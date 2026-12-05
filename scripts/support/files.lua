local M = {}

local function open(path, mode)
    local handle, reason = io.open(path, mode)
    if not handle then
        error(reason, 0)
    end
    return handle
end

function M.read(path)
    local handle = open(path, "rb")
    local text = assert(handle:read("*a"))
    handle:close()
    return text
end

--- Whether a file can be opened for reading.
---@param path string
---@return boolean
function M.exists(path)
    local handle = io.open(path, "rb")
    if handle then
        handle:close()
    end
    return handle ~= nil
end

local function put(path, mode, text)
    local handle = open(path, mode)
    assert(handle:write(text))
    assert(handle:close())
end

function M.write(path, text)
    put(path, "wb", text)
end

function M.append(path, text)
    put(path, "ab", text)
end

--- Use the host's SHA-256 utility. Bootstrap supplies its runner before luv is installed.
---@param path string
---@param check? fun(argv: string[]): string
---@return string
function M.sha256(path, check)
    check = check or require("support.proc").check
    local ok, output = pcall(check, { "sha256sum", path })
    if not ok then
        output = check({ "shasum", "-a", "256", path })
    end
    return assert(output:match("^(%x+)"), "cannot read a digest of " .. path)
end

return M
