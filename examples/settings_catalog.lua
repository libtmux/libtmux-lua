local tmux = require("libtmux")

for _, release in ipairs({ "3.3a", "3.8" }) do
    local options = assert(tmux.option_names(release))
    local hooks = assert(tmux.hook_names(release))
    local schema = assert(tmux.setting_descriptor(release, "allow-passthrough"))
    local counts = ("%d options  %d hooks"):format(#options, #hooks)
    print(
        release
            .. "  "
            .. counts
            .. "  allow-passthrough "
            .. schema.native_type
    )
end
