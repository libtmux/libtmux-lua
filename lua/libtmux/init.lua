local catalog = require("libtmux._internal.options_catalog")

--- Inspect built-in tmux settings for an explicitly cataloged release.
---@class libtmux
local M = {
    _VERSION = "0.2.0alpha1",
}

--- List the built-in option names in alphabetical order.
---@param version string An exact cataloged release, such as "3.8".
---@return libtmux.OptionName[]? names
---@return libtmux.Error? error
function M.option_names(version)
    return catalog.names(version, "option")
end

--- List the built-in hook names in alphabetical order.
---@param version string An exact cataloged release, such as "3.8".
---@return libtmux.HookName[]? names
---@return libtmux.Error? error
function M.hook_names(version)
    return catalog.names(version, "hook")
end

--- Look up a built-in option or hook by its canonical name.
---@param version string An exact cataloged release, such as "3.8".
---@param name libtmux.OptionName|libtmux.HookName|string
---@return libtmux.OptionDescriptor? descriptor A copy of the release's definition.
---@return libtmux.Error? error
function M.setting_descriptor(version, name)
    return catalog.lookup(version, name)
end

return M
