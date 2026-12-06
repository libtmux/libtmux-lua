-- Set up the cached tools the gates need: interpreters, rocks, Neovim hosts and LuaLS. Network and
-- builds happen here and never inside a test loop.
--
--   lua scripts/bootstrap/bootstrap.lua runtimes 5.4.9 luajit
--   lua scripts/bootstrap/bootstrap.lua select-lua 5.4.9 [--github-env=FILE]
--   luajit scripts/bootstrap/bootstrap.lua unit-setup [--github-env=FILE]
--   lua scripts/bootstrap/bootstrap.lua rocks dev live [--lua=PATH] [--luarocks=PATH]
--   luajit scripts/bootstrap/bootstrap.lua hosts 0.10.0 0.12.5 [--check]
--   lua scripts/bootstrap/bootstrap.lua luals
--
-- `runtimes`, `select-lua`, `rocks` and `luals` use only the standard library, so any Lua 5.1 to
-- 5.5 runs them before the tool LuaJIT exists. `hosts` and `unit-setup` read JSON and run under
-- the tool LuaJIT. See README.md.
local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
package.path = here .. "/../?.lua;" .. package.path

local function parse(argv)
    local positional, options = {}, {}
    for _, value in ipairs(argv) do
        local name, setting = value:match("^%-%-([%w%-]+)=(.*)$")
        if name then
            options[name] = setting
        elseif value:match("^%-%-[%w%-]+$") then
            options[value:sub(3)] = true
        else
            positional[#positional + 1] = value
        end
    end
    return table.remove(positional, 1), positional, options
end

local command, arguments, options = parse({ ... })
local ok, failure = pcall(function()
    if command == "runtimes" then
        require("bootstrap.runtimes").main(arguments)
    elseif command == "select-lua" then
        if #arguments ~= 1 then
            error("usage: bootstrap.lua select-lua VERSION [--github-env=FILE]", 0)
        end
        print(require("bootstrap.select").main(arguments[1], options["github-env"]))
    elseif command == "unit-setup" then
        local repo = require("support.repo")
        repo.use_rocks()
        local files = require("support.files")
        local json = require("support.json")
        local select_lua = require("bootstrap.select")
        local rocks = require("bootstrap.rocks")
        local manifest = json.read(repo.root .. "/data/ci-matrix.json")
        local default_path
        for _, version in ipairs(manifest.unit) do
            local exe = select_lua.main(version)
            if version == select_lua.PROVIDED then
                default_path = exe
            end
            rocks.main({ "dev", "live" }, exe)
        end
        if options["github-env"] and default_path then
            files.append(options["github-env"], "TEST_LUA=" .. default_path .. "\n")
        end
    elseif command == "rocks" then
        require("bootstrap.rocks").main(arguments, options.lua, options.luarocks)
    elseif command == "luals" then
        require("bootstrap.luals").main()
    elseif command == "hosts" then
        require("support.repo").use_rocks()
        os.exit(require("bootstrap.hosts").main(arguments, options.check == true))
    else
        error(
            "usage: bootstrap.lua runtimes|select-lua|rocks|hosts|luals ..."
                .. " (see scripts/bootstrap/README.md)",
            0
        )
    end
end)
if not ok then
    io.stderr:write("bootstrap: ", tostring(failure), "\n")
    os.exit(1)
end
