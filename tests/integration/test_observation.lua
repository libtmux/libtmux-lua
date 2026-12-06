-- Public session leases share a native client and preserve borrowed topology.
local test = require("luaunit")
local fixture = require("tests.support.fixture")
local repo = require("support.repo")
local M = {}

local TOPOLOGY = "#{session_id};#{pane_id};#{window_id};#{window_width};#{window_height}"

local function run_case(host, mode)
    fixture.with(function(f)
        fixture.require_control(f)
        f:run("resize-window", "-t", "fixture:0", "-x", "121", "-y", "37")
        local before = f:out("display-message", "-p", "-t", "fixture:0.0", TOPOLOGY)
        local result = f:program(host, "observation", {
            LIBTMUX_OUTPUT_SCRIPT = repo.root .. "/tests/support/programs/output.lua",
            LIBTMUX_OBSERVATION_CASE = mode,
        }, { timeout = mode == "deadlines" and 3 or nil })
        test.assertStrContains(result.stdout, "shared observation passed")
        test.assertEquals(f:out("display-message", "-p", "-t", "fixture:0.0", TOPOLOGY), before)
        test.assertEquals(f:out("list-clients"), "")
    end)
end

fixture.each_host(M, "shared_client_streams_and_reopen_after_native_cleanup", function(host)
    run_case(host)
end)
fixture.each_host(M, "watch_reads_validate_both_limits_and_remain_readable", function(host)
    run_case(host, "deadlines")
end)

return M
