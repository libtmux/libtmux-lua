local test = require("luaunit")
local files = require("support.files")
local fs = require("support.fs")
local repo = require("support.repo")
local proc = require("support.proc")

local M = {}
local root

function M.setUp()
    root = fs.mkdtemp("libtmux-lua-candidate-")
    files.write(
        root .. "/git",
        [[#!/usr/bin/env luajit
assert(table.concat(arg, "\n") == os.getenv("TEST_GIT_ARGS"), "unexpected candidate lookup")
if os.getenv("TEST_INHERITED_GIT") == "1" then
    assert(os.getenv("GIT_DIR") == nil, "borrowed GIT_DIR reached the candidate lookup")
    assert(os.getenv("GIT_COMMON_DIR") == nil)
    assert(os.getenv("GIT_WORK_TREE") == nil)
    assert(os.getenv("GIT_TRACE") == "1")
    assert(os.getenv("GIT_CONFIG_COUNT") == "1")
    assert(os.getenv("GIT_CONFIG_KEY_0") == "core.hooksPath")
    assert(os.getenv("GIT_CONFIG_VALUE_0") == "/dev/null")
end
io.stderr:write(os.getenv("TEST_GIT_STDERR"))
os.exit(tonumber(os.getenv("TEST_GIT_STATUS")))
]]
    )
    test.assertEquals(proc.run({ "chmod", "+x", root .. "/git" }, { timeout = 5 }).code, 0)
end

function M.tearDown()
    fs.remove_tree(root)
end

local function check(version, ref, status, stderr, inherited)
    files.write(root .. "/release.json", ('{"package":"libtmux","version":"%s"}\n'):format(version))
    local destination = root .. "/github-output"
    local env = proc.environment()
    env.PWD = root
    env.PATH = root .. ":" .. env.PATH
    env.TEST_GIT_ARGS = table.concat({ "show-ref", "--exists", ref }, "\n")
    env.TEST_GIT_STDERR = stderr or ""
    env.TEST_GIT_STATUS = tostring(status or 0)
    if inherited then
        env.TEST_INHERITED_GIT = "1"
        env.GIT_DIR = root .. "/foreign"
        env.GIT_COMMON_DIR = root .. "/common"
        env.GIT_WORK_TREE = root .. "/work"
        env.GIT_TRACE = "1"
        env.GIT_CONFIG_COUNT = "1"
        env.GIT_CONFIG_KEY_0 = "core.hooksPath"
        env.GIT_CONFIG_VALUE_0 = "/dev/null"
    end
    local result = proc.run({
        arg[-1],
        repo.root .. "/scripts/release/main.lua",
        "candidate-pending",
        "--github-output",
        destination,
    }, { cwd = root, env = env, timeout = 8 })
    return result.code, result.stderr, fs.is_file(destination) and files.read(destination) or nil
end

function M.test_source_tag_suppresses_rehearsal()
    local ref = "refs/tags/v0.1.1"
    local code, output, result = check("0.1.1-1", ref, 0)
    test.assertEquals(code, 0, output)
    test.assertEquals(result, "pending=false\n")
end

function M.test_missing_candidate_ref_allows_rehearsal()
    local code, output, result =
        check("0.1.2rc1-1", "refs/tags/v0.1.2rc1", 2, "error: reference does not exist")
    test.assertEquals(code, 0, output)
    test.assertEquals(result, "pending=true\n")
end

function M.test_revision_checks_its_packaging_tag_instead_of_the_source_tag()
    local ref = "refs/tags/rocks/0.1.1-2"
    local code, output, result = check("0.1.1-2", ref, 2)
    test.assertEquals(code, 0, output)
    test.assertEquals(result, "pending=true\n")
end

function M.test_a_tagged_packaging_revision_suppresses_rehearsal()
    local ref = "refs/tags/rocks/0.1.1-2"
    local code, output, result = check("0.1.1-2", ref, 0)
    test.assertEquals(code, 0, output)
    test.assertEquals(result, "pending=false\n")
end

function M.test_git_trace_still_allows_a_decision()
    local code, output, result = check("0.1.1-1", "refs/tags/v0.1.1", 0, "trace: git show-ref")
    test.assertEquals(code, 0, output)
    test.assertEquals(result, "pending=false\n")
end

function M.test_a_failed_lookup_publishes_no_decision()
    local code, output, result =
        check("0.1.1-1", "refs/tags/v0.1.1", 1, "candidate ref lookup failed")
    test.assertEquals(code, 1)
    test.assertStrContains(output, "candidate ref lookup failed")
    test.assertNil(result)
end

function M.test_candidate_drops_borrowed_git_paths_and_keeps_configuration()
    local code, output, result =
        check("0.1.1-1", "refs/tags/v0.1.1", 0, "trace: git show-ref", true)
    test.assertEquals(code, 0, output)
    test.assertEquals(result, "pending=false\n")
end

return M
