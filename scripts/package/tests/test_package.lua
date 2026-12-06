local test = require("luaunit")
local files = require("support.files")
local fs = require("support.fs")
local package_checks = require("package.package")
local repo = require("support.repo")
local shell = require("support.shell")
local M = {}

local root

local function git(...)
    return shell.check({ "git", ... }, repo.git_options(root))
end

function M.setUp()
    root = fs.mkdtemp("libtmux-lua-package-")
end

local function source_tree()
    fs.mkdir_p(root .. "/lua/libtmux")
    files.write(root .. "/lua/libtmux/init.lua", "return {}\n")
    files.write(root .. "/LICENSE", "MIT\n")
    git("init", "-q")
    git("add", ".")
    return assert(git("write-tree"):match("^(%x+)"))
end

function M.tearDown()
    fs.remove_tree(root)
end

function M.test_an_unchanged_checkout_matches_its_source_tree()
    local tree = source_tree()
    test.assertFalse(package_checks.drifted_from(tree, root))
end

function M.test_the_source_fixture_leaves_the_callers_git_index_alone()
    local uv = require("support.uv")
    local directory = fs.mkdtemp("libtmux-lua-caller-")
    local index = directory .. "/index"
    local previous = os.getenv("GIT_INDEX_FILE")
    assert(uv.os_setenv("GIT_INDEX_FILE", index))
    local ok, result = pcall(function()
        return package_checks.drifted_from(source_tree(), root)
    end)
    if previous then
        assert(uv.os_setenv("GIT_INDEX_FILE", previous))
    else
        assert(uv.os_unsetenv("GIT_INDEX_FILE"))
    end
    local touched = fs.stat(index) ~= nil
    fs.remove_tree(directory)
    test.assertTrue(ok, tostring(result))
    test.assertFalse(result)
    test.assertFalse(touched, "the fixture wrote to the caller's index")
end

function M.test_a_changed_lua_source_is_drift()
    local tree = source_tree()
    files.write(root .. "/lua/libtmux/init.lua", "return { changed = true }\n")
    test.assertTrue(package_checks.drifted_from(tree, root))
end

function M.test_a_changed_license_is_drift()
    local tree = source_tree()
    files.write(root .. "/LICENSE", "MIT, amended\n")
    test.assertTrue(package_checks.drifted_from(tree, root))
end

function M.test_an_untracked_lua_module_is_part_of_the_release_source()
    local tree = source_tree()
    local directory = root .. "/lua/libtmux/draft"
    fs.mkdir_p(directory)
    files.write(directory .. "/.gitignore", "*.local.lua\n")
    files.write(directory .. "/scratch.local.lua", "return {}\n")
    test.assertFalse(package_checks.drifted_from(tree, root))

    files.write(directory .. "/session editor.lua", "return {}\n")
    test.assertTrue(package_checks.drifted_from(tree, root))
end

function M.test_the_rockspec_lists_only_files_that_can_go_in_the_source_rock()
    source_tree()
    local spec = root .. "/libtmux-0.1.1-2.rockspec"
    files.write(root .. "/release.json", '{"package":"libtmux","version":"0.1.1-2"}\n')
    files.write(root .. "/lua/.gitignore", "scratch.lua\n")
    files.write(root .. "/lua/scratch.lua", "return {}\n")
    local source = [[
version = "0.1.1-2"
description = { license = "MIT" }
dependencies = { "lua >= 5.1, < 5.6" }
build = { modules = { libtmux = "lua/libtmux/init.lua" } }
]]
    source = source
        .. ('source = { url = "git+%s", tag = "v0.1.1" }\n'):format(
            require("release.release").REPOSITORY
        )
    files.write(spec, source)
    local function inspect()
        package_checks.inspect_spec(spec, root, { lua = true }, "luajit", {}, "0.1.1-2")
    end
    inspect()
    files.write(spec, source .. 'build.modules["scratch"] = "lua/scratch.lua"\n')
    test.assertErrorMsgContains("module inventory differs: lua/scratch.lua", inspect)
end

function M.test_other_files_are_not_drift()
    local tree = source_tree()
    files.write(root .. "/lua/libtmux/README.md", "Notes.\n")
    files.write(root .. "/README.md", "Notes.\n")
    test.assertFalse(package_checks.drifted_from(tree, root))
end

local function write_installed_notes(content)
    local doc = root .. "/lib/luarocks/rocks-5.5/libtmux/0.1.1-2/doc"
    fs.mkdir_p(doc)
    files.write(doc .. "/CHANGES.md", content)
end

function M.test_a_packaging_revision_is_held_to_the_source_rocks_notes()
    local tagged = "# Changelog\n\n## 0.1.1-1\n"
    write_installed_notes(tagged)
    package_checks.inspect_installed_changelog("libtmux", root, "5.5", "0.1.1-2", tagged)
    test.assertErrorMsgContains(
        "installed doc/CHANGES.md differs",
        package_checks.inspect_installed_changelog,
        "libtmux",
        root,
        "5.5",
        "0.1.1-2",
        tagged .. "- Fix packaging.\n"
    )
end

function M.test_without_an_expected_file_the_checkouts_is_the_standard()
    write_installed_notes(files.read(repo.root .. "/CHANGES.md"))
    package_checks.inspect_installed_changelog("libtmux", root, "5.5", "0.1.1-2")
    write_installed_notes("not the changelog\n")
    test.assertErrorMsgContains(
        "installed doc/CHANGES.md differs",
        package_checks.inspect_installed_changelog,
        "libtmux",
        root,
        "5.5",
        "0.1.1-2"
    )
end

function M.test_the_closure_check_accepts_exactly_the_core_rock()
    test.assertTrue(package_checks.only({ libtmux = true }, "libtmux"))
    test.assertFalse(package_checks.only({ libtmux = true, luv = true }, "libtmux"))
    test.assertFalse(package_checks.only({}, "libtmux"))
    test.assertFalse(package_checks.only({ luv = true }, "libtmux"))
end

function M.test_tmux_binary_prefers_libtmux_test_tmux_and_falls_back_to_tmux_bin()
    local preferred = root .. "/preferred-tmux"
    local fallback = root .. "/fallback-tmux"
    for _, path in ipairs({ preferred, fallback }) do
        files.write(path, "#!/bin/sh\nexit 0\n")
        shell.check({ "chmod", "+x", path })
    end
    local function getenv(values)
        return function(name)
            return values[name]
        end
    end
    test.assertEquals(
        package_checks.tmux_binary(getenv({
            LIBTMUX_TEST_TMUX = preferred,
            TMUX_BIN = fallback,
        })),
        preferred
    )
    for _, blank in ipairs({ "", " ", " \t" }) do
        test.assertEquals(
            package_checks.tmux_binary(getenv({
                LIBTMUX_TEST_TMUX = blank,
                TMUX_BIN = fallback,
            })),
            fallback
        )
    end
end

return M
