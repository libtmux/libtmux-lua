-- Build and test installed rocks offline; dependency setup is an outer step.
--
--   luajit scripts/package/main.lua [--lua PATH] [--luarocks PATH] [--cache TREE]
--   luajit scripts/package/main.lua --release [--output DIR] [--public-tag]
--
-- The default installs the checkout's SCM rock and runs its examples.
-- --release checks the candidate source rock and its installed examples. --output retains
-- candidate artifacts, and --public-tag fetches the public source tag. See README.md.
local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
package.path = here .. "/../?.lua;" .. here .. "/../../?.lua;" .. package.path
local repo = require("support.repo")
repo.use_rocks()
local argparse = require("argparse")

local cli = argparse("main.lua", "Build and test installed rocks offline.")
local development = cli:flag("--development"):hidden(true)
local release = cli:flag("--release", "check only the core release candidate")
local output = cli:option("--output", "retain validated release artifacts in an empty directory")
local public_tag = cli:flag("--public-tag", "fetch the actual public source tag (network)")
cli:mutex(development, release)
cli:mutex(development, output)
cli:mutex(development, public_tag)
cli:option("--cache", "installed prerequisite LuaRocks tree")
cli:option("--lua", "interpreter executable"):default("lua")
cli:option("--luarocks", "LuaRocks executable"):default("luarocks")
local parsed, arguments = cli:pparse({ ... })
if not parsed then
    io.stderr:write(cli:get_usage(), "\nmain.lua: error: ", arguments, "\n")
    os.exit(2)
end
local release_option = arguments.output and "--output" or arguments.public_tag and "--public-tag"
if release_option and not arguments.release then
    io.stderr:write("main.lua: error: ", release_option, " requires --release\n")
    os.exit(2)
end

os.exit(require("tests.support.sandbox_host").run(function()
    local ok, failure = pcall(function()
        require("package.package").main({
            lua = arguments.lua,
            luarocks = arguments.luarocks,
            cache = arguments.cache,
            release = arguments.release,
            output = arguments.output,
            public_tag = arguments.public_tag,
        })
    end)
    if not ok then
        io.stderr:write("FAIL package checks: ", tostring(failure), "\n")
        return 1
    end
    return 0
end))
