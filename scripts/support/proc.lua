-- Run a program to completion on luv: no shell, an explicit environment, bounded time.
local process_group = require("support.process_group")
local uv = require("support.uv")

local M = {}

-- A write to a pipe whose reader has exited raises SIGPIPE, which kills a process that leaves it at
-- its default. A child that exits without reading its input is ordinary, so the write fails with
-- EPIPE instead: libuv handles the signal once something listens for it.
local sigpipe = assert(uv.new_signal())
sigpipe:unref()
sigpipe:start("sigpipe", function() end)

---@param env table<string, string>
---@return string[]
local function environment_list(env)
    local list = {}
    for name, value in pairs(env) do
        list[#list + 1] = name .. "=" .. value
    end
    table.sort(list)
    return list
end

--- This process's environment as a table. Children inherit it unless they are given another.
---@return table<string, string>
function M.environment()
    return uv.os_environ()
end

-- One pipe preserves the order of writes to stdout and stderr.
local function merged_output()
    local pipe = assert(uv.new_pipe(false))
    local pair, failure = uv.pipe({ nonblock = true })
    if not pair then
        pipe:close()
        error(failure, 0)
    end
    local opened, reason = pipe:open(pair.read)
    if not opened then
        pipe:close()
        uv.fs_close(pair.read)
        uv.fs_close(pair.write)
        error(reason, 0)
    end
    return pipe, pair.write
end

---@class support.RunOptions
---@field cwd? string
---@field env? table<string, string> Replaces the whole environment. Defaults to this process's.
---@field stdin? string Written to the child's standard input, which is then closed.
---@field timeout? number Seconds to run the child and drain its pipes.
---@field inherit? boolean Give the child this process's standard streams instead of capturing them.
---@field output? fun(chunk: string) Consume merged stdout and stderr as they arrive.

---@class support.RunResult
---@field code integer
---@field signal integer
---@field stdout string
---@field stderr string
---@field timed_out boolean
---@field cleanup_error? string Why group cleanup could not be confirmed or requested.

--- Runs argv, waits, and returns its exit code, signal and captured output.
---@param argv string[]
---@param opts? support.RunOptions
---@return support.RunResult
function M.run(argv, opts)
    opts = opts or {}
    local result = { code = -1, signal = 0, stdout = "", stderr = "", timed_out = false }
    local input, out, err, output_fd
    local stdio
    if opts.inherit then
        stdio = { 0, 1, 2 }
    else
        if opts.output then
            out, output_fd = merged_output()
        else
            out, err = uv.new_pipe(false), uv.new_pipe(false)
        end
        input = opts.stdin and uv.new_pipe(false) or nil
        stdio = { input or 0, output_fd or out, output_fd or err }
    end
    local open = 0
    local timer
    local function closed()
        open = open - 1
        -- Keep the deadline until the process and its streams close.
        if timer and open == 1 then
            timer:stop()
            timer:close(closed)
            timer = nil
        end
    end
    local function close_input()
        if input then
            input:close(closed)
            input = nil
        end
    end
    local chunks = { stdout = {}, stderr = {} }
    local reading = {}
    local function release(pipe)
        if reading[pipe] then
            reading[pipe] = nil
            pipe:read_stop()
            pipe:close(closed)
        end
    end
    local function collect(pipe, name)
        open = open + 1
        reading[pipe] = true
        pipe:read_start(function(read_error, data)
            assert(not read_error, read_error)
            if data then
                if opts.output then
                    opts.output(data)
                else
                    chunks[name][#chunks[name] + 1] = data
                end
            else
                release(pipe)
            end
        end)
    end
    local handle, started
    local exited = false
    open = open + 1
    handle, started = uv.spawn(argv[1], {
        args = { unpack(argv, 2) },
        env = environment_list(opts.env or uv.os_environ()),
        cwd = opts.cwd,
        stdio = stdio,
        -- A timeout ends the child's whole process group, so the child leads one. A child given
        -- this process's own streams stays in its session, for programs that need the terminal.
        detached = opts.timeout ~= nil and not opts.inherit,
    }, function(code, signal)
        exited = true
        result.code, result.signal = code, signal
        handle:close(closed)
    end)
    if output_fd then
        uv.fs_close(output_fd)
    end
    if not handle then
        for _, pipe in pairs({ input, out, err }) do
            pipe:close()
        end
        error("cannot start " .. argv[1] .. ": " .. tostring(started), 0)
    end
    local group = opts.timeout ~= nil and not opts.inherit and process_group.open(started) or nil
    local group_error
    if out then
        collect(out, "stdout")
    end
    if err then
        collect(err, "stderr")
    end
    if input then
        open = open + 1
        input:write(opts.stdin, function()
            if input then
                input:shutdown(close_input)
            end
        end)
    end
    if opts.timeout then
        timer = uv.new_timer()
        open = open + 1
        timer:start(opts.timeout * 1000, 0, function()
            result.timed_out = true
            local killed_group
            if group then
                killed_group, group_error = group:kill(not exited)
            end
            if not killed_group and not exited then
                handle:kill("sigkill")
            end
            -- A descendant outside the group can still hold a pipe open.
            close_input()
            release(out)
            release(err)
        end)
    end
    -- A caller's own handles, such as a listening socket, keep the loop alive, so run it only until
    -- this child is finished.
    while open > 0 do
        uv.run("once")
    end
    if group then
        group:close()
    end
    result.cleanup_error = group_error
    result.stdout = table.concat(chunks.stdout)
    result.stderr = table.concat(chunks.stderr)
    return result
end

---@class support.CommandOptions
---@field cwd? string
---@field env? table<string, string> Added to the inherited environment.
---@field unset? string[] Names to remove before applying env.
---@field stdin? string Written to the child, then closed.

--- Capture stdout for parsing and include both streams when the command fails.
---@param argv string[]
---@param opts? support.CommandOptions
---@return integer status
---@return string output
function M.output(argv, opts)
    opts = opts or {}
    local env = M.environment()
    local cwd = opts.cwd
    if cwd then
        env.PWD = uv.fs_realpath(cwd) or cwd
    end
    for _, name in ipairs(opts.unset or {}) do
        env[name] = nil
    end
    for name, value in pairs(opts.env or {}) do
        env[name] = value
    end
    local result = M.run(argv, { cwd = cwd, env = env, stdin = opts.stdin })
    local status = result.signal ~= 0 and 128 + result.signal or result.code
    return status, status == 0 and result.stdout or result.stdout .. result.stderr
end

---@param argv string[]
---@param opts? support.CommandOptions
---@return string
function M.check(argv, opts)
    local status, output = M.output(argv, opts)
    if status ~= 0 then
        error(("%s failed (%d): %s"):format(argv[1], status, output), 0)
    end
    return output
end

return M
