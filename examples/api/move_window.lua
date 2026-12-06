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
    local source = must(
        owned.server
            :new_session({ name = "work", argv = { "/bin/cat" } })
            :await()
    )
    local target = must(
        owned.server
            :new_session({ name = "ops", argv = { "/bin/cat" } })
            :await()
    )
    local logs = must(
        source.session
            :new_window({ name = "logs", argv = { "/bin/cat" } })
            :await()
    )

    must(logs.window_link:move({ session = target.session, index = 5 }):await())
    local state = must(owned.server:snapshot({ strict = true }):await())
    local link = must(state.window_links
        :where({
            window_id = logs.window:reference().id,
        })
        :one())
    assert(link.session == state.sessions:where({ name = "ops" }):one())
    assert(link.index == 5)
    print("logs moved to ops:" .. link.index)

    must(owned:stop():await())
    return true
end))
