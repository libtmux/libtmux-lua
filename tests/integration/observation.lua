local host = rawget(_G, "vim")
local adapter = require(host and "libtmux.runtime.nvim" or "libtmux.runtime.luv")
local mode = os.getenv("LIBTMUX_OBSERVATION_CASE")

---@diagnostic disable-next-line: different-requires
local uv = host and (host.uv or host.loop) or require("luv")

local function now()
    return uv.hrtime() / 1e6
end

local function check_deadlines(watch)
    local function rejected(options, code)
        local request = watch:next(options)
        if code == "invalid_request" then
            assert(request:is_settled(), "an invalid deadline subscribed to the watch")
        end
        local value, err = request:await()
        assert(value == nil and err and err.code == code, tostring(err and err.code))
    end
    for _, deadline in ipairs({ "soon", 1e15 }) do
        rejected({ deadline = deadline }, "invalid_request")
        rejected({ deadline = deadline, timeout = 750 }, "invalid_request")
    end
    for _, options in ipairs({
        { deadline = now() - 1 },
        { deadline = now() - 1, timeout = 750 },
        { deadline = now() + 750, timeout = 0 },
    }) do
        local request = watch:next(options)
        assert(request:is_settled(), "expired read subscribed to the watch")
        local value, err = request:await()
        assert(value == nil and err and err.code == "deadline_exceeded", tostring(err))
    end
    for _, options in ipairs({
        { deadline = now() + 40, timeout = 10000 },
        { deadline = now() + 10000, timeout = 40 },
    }) do
        local started = now()
        rejected(options, "deadline_exceeded")
        assert(now() - started < 1000, "the later limit extended the watch read")
    end
end

local function handles(runtime)
    local server = assert(runtime
        :connect({
            binary = assert(os.getenv("TMUX_BIN")),
            socket_path = assert(os.getenv("TMUX_SOCKET")),
        })
        :await())
    local snapshot = assert(server
        :snapshot({
            fields = {
                sessions = { "id", "name" },
                windows = { "id" },
                panes = { "id", "window_id", "index" },
                window_links = { "session_id", "window_id", "index" },
                clients = { "name", "tty", "session_name" },
                buffers = { "name" },
            },
        })
        :await())
    local session = assert(server:handle(snapshot, assert(snapshot.sessions:first())))
    local pane = assert(server:handle(snapshot, assert(snapshot.panes:first())))
    return server, session, pane
end

local function work(runtime)
    local server, session, pane = handles(runtime)
    local first, second = server:observe(session), server:observe(session)
    local a, b = assert(first:await()), assert(second:await())
    local generation = assert(a:coverage()).generation
    assert(rawequal(generation, assert(b:coverage()).generation))
    local clients =
        assert(server:command({ "list-clients", "-F", "#{client_control_mode}" }):await())
    assert(clients.stdout == "1\n", clients.stdout)
    local aw = assert(a:watch_pane(pane):await())
    local bw = assert(b:watch_pane(pane):await())
    if mode == "deadlines" then
        check_deadlines(aw)
    end
    local format = assert(b:subscribe_format(pane, { "title", "dead" }):await())
    assert(format:close():await())
    local program = {
        assert(os.getenv("LIBTMUX_TEST_LUA")),
        assert(os.getenv("LIBTMUX_OUTPUT_SCRIPT")),
        "raw",
        "READY",
    }
    assert(pane:respawn({ kill = true, argv = program }):await())
    for _, watch in ipairs({ aw, bw }) do
        local bytes = ""
        repeat
            local options = { timeout = 750, deadline = mode == "deadlines" and now() + 750 or nil }
            local event = assert(watch:next(options):await())
            bytes = bytes .. event.data
            assert(rawequal(event.generation, generation))
        until bytes:find("READY", 1, true)
    end
    local canceled_read = aw:next()
    assert(a:close():await())
    local ended, ended_error = canceled_read:await()
    assert(ended == nil and ended_error == nil, tostring(ended_error))
    assert(pane:send_text("INPUT"):await())
    assert(pane:send_keys({ "Enter" }):await())
    local bytes = ""
    repeat
        bytes = bytes .. assert(bw:next({ timeout = 750 }):await()).data
    until bytes:find("INPUT\r", 1, true)
    local final_read = bw:next()
    assert(b:close():await())
    ended, ended_error = final_read:await()
    assert(ended == nil and ended_error == nil, tostring(ended_error))
    clients = assert(server:command({ "list-clients", "-F", "#{client_control_mode}" }):await())
    assert(clients.stdout == "", clients.stdout)
    local reopened = assert(server:observe(session):await())
    assert(not rawequal(generation, assert(reopened:coverage()).generation))
    -- Root return must close the remaining observer without explicit close.
    return "shared observation passed"
end

local function read_reply(runtime)
    local server, session, pane = handles(runtime)
    assert(pane:respawn({
        kill = true,
        argv = {
            assert(os.getenv("LIBTMUX_TEST_LUA")),
            assert(os.getenv("LIBTMUX_OUTPUT_SCRIPT")),
            "reply",
        },
    }):await())
    assert(pane:wait_for_text("READY", { timeout = 1500 }):await())
    local observation = assert(server:observe(session):await())
    local raw = assert(observation:watch_pane(pane, { max_bytes = 1024 }):await())
    local lines = assert(observation:watch_pane_lines(pane):await())
    assert(pane:send_text("sum 19 23"):await())
    assert(pane:send_keys({ "Enter" }):await())
    local deadline = now() + 1500
    local bytes = ""
    repeat
        bytes = bytes .. assert(raw:next({ deadline = deadline }):await()).data
    until bytes:find("result=\195", 1, true)
    assert(bytes:find("sum 19 23\r\n", 1, true), "expected terminal echo")
    local reply, err = lines:next({ prefix = "result=", timeout = 50 }):await()
    assert(reply == nil and err and err.code == "deadline_exceeded", tostring(err or reply))
    assert(pane:send_text("continue"):await())
    assert(pane:send_keys({ "Enter" }):await())
    reply = assert(lines:next({ prefix = "result=", timeout = 1500 }):await())
    assert(reply == "result=\195\169=42", reply)
    assert(assert(lines:next({ timeout = 1500 }):await()) == "next line")
    assert(observation:close():await())
    return "complete reply passed"
end

if os.getenv("LIBTMUX_OBSERVATION_CASE") == "reply" then
    work = read_reply
end

if host then
    adapter.start(work, function(value, err)
        if err then
            io.stderr:write(tostring(err), "\n")
            host.cmd("cquit 1")
        else
            io.stdout:write(value, "\n")
            host.cmd("qa!")
        end
    end)
else
    local value, err = adapter.run(work)
    assert(value, tostring(err))
    io.stdout:write(value, "\n")
end
