-- Real host-loop ownership and callback scheduling regressions.
local test = require("luaunit")
local child = require("tests.support.child")
local fixture = require("tests.support.fixture")
local sandbox = require("tests.support.sandbox")
local sandbox_host = require("tests.support.sandbox_host")
local files = require("support.files")
local fs = require("support.fs")
local repo = require("support.repo")
local uv = require("support.uv")
local M = {}

local function run(argv, env, timeout)
    return child.run(argv, {
        env = env or fixture.environment(),
        cwd = repo.root,
        timeout = timeout or fixture.DEADLINE,
    })
end

--- The environment for Neovim, which runs the program in its own Lua.
local function nvim_environment(extra)
    local env = fixture.environment(extra)
    env.LUA_CPATH = nil
    return env
end

local function nvim(...)
    local argv = { fixture.nvim(), "--headless", "-u", "NONE", "-i", "NONE" }
    for _, word in ipairs({ ... }) do
        argv[#argv + 1] = word
    end
    return argv
end

local function snapshot_example()
    return nvim("--cmd", "set runtimepath+=.", "-c", "luafile tests/support/nvim_example.lua")
end

local function release_example(root, binary, ok, failure)
    local released = sandbox_host.release(root, binary)
    fixture.settle(ok, failure, #released.leaked == 0, sandbox_host.describe(released, root))
end

function M.test_foreign_luv_callback_cannot_drive_nested_loop()
    local result = run({ fixture.lua(), "tests/support/luv_reentry.lua" })
    test.assertEquals(result.code, 0, result.stderr)
    test.assertStrContains(result.stdout, "Foreign luv callback rejection PASS")
end

function M.test_nvim_borrows_loop_and_preserves_unrelated_handle()
    local result =
        run(nvim("-c", "lua dofile('tests/support/nvim_runtime.lua')"), nvim_environment())
    test.assertEquals(result.code, 0, result.stderr)
    test.assertStrContains(result.stdout .. result.stderr, "Neovim runtime smoke PASS")
end

local function check_nvim_example(argv, stdout, timeout)
    local tmux = fixture.tmux()
    local root = fs.mkdtemp(sandbox.PREFIX)
    local sockets, bin = root .. "/sockets", root .. "/bin"
    local ok, failure = pcall(function()
        fs.mkdir_p(sockets)
        fs.mkdir_p(bin)
        assert(uv.fs_symlink(tmux, bin .. "/tmux"))
        local env = nvim_environment({
            TMPDIR = sockets,
            TMUX_BIN = tmux,
            PATH = bin .. ":" .. (os.getenv("PATH") or ""),
        })
        local result = run(argv, env, timeout)
        test.assertEquals(result.code, 0, result.stdout .. result.stderr)
        test.assertEquals(result.stdout, stdout)
        test.assertEquals(fs.list(sockets), {}, "the example left its server directory")
    end)
    release_example(root, tmux, ok, failure)
end

function M.test_neovim_example_starts_its_own_server_and_reports_the_pane_count()
    check_nvim_example(snapshot_example(), "Panes: 1\n", 3)
end

-- A snapshot command records the owned processes, then waits indefinitely on the FIFO.
local HOLD_SNAPSHOT = [[
package.path, package.cpath = %q, %q
local files = require("support.files")
local proc = require("support.proc")
local uv = require("support.uv")

local binary = assert(os.getenv("WATCHDOG_TMUX"))
local socket
for index, word in ipairs(arg) do
    if word == "-S" then
        socket = arg[index + 1]
    elseif word == "list-panes" then
        local result = proc.run({
            binary, "-N", "-S", assert(socket), "display-message", "-p", "-t", "demo:0.0",
            "#{socket_path} #{pid} #{pane_pid}",
        }, { stdin = "" })
        assert(result.code == 0, result.stderr)
        files.write(
            assert(os.getenv("WATCHDOG_RECEIPT")),
            tostring(uv.os_getpid()) .. "\n" .. result.stdout
        )
        local fifo = assert(io.open(assert(os.getenv("WATCHDOG_FIFO")), "r"))
        fifo:read()
        fifo:close()
        os.exit(1)
    end
end

local result = proc.run({ binary, unpack(arg) }, { inherit = true })
os.exit(result.signal == 0 and result.code or 128 + result.signal)
]]

local function release_listing(fifo, writer)
    if writer then
        -- A reader already on the FIFO gets EOF. A later open sees the missing path.
        local removed, unlink_error = uv.fs_unlink(fifo)
        local closed, close_error = uv.fs_close(writer)
        assert(removed, unlink_error)
        assert(closed, close_error)
    end
end

local function retire_snapshot_program(program, fifo, writer, receipt)
    local released, release_error = pcall(release_listing, fifo, writer)
    local closed, close_error = true, nil
    if program then
        closed, close_error = pcall(program.close, program)
    end
    local receipt_text = fs.is_file(receipt) and files.read(receipt) or ""
    local client = tonumber(receipt_text:match("^(%d+)\n"))
    if client then
        test.assertEquals(child.wait_gone({ client }, fixture.DEADLINE), {})
    end
    fixture.settle(released, release_error, closed, close_error)
end

function M.test_neovim_example_watchdog_retires_the_daemon_and_pane()
    local root = fs.mkdtemp(sandbox.PREFIX)
    local wrapper, receipt, fifo = root .. "/tmux", root .. "/receipt", root .. "/hold"
    local binary = fixture.tmux()
    local program, writer
    local ok, failure = pcall(function()
        files.write(
            wrapper,
            ("#!%s\n"):format(fixture.luajit()) .. HOLD_SNAPSHOT:format(package.path, package.cpath)
        )
        assert(uv.fs_chmod(wrapper, 448))
        child.mkfifo(fifo)
        writer = assert(uv.fs_open(fifo, "r+", 448))
        local env = nvim_environment({
            TMPDIR = root,
            PATH = root .. ":" .. (os.getenv("PATH") or ""),
            WATCHDOG_TMUX = binary,
            WATCHDOG_RECEIPT = receipt,
            WATCHDOG_FIFO = fifo,
        })
        program = child.spawn(snapshot_example(), { env = env, cwd = repo.root })
        local result = program:finish(3)
        test.assertEquals(result.code, 1, result.stdout .. result.stderr)
        test.assertStrContains(result.stderr, "Neovim example did not report")
        local client, socket, server, pane = files.read(receipt):match("^(%d+)\n(%S+) (%d+) (%d+)")
        test.assertNotNil(pane, "the snapshot command did not record its fixture")
        test.assertEquals(
            child.wait_gone(
                { tonumber(client), tonumber(server), tonumber(pane) },
                fixture.DEADLINE
            ),
            {},
            "the watchdog left a snapshot process running"
        )
        test.assertNil(fs.stat(socket), "the watchdog left its socket")
    end)
    local retired, retire_error = pcall(retire_snapshot_program, program, fifo, writer, receipt)
    local released, release_error = pcall(release_example, root, binary, retired, retire_error)
    fixture.settle(ok, failure, released, release_error)
end

function M.test_neovim_program_example()
    local manifest = require("docs.api_examples").load_examples(repo.root)
    for _, example in ipairs(manifest.examples) do
        if example.id == "owned_program" then
            check_nvim_example(nvim("-l", example.file), example.stdout, 30)
            return
        end
    end
    error("the Program example is missing from the manifest", 0)
end

function M.test_neovim_quick_start_calculates_the_requested_sum()
    local binary = fixture.tmux()
    local version = run({ binary, "-V" })
    test.assertEquals(version.code, 0, version.stderr)
    if not fixture.at_least(assert(version.stdout:match("^tmux (%S+)")), 3, 7) then
        test.skip("the calculator needs tmux 3.7 or newer")
    end

    local root = fs.mkdtemp(sandbox.PREFIX)
    local bin = fs.mkdtemp("libtmux-lua-")
    local ok, failure = pcall(function()
        assert(uv.fs_symlink(binary, bin .. "/tmux"))
        local env = nvim_environment({
            TMPDIR = root,
            XDG_RUNTIME_DIR = bin,
            PATH = bin .. ":" .. (os.getenv("PATH") or ""),
        })
        env.LUA_PATH, env.TMUX_BIN = nil, nil

        local wait_for_answer = ([[lua local expected = %q
            local received = vim.wait(650, function()
                local lines = vim.split(vim.fn.execute("messages"), "\n")
                return vim.tbl_contains(lines, expected)
            end)
            if not received then
                io.stderr:write("Neovim did not report ", expected, "\n")
            end
            vim.cmd(received and "qall!" or "cquit 1")]]):gsub("\n%s*", " ")
        for _, case in ipairs({
            { "luafile examples/api/watch_pane.lua", "19 + 23 = 42" },
            { [[lua assert(loadfile("examples/api/watch_pane.lua"))("7 + 8")]], "7 + 8 = 15" },
        }) do
            local result = run({
                fixture.nvim(),
                "--headless",
                "--clean",
                "--cmd",
                "set runtimepath^=.",
                "-c",
                case[1],
                "-c",
                wait_for_answer:format(case[2]),
            }, env)
            test.assertEquals(result.code, 0, result.stdout .. result.stderr)
            test.assertEquals(fs.list(root), {}, "the calculator left its server directory")
        end
    end)
    fs.remove_tree(bin)
    local released = sandbox_host.release(root, binary)
    return fixture.settle(ok, failure, #released.leaked == 0, sandbox_host.describe(released, root))
end

return M
