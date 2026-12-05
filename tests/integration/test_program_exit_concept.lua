local child = require("tests.support.child")
local fixture = require("tests.support.fixture")
local repo = require("support.repo")
local fs = require("support.fs")
local test = require("luaunit")

local M = {}
local concept = "examples/concepts/program_exit/"

local function run(argv)
    local env = fixture.environment({ TMUX_BIN = fixture.tmux() })
    return child.run(argv, { env = env, cwd = repo.root, timeout = 3 })
end

local function demo(...)
    return run({ fixture.lua(), concept .. "run.lua", "--", ... })
end

function M.test_the_same_visible_done_leads_to_two_different_build_results()
    local command = { fixture.lua(), concept .. "check.lua" }
    for _, case in ipairs({
        { source = "lua/libtmux/init.lua", status = 0 },
        { source = "README.md", status = 23 },
    }) do
        local direct = run({ command[1], command[2], case.source })
        test.assertEquals(direct.code, case.status)
        test.assertEquals(direct.stdout, "done\n")

        local result = demo(command[1], command[2], case.source)
        test.assertEquals(result.stderr, "")
        test.assertEquals(result.code, case.status)
        test.assertEquals(
            result.stdout,
            ("pane closed\njob exited %d\nscreen unavailable\n"):format(case.status)
        )
    end
end

function M.test_exit_143_and_sigterm_are_distinct()
    local exited = demo("/bin/sh", "-c", "exit 143")
    local signaled = demo("/bin/sh", "-c", "kill -TERM $$")
    test.assertEquals(exited.code, 143, exited.stderr)
    test.assertEquals(signaled.code, 143, signaled.stderr)
    test.assertStrContains(exited.stdout, "job exited 143")
    test.assertStrContains(signaled.stdout, "job killed by signal 15")
end

function M.test_literal_argv_and_input_reach_a_real_pty()
    local input = "one line from the Lua app"
    local expected = [[$(printf altered); #{pane_id}]]
    local result = run({
        fixture.lua(),
        concept .. "run.lua",
        "--screen",
        "--input",
        input,
        "--",
        "/bin/sh",
        "-c",
        [=[
        test -t 0 && test -t 1 && test -t 2 || exit 31
        test "$1" = '$(printf altered); #{pane_id}' || exit 32
        test "$#" -eq 3 && test -z "$3" || exit 36
        test -z "$LIBTMUX_LUA_CONCEPT_LAUNCH" || exit 35
        IFS= read -r line && test "$line" = "$2" || exit 33
        for i in 1 2 3 4 5 6 7 8 9; do printf 'reply: [%s]\n' "$line"; done
        ]=],
        "sh",
        expected,
        input,
        "",
    })
    test.assertEquals(result.stderr, "")
    test.assertEquals(result.code, 0, result.stdout)
    local screen = result.stdout:match("screen sample\n(.*)$")
    test.assertNotNil(screen, result.stdout)
    test.assertStrContains(screen, "reply: [" .. input .. "]\n")
    local _, lines = screen:gsub("\n", "")
    test.assertEquals(lines, 4)
    test.assertTrue(#screen <= 1024)
end

function M.test_a_missing_executable_has_no_exit_status()
    local result = demo("/this-directory-does-not-exist-libtmux/command")
    test.assertEquals(result.code, 125, result.stderr)
    test.assertStrContains(result.stdout, "job could not start (ENOENT)")
end

function M.test_early_exit_keeps_its_status_when_the_runner_sends_input()
    local result = run({
        fixture.lua(),
        concept .. "run.lua",
        "--input",
        "build next",
        "--",
        "/bin/sh",
        "-c",
        "exit 23",
    })
    test.assertEquals(result.code, 23, result.stdout .. result.stderr)
    test.assertStrContains(result.stdout, "job exited 23")
end

function M.test_cli_timeout_has_no_exit_status()
    local result = run({
        fixture.lua(),
        concept .. "run.lua",
        "--timeout-ms",
        "25",
        "--",
        "/bin/sh",
        "-c",
        "IFS= read -r line; exit 91",
    })
    test.assertEquals(result.code, 125, result.stderr)
    test.assertStrContains(result.stderr, "completion wait timed out")
    test.assertEquals(result.stdout, "")
end

function M.test_waiting_and_replacing_the_pane()
    fixture.program("luv", "program_exit_concept", { TMUX_BIN = fixture.tmux() }, { timeout = 4 })
end

local function startup(respawn)
    local root = fs.mkdtemp("libtmux-lua-job-startup-")
    local ok, err = pcall(fixture.program, "luv", "program_exit_concept", {
        TMUX_BIN = fixture.tmux(),
        LIBTMUX_JOB_STARTUP_TEST = root,
        LIBTMUX_JOB_STARTUP_RESPAWN = respawn,
    }, { timeout = 3 })
    fs.remove_tree(root)
    assert(ok, err)
end

function M.test_respawn_before_connect_cannot_start_the_original_job()
    startup("yes")
end

function M.test_startup_deadline_cleans_up_a_stalled_supervisor_and_lease()
    startup("no")
end

return M
