local test = require("luaunit")
local files = require("support.files")
local repo = require("support.repo")
local M = {}

local workflow = files.read(repo.root .. "/.github/workflows/docs.yml")

function M.test_the_builder_and_publisher_use_one_provider()
    local builder = workflow:match("port%-docs%.yml@(%x+)")
    local publisher = workflow:match("reusable%-deploy%.yml@(%x+)")
    test.assertNotNil(builder)
    test.assertEquals(#builder, 40)
    test.assertEquals(publisher, builder)
end

function M.test_the_caller_sets_the_lua_artifact_and_preview_role()
    test.assertStrContains(workflow, "artifact: docs-lua-")
    test.assertStrContains(workflow, "publish-previews: true")
    test.assertStrContains(workflow, "require-current-pr: true")
    test.assertStrContains(
        workflow,
        "matrix.kind == 'pr' && 'LIBTMUX_DOCS_PREVIEW_ROLE_ARN' || 'LIBTMUX_DOCS_ROLE_ARN'"
    )
end

return M
