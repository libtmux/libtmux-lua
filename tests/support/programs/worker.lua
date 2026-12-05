-- Lets test_fixture check cancellation in a separate process. The fixture case reports its
-- directory, socket, server pid and pane pid. The group case interrupts a wait after leader exit.
local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$")
package.path = here .. "/../../../scripts/?.lua;" .. here .. "/../../../?.lua;" .. package.path
require("support.repo").use_rocks()
local child = require("tests.support.child")
local fixture = require("tests.support.fixture")
local uv = require("support.uv")

child.watch_signals()
if arg[1] == "group" then
    local program = child.spawn({ "/bin/sh", "-c", "/bin/sleep 2 & printf '%s\\n' $!" }, {
        process_group = true,
    })
    assert(
        child.pump(function()
            return program.exited and tonumber(program:output()) ~= nil
        end, fixture.DEADLINE),
        "the group leader did not exit"
    )
    local holder = assert(tonumber(program:output()))
    assert(child.alive(holder), "the pipe holder did not outlive the group leader")
    assert(uv.kill(uv.os_getpid(), "sigterm"))
    local ok, failure = pcall(program.finish, program, 1)
    local remaining = child.wait_gone({ holder }, 0.2)
    local closed, cleanup = pcall(program.close, program)
    if #remaining > 0 then
        uv.kill(holder, "sigkill")
        assert(#child.wait_gone({ holder }, fixture.DEADLINE) == 0)
        io.write("holder needed cleanup\n")
        assert(not closed, "close reported success with a live group")
    else
        assert(closed, cleanup)
    end
    assert(not ok and failure == child.CANCELLED, "SIGTERM did not interrupt the wait")
    os.exit(128 + assert(child.cancelled))
end

local ok, failure = pcall(fixture.with, function(f)
    io.write(f.path, "\n", f.socket, "\n", f.server_pid, "\n", f.pane_pids[1], "\n")
    io.flush()
    child.pump(function()
        return false
    end, 60)
end)
os.exit(ok and 0 or (failure == child.CANCELLED and 143 or 1))
