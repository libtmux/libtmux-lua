local test = require("luaunit")
local child = require("tests.support.child")
local files = require("support.files")
local fixture = require("tests.support.fixture")
local repo = require("support.repo")
local M = {}
local slow = {
    busy_caller = true,
    other_pipe = true,
    printing_hook = true,
    slow_hooks = true,
    socket_names = true,
}

for _, case in ipairs({
    "interactive",
    "noninteractive",
    "client_directory",
    "application_directory",
    "admission",
    "literal_argv",
    "unicode_and_bytes",
    "stopping",
    "stop_grace",
    "cancellation",
    "replacement",
    "expired_start",
    "unnamed_start",
    "kept_pane",
    "socket_names",
    "respawned_start",
    "quoted_command",
    "busy_caller",
    "setup_cancel",
    "loud_child",
    "swapped_screen",
    "group_signal",
    "lost_terminal",
    "other_pipe",
    "slow_hooks",
    "refused_start",
    "printing_hook",
    "pressure",
    "closing",
    "tree_requirement",
}) do
    fixture.each_host(M, "public_program_" .. case, function(host)
        fixture.with(function(f)
            if case == "application_directory" then
                f:run("set-environment", "-g", "LUA_CPATH", "")
            end
            local result = f:program(host, "program_contract", {
                LIBTMUX_PROGRAM_CASE = case,
                LIBTMUX_PROGRAM_TEST_CWD = repo.root,
                LIBTMUX_PROGRAM_TEST_DIR = assert(f.path),
            }, {
                timeout = slow[case] and 20 or 8,
            })
            test.assertStrContains(result.stdout .. result.stderr, "public owned program passed")
            test.assertEquals(f:out("list-sessions", "-F", "#{session_name}"), "fixture\n")
        end)
    end)
end

-- tmux runs an empty pipe-pane command when one that holds "%" expands past
-- 8191 bytes. Only standalone Lua puts its module path in that command.
function M.test_public_program_output_command_limit_luv()
    local function run(pad)
        local output
        fixture.with(function(f)
            local result = f:program("luv", "program_contract", {
                LIBTMUX_PROGRAM_CASE = "long_output_command",
                LIBTMUX_PROGRAM_PAD = tostring(pad),
            }, { timeout = 8 })
            output = result.stdout .. result.stderr
            test.assertStrContains(output, "public owned program passed")
            test.assertEquals(f:out("list-sessions", "-F", "#{session_name}"), "fixture\n")
        end)
        return output:match("pipe%-command: (%w+)\n")
    end
    local pad = 9000
    local bytes = tonumber(run(pad))
    test.assertNotNil(bytes, "a command past the limit was not refused")
    local fitting = pad - (bytes - 8191)
    test.assertEquals(run(fitting), "fits")
    test.assertEquals(run(fitting + 1), "8192")
end

local function terminal_bytes(control, pane)
    local bytes = {}
    for line in control:output():gmatch("([^\n]+)\n") do
        local id, data = line:match("^%%output (%%%d+) (.*)$")
        if id == pane then
            bytes[#bytes + 1] = data:gsub("\\([0-7][0-7][0-7])", function(octal)
                return string.char(tonumber(octal, 8))
            end)
        end
    end
    return table.concat(bytes)
end

fixture.each_host(M, "public_program_same_screen_different_output_and_exit", function(host)
    local first_screen
    for _, label in ipairs({ "A", "B" }) do
        fixture.with(function(f)
            local directory = assert(f.path)
            local app = f:start_program(host, "program_contract", {
                LIBTMUX_PROGRAM_CASE = "output_witness",
                LIBTMUX_PROGRAM_TEST_DIR = directory,
                LIBTMUX_PROGRAM_JOB = label,
            })
            test.assertTrue(
                child.pump(function()
                    return files.exists(directory .. "/observing")
                        and files.exists(directory .. "/ready")
                end, fixture.DEADLINE),
                app:errors()
            )
            local session, pane = files.read(directory .. "/observing"):match("^(%$%d+) (%%%d+)$")
            test.assertNotNil(pane)
            local control = f:spawn(
                { "-C", "attach-session", "-f", "ignore-size", "-t", session },
                { stdin = "pipe" }
            )
            control:write("display-message -p WITNESS_READY\n")
            test.assertTrue(
                child.pump(function()
                    return control:output():find("\nWITNESS_READY\n", 1, true) ~= nil
                end, fixture.DEADLINE),
                control:errors()
            )
            f:run("wait-for", "-S", "witness-listening")
            local expected = "progress " .. label .. "\r\027[Kdone"
            test.assertTrue(
                child.pump(function()
                    return terminal_bytes(control, pane):find("done", 1, true) ~= nil
                end, fixture.DEADLINE),
                control:output()
            )
            local bytes = terminal_bytes(control, pane)
            local screen = f:out("capture-pane", "-p", "-t", pane)
            test.assertEquals(bytes, expected)
            test.assertStrMatches(screen, "^done\n+$")
            if first_screen then
                test.assertEquals(screen, first_screen)
            end
            first_screen = screen
            test.assertEquals(files.read(directory .. "/ack"), "token-" .. label)
            files.write(directory .. "/terminal", bytes)
            files.write(directory .. "/screen", screen)
            control:write("detach-client\n")
            test.assertTrue(control:wait(fixture.DEADLINE), control:errors())
            f:run("wait-for", "-S", "witness-captured")
            local result = app:finish(fixture.DEADLINE)
            test.assertEquals(result.code, 0, result.stderr)
            test.assertEquals(files.read(directory .. "/exit"), label == "A" and "0" or "7")
            test.assertEquals(f:out("list-sessions", "-F", "#{session_name}"), "fixture\n")
        end)
    end
end)

for _, mode in ipairs({ "session", "server" }) do
    fixture.each_host(M, "public_program_operator_stop_" .. mode, function(host)
        fixture.with(function(f)
            local client = f:start_program(host, "program_contract", {
                LIBTMUX_PROGRAM_CASE = "operator_stop",
                LIBTMUX_PROGRAM_OPERATOR_MODE = mode,
                LIBTMUX_PROGRAM_TEST_DIR = assert(f.path),
            })
            local session
            test.assertTrue(
                client:expect(function()
                    session = client:output():match("operator%-wait: (%$%d+)\n")
                    return session ~= nil
                end, fixture.DEADLINE),
                client:errors()
            )
            if mode == "session" then
                f:run("kill-session", "-t", assert(session))
                test.assertEquals(f:out("list-sessions", "-F", "#{session_name}"), "fixture\n")
            else
                f:run("kill-server")
                f:wait_exits()
            end
            local result = client:finish(fixture.DEADLINE)
            test.assertEquals(result.code, 0, result.stderr)
            test.assertStrContains(result.stdout .. result.stderr, "public owned program passed")
        end)
    end)
end

return M
