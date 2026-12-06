local test = require("luaunit")
local fixture = require("tests.support.fixture")
local repo = require("support.repo")
local M = {}

for _, case in ipairs({
    "interactive",
    "noninteractive",
    "client_directory",
    "application_directory",
    "admission",
    "stopping",
    "cancellation",
    "replacement",
    "setup_cancel",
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
            }, { timeout = 8 })
            test.assertStrContains(result.stdout .. result.stderr, "public owned program passed")
            test.assertEquals(f:out("list-sessions", "-F", "#{session_name}"), "fixture\n")
        end)
    end)
end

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
