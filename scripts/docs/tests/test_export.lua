local test = require("luaunit")
local export = require("docs.export")
local files = require("support.files")
local fs = require("support.fs")
local json = require("support.json")
local repo = require("support.repo")
local shell = require("support.shell")
local M = {}

local CURRENT_TYPES = {
    "libtmux.Buffer",
    "libtmux.Client",
    "libtmux.Configurable",
    "libtmux.Entity",
    "libtmux.Pane",
    "libtmux.Reference",
    "libtmux.Request",
    "libtmux.Runtime",
    "libtmux.Selection",
    "libtmux.Server",
    "libtmux.Session",
    "libtmux.Snapshot",
    "libtmux.Window",
    "libtmux.WindowLink",
}

local function read(relative)
    return files.read(repo.root .. "/" .. relative)
end

--- The members the Server overview names and the ones the class declares.
local function server_members(source)
    local lines = {}
    for line in (source .. "\n"):gmatch("(.-)\n") do
        lines[#lines + 1] = line
    end
    local declaration
    for index, line in ipairs(lines) do
        if line == "---@class libtmux.Server" then
            declaration = index
        end
    end
    local start = declaration
    while lines[start - 1]:sub(1, 3) == "---" and lines[start - 1]:sub(1, 4) ~= "---@" do
        start = start - 1
    end
    local listed, declared = {}, {}
    for member in table.concat(lines, "\n", start, declaration - 1):gmatch("`Server:([%w_]+)`") do
        listed[member] = true
    end
    for index = declaration + 1, #lines do
        if lines[index]:sub(1, 3) ~= "---" then
            break
        end
        local member = lines[index]:match("^%-%-%-@field ([%w_]+)%f[^%w_]")
        if member then
            declared[member] = true
        end
    end
    return listed, declared
end

local function difference(left, right)
    local names = {}
    for name in pairs(left) do
        if not right[name] then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    return names
end

function M.test_export_annotations_are_isolated_from_runtime_modules()
    for _, row in ipairs(export.ANNOTATED) do
        local source = read("lua/" .. row[1])
        test.assertNil(source:find("---@class " .. row[2], 1, true), row[1])
    end
    test.assertEquals(#export.ANNOTATED, 3)
end

function M.test_export_skips_generated_bundles_inside_its_sources()
    local root = fs.mkdtemp("libtmux-docs-inputs-")
    for _, path in ipairs({
        "docs/_build/guides",
        "docs/drafts/guides",
        "docs/previous/guides",
        "examples/preview/examples",
    }) do
        fs.mkdir_p(root .. "/" .. path)
    end
    local model = {
        schema = 1,
        port = "lua",
        source = { repository = "libtmux/libtmux-lua" },
        exporter = { name = "scripts/docs/docs.lua" },
        guides = {},
        examples = {},
    }
    json.write(root .. "/examples/preview/api.json", model)
    model.exporter.name = "scripts/export-docs"
    json.write(root .. "/docs/previous/api.json", model)
    files.write(root .. "/docs/previous/guides/copied.md", "previous export\n")
    files.write(root .. "/docs/_build/guides/README.md", "previous export\n")
    files.write(root .. "/docs/previous/notes.md", "author notes beside the export\n")
    files.write(root .. "/docs/drafts/api.json", '{"schema":1}')
    files.write(root .. "/docs/drafts/guides/guide.md", "new guide\n")
    files.write(root .. "/examples/preview/examples/demo.lua", "print('previous export')\n")
    files.write(root .. "/examples/preview.lua", "print('demo')\n")
    local rows = export.content_files(root, { { "docs", ".md" }, { "examples", ".lua" } })
    fs.remove_tree(root)
    local paths = {}
    for _, row in ipairs(rows) do
        paths[#paths + 1] = row.path
    end
    test.assertEquals(
        paths,
        { "docs/drafts/guides/guide.md", "docs/previous/notes.md", "examples/preview.lua" }
    )
end

function M.test_export_preserves_a_guide_in_another_projects_output_directory()
    local output = fs.mkdtemp("libtmux-docs-destination-")
    fs.mkdir_p(output .. "/guides")
    files.write(output .. "/guides/welcome.md", "Welcome\n")
    test.assertErrorMsgContains(output .. "/guides", export.write_export, output, {})
    test.assertEquals(files.read(output .. "/guides/welcome.md"), "Welcome\n")
    fs.remove_tree(output)
end

function M.test_rebuilding_preserves_edits_in_a_previous_export()
    local output = fs.mkdtemp("libtmux-docs-rebuild-")
    local model = {
        schema = 1,
        port = "lua",
        source = { repository = "libtmux/libtmux-lua" },
        exporter = { name = "scripts/docs/docs.lua" },
        guides = { { path = "docs/guide.md", content = "Old guide\n" } },
        examples = { { path = "examples/demo.lua", content = "print(1)\n" } },
    }
    export.write_export(output, model)
    local demo = output .. "/examples/examples/demo.lua"
    local guide = output .. "/guides/docs/guide.md"
    model.guides[1].content = "New guide\n"
    model.invalid = math.huge
    test.assertErrorMsgContains("non-finite", export.write_export, output, model)
    test.assertEquals(files.read(guide), "Old guide\n")
    model.invalid = nil
    files.write(demo, "print(2)\n")
    test.assertErrorMsgContains(demo, export.write_export, output, model)
    test.assertEquals(files.read(demo), "print(2)\n")
    test.assertEquals(files.read(guide), "Old guide\n")
    files.write(demo, "print(1)\n")
    export.write_export(output, model)
    test.assertEquals(files.read(guide), "New guide\n")
    fs.remove_tree(output)
end

function M.test_native_export_keeps_the_named_layout_alias()
    local luals = repo.root .. "/.cache/tools/luals-3.19.1/bin/lua-language-server"
    if not fs.is_file(luals) then
        test.skip("pinned LuaLS is unavailable")
    end
    local payload = export.build_payload(repo.root, luals)
    for _, declaration in ipairs(payload.declarations) do
        if declaration.name == "libtmux.LayoutOptions" then
            for _, field in ipairs(declaration.fields) do
                if field.name == "named" then
                    test.assertEquals(field.view, "(libtmux.NamedLayout)?")
                    return
                end
            end
        end
    end
    test.fail("the native export is missing libtmux.LayoutOptions.named")
end

function M.test_export_uses_the_original_lines_and_bytes_for_annotated_modules()
    local luals = repo.root .. "/.cache/tools/luals-3.19.1/bin/lua-language-server"
    if not fs.is_file(luals) then
        test.skip("pinned LuaLS is unavailable")
    end
    local payload = export.build_payload(repo.root, luals)
    local methods = {
        ["libtmux.query"] = "compile",
        ["libtmux.runtime.luv"] = "run",
        ["libtmux.runtime.nvim"] = "start",
    }
    for _, declaration in ipairs(payload.declarations) do
        local method = methods[declaration.name]
        if method then
            for _, field in ipairs(declaration.fields) do
                if field.name == method then
                    local lines = {}
                    for line in (read(field.file) .. "\n"):gmatch("(.-)\n") do
                        lines[#lines + 1] = line
                    end
                    test.assertStrContains(lines[field.start[1]], "function M." .. method .. "(")
                    test.assertEquals(field.extends.start[1], field.start[1])
                    test.assertEquals(lines[field.extends.finish[1]], "end")
                    local class = declaration.defines[1]
                    test.assertEquals(lines[class.start[1]], "local M = {}")
                    test.assertEquals(class.start, class.finish)
                    methods[declaration.name] = nil
                end
            end
        end
    end
    test.assertEquals(methods, {})
    local digests = {}
    local previous = ""
    for _, row in ipairs(payload.source.files) do
        test.assertTrue(previous < row.path)
        digests[row.path] = row.sha256
        previous = row.path
    end
    for _, row in ipairs(export.ANNOTATED) do
        local path = "lua/" .. row[1]
        test.assertEquals(digests[path], shell.sha256(repo.root .. "/" .. path))
    end
    local helper = "lua/libtmux/_internal/error.lua"
    test.assertEquals(digests[helper], shell.sha256(repo.root .. "/" .. helper))
end

function M.test_the_export_is_deterministic_json()
    local value = json.decode('{"b":[2,{"z":1,"a":2}],"a":"x"}')
    test.assertEquals(json.encode(value, nil, true), '{"a":"x","b":[2,{"a":2,"z":1}]}')
    test.assertEquals(json.encode(value), '{"b":[2,{"z":1,"a":2}],"a":"x"}')
end

function M.test_the_checkout_requires_all_current_handle_classes()
    local required = export.required_types(repo.root)
    for _, name in ipairs(CURRENT_TYPES) do
        test.assertTrue(required[name], name)
    end
end

function M.test_declarations_drop_private_fields_and_sort_by_name_and_position()
    local raw = json.decode([==[[
        {"name":"libtmux.B","fields":[{"name":"_hidden"},{"name":"z","start":[3,0]},
            {"name":"a","start":[1,0],"DOC":"x"}]},
        {"name":"other.C"},
        {"name":"libtmux.A","defines":[{"name":"d","file":"lua/x.lua"}]}]]==])
    local declarations = export.public_declarations(raw, { ["lua/x.lua"] = false })
    test.assertEquals({ declarations[1].name, declarations[2].name }, { "libtmux.A", "libtmux.B" })
    test.assertEquals(#declarations[1].fields, 0)
    local fields = declarations[2].fields
    test.assertEquals({ fields[1].name, fields[2].name }, { "a", "z" })
    test.assertEquals(fields[1].start, { 2, 0 })
    test.assertNil(fields[1].DOC)
    test.assertEquals(declarations[1].defines[1].file, "lua/x.lua")
    test.assertErrorMsgContains(
        "invalid declaration source: lua/x.lua",
        export.public_declarations,
        raw,
        {}
    )
end

function M.test_root_module_keeps_public_fields()
    local raw = json.decode([==[[
        {"name":"libtmux","fields":[{"name":"_VERSION"},{"name":"option_names"}]}]]==])
    local declarations = export.public_declarations(raw)
    test.assertEquals(#declarations, 1)
    test.assertEquals(declarations[1].name, "libtmux")
    test.assertEquals(#declarations[1].fields, 1)
    test.assertEquals(declarations[1].fields[1].name, "option_names")
end

local function historical_source()
    local root = fs.mkdtemp("libtmux-docs-source-")
    fs.mkdir_p(root .. "/lua/libtmux")
    files.write(root .. "/lua/libtmux/init.lua", 'return { _VERSION = "0.1.1" }\n')
    return root
end

local function payload(source, declarations)
    local all = {}
    for name in pairs(export.required_types(source)) do
        all[#all + 1] = { name = name, fields = {}, defines = {} }
    end
    for module, names in pairs(export.EXPECTED_MODULES) do
        local fields = {}
        for _, name in ipairs(names) do
            fields[#fields + 1] = { name = name, file = "lua/libtmux/x.lua" }
        end
        all[#all + 1] = { name = module, fields = fields, defines = {} }
    end
    for _, extra in ipairs(declarations or {}) do
        all[#all + 1] = extra
    end
    return { declarations = all }
end

function M.test_root_module_coverage_follows_the_selected_initializer()
    local root = historical_source()
    local init = root .. "/lua/libtmux/init.lua"
    local historical_payload = payload(root)
    local previous_root = export.EXPECTED_MODULES.libtmux
    export.EXPECTED_MODULES.libtmux = { "catalog_field" }
    local historical, historical_error = pcall(export.validate, historical_payload, root)
    export.EXPECTED_MODULES.libtmux = previous_root
    local extra_module, extra_module_error =
        pcall(export.validate, payload(root, { { name = "libtmux" } }), root)
    local missing_runtime = payload(root)
    for _, entry in ipairs(missing_runtime.declarations) do
        if entry.name == "libtmux.runtime.nvim" then
            entry.fields = {}
        end
    end
    local runtime, runtime_error = pcall(export.validate, missing_runtime, root)

    files.write(
        init,
        [[---@class libtmux
local Root = { _VERSION = "0.1.1" }
function Root.option_names() end
function Root.hook_names() end
Root.setting_descriptor = function() end
function Root._private() end
return Root
]]
    )
    local missing_module, module_error = pcall(export.validate, payload(root), root)
    local declaration = {
        name = "libtmux",
        fields = { { name = "option_names" }, { name = "hook_names" } },
    }
    local missing_field, field_error = pcall(export.validate, payload(root, { declaration }), root)
    declaration.fields[3] = { name = "setting_descriptor" }
    local complete, complete_error = pcall(export.validate, payload(root, { declaration }), root)
    declaration.fields[4] = { name = "unexpected" }
    local extra_field, extra_error = pcall(export.validate, payload(root, { declaration }), root)
    fs.remove_tree(root)

    test.assertTrue(historical, tostring(historical_error))
    test.assertFalse(extra_module)
    test.assertStrContains(tostring(extra_module_error), "unexpected public module: libtmux")
    test.assertFalse(runtime)
    test.assertStrContains(
        tostring(runtime_error),
        "coverage differs for libtmux.runtime.nvim: missing=[start]"
    )
    test.assertFalse(missing_module)
    test.assertStrContains(tostring(module_error), "missing public module: libtmux")
    test.assertFalse(missing_field)
    test.assertStrContains(
        tostring(field_error),
        "coverage differs for libtmux: missing=[setting_descriptor]"
    )
    test.assertTrue(complete, tostring(complete_error))
    test.assertFalse(extra_field)
    test.assertStrContains(
        tostring(extra_error),
        "coverage differs for libtmux: missing=[] extra=[unexpected]"
    )
end

function M.test_export_checks_the_classes_and_aliases_declared_in_the_selected_source()
    local root = historical_source()
    fs.mkdir_p(root .. "/lua/libtmux/_internal")
    local entities = root .. "/lua/libtmux/_internal/entity.lua"
    files.write(entities, "---@class libtmux.Reference\n---@class libtmux.Entity<T>\n")
    local archive = payload(root)
    local ok, problem = pcall(export.validate, archive, root)
    local options = root .. "/lua/libtmux/_internal/options_catalog.lua"
    files.write(options, "---@alias libtmux.ShellOption string\n")
    local accepted_option, missing_option = pcall(export.validate, archive, root)
    assert(os.remove(options))
    files.append(entities, "---@class libtmux.Pane: libtmux.Entity\n")
    local accepted, missing = pcall(export.validate, archive, root)
    fs.remove_tree(root)
    test.assertTrue(ok, tostring(problem))
    test.assertFalse(accepted_option)
    test.assertStrContains(tostring(missing_option), "missing public types: libtmux.ShellOption")
    test.assertFalse(accepted)
    test.assertStrContains(tostring(missing), "missing public types: libtmux.Pane")
end

function M.test_the_export_refuses_what_it_must_not_publish()
    local root = historical_source()
    local ok, problem = pcall(function()
        export.validate(payload(root), root)
        test.assertErrorMsgContains(
            "invalid declaration source",
            export.validate,
            payload(
                root,
                { { name = "libtmux.X", fields = { { name = "x", file = "lua/tests/y.lua" } } } }
            ),
            root
        )
        test.assertErrorMsgContains(
            "invalid declaration source",
            export.validate,
            payload(
                root,
                { { name = "libtmux.X", fields = { { name = "x", file = "elsewhere.lua" } } } }
            ),
            root
        )
        test.assertErrorMsgContains(
            "private helper exported",
            export.validate,
            payload(
                root,
                { { name = "libtmux.X", defines = { { name = "_p", file = "lua/a.lua" } } } }
            ),
            root
        )
        test.assertErrorMsgContains(
            "machine-specific path",
            export.validate,
            payload(root, {
                {
                    name = "libtmux.X",
                    defines = { { name = "p", file = "lua/a.lua", note = "/home/x/y" } },
                },
            }),
            root
        )
        local missing = payload(root)
        table.remove(missing.declarations, 1)
        test.assertErrorMsgContains("missing public types", export.validate, missing, root)
        local extra = payload(root)
        table.insert(
            extra.declarations[#extra.declarations].fields,
            { name = "surprise", file = "lua/a.lua" }
        )
        test.assertErrorMsgContains("public module coverage differs", export.validate, extra, root)
    end)
    fs.remove_tree(root)
    if not ok then
        error(problem, 0)
    end
end

function M.test_the_rock_metadata_and_bundles_come_from_the_checkout()
    local metadata = export.rock_metadata(repo.root)
    test.assertEquals(metadata.name, "libtmux")
    test.assertStrMatches(metadata.version, "%d+%.%d+%.%d+%-%d+")
    test.assertStrMatches(metadata.source_tag, "v%d+%.%d+%.%d+")
    local guides = export.content_files(repo.root, { { "README.md", "" }, { "docs", ".md" } })
    test.assertEquals(guides[1].path, "README.md")
    for index = 2, #guides do
        test.assertTrue(guides[index - 1].path < guides[index].path)
    end
end

function M.test_the_export_uses_the_rock_named_in_the_selected_release()
    local root = fs.mkdtemp("libtmux-docs-version-")
    fs.mkdir_p(root .. "/rockspecs")
    files.write(root .. "/release.json", '{"package":"libtmux","version":"0.2.0beta1-2"}\n')
    for _, version in ipairs({ "0.1.0-1", "0.2.0beta1-2", "0.3.0-1" }) do
        local path = root .. "/rockspecs/libtmux-" .. version .. ".rockspec"
        local tag = "v" .. assert(version:match("^(.+)%-"))
        files.write(path, ('version = "%s"\nsource = {\n    tag = "%s",\n}\n'):format(version, tag))
    end
    local ok, metadata = pcall(export.rock_metadata, root)
    local spec = root .. "/rockspecs/libtmux-0.2.0beta1-2.rockspec"
    files.write(spec, (files.read(spec):gsub("v0%.2%.0beta1", "v0.1.0")))
    local accepted, failure = pcall(export.rock_metadata, root)
    fs.remove_tree(root)
    test.assertTrue(ok, tostring(metadata))
    test.assertEquals(
        metadata,
        { name = "libtmux", version = "0.2.0beta1-2", source_tag = "v0.2.0beta1" }
    )
    test.assertFalse(accepted, "accepted a rockspec for a different source release")
    test.assertStrContains(tostring(failure), "v0.2.0beta1")
end

function M.test_server_overview_names_exactly_the_class_members()
    local listed, declared = server_members(read("lua/libtmux/_internal/server.lua"))
    test.assertTrue(next(declared) ~= nil)
    test.assertEquals(difference(declared, listed), {})
    test.assertEquals(difference(listed, declared), {})
end

function M.test_server_overview_check_reports_missing_and_invented_members()
    local source = read("lua/libtmux/_internal/server.lua")
    test.assertNotNil(source:find("`Server:batch`", 1, true))
    local listed, declared = server_members((source:gsub("`Server:batch`", "`batch`")))
    test.assertEquals(difference(declared, listed), { "batch" })
    listed, declared =
        server_members((source:gsub("`Server:batch`", "`Server:batch` and `Server:kill_server`")))
    test.assertEquals(difference(listed, declared), { "kill_server" })
end

return M
