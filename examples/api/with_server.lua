local adapter = require("libtmux.runtime.luv")

local function must(value, err)
    if err ~= nil then
        error(tostring(err), 0)
    end
    return value
end

must(adapter.run(function(runtime)
    -- The server stops when the body returns, fails or raises.
    local count = must(runtime
        :with_server({}, function(server)
            local session = { name = "demo", argv = { "/bin/cat" } }
            must(server:new_session(session):await())
            local snapshot = must(server:snapshot():await())
            return #snapshot.sessions
        end)
        :await())
    print("sessions: " .. count)
    return true
end))
