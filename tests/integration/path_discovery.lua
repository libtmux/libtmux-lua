local host = rawget(_G, "vim")
local adapter = require(host and "libtmux.runtime.nvim" or "libtmux.runtime.luv")
---@diagnostic disable-next-line: different-requires
local uv = host and (host.uv or host.loop) or require("luv")
local mode = assert(os.getenv("LIBTMUX_PATH_CASE"))
local directory = assert(os.getenv("LIBTMUX_PATH_DIRECTORY"))
local binary = directory .. "/bin/tmux"
local real = assert(os.getenv("LIBTMUX_TEST_TMUX"))

local function must(value, err)
    assert(value, tostring(err))
    return value
end

-- Change both inputs before the operation can start.
local function submitted(submit)
    local cwd = assert(uv.cwd())
    assert(uv.chdir(directory))
    assert(uv.os_setenv("PATH", "directory:no-execute:bin"))
    local request = submit()
    assert(uv.chdir(cwd))
    assert(uv.os_setenv("PATH", directory .. "/missing"))
    return request
end

local function refused(request, code, operation, effect)
    local value, err = request:await()
    assert(value == nil and err, "expected an error from " .. operation)
    assert(err.code == code, tostring(err))
    assert(err.operation == operation, "unexpected operation " .. tostring(err.operation))
    assert(err.effect == effect, "unexpected effect " .. tostring(err.effect))
end

local function count_selected()
    local spawn, calls = uv.spawn, 0
    uv.spawn = function(path, ...)
        if path == binary then
            calls = calls + 1
        end
        return spawn(path, ...)
    end
    return function()
        uv.spawn = spawn
        assert(calls > 0, "the captured executable was never used")
    end
end

local cases = {}

function cases.lookup(rt)
    assert(type(rt.find_tmux) == "function", "the runtime has no public tmux lookup")
    local found = submitted(function()
        return rt:find_tmux()
    end)
    assert(must(found:await()) == binary)
    local cwd = assert(uv.cwd())
    assert(uv.chdir(directory .. "/bin"))
    assert(uv.os_setenv("PATH", ""))
    local local_tmux = rt:find_tmux()
    assert(uv.chdir(cwd))
    assert(uv.os_setenv("PATH", directory .. "/missing"))
    assert(must(local_tmux:await()) == binary)
end

function cases.start(rt)
    local observed = count_selected()
    local request = submitted(function()
        return rt:start_server()
    end)
    local owned = must(request:await())
    must(owned:stop():await())
    observed()
end

function cases.connect(rt)
    local owned = must(rt:start_server({ binary = real }):await())
    local observed = count_selected()
    local options = { socket_path = owned.socket_path }
    local request = submitted(function()
        return rt:connect(options)
    end)
    options.binary = "tmux"
    local server = must(request:await())
    must(server:close():await())
    observed()
    must(owned:stop():await())
end

function cases.scope(rt)
    local observed = count_selected()
    local options = {}
    local socket
    local request = submitted(function()
        return rt:with_server(options, function(server, owned)
            socket = owned.socket_path
            return must(server:snapshot():await()).sessions
        end)
    end)
    options.binary = "tmux"
    assert(#must(request:await()) == 0)
    assert(socket and uv.fs_stat(socket) == nil, "the scope left its socket")
    observed()
end

function cases.errors(rt)
    assert(uv.os_setenv("PATH", directory .. "/missing"))
    local spawn = uv.spawn
    uv.spawn = function()
        error("binary selection failure tried to send a tmux command", 0)
    end
    refused(rt:start_server({}), "invalid_endpoint", "start_server", "not_sent")
    refused(
        rt:with_server({}, function()
            error("missing executable entered the body", 0)
        end),
        "invalid_endpoint",
        "with_server",
        "not_sent"
    )
    refused(rt:connect({}), "invalid_endpoint", "connect", "not_sent")
    refused(rt:find_tmux(), "invalid_endpoint", "find_tmux", "not_sent")
    refused(rt:connect(false), "invalid_options", "connect", "not_sent")
    refused(rt:start_server({ binary = "tmux" }), "invalid_endpoint", "start_server", "not_sent")
    refused(rt:connect({ binary = "tmux" }), "invalid_endpoint", "connect", "not_sent")
    refused(
        rt:with_server({ binary = "tmux" }, function() end),
        "invalid_endpoint",
        "with_server",
        "not_sent"
    )
    uv.spawn = spawn
    local owned = must(rt:start_server({ binary = real }):await())
    local peer = must(rt:connect({ binary = real, socket_path = owned.socket_path }):await())
    must(peer:close():await())
    must(owned:stop():await())
end

function cases.cancel_lookup(rt)
    local spawn, stat = uv.spawn, uv.fs_stat
    uv.spawn = function()
        error("cancelled lookup tried to send a tmux command", 0)
    end
    local function cancel(operation, submit)
        local request, seen
        uv.fs_stat = function(path, callback)
            if path ~= binary then
                return stat(path, callback)
            end
            assert(type(callback) == "function", "executable search blocked on stat")
            return stat(path, function(err, value)
                seen = true
                assert(request:cancel())
                callback(err, value)
            end)
        end
        request = submitted(submit)
        refused(request, "cancelled", operation, "not_sent")
        uv.fs_stat = stat
        assert(seen, "no native lookup was cancelled")
    end
    cancel("start_server", function()
        return rt:start_server({})
    end)
    cancel("with_server", function()
        return rt:with_server({}, function()
            error("cancelled lookup entered the body", 0)
        end)
    end)
    cancel("connect", function()
        return rt:connect({})
    end)
    cancel("find_tmux", function()
        return rt:find_tmux()
    end)
    uv.spawn = spawn
end

function cases.cancel_started(rt)
    local spawn = uv.spawn
    local request, saw_start
    uv.spawn = function(path, options, callback)
        for _, argument in ipairs(options.args or {}) do
            if argument == "start-server" then
                return spawn(path, options, function(code, signal)
                    callback(code, signal)
                    saw_start = code == 0
                    assert(request:cancel())
                end)
            end
        end
        return spawn(path, options, callback)
    end
    request = rt:with_server({ binary = real }, function()
        error("cancelled startup entered the body", 0)
    end)
    refused(request, "cancelled", "with_server", "unknown")
    uv.spawn = spawn
    assert(saw_start, "tmux did not complete the startup command")
end

local function work(runtime)
    assert(cases[mode])(runtime)
    return mode .. " passed"
end

if host then
    adapter.start(work, function(value, err)
        if err then
            io.stderr:write(tostring(err), "\n")
            host.cmd("cquit 1")
        else
            io.stdout:write(value, "\n")
            host.cmd("qa!")
        end
    end)
else
    print(must(adapter.run(work)))
end
