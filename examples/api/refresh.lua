local adapter = require("libtmux.runtime.luv")

local function must(value, err)
    if err ~= nil then
        error(tostring(err), 0)
    end
    return value
end

must(adapter.run(function(runtime)
    local owned = must(runtime:start_server():await())
    local created = must(owned.server
        :new_session({
            name = "demo",
            window_name = "editor",
            argv = { "/bin/cat" },
        })
        :await())
    local window = created.window
    local held = must(window:snapshot():await())
    must(window:rename("build"):await())
    local fresh = must(window:snapshot():await())
    local renamed = held.name == "editor" and fresh.name == "build"
    assert(renamed, "refresh did not read the rename")
    print(held.name .. " " .. fresh.name)

    must(owned:stop():await())
    return true
end))
