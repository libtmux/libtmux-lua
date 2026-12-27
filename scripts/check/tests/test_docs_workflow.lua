-- The docs workflow calls libtmux/docs' two shared workflows at one commit and publishes one tree.
local test = require("luaunit")
local files = require("support.files")
local repo = require("support.repo")
local M = {}

local WORKFLOW = files.read(repo.root .. "/.github/workflows/docs.yml")

local function has(text)
    test.assertNotNil(WORKFLOW:find(text, 1, true), "docs.yml lacks: " .. text)
end

function M.test_preview_publication_uses_the_preview_role_and_environment()
    has("publish-previews: true")
    has("require-current-pr: true")
    has("environment: ${{ matrix.kind == 'pr' && 'docs-preview' || 'docs' }}")
    has(
        "role-arn: ${{ secrets[matrix.kind == 'pr' && "
            .. "'LIBTMUX_DOCS_PREVIEW_ROLE_ARN' || 'LIBTMUX_DOCS_ROLE_ARN'] }}"
    )
end

function M.test_the_build_and_the_publisher_use_one_full_commit()
    local shared = "uses: libtmux/docs/.github/workflows/"
    local sha = WORKFLOW:match("port%-docs%.yml@(%x+)\n")
    test.assertNotNil(sha)
    test.assertEquals(#sha, 40)
    has(shared .. "port-docs.yml@" .. sha)
    has(shared .. "reusable-deploy.yml@" .. sha)
end

function M.test_every_release_tag_rebuilds_the_one_published_tree()
    has("  push:\n    branches: [master]\n    tags: ['v*']\n")
    has("path-prefix: ${{ matrix.tree }}")
end

return M
