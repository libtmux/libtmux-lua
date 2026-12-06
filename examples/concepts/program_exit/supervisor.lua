---@type any
---@diagnostic disable-next-line: different-requires
local uv = require("luv")

local variable = "LIBTMUX_LUA_CONCEPT_LAUNCH"
local identity = os.getenv(variable)
if not identity then
    return
end
assert(uv.os_unsetenv(variable))
local socket, executable = ...
local argv = { select(3, ...) }
local pipe = assert(uv.new_pipe(false))
local hangup = assert(uv.new_signal())
local interrupt = assert(uv.new_signal())
local child

local function close_signals()
    if not hangup:is_closing() then
        hangup:close()
        interrupt:close()
    end
end

local function disconnect()
    if not pipe:is_closing() then
        pipe:close()
    end
    if child then
        child:kill("sigkill")
    else
        close_signals()
    end
end

local function send(frame, final)
    if pipe:is_closing() then
        close_signals()
        return
    end
    if
        not pipe:write(frame, function(err)
            if err or final then
                disconnect()
            end
        end)
    then
        disconnect()
    end
end

assert(hangup:start("sighup", disconnect))
-- Ctrl-C reaches the child in the same foreground process group. Stay to reap it.
assert(interrupt:start("sigint", function() end))
pipe:connect(socket, function(err)
    if err then
        disconnect()
        return
    end
    local started = false
    if
        not pipe:read_start(function(read_error, bytes)
            if read_error or bytes ~= "S" or started then
                disconnect()
                return
            end
            started = true
            local _, cause
            child, _, cause = uv.spawn(
                executable,
                { args = argv, stdio = { 0, 1, 2 } },
                function(code, signal)
                    child:close()
                    child = nil
                    local status = signal == 0 and ("exit %d\n"):format(code)
                        or ("signal %d\n"):format(signal)
                    send(status, true)
                end
            )
            if child then
                send("started\n")
            else
                send(("spawn_failed %s\n"):format(cause or "UNKNOWN"), true)
            end
        end)
    then
        disconnect()
        return
    end
    send(identity .. "\n")
end)

uv.run("default")
