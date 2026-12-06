-- Real tmux ownership and cleanup checks.
local test = require("luaunit")
local child = require("tests.support.child")
local fixture = require("tests.support.fixture")
local fs = require("support.fs")
local repo = require("support.repo")
local sandbox = require("tests.support.sandbox")
local sandbox_host = require("tests.support.sandbox_host")
local uv = require("support.uv")
local M = {}

local NO_GROUP_SIGNAL = "requires process-group pidfd signals"

--- A function that tells whether the process is gone.
local function observe(pid)
    return function()
        return not child.alive(pid)
    end
end

local function assert_removed(f, exited)
    test.assertNil(fs.stat(f.socket))
    test.assertNil(fs.stat(f.path))
    for name, gone in pairs(exited) do
        test.assertTrue(gone(), ("owned %s process did not exit"):format(name))
    end
end

function M.test_success_cleanup_preserves_another_owned_server()
    local borrowed_path
    fixture.with(function(borrowed)
        borrowed_path = borrowed.path
        uv.os_setenv("TMUX", borrowed.socket)
        uv.os_setenv("TMUX_PANE", "%999")
        local owned, client, exited
        local ok, failure = pcall(fixture.with, function(o)
            owned = o
            test.assertNotEquals(o.socket, borrowed.socket)
            test.assertEquals(o.path:match("^(.*)/[^/]+$"), os.getenv("TMUX_TMPDIR"))
            test.assertTrue(#o.socket < 100)
            test.assertNil(o.env.TMUX)
            test.assertNil(o.env.TMUX_PANE)
            test.assertEquals(uv.fs_stat(o.path).mode % 512, 448)
            test.assertEquals(
                o:out("display-message", "-p", "#{socket_path}"):gsub("%s+$", ""),
                o.socket
            )
            client = o:spawn({ "wait-for", "never-signalled" })
            exited = {
                server = observe(o.server_pid),
                pane = observe(o.pane_pids[1]),
                client = observe(client.pid),
            }
        end)
        -- The decoys must not outlive this test, whatever the fixture did with them.
        uv.os_unsetenv("TMUX")
        uv.os_unsetenv("TMUX_PANE")
        if not ok then
            error(failure, 0)
        end
        assert_removed(owned, exited)
        test.assertTrue(client.exited)
        test.assertEquals(borrowed:try("has-session", "-t", "fixture").code, 0)
    end)
    test.assertNil(fs.stat(borrowed_path))
end

function M.test_exception_and_cancellation_cleanup()
    for _, failure in ipairs({ "injected fixture exit", child.CANCELLED }) do
        local owned, exited
        local ok, raised = pcall(fixture.with, function(o)
            owned = o
            exited = { server = observe(o.server_pid), pane = observe(o.pane_pids[1]) }
            error(failure, 0)
        end)
        test.assertFalse(ok)
        test.assertEquals(raised, failure)
        assert_removed(owned, exited)
    end
end

function M.test_requiring_the_harness_starts_no_process_and_creates_no_directory()
    local probe = ([[
        package.path = %q
        require("support.repo").use_rocks()
        local uv = require("support.uv")
        for _, name in ipairs({ "spawn", "fs_mkdtemp" }) do
            uv[name] = function()
                error("requiring the harness used uv." .. name)
            end
        end
        require("tests.support.child")
        require("tests.support.fixture")
    ]]):format(package.path)
    local result = child.run({ fixture.luajit(), "-e", probe }, { timeout = 3 })
    test.assertEquals(result.code, 0, result.stderr)
end

function M.test_cleanup_failures_still_release_owned_resources()
    fixture.with(function(borrowed)
        for _, failed in ipairs({ { "list-panes" }, { "list-panes", "kill-server" } }) do
            local owned = fixture.new()
            owned:open()
            local client = owned:spawn({ "wait-for", "never-signalled" })
            local exited = {
                server = observe(owned.server_pid),
                pane = observe(owned.pane_pids[1]),
                client = observe(client.pid),
            }
            local real = owned.try
            owned.try = function(self, command, ...)
                for _, name in ipairs(failed) do
                    if command == name then
                        error("timed out: " .. command, 0)
                    end
                end
                return real(self, command, ...)
            end
            local ok, failure = pcall(owned.close, owned)
            test.assertFalse(ok)
            test.assertStrContains(failure, "tmux fixture cleanup failed")
            for _, name in ipairs(failed) do
                test.assertStrContains(failure, name)
            end
            assert_removed(owned, exited)
            test.assertNil(client.out_pipe or client.err_pipe)
            test.assertEquals(borrowed:try("has-session", "-t", "fixture").code, 0)
        end
    end)
end

function M.test_reaped_client_pipes_close()
    local client
    fixture.with(function(owned)
        client = owned:spawn({ "display-message", "-p", "ready" })
        test.assertTrue(client:wait(fixture.DEADLINE))
        test.assertEquals(client:output(), "ready\n")
    end)
    test.assertNil(client.out_pipe or client.err_pipe)
end

local function stop_holder(pid)
    if child.alive(pid) then
        uv.kill(pid, "sigkill")
        test.assertEquals(child.wait_gone({ pid }, fixture.DEADLINE), {})
        return true
    end
    return false
end

function M.test_group_timeout_checks_cleanup_after_the_leader_exits()
    local program = child.spawn({ "/bin/sh", "-c", "/bin/sleep 2 & printf '%s\\n' $!" }, {
        process_group = true,
    })
    test.assertTrue(child.pump(function()
        return program.exited and program:output():match("^%d+\n$") ~= nil
    end, fixture.DEADLINE))
    local holder = assert(tonumber(program:output()))
    local finished, failure = pcall(program.finish, program, 0.1)
    local drained = program:wait(0)
    local closed, cleanup = pcall(program.close, program)
    local still_running = stop_holder(holder)
    test.assertFalse(finished)
    test.assertTrue(drained, "the fixture kept reading the timed-out group's pipes")
    test.assertEquals(program.code, 0)
    test.assertStrContains(failure, "did not finish within 0.1 s")
    if still_running then
        test.assertStrContains(failure, NO_GROUP_SIGNAL)
        test.assertFalse(closed)
        test.assertStrContains(cleanup, NO_GROUP_SIGNAL)
    else
        test.assertTrue(closed, cleanup)
    end
end

function M.test_finish_checks_the_group_after_its_streams_close()
    local program = child.spawn({
        "/bin/sh",
        "-c",
        "/bin/sleep 2 </dev/null >/dev/null 2>&1 & printf '%s\\n' $!",
    }, { process_group = true })
    local finished, result = pcall(program.finish, program, fixture.DEADLINE)
    local member = assert(tonumber(program:output()))
    local still_running = stop_holder(member)
    test.assertEquals(program.code, 0)
    if finished then
        test.assertFalse(still_running, "a successful run left a group member alive")
    else
        test.assertStrContains(result, NO_GROUP_SIGNAL)
        test.assertTrue(still_running)
    end
end

function M.test_group_cleanup_closes_capture_when_another_group_holds_the_pipe()
    if not fs.is_file("/usr/bin/setsid") then
        test.skip("requires setsid")
    end
    local program = child.spawn({
        "/bin/sh",
        "-c",
        [=[/usr/bin/setsid /bin/sh -c 'echo "$$"; exec /bin/sleep 2' &]=],
    }, { process_group = true })
    test.assertTrue(child.pump(function()
        return program.exited and program:output():match("^%d+\n$") ~= nil
    end, fixture.DEADLINE))
    local pid = assert(tonumber(program:output()))
    local closed, failure = pcall(program.close, program)
    local unaffected = child.alive(pid)
    test.assertEquals(child.wait_gone({ pid }, 2.1), {})
    test.assertTrue(closed, tostring(failure))
    test.assertNil(program.out_pipe or program.err_pipe)
    test.assertTrue(unaffected)
end

function M.test_sigterm_preserves_exit_status_after_the_group_leader_exits()
    local result = child.run({
        fixture.luajit(),
        repo.root .. "/tests/support/programs/worker.lua",
        "group",
    }, { timeout = 3 })
    test.assertEquals(result.code, 143, result.stderr)
    test.assertEquals(
        result.stdout,
        result.stderr:find(NO_GROUP_SIGNAL, 1, true) and "holder needed cleanup\n" or ""
    )
end

local function start_worker()
    return child.spawn({ fixture.luajit(), repo.root .. "/tests/support/programs/worker.lua" }, {})
end

local function worker_fixture(worker)
    test.assertTrue(
        worker:expect(function(fresh)
            return select(2, fresh:gsub("\n", "")) >= 4
        end, fixture.DEADLINE),
        worker:errors()
    )
    local lines = {}
    for line in worker:output():gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    return lines[1], lines[2], tonumber(lines[3]), tonumber(lines[4])
end

local function release_worker_fixture(path)
    if path and fs.stat(path) then
        local released = sandbox_host.release(path, fixture.tmux())
        assert(#released.answering == 0, sandbox_host.describe(released, path))
        fs.remove_tree(path)
    end
end

function M.test_sigterm_unwinds_fixture_in_worker()
    local worker = start_worker()
    local path, server, pane
    local ok, failure = pcall(function()
        local _
        path, _, server, pane = worker_fixture(worker)
        worker:kill("sigterm")
        test.assertTrue(worker:wait(fixture.DEADLINE), worker:errors())
        test.assertEquals(worker.code, 143, worker:errors())
        test.assertNil(fs.stat(path))
        test.assertTrue(observe(server)(), "owned server survived SIGTERM")
        test.assertTrue(observe(pane)(), "owned pane survived SIGTERM")
    end)
    worker:close()
    release_worker_fixture(path)
    if not ok then
        error(failure, 0)
    end
end

function M.test_sandbox_owner_retires_the_fixture_of_a_killed_worker()
    local outer = assert(os.getenv(sandbox.MARKER))
    uv.os_unsetenv(sandbox.MARKER)
    uv.os_unsetenv("TMUX_TMPDIR")
    local worker, directory, path, socket, server, pane
    local ok, status = pcall(sandbox_host.run, function()
        directory = assert(os.getenv(sandbox.MARKER))
        worker = start_worker()
        path, socket, server, pane = worker_fixture(worker)
        test.assertTrue(child.alive(server))
        test.assertTrue(child.alive(pane))
        worker:kill()
        test.assertTrue(worker:wait(fixture.DEADLINE), worker:errors())
        test.assertEquals(worker.signal, 9)
        return 128 + worker.signal
    end)
    uv.os_setenv(sandbox.MARKER, outer)
    uv.os_setenv("TMUX_TMPDIR", outer)
    if worker then
        worker:close()
    end
    local remaining = server and child.wait_gone({ server, pane }, fixture.DEADLINE)
    local socket_stat = socket and fs.stat(socket)
    release_worker_fixture(path)
    test.assertTrue(ok, status)
    test.assertNotNil(remaining, "worker did not start a fixture")
    test.assertEquals(remaining, {}, "the sandbox owner left the worker's processes alive")
    test.assertNil(socket_stat, "the sandbox owner left the worker's socket")
    test.assertNil(fs.stat(directory), "the sandbox owner left its directory")
    test.assertEquals(status, 137, "the sandbox owner replaced the worker's failure")
end

return M
