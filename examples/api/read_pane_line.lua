local adapter = require("libtmux.runtime.luv")
---@diagnostic disable-next-line: different-requires
local uv = require("luv")

if arg[1] == "--worker" then
    io.stdout:setvbuf("no")
    local a, b = assert(io.read("*l")):match("^sum (%d+) (%d+)$")
    assert(a and b, "expected sum and two integers")
    local sum = assert(tonumber(a)) + assert(tonumber(b))
    io.write("working\n")
    io.write("result=", tostring(sum), "\n")
    for _ in io.lines() do
    end
    return
end

local function must(value, err)
    if err ~= nil then
        error(tostring(err), 0)
    end
    return assert(value)
end

local binary = os.getenv("TMUX_BIN") or "/usr/bin/tmux"
local script = assert(uv.fs_realpath(arg[0]))
local reply = must(adapter.run(function(runtime)
    local owned = must(runtime:start_server({ binary = binary }):await())
    local created = must(owned.server
        :new_session({
            name = "calc",
            argv = { assert(uv.exepath()), script, "--worker" },
        })
        :await())
    local pane = created.pane
    local observation = must(owned.server:observe(created.session):await())
    local lines = must(observation:watch_pane_lines(pane):await())
    must(pane:send_text("sum 19 23"):await())
    must(pane:send_keys({ "Enter" }):await())
    local line, err = lines:next({ prefix = "result=", timeout = 5000 }):await()
    must(observation:close():await())
    must(owned:stop():await())
    return line, err
end))
assert(reply == "result=42", reply)
print(reply)
