local test = require("luaunit")
local files = require("support.files")
local fs = require("support.fs")
local proc = require("support.proc")
local repo = require("support.repo")
local M = {}

function M.test_ci_log_keeps_merged_bytes_and_the_child_status()
    local directory = fs.mkdtemp("libtmux-lua-ci-log-")
    local ok, failure = pcall(function()
        local program, log = directory .. "/tool.lua", directory .. "/tool log"
        files.write(log, "a previous log")
        files.write(
            program,
            [[
io.stdout:setvbuf("no")
io.stderr:setvbuf("no")
io.stdout:write("out\n")
io.stderr:write(arg[1], "\n")
io.stdout:write("last\n")
os.exit(23)
]]
        )
        local result = proc.run({
            arg[-1],
            repo.root .. "/scripts/ci_plan/ci_plan.lua",
            "log",
            log,
            "--",
            arg[-1],
            program,
            "--flag with spaces | text",
        }, { timeout = 2 })
        local expected = "out\n--flag with spaces | text\nlast\n"
        test.assertEquals(result.code, 23, result.stderr)
        test.assertEquals(result.stderr, "")
        test.assertEquals(result.stdout, expected)
        test.assertEquals(files.read(log), expected)
    end)
    fs.remove_tree(directory)
    if not ok then
        error(failure, 0)
    end
end

return M
