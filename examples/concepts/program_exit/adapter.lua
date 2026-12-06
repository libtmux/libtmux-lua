local adapter = require("libtmux.runtime.luv")
local errors = require("libtmux._internal.error")
local process = require("libtmux._internal.process")
---@type any
---@diagnostic disable-next-line: different-requires
local uv = require("luv")

local M = { run = adapter.run }
local IDENTITY = "LIBTMUX_LUA_CONCEPT_LAUNCH"
local FRAME_LIMIT = 64

local function must(value, err)
    if not value then
        error(tostring(err), 0)
    end
    return value
end

local function now()
    return tonumber(uv.hrtime()) / 1e6
end

local source = debug.getinfo(1, "S").source:sub(2)
local supervisor =
    must(uv.fs_realpath(source)):gsub("adapter%.lua$", "supervisor.lua")

local function decode(frame)
    local kind, number = frame:match("^(%a+) (%d+)$")
    number = tonumber(number)
    if
        kind == "exit" and number <= 255
        or kind == "signal" and number > 0 and number <= 127
    then
        return { kind = kind, number = number }
    end
    return { kind = "unknown" }
end

local function mailbox(runtime)
    local saved, waiters = nil, {}
    local function publish(result)
        if not saved then
            saved = result
            for wake in pairs(waiters) do
                wake(result)
            end
        end
    end
    local function wait(deadline)
        return runtime:_logical_request({
            deadline = deadline,
            bytes = FRAME_LIMIT,
            start = function(settle, retire)
                local function wake(result)
                    waiters[wake] = nil
                    settle({
                        kind = result.kind,
                        number = result.number,
                        cause = result.cause,
                    })
                    retire()
                end
                if saved then
                    wake(saved)
                else
                    waiters[wake] = true
                end
                return function()
                    waiters[wake] = nil
                    retire()
                end
            end,
        })
    end
    return publish, wait
end

function M.launch(runtime, session, argv)
    local launch, invalid = process.prepare(argv)
    if not launch then
        return nil, invalid
    end
    local deadline = now() + 750
    local identity = must(uv.random(16)):gsub(".", function(byte)
        return ("%02x"):format(byte:byte())
    end)
    local directory = must(uv.fs_mkdtemp("/tmp/libtmux-lua-job-XXXXXX"))
    local socket = directory .. "/job.sock"
    local listener, peer
    local cleanup, closing = nil, 0

    local function remove_directory()
        if cleanup and closing == 0 then
            local done = cleanup
            cleanup = nil
            local _, err = uv.fs_rmdir(directory)
            done(err)
        end
    end

    local function close(handle)
        if handle and not handle:is_closing() then
            closing = closing + 1
            handle:close(function()
                closing = closing - 1
                remove_directory()
            end)
        end
    end

    local lease, err = runtime:_resource(function(done)
        cleanup = done
        close(listener)
        close(peer)
        remove_directory()
    end)
    if not lease then
        must(uv.fs_rmdir(directory))
        return nil, err
    end

    local publish_start, wait_start = mailbox(runtime)
    local publish_exit, wait_exit = mailbox(runtime)
    local phase = "identity"
    local function finish(result)
        if phase ~= "finished" then
            phase = "finished"
            lease:close()
            publish_start(result)
            publish_exit(result)
        end
    end
    local function lost()
        finish({ kind = "unknown" })
    end

    local creation
    local function grant()
        if not creation or phase ~= "permission" then
            return
        end
        if now() >= deadline then
            lost()
            return
        end
        phase = "startup"
        if
            not peer:write("S", function(write_error)
                if write_error then
                    lost()
                end
            end)
        then
            lost()
        end
    end

    local function receive(line)
        if phase == "startup" and now() >= deadline then
            lost()
        elseif phase == "identity" and line == identity then
            phase = "permission"
            grant()
        elseif phase == "startup" and line == "started" then
            phase = "exit"
            publish_start({ kind = "started" })
        elseif
            phase == "startup" and line:match("^spawn_failed [A-Z0-9_]+$")
        then
            finish({ kind = "spawn_failed", cause = line:sub(14) })
        elseif phase == "exit" then
            finish(decode(line))
        else
            lost()
        end
    end

    listener = must(uv.new_pipe(false))
    must(listener:bind(socket))
    must(listener:listen(1, function(accept_error)
        if accept_error then
            lost()
            return
        end
        peer = uv.new_pipe(false)
        if not peer or not listener:accept(peer) then
            lost()
            return
        end
        close(listener)
        local pending = ""
        if
            not peer:read_start(function(read_error, bytes)
                if
                    read_error
                    or bytes == nil
                    or #pending + #bytes > FRAME_LIMIT
                then
                    lost()
                    return
                end
                pending = pending .. bytes
                while phase ~= "finished" do
                    local newline = pending:find("\n", 1, true)
                    if not newline then
                        break
                    end
                    local line = pending:sub(1, newline - 1)
                    pending = pending:sub(newline + 1)
                    receive(line)
                end
            end)
        then
            lost()
        end
    end))

    local command = { must(uv.exepath()), supervisor, socket }
    for _, value in ipairs(launch.argv) do
        command[#command + 1] = value
    end
    -- tmux reuses argv on respawn. This value belongs to the initial spawn.
    creation, err = session
        :new_window({
            argv = command,
            cwd = uv.cwd(),
            process = { deadline = deadline },
            environment = { [IDENTITY] = identity },
        })
        :await()
    if not creation then
        lost()
        local _, cleanup_error = lease:close():await()
        return nil, cleanup_error or err
    end
    grant()

    local pane = creation.pane
    local startup, reason = wait_start(deadline):await()
    if not startup or startup.kind ~= "started" then
        lost()
        local _, channel_error = lease:close():await()
        local _, kill_error = pane:kill({ process = { timeout = 250 } }):await()
        local cleanup_error = channel_error or kill_error
        if startup and startup.kind == "spawn_failed" then
            return nil,
                errors.new(
                    "spawn_failed",
                    startup.cause,
                    { cleanup_error = cleanup_error }
                )
        end
        return nil,
            errors.new(
                "launch_unknown",
                "supervisor did not acknowledge command startup",
                {
                    effect = "unknown",
                    cause = reason,
                    cleanup_error = cleanup_error,
                }
            )
    end

    return {
        pane = pane,
        directory = directory,
        close = function(_)
            lost()
            return lease:close()
        end,
        wait = function(_, limit)
            return wait_exit(limit)
        end,
    }
end

return M
