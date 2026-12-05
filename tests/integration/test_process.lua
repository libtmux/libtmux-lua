-- Owned-client PROCESS integration against real luv, Neovim and tmux.
local test = require("luaunit")
local child = require("tests.support.child")
local files = require("support.files")
local fixture = require("tests.support.fixture")
local fs = require("support.fs")
local uv = require("support.uv")
local M = {}

local function run_case(case, host, env)
    env = fixture.environment(env)
    env.LIBTMUX_PROCESS_CASE = case
    return fixture.program(host, "process", env).stdout
end

fixture.each_host(M, "literal_bytes_exit_and_spawn_errors", function(host)
    test.assertStrContains(run_case("bytes", host), "bytes passed")
end)

fixture.each_host(M, "live_tmux_cancellation_preserves_server_and_other_progress", function(host)
    fixture.with(function(f)
        local env = f:program_env()
        test.assertStrContains(run_case("tmux", host, env), "tmux passed")
        test.assertEquals(f:try("has-session", "-t", "fixture").code, 0)
    end)
end)

fixture.each_host(M, "post_exit_drain_leaves_descendant_for_its_owner", function(host)
    local directory = fs.mkdtemp("libtmux-lua-process-")
    local fifo, pidfile = directory .. "/release", directory .. "/descendant.pid"
    local writer
    local ok, failure = pcall(function()
        child.mkfifo(fifo)
        writer = assert(uv.fs_open(fifo, "r+", 448))
        local result = run_case("drain", host, {
            LIBTMUX_RELEASE_FIFO = fifo,
            LIBTMUX_DESCENDANT_PID = pidfile,
        })
        local pid = tonumber(result:match("descendant (%d+)"))
        test.assertNotNil(pid, result)
        test.assertEquals(pid, tonumber(files.read(pidfile)))
        test.assertTrue(child.alive(assert(pid)), "the descendant did not outlive its parent")
    end)
    local retired, retire_error = pcall(function()
        if writer then
            local unlinked, unlink_error = uv.fs_unlink(fifo)
            local closed, close_error = uv.fs_close(writer)
            assert(unlinked, unlink_error)
            assert(closed, close_error)
        end
        if fs.is_file(pidfile) then
            local pid = tonumber(files.read(pidfile))
            if pid then
                local left = child.wait_gone({ pid }, fixture.DEADLINE)
                test.assertEquals(left, {}, "owned descendant failed to exit after FIFO release")
            end
        end
        fs.remove_tree(directory)
    end)
    fixture.settle(ok, failure, retired, retire_error)
end)

return M
