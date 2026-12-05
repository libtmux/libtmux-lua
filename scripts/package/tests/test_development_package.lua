local test = require("luaunit")
local root = require("support.repo").root
local proc = require("support.proc")

return {
    test_development_rejects_release_options_before_building = function()
        for _, release_args in ipairs({
            { "--release" },
            { "--output", "unused-output" },
            { "--public-tag" },
        }) do
            local result = proc.run({
                arg[-1],
                root .. "/scripts/package/main.lua",
                "--development",
                "--lua",
                "unused-lua-executable",
                unpack(release_args),
            }, { cwd = root, timeout = 5 })
            test.assertEquals(result.code, 2)
            test.assertStrContains(result.stderr, "can not be used together with")
        end
    end,

    test_default_rejects_release_only_options_before_building = function()
        for _, option in ipairs({ { "--output", "unused-output" }, { "--public-tag" } }) do
            local result = proc.run({
                arg[-1],
                root .. "/scripts/package/main.lua",
                "--lua",
                "unused-lua-executable",
                unpack(option),
            }, { cwd = root, timeout = 5 })
            test.assertEquals(result.code, 2)
            test.assertStrContains(result.stderr, option[1] .. " requires --release")
        end
    end,
}
