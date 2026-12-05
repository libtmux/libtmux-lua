-- Identify a Lua interpreter's ABI and name its rock tree, so PUC Lua 5.1 and LuaJIT, which share
-- the 5.1 ABI, never share compiled rocks.
local shell = require("support.shell")

local M = {}

--- Lua and LuaRocks also consult settings that name the interpreter ABI.
M.LUA_VARIABLES = {}
for _, name in ipairs({ "LUA_PATH", "LUA_CPATH", "LUA_INIT", "LUAROCKS_CONFIG" }) do
    M.LUA_VARIABLES[#M.LUA_VARIABLES + 1] = name
    for minor = 1, 5 do
        M.LUA_VARIABLES[#M.LUA_VARIABLES + 1] = name .. "_5_" .. minor
    end
end

---@param env table<string, string>
function M.clear_lua_variables(env)
    for _, name in ipairs(M.LUA_VARIABLES) do
        env[name] = nil
    end
end

---@alias support.BootstrapCommand fun(argv: string[]): number, string

---@param path string
---@param bootstrap? support.BootstrapCommand
---@return boolean
local function is_executable_file(path, bootstrap)
    if bootstrap then
        return bootstrap({ "test", "-f", path }) == 0 and bootstrap({ "test", "-x", path }) == 0
    end
    local uv = require("support.uv")
    local stat = uv.fs_stat(path)
    return stat ~= nil and stat.type == "file" and uv.fs_access(path, "X") == true
end

--- The absolute path of an executable on PATH. A mise shim resolves to the tool it stands for.
---@param name string
---@param bootstrap? support.BootstrapCommand
---@return string
function M.executable_path(name, bootstrap)
    local found
    if name:find("/", 1, true) then
        found = is_executable_file(name, bootstrap) and name or nil
    else
        for directory in (os.getenv("PATH") or ""):gmatch("[^:]+") do
            if is_executable_file(directory .. "/" .. name, bootstrap) then
                found = directory .. "/" .. name
                break
            end
        end
    end
    if not found then
        error("Missing executable: " .. name, 0)
    end
    if found:sub(1, 1) ~= "/" then
        -- A build runs in another directory, so a relative path would stop naming it.
        local cwd = bootstrap and shell.cwd() or require("support.uv").cwd()
        found = cwd .. "/" .. found:gsub("^%./", "")
    end
    local target
    if bootstrap then
        local status, path = bootstrap({ "readlink", "-f", found })
        target = status == 0 and path:match("[^\n]+") or nil
    else
        target = require("support.uv").fs_realpath(found)
    end
    if target and target:match("/mise$") and not found:match("/mise$") then
        local argv = { target, "which", found:match("[^/]+$") }
        local code, output
        if bootstrap then
            code, output = bootstrap(argv)
        else
            local result = require("support.proc").run(argv)
            code, output = result.code, result.stdout
        end
        local resolved = code == 0 and output:match("[^\n]+")
        if resolved then
            return resolved
        end
    end
    return found
end

---@class support.LuaRuntime
---@field executable string
---@field version string "5.1" to "5.5"
---@field cache_label string "5.4", or "luajit-2.1.<build>"
---@field jit_version? string

---@param executable string
---@param bootstrap? support.BootstrapCommand
---@return support.LuaRuntime
function M.identify(executable, bootstrap)
    local resolved = M.executable_path(executable, bootstrap)
    local output = shell.check({
        resolved,
        "-e",
        'io.write((_VERSION:gsub("Lua ", "")), "\\n"); if jit then io.write(jit.version) end',
    }, { unset = M.LUA_VARIABLES })
    local lines = {}
    for line in output:gmatch("[^\n]+") do
        lines[#lines + 1] = line
    end
    local version = lines[1]
    if #lines > 2 or not (version and version:match("^5%.[1-5]$")) then
        error("Interpreter reports an unrecognized Lua ABI", 0)
    end
    local cache_label, jit_version = version, lines[2]
    if jit_version then
        local build = jit_version:match("^LuaJIT (2%.1[%.%w%-]*)$")
        if not build or version ~= "5.1" then
            error("Interpreter reports an unrecognized LuaJIT version", 0)
        end
        cache_label = "luajit-" .. build
    end
    return {
        executable = resolved,
        version = version,
        cache_label = cache_label,
        jit_version = jit_version,
    }
end

return M
