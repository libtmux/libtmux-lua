-- Export the public LuaLS model, the source guides and the examples as deterministic JSON, for
-- the documentation site to render.
local api_examples = require("docs.api_examples")
local release = require("release.release")
local files = require("support.files")
local fs = require("support.fs")
local json = require("support.json")
local repo = require("support.repo")
local shell = require("support.shell")
local uv = require("support.uv")

local M = {}
local write_directory = ".libtmux-docs-write"

---@type table<string, string[]>
M.EXPECTED_MODULES = {
    ["libtmux.query"] = {
        "NULL",
        "compile",
        "count",
        "decode_json",
        "encode_json",
        "exists",
        "filter",
        "first",
        "iter",
        "one",
        "one_or_nil",
        "select",
        "to_table",
        "where",
    },
    ["libtmux.runtime.luv"] = { "run" },
    ["libtmux.runtime.nvim"] = { "start" },
}
-- Public modules whose annotations the export adds to a copy of the source, so the runtime
-- modules stay free of export-only tags.
M.ANNOTATED = {
    { "libtmux/query.lua", "libtmux.query" },
    { "libtmux/runtime/luv.lua", "libtmux.runtime.luv" },
    { "libtmux/runtime/nvim.lua", "libtmux.runtime.nvim" },
}

local function fail(message)
    error(message, 0)
end

local function is_integer(value)
    return type(value) == "number" and value % 1 == 0
end

--- Copy a LuaLS node without DOC keys and map its ranges to the original source.
local function normalize(value, annotations, inserted_line, key)
    if type(value) ~= "table" then
        return value
    end
    if not json.is_object(value) then
        if
            (key == "start" or key == "finish")
            and #value == 2
            and is_integer(value[1])
            and is_integer(value[2])
        then
            local line = value[1] + 1
            if inserted_line then
                if line == inserted_line then
                    -- The class annotation occupies a point at the original table declaration.
                    return { line, 0 }
                elseif line > inserted_line then
                    line = line - 1
                end
            end
            return { line, value[2] }
        end
        local list = {}
        for index, item in ipairs(value) do
            list[index] = normalize(item, annotations, inserted_line)
        end
        return list
    end
    local path
    if type(value.file) == "string" then
        path = "lua/" .. value.file:gsub("^lua/", "")
        if annotations then
            inserted_line = annotations[path]
            if inserted_line == nil then
                fail("invalid declaration source: " .. path)
            end
        end
    end
    local keys, result = {}, {}
    for _, child_key in ipairs(json.keys(value)) do
        if child_key ~= "DOC" then
            result[child_key] = normalize(value[child_key], annotations, inserted_line, child_key)
            keys[#keys + 1] = child_key
        end
    end
    if path then
        result.file = path
    end
    return json.object(keys, result)
end

local function sort_key(item)
    local start = item.start
    return { item.name or "", item.type or "", item.file or "", start and start[1] or 0 }
end

local function before(left, right)
    for index = 1, 4 do
        if left[index] ~= right[index] then
            return left[index] < right[index]
        end
    end
    return false
end

--- A stable sort: equal keys keep the order they had.
local function sorted(list, key)
    local rows = {}
    for index, item in ipairs(list) do
        rows[index] = { key(item), index, item }
    end
    table.sort(rows, function(a, b)
        if before(a[1], b[1]) then
            return true
        elseif before(b[1], a[1]) then
            return false
        end
        return a[2] < b[2]
    end)
    local result = {}
    for index, row in ipairs(rows) do
        result[index] = row[3]
    end
    return result
end

local function declaration_key(item)
    return sort_key(item)
end

---@param raw table[] The LuaLS documentation entries.
---@param annotations? table<string, integer|false> Insertion line or false by Lua input path.
---@return table[]
function M.public_declarations(raw, annotations)
    local declarations = {}
    for _, entry in ipairs(raw) do
        local name = entry.name or ""
        if name == "libtmux" or name:sub(1, 8) == "libtmux." then
            local item = normalize(entry, annotations)
            local fields = {}
            for _, field in ipairs(item.fields or {}) do
                if (field.name or ""):sub(1, 1) ~= "_" then
                    fields[#fields + 1] = field
                end
            end
            item.fields = sorted(fields, declaration_key)
            item.defines = sorted(item.defines or {}, declaration_key)
            local keys = json.keys(item)
            for _, extra in ipairs({ "fields", "defines" }) do
                local present = false
                for _, key in ipairs(keys) do
                    present = present or key == extra
                end
                if not present then
                    keys[#keys + 1] = extra
                end
            end
            declarations[#declarations + 1] = item
        end
    end
    table.sort(declarations, function(a, b)
        return a.name < b.name
    end)
    return declarations
end

local function read_lines(path)
    local lines = {}
    for line in (files.read(path) .. "\n"):gmatch("(.-)\n") do
        lines[#lines + 1] = line
    end
    return lines
end

---@param source string
---@return table
function M.rock_metadata(source)
    local candidate = release.candidate(source)
    local source_tag = "v" .. release.identity(candidate)
    local spec = "rockspecs/libtmux-" .. candidate .. ".rockspec"
    local version, tag
    for _, line in ipairs(read_lines(source .. "/" .. spec)) do
        version = version or line:match('^version = "([^"]+)"')
        tag = tag or line:match('^%s+tag = "([^"]+)"')
    end
    if version ~= candidate or tag ~= source_tag then
        fail(spec .. " must declare version " .. candidate .. " and source tag " .. source_tag)
    end
    return { name = "libtmux", version = version, source_tag = tag }
end

local function previous_export(directory)
    local manifest = directory .. "/api.json"
    if fs.is_symlink(manifest) or not fs.is_file(manifest) then
        return nil
    end
    local ok, model = pcall(json.read, manifest)
    if
        ok
        and type(model) == "table"
        and model.schema == 1
        and model.port == "lua"
        and type(model.source) == "table"
        and model.source.repository == "libtmux/libtmux-lua"
        and type(model.exporter) == "table"
        and type(model.guides) == "table"
        and type(model.examples) == "table"
        and (
            model.exporter.name == "scripts/docs/docs.lua"
            or model.exporter.name == "scripts/export-docs"
        )
    then
        return model
    end
    return nil
end

--- The guides or examples under `source`, as { path, content } rows sorted by path.
---@param source string
---@param entries { [1]: string, [2]: string }[] pairs of a directory (or file) and a file suffix
function M.content_files(source, entries)
    local function skip(directory)
        if directory == source .. "/docs/_build" then
            return true
        end
        local parent, name = directory:match("^(.*)/([^/]+)$")
        if name == write_directory then
            return true
        end
        return (name == "guides" or name == "examples") and previous_export(parent) ~= nil
    end
    local paths, seen = {}, {}
    local function add(path)
        if not seen[path] then
            seen[path] = true
            paths[#paths + 1] = path
        end
    end
    for _, entry in ipairs(entries) do
        local base, suffix = entry[1], entry[2]
        if suffix == "" then
            if fs.is_file(source .. "/" .. base) then
                add(base)
            end
        elseif fs.is_directory(source .. "/" .. base) then
            for _, relative in ipairs(fs.walk(source .. "/" .. base, skip)) do
                if relative:sub(-#suffix) == suffix then
                    add(base .. "/" .. relative)
                end
            end
        end
    end
    table.sort(paths)
    local rows = {}
    for index, path in ipairs(paths) do
        rows[index] = json.object(
            { "path", "content" },
            { path = path, content = files.read(source .. "/" .. path) }
        )
    end
    return rows
end

--- Public types declared in this checkout, plus the API shared by every release.
---@param source string
---@return table<string, boolean>
function M.required_types(source)
    local required = {
        ["libtmux.Entity"] = true,
        ["libtmux.Reference"] = true,
        ["libtmux.Request"] = true,
        ["libtmux.Runtime"] = true,
        ["libtmux.Selection"] = true,
        ["libtmux.Server"] = true,
        ["libtmux.Snapshot"] = true,
    }
    local directory = source .. "/lua"
    for _, relative in ipairs(fs.walk(directory)) do
        if relative:match("%.lua$") then
            local text = "\n" .. files.read(directory .. "/" .. relative)
            for kind, name in text:gmatch("\n%-%-%-@(%a+)[ \t]+(libtmux%.[%w_%.]+)") do
                if kind == "class" or kind == "alias" then
                    required[name] = true
                end
            end
        end
    end
    return required
end

local function required_modules(source)
    local required = {}
    for name, fields in pairs(M.EXPECTED_MODULES) do
        required[name] = fields
    end
    -- Root coverage comes from the selected initializer.
    required.libtmux = nil
    local path = source .. "/lua/libtmux/init.lua"
    if not fs.is_file(path) then
        return required
    end

    local text = "\n" .. files.read(path)
    local class = text:find("\n%-%-%-@class[ \t]+libtmux%f[^%w_.]")
    local returned = text:match("\nreturn[ \t]+([%a_][%w_]*)%f[^%w_]")
    local fields = {}
    if returned then
        local member = returned .. "%.([%a][%w_]*)"
        for line in text:gmatch("\n([^\n]*)") do
            local name = line:match("^function[ \t]+" .. member .. "[ \t]*%(")
                or line:match("^" .. member .. "[ \t]*=")
            if name then
                fields[#fields + 1] = name
            end
        end
    end
    -- Older initializers return an unannotated table containing only version metadata.
    if class or #fields > 0 then
        required.libtmux = fields
    end
    return required
end

---@param payload table
---@param source? string
function M.validate(payload, source)
    source = source or repo.root
    local declarations = {}
    for _, entry in ipairs(payload.declarations) do
        declarations[entry.name] = entry
    end
    local missing = {}
    for name in pairs(M.required_types(source)) do
        if not declarations[name] then
            missing[#missing + 1] = name
        end
    end
    if #missing > 0 then
        table.sort(missing)
        fail("missing public types: " .. table.concat(missing, ", "))
    end
    local modules = required_modules(source)
    if declarations.libtmux and not modules.libtmux then
        fail("unexpected public module: libtmux")
    end
    for module, expected in pairs(modules) do
        local entry = declarations[module]
        if not entry then
            fail("missing public module: " .. module)
        end
        local actual, absent, extra = {}, {}, {}
        for _, field in ipairs(entry.fields or {}) do
            actual[field.name] = true
        end
        local wanted = {}
        for _, name in ipairs(expected) do
            wanted[name] = true
            if not actual[name] then
                absent[#absent + 1] = name
            end
        end
        for name in pairs(actual) do
            if not wanted[name] then
                extra[#extra + 1] = name
            end
        end
        table.sort(absent)
        table.sort(extra)
        if #absent > 0 or #extra > 0 then
            fail(
                ("public module coverage differs for %s: missing=[%s] extra=[%s]"):format(
                    module,
                    table.concat(absent, ", "),
                    table.concat(extra, ", ")
                )
            )
        end
    end
    for _, entry in ipairs(payload.declarations) do
        local nodes = {}
        for _, group in ipairs({ entry.defines or {}, entry.fields or {} }) do
            for _, node in ipairs(group) do
                nodes[#nodes + 1] = node
            end
        end
        for _, node in ipairs(nodes) do
            local path = node.file
            if path and (path:sub(1, 4) ~= "lua/" or path:find("/tests/", 1, true)) then
                fail("invalid declaration source: " .. path)
            end
            if (node.name or ""):sub(1, 1) == "_" then
                fail(("private helper exported: %s.%s"):format(entry.name, node.name))
            end
        end
    end
    local text = json.encode(payload, nil, true)
    if text:find("/home/", 1, true) or text:find("/Users/", 1, true) then
        fail("machine-specific path in export")
    end
    if text:find("luals.config", 1, true) or text:find("package.loaded", 1, true) then
        fail("tool configuration leaked into export")
    end
end

local function annotate(source_lua, annotations)
    for _, row in ipairs(M.ANNOTATED) do
        local path, module = source_lua .. "/" .. row[1], row[2]
        local text = files.read(path)
        local marker = "---@class " .. module
        if not text:find(marker, 1, true) then
            local padded = "\n" .. text
            local offset, _, cr = padded:find("\nlocal M = {}(\r?)\n")
            if not offset then
                fail("could not annotate public module " .. module)
            end
            local _, line = padded:sub(1, offset):gsub("\n", "")
            annotations["lua/" .. row[1]] = line
            files.write(path, text:sub(1, offset - 1) .. marker .. cr .. "\n" .. text:sub(offset))
        end
    end
end

--- Collect example source and the manifest that assigns complete programs to API symbols.
---@param source string
---@param symbols table<string, boolean>
---@return table[] examples
---@return table? manifest
function M.example_bundle(source, symbols)
    local entries = { { "examples", ".lua" } }
    local manifest
    if fs.is_directory(source .. "/examples/api") then
        manifest = api_examples.load_examples(source, symbols, { allow_launcher = true })
        if manifest.setup.launcher then
            entries[#entries + 1] = { manifest.setup.launcher, "" }
        end
    end
    return M.content_files(source, entries), manifest
end

---@param source string The checkout to export.
---@param luals string The language server executable.
---@return table payload
function M.build_payload(source, luals)
    local temporary = fs.mkdtemp("libtmux-lua-docs-")
    local ok, declarations, sources = pcall(function()
        local staged_lua = temporary .. "/source/lua"
        fs.copy_tree(source .. "/lua", staged_lua)
        local lua_files, annotations = {}, {}
        for _, relative in ipairs(fs.walk(staged_lua)) do
            if relative:match("%.lua$") then
                local path = "lua/" .. relative
                lua_files[#lua_files + 1] =
                    { path = path, sha256 = shell.sha256(staged_lua .. "/" .. relative) }
                annotations[path] = false
            end
        end
        annotate(staged_lua, annotations)
        fs.mkdir_p(temporary .. "/output")
        fs.mkdir_p(temporary .. "/log")
        -- Keep named types in the exported signatures.
        local config = {}
        for name, value in pairs(json.read(repo.root .. "/.luarc.json")) do
            config[name] = value
        end
        config["hover.expandAlias"] = false
        local config_path = temporary .. "/source/.luarc.json"
        json.write(config_path, config)
        local code, output = shell.run({
            luals,
            "--doc=" .. staged_lua,
            "--doc_out_path=" .. temporary .. "/output",
            "--configpath=" .. config_path,
            "--logpath=" .. temporary .. "/log",
        }, { cwd = source })
        if code ~= 0 then
            fail("LuaLS export failed: " .. output)
        end
        local model = M.public_declarations(json.read(temporary .. "/output/doc.json"), annotations)
        return model, lua_files
    end)
    fs.remove_tree(temporary)
    if not ok then
        error(declarations, 0)
    end
    local revision = shell
        .check({ "git", "rev-parse", "HEAD" }, { cwd = source })
        :match("^(%x+)%s*$")
    if not revision or #revision ~= 40 then
        fail("could not resolve source revision")
    end
    local version = shell.check({ luals, "--version" }):match("%d+%.%d+%.%d+")
    if not version then
        fail("could not resolve LuaLS version")
    end
    local payload = {
        schema = 1,
        port = "lua",
        source = { repository = "libtmux/libtmux-lua", revision = revision, files = sources },
        exporter = { name = "scripts/docs/docs.lua", version = 1, luals = version },
        package = M.rock_metadata(source),
        declarations = declarations,
        guides = M.content_files(source, { { "README.md", "" }, { "docs", ".md" } }),
    }
    payload.examples, payload.api_examples =
        M.example_bundle(source, api_examples.public_symbols(declarations))
    M.validate(payload, source)
    return payload
end

local function write_bundle(output, name, rows)
    local directory = output .. "/" .. name
    for _, entry in ipairs(rows) do
        local target = directory .. "/" .. entry.path
        fs.mkdir_p(target:match("^(.*)/[^/]+$"))
        files.write(target, entry.content)
    end
end

local function occupied(path)
    fail(path .. " already exists. Choose an unused export directory.")
end

local function check_bundle(directory, rows)
    if fs.is_symlink(directory) then
        occupied(directory)
    end
    if not fs.stat(directory) then
        return
    end
    if not rows or not fs.is_directory(directory) then
        occupied(directory)
    end
    local owned = { [directory] = true }
    for _, row in ipairs(rows) do
        if type(row) ~= "table" or type(row.path) ~= "string" or type(row.content) ~= "string" then
            occupied(directory)
        end
        local path = directory .. "/" .. row.path
        owned[path] = row.content
        local parent = path:match("^(.*)/")
        while parent and not owned[parent] do
            owned[parent] = true
            parent = parent:match("^(.*)/")
        end
    end
    local paths = fs.walk(directory, function(path)
        if owned[path] ~= true then
            occupied(path)
        end
        return false
    end)
    for _, name in ipairs(paths) do
        local path = directory .. "/" .. name
        if
            type(owned[path]) ~= "string"
            or fs.is_symlink(path)
            or not fs.is_file(path)
            or files.read(path) ~= owned[path]
        then
            occupied(path)
        end
    end
end

--- Stage all three outputs on the destination filesystem before replacing a previous export.
function M.write_export(output, payload)
    if output == "" then
        fail("Choose a directory for the export.")
    end
    output = output:gsub("([^/])/+$", "%1")
    if fs.is_symlink(output) then
        occupied(output)
    end
    fs.mkdir_p(output)
    local stage = output .. "/" .. write_directory
    local made, reason = uv.fs_mkdir(stage, 448)
    if not made then
        fail("Cannot create export directory " .. stage .. ": " .. tostring(reason))
    end
    local saved, installed = {}, {}
    local ok, message = pcall(function()
        local previous = previous_export(output)
        local manifest = output .. "/api.json"
        if not previous and (fs.stat(manifest) or fs.is_symlink(manifest)) then
            occupied(manifest)
        end
        for _, name in ipairs({ "guides", "examples" }) do
            check_bundle(output .. "/" .. name, previous and previous[name])
            write_bundle(stage, name, payload[name])
        end
        json.write(stage .. "/api.json", payload, 2, true)
        fs.mkdir_p(stage .. "/previous")
        for _, name in ipairs({ "guides", "examples", "api.json" }) do
            local target = output .. "/" .. name
            if fs.stat(target) then
                assert(os.rename(target, stage .. "/previous/" .. name))
                saved[#saved + 1] = name
            end
            if fs.stat(stage .. "/" .. name) then
                assert(os.rename(stage .. "/" .. name, target))
                installed[#installed + 1] = name
            end
        end
    end)
    if not ok then
        for _, name in ipairs(installed) do
            assert(os.rename(output .. "/" .. name, stage .. "/" .. name))
        end
        for _, name in ipairs(saved) do
            assert(os.rename(stage .. "/previous/" .. name, output .. "/" .. name))
        end
    end
    fs.remove_tree(stage)
    if not ok then
        error(message, 0)
    end
end

--- Exports the source and, unless `check` is set, writes api.json and the guide and example
--- bundles into `output`. Returns a one-line summary.
---@param options { source: string, luals: string, output: string, check: boolean }
---@return string
function M.run(options)
    if not fs.is_file(options.source .. "/lua/libtmux/init.lua") then
        fail("Invalid source checkout: " .. options.source)
    end
    if not fs.is_file(options.luals) then
        fail("Missing pinned LuaLS 3.19.1; see CONTRIBUTING.md")
    end
    local payload = M.build_payload(options.source, options.luals)
    if not options.check then
        M.write_export(options.output, payload)
    end
    local fields = 0
    for _, item in ipairs(payload.declarations) do
        fields = fields + #(item.fields or {})
    end
    return ("Documentation export: %d declarations; %d fields"):format(
        #payload.declarations,
        fields
    )
end

return M
