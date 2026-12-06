local adapter = require("libtmux.runtime.luv")

local function must(value, err)
    if err ~= nil then
        error(tostring(err), 0)
    end
    return value
end

must(adapter.run(function(runtime)
    local socket = os.getenv("LIBTMUX_SOCKET_PATH")
    local owned
    if not socket or socket == "" then
        owned = must(runtime:start_server():await())
        local session = { name = "work", argv = { "/bin/cat" } }
        must(owned.server:new_session(session):await())
        socket = owned.socket_path
    end

    local target = { socket_path = socket }
    local server = must(runtime:connect(target):await())
    local snapshot = must(server:snapshot({ strict = true }):await())
    must(server:close():await())
    local work = snapshot.sessions:where({ name = "work" })
    assert(work[1], "The work session does not exist")
    print(work[1].name)

    if owned then
        must(owned:stop():await())
    end
    return true
end))
