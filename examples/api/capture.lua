local adapter = require("libtmux.runtime.luv")

local function must(value, err)
    if err ~= nil then
        error(tostring(err), 0)
    end
    return value
end

must(adapter.run(function(runtime)
    local owned = must(runtime:start_server():await())
    local session = { name = "demo", argv = { "/bin/sh" } }
    local created = must(owned.server:new_session(session):await())
    local pane = created.pane

    -- Start the reply on a fresh line and split the marker in the command
    -- so an input echo cannot satisfy the wait.
    must(pane:send_text("printf '\\n%s%s\\n' 'lua capture ' 'ready'"):await())
    must(pane:send_keys({ "Enter" }):await())
    must(pane:wait_for_text("lua capture ready", { timeout = 5000 }):await())
    local capture = must(pane:capture({ history_lines = 20 }):await())
    local found = false
    for line in must(capture:text()):gmatch("[^\r\n]+") do
        if line == "lua capture ready" then
            found = true
        end
    end
    assert(found, "completed command did not print the expected line")
    print("lua capture ready")

    must(owned:stop():await())
    return true
end))
