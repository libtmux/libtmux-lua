-- The docs workflow builds with libtmux/docs' action at one commit,
-- and publishes only the newest master.
local test = require("luaunit")
local files = require("support.files")
local repo = require("support.repo")
local M = {}

local WORKFLOW = files.read(repo.root .. "/.github/workflows/docs.yml")
local PUBLISHES = "github.event_name == 'push' || inputs.publish"

local function has(text)
    test.assertNotNil(WORKFLOW:find(text, 1, true), "docs.yml lacks: " .. text)
end

function M.test_the_action_is_pinned_to_one_full_commit()
    local sha = WORKFLOW:match("uses: libtmux/docs@(%x+)\n")
    test.assertNotNil(sha)
    test.assertEquals(#sha, 40)
end

function M.test_only_master_a_release_tag_and_a_maintainer_publish()
    has("  push:\n    branches: [master]\n    tags: ['v*']\n")
    has("        type: boolean\n        default: false\n")
    has("publish: ${{ " .. PUBLISHES .. " == true }}\n")
    has("    environment: ${{ (" .. PUBLISHES .. ") && 'docs' || '' }}\n")
end

function M.test_every_publication_builds_the_newest_master()
    has("ref: ${{ (" .. PUBLISHES .. ") && 'master' || '' }}\n")
end

function M.test_a_publication_and_a_pull_request_never_cancel_each_other()
    has("  group: docs-${{ (" .. PUBLISHES .. ") && 'publish' || github.ref }}\n")
    has("  cancel-in-progress: ${{ github.event_name == 'pull_request' }}\n")
end

function M.test_the_build_can_run_the_plan_that_proves_the_core_examples()
    has('echo "$PWD/.cache/toolchains/luajit-2.1/bin" >> "$GITHUB_PATH"\n')
    for _, path in ipairs({ "scripts/ci_plan/**", "scripts/package/**", ".github/workflows/ci.yml" }) do
        has(path)
    end
end

return M
