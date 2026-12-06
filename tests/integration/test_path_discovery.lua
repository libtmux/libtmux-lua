-- Run the public executable lookup and its callers on both host loops.
local test = require("luaunit")
local files = require("support.files")
local fixture = require("tests.support.fixture")
local fs = require("support.fs")
local sandbox = require("tests.support.sandbox")
local uv = require("support.uv")
local M = {}

local directory

function M.setUp()
    directory = fs.mkdtemp("libtmux-lua-path-")
    for _, name in ipairs({ "directory/tmux", "no-execute", "bin" }) do
        fs.mkdir_p(directory .. "/" .. name)
    end
    local regular = directory .. "/no-execute/tmux"
    files.write(regular, "")
    assert(uv.fs_chmod(regular, 420))
    local binary = fixture.tmux()
    assert(uv.fs_symlink(binary, directory .. "/bin/tmux"))
end

function M.tearDown()
    fs.remove_tree(directory)
end

local function register(name, case)
    fixture.each_host(M, name, function(host)
        local result = fixture.program(host, "path_discovery", {
            LIBTMUX_PATH_CASE = case,
            LIBTMUX_PATH_DIRECTORY = directory,
            TMPDIR = assert(os.getenv(sandbox.MARKER)),
        })
        test.assertEquals(result.stdout, case .. " passed\n")
    end)
end

register("lookup_captures_path_and_cwd_and_skips_nonexecutables", "lookup")
register("start_uses_the_captured_executable", "start")
register("connect_uses_the_captured_executable", "connect")
register("scope_uses_the_captured_executable_and_stops_the_server", "scope")
register("missing_and_relative_executables_name_the_public_operation", "errors")
register("cancellation_during_executable_lookup_sends_nothing", "cancel_lookup")
register("cancellation_after_scoped_start_reports_an_unknown_effect", "cancel_started")
return M
