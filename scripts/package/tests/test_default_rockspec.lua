local test = require("luaunit")
local fs = require("support.fs")
local root = require("support.repo").root

return {
    test_luarocks_discovers_the_canonical_development_rockspec = function()
        test.assertTrue(fs.is_file(root .. "/rockspecs/libtmux-scm-1.rockspec"))
        test.assertFalse(
            fs.is_file(root .. "/libtmux-scm-1.rockspec"),
            "LuaRocks would select the root copy before the canonical rockspec"
        )
    end,
}
