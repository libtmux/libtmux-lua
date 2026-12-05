local adapter = require("libtmux.runtime.luv")

local function must(value, err)
    if err ~= nil then
        error(tostring(err), 0)
    end
    return value
end

local binary = os.getenv("TMUX_BIN")

must(adapter.run(function(runtime)
    local owned = must(runtime:start_server({ binary = binary }):await())
    must(owned.server
        :new_session({
            name = "work",
            window_name = "editor",
            argv = { "/bin/cat" },
        })
        :await())

    local snapshot = must(owned.server:snapshot({ strict = true }):await())
    local session = must(snapshot.sessions:one())
    local window = assert(session.window_links[1].window)
    local pane = assert(window.panes[1])
    assert(pane.window == window)
    print(session.name .. " / " .. window.name .. " / pane " .. pane.index)

    must(owned:stop():await())
    return true
end))
