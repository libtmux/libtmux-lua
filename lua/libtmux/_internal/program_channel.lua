local errors = require("libtmux._internal.error")
local M, Channel = {}, {}
Channel.__index = Channel

local FRAME_LIMIT = 128

local function failure(code, message, cause)
    return errors.new(code, message, { operation = "program.channel", cause = cause })
end

local function hex(bytes)
    return (bytes:gsub(".", function(byte)
        return ("%02x"):format(byte:byte())
    end))
end

function Channel:_notify()
    for wake in pairs(self.waiters) do
        wake()
    end
    if self.updated then
        self.updated()
    end
    if self.close_done and (self.result or self.status_ended) then
        if
            self.granted
            and not self.result
            and not self.spawn_failed
            and not self.terminal_error_observed
        then
            self.close_error = self.start_error
        end
        self:_shutdown()
    end
end

function Channel:wait_until(predicate, deadline)
    return self.runtime:_logical_request({
        deadline = deadline,
        operation = "program.channel",
        start = function(settle, retire)
            local function wake()
                if deadline and self.runtime._driver.now() >= deadline then
                    self.waiters[wake] = nil
                    settle(nil, failure("deadline_exceeded", "request deadline expired"))
                    retire()
                elseif predicate() then
                    self.waiters[wake] = nil
                    settle(true)
                    retire()
                end
            end
            self.waiters[wake] = true
            wake()
            return function()
                self.waiters[wake] = nil
                retire()
            end
        end,
    })
end

function Channel:_close_handle(handle)
    if handle and not handle:is_closing() then
        self.closing_handles = self.closing_handles + 1
        handle:close(function()
            self.closing_handles = self.closing_handles - 1
            self:_retire()
        end)
    end
end

function Channel:_remove_directory()
    if not self.directory then
        return
    end
    local removed, err = self.uv.fs_rmdir(self.directory)
    if removed then
        self.directory = nil
    end
    return err
end

function Channel:_retire()
    if not self.shutdown or self.closing_handles ~= 0 or not self.close_done then
        return
    end
    local done = self.close_done
    self.close_done = nil
    self.budget:release(self.charged)
    self.charged, self.chunks = 0, {}
    done(self:_remove_directory() or self.close_error)
end

function Channel:_shutdown()
    if self.shutdown then
        return
    end
    self.shutdown = true
    if self.cancel_close then
        self.cancel_close()
        self.cancel_close = nil
    end
    self:_close_handle(self.status_listener)
    self:_close_handle(self.output_listener)
    self:_close_handle(self.status)
    self:_close_handle(self.output)
    self:_retire()
end

function Channel:_end_status(cause)
    if self.status_ended then
        return
    end
    self.status_ended = true
    self:_close_handle(self.status)
    if not self.result and not self.start_error then
        self.start_error = failure("program_unknown", "program supervisor connection ended", cause)
    end
    self:_notify()
end

function Channel:send(message)
    if not self.status or self.status_ended or self.status:is_closing() then
        return nil, self.start_error or failure("program_unknown", "program supervisor is gone")
    end
    local written, err = self.status:write(message, function(cause)
        if cause then
            self:_end_status(cause)
        end
    end)
    if not written then
        self:_end_status(err)
        return nil, self.start_error
    end
    return true
end

function Channel:_status_line(line)
    if not self.pid then
        local token, pid, scope = line:match("^hello (%x+) (%d+) (%a+)$")
        if token ~= self.token or (scope ~= "tree" and scope ~= "direct") then
            self:_end_status("program supervisor identity differs")
            return
        end
        self.pid, self.scope = pid, scope
    elseif not self.started and self.granted then
        if line == "started" then
            self.started = true
        else
            local errno = line:match("^spawn_failed ([A-Z0-9_]+)$")
            if errno then
                self.spawn_failed = true
                self.start_error = failure("spawn_failed", errno)
            end
            self:_end_status("program did not acknowledge startup")
        end
    elseif not self.result and self.started then
        local errno = line:match("^cleanup_failed ([A-Z0-9_]+)$")
        if errno then
            self.cleanup_error =
                failure("cleanup_failed", "program supervisor cleanup failed", errno)
        else
            local kind, number = line:match("^(%a+) (%d+)$")
            number = tonumber(number)
            if kind == "exit" and number <= 255 then
                self.result = { kind = "exit", exit_code = number }
            elseif kind == "signal" and number > 0 and number <= 127 then
                self.result = { kind = "signal", signal = number }
            else
                self:_end_status("program supervisor sent an invalid status")
            end
        end
    else
        self:_end_status("program supervisor sent an unexpected status")
    end
    self:_notify()
end

function Channel:_retain(data)
    self.output_total = self.output_total + #data
    if self.output_lost or #data == 0 then
        return
    end
    local size = math.min(#data, self.limit - self.output_bytes)
    if size > 0 then
        local charge = size + 32
        if self.budget:retain(charge) then
            self.charged = self.charged + charge
            self.output_bytes = self.output_bytes + size
            self.chunks[#self.chunks + 1] = data:sub(1, size)
        else
            self.output_lost = true
        end
    end
    if size < #data then
        self.output_lost = true
    end
end

function Channel:_raw(data)
    if self.fenced or self.output_ended then
        return
    end
    local bytes = self.tail .. data
    local start = bytes:find(self.fence, 1, true)
    if start then
        self:_retain(bytes:sub(1, start - 1))
        self.fenced, self.tail = true, ""
        self:_notify()
        return
    end
    local through = #bytes - #self.fence + 1
    if through > 0 then
        self:_retain(bytes:sub(1, through))
        self.tail = bytes:sub(through + 1)
    else
        self.tail = bytes
    end
end

function Channel:_end_output(cause)
    if not self.output_ended then
        self:_retain(self.tail)
        self.tail, self.output_ended, self.output_cause = "", true, cause
        self:_close_handle(self.output)
        self:_notify()
    end
end

function Channel:output_result()
    local dropped = self.output_total - self.output_bytes
    return {
        bytes = table.concat(self.chunks),
        source = "tmux_pipe_pane",
        complete = self.fenced == true and dropped == 0,
        truncated = dropped > 0,
        dropped_bytes = dropped,
        error = not self.fenced and failure(
            "output_gap",
            "terminal stream ended without the program fence",
            self.output_cause
        ) or nil,
    }
end

function Channel:_listen(name, path)
    local listener = assert(self.uv.new_pipe(false))
    self[name .. "_listener"] = listener
    assert(listener:bind(path))
    local end_peer = name == "status" and self._end_status or self._end_output
    assert(listener:listen(1, function(accept_error)
        if accept_error or self.shutdown then
            return end_peer(self, accept_error)
        end
        local peer, cause = self.uv.new_pipe(false)
        if not peer then
            return end_peer(self, cause)
        end
        self[name] = peer
        local accepted, accept_cause = listener:accept(peer)
        self:_close_handle(listener)
        if not accepted then
            return end_peer(self, accept_cause)
        end
        self.accepted_listeners = self.accepted_listeners + 1
        if self.accepted_listeners == 2 then
            -- Listener close unlinks its socket name synchronously.
            -- Retirement retries if the directory cannot be removed here.
            self:_remove_directory()
        end
        local partial = ""
        local reading, read_cause = peer:read_start(function(err, data)
            if err or not data then
                return end_peer(self, err)
            end
            if name == "output" and self.output_ready then
                return self:_raw(data)
            end
            local bytes = partial .. data
            while true do
                local newline = bytes:find("\n", 1, true)
                if (newline or #bytes) > FRAME_LIMIT then
                    return end_peer(self, "program frame exceeds its byte limit")
                elseif not newline then
                    partial = bytes
                    return
                end
                local line = bytes:sub(1, newline - 1)
                bytes = bytes:sub(newline + 1)
                if name == "output" then
                    if line ~= "output " .. self.output_token then
                        return end_peer(self, "program output identity differs")
                    end
                    self.output_ready = true
                    self:_notify()
                    return self:_raw(bytes)
                end
                self:_status_line(line)
                if self.status_ended then
                    return
                end
            end
        end)
        if not reading then
            end_peer(self, read_cause)
        end
    end))
end

function M.open(runtime, limit)
    local uv = runtime._driver.uv
    local random, random_error = uv.random(48)
    if not random then
        return nil,
            failure("host_error", "cannot generate program channel identities", random_error)
    end
    local directory, directory_error = uv.fs_mkdtemp("/tmp/libtmux-lua-program-XXXXXX")
    if not directory then
        return nil,
            failure("host_error", "cannot create a private program directory", directory_error)
    end
    local fence_token = hex(random:sub(33))
    local channel = setmetatable({
        runtime = runtime,
        uv = uv,
        directory = directory,
        token = hex(random:sub(1, 16)),
        output_token = hex(random:sub(17, 32)),
        fence_token = fence_token,
        -- Private OSC 697 framing marker emitted by program_supervisor.lua after exit.
        fence = "\027]697;libtmux-program=" .. fence_token .. "\007",
        status_path = directory .. "/status",
        output_path = directory .. "/output",
        limit = limit,
        chunks = {},
        output_total = 0,
        output_bytes = 0,
        charged = 0,
        tail = "",
        accepted_listeners = 0,
        closing_handles = 0,
        waiters = {},
    }, Channel)
    local lease, err = runtime:_resource(function(done)
        channel.close_done = done
        if
            channel.granted
            and not channel.result
            and not channel.spawn_failed
            and not channel.terminal_error_observed
        then
            if channel.status_ended then
                channel.close_error = channel.start_error
            elseif channel:send("X") then
                channel.cancel_close = runtime._driver.timer(1200, function()
                    channel.close_error =
                        failure("cleanup_failed", "program supervisor did not acknowledge stop")
                    channel:_shutdown()
                end)
                return
            end
        end
        channel:_shutdown()
    end)
    if not lease then
        uv.fs_rmdir(directory)
        return nil, err
    end
    channel.lease = lease
    channel.budget = assert(lease:_budget(limit + 1048576))
    local ok, cause = pcall(function()
        channel:_listen("status", channel.status_path)
        channel:_listen("output", channel.output_path)
    end)
    if not ok then
        lease:close():await()
        return nil, failure("host_error", "cannot listen on a private program socket", cause)
    end
    return channel
end

return M
