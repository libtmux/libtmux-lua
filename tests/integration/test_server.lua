-- Public snapshot capture preserves links and sessionless daemon buffers.
local test = require("luaunit")
local child = require("tests.support.child")
local fixture = require("tests.support.fixture")
local repo = require("support.repo")
local uv = require("support.uv")
local M = {}

local function run_case(mode, host)
    fixture.with(function(f)
        local version = f:version()
        if mode == "empty" then
            f:run("set-option", "-s", "exit-empty", "off")
            f:run("set-buffer", "-b", "retained", "bytes")
            f:run("kill-session", "-t", "$0")
        elseif mode == "linked" then
            f:run("link-window", "-s", "@0", "-t", "$0:9")
        end
        local result = f:program(
            host,
            "server",
            { TMUX_DAEMON_VERSION = version, LIBTMUX_SNAPSHOT_CASE = mode }
        )
        test.assertStrContains(result.stdout, ("public snapshot %s PASS"):format(mode))
        test.assertEquals(f:pins(), {})
        test.assertEquals(f:version(), version)
    end)
end

fixture.each_host(M, "repeated_window_links_and_explicit_refresh", function(host)
    run_case("linked", host)
end)
fixture.each_host(M, "sessionless_daemon_keeps_named_buffers", function(host)
    run_case("empty", host)
end)
fixture.each_host(M, "retained_pane_keeps_default_snapshots_and_native_pid_types", function(host)
    run_case("retained", host)
end)

function M.test_connect_example_reads_work_on_the_supplied_socket()
    fixture.with(function(f)
        assert(uv.fs_symlink(f.binary, f.path .. "/tmux"))
        local function connect(socket)
            return child.run({ fixture.lua(), "examples/api/connect.lua" }, {
                env = f:program_env({
                    LIBTMUX_SOCKET_PATH = socket,
                    PATH = f.path .. ":" .. (f.env.PATH or ""),
                }),
                cwd = repo.root,
                timeout = fixture.DEADLINE,
            })
        end
        local function sessions()
            return f:out("list-sessions", "-F", "#{session_id} #{session_name}")
        end

        f:run("rename-session", "-t", "$0", "work-long")
        local missing = connect(f.socket)
        test.assertNotEquals(missing.code, 0, missing.stdout)
        test.assertStrContains(missing.stderr, "The work session does not exist")
        test.assertEquals(missing.stdout, "")
        test.assertEquals(sessions(), "$0 work-long\n")

        f:run("rename-session", "-t", "$0", "work")
        local found = connect(f.socket)
        test.assertEquals(found.code, 0, found.stderr)
        test.assertEquals(found.stdout, "work\n")
        test.assertEquals(sessions(), "$0 work\n")
        test.assertEquals(f:pins(), {})
    end)
end

return M
