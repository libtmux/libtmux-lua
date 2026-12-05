-- Public session leases share a native client and preserve borrowed topology.
local test = require("luaunit")
local child = require("tests.support.child")
local fixture = require("tests.support.fixture")
local repo = require("support.repo")
local M = {}

local TOPOLOGY = "#{session_id};#{pane_id};#{window_id};#{window_width};#{window_height}"

fixture.each_host(M, "shared_client_streams_and_reopen_after_native_cleanup", function(host)
    fixture.with(function(f)
        fixture.require_control(f)
        f:run("resize-window", "-t", "fixture:0", "-x", "121", "-y", "37")
        local before = f:out("display-message", "-p", "-t", "fixture:0.0", TOPOLOGY)
        local result = f:program(host, "observation", {
            LIBTMUX_OUTPUT_SCRIPT = repo.root .. "/tests/support/programs/output.lua",
        })
        test.assertStrContains(result.stdout, "shared observation passed")
        test.assertEquals(f:out("display-message", "-p", "-t", "fixture:0.0", TOPOLOGY), before)
        test.assertEquals(f:out("list-clients"), "")
    end)
end)

fixture.each_host(M, "read_complete_reply_after_a_partial_timeout", function(host)
    fixture.with(function(f)
        fixture.require_control(f)
        local result = f:program(host, "observation", {
            LIBTMUX_OBSERVATION_CASE = "reply",
            LIBTMUX_OUTPUT_SCRIPT = repo.root .. "/tests/support/programs/output.lua",
        })
        test.assertStrContains(result.stdout, "complete reply passed")
        test.assertEquals(f:out("list-clients"), "")
    end)
end)

function M.test_result_example_reports_the_reply_or_required_tmux_release()
    fixture.with(function(f)
        local version = f:version()
        local env = fixture.environment({
            TMUX_BIN = f.binary,
            TMPDIR = assert(os.getenv("TMUX_TMPDIR")),
        })
        local result = child.run({ fixture.lua(), "examples/api/read_pane_line.lua" }, {
            cwd = repo.root,
            env = env,
            timeout = 6,
        })
        if fixture.at_least(version, 3, 7) then
            test.assertEquals(result.code, 0, result.stderr)
            test.assertEquals(result.stdout, "result=42\n")
        else
            test.assertNotEquals(result.code, 0)
            test.assertStrContains(result.stderr, "control observation requires tmux 3.7")
        end
    end)
end

return M
