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
    local created = must(
        owned.server
            :new_session({ name = "work", argv = { "/bin/cat" } })
            :await()
    )
    local second = must(
        created.pane
            :split({ direction = "right", argv = { "/bin/cat" } })
            :await()
    )
    must(created.window:layout({ named = "even-vertical" }):await())

    local first = must(created.pane:snapshot():await())
    local other = must(second.pane:snapshot():await())
    assert(first.left == other.left and first.width == other.width)
    assert(first.top ~= other.top)
    print("panes stacked vertically")

    must(owned:stop():await())
    return true
end))
