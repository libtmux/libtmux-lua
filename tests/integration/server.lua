local host = rawget(_G, "vim")
local adapter = require(host and "libtmux.runtime.nvim" or "libtmux.runtime.luv")
local mode = assert(os.getenv("LIBTMUX_SNAPSHOT_CASE"))

local function must(value, err)
    if err ~= nil then
        error(err, 0)
    end
    return value
end

local function check_retained(server)
    local null = require("libtmux.query").NULL
    local function command(argv)
        local result = must(server:command(argv):await())
        assert(result.exit_code == 0, result.stderr)
        return result.stdout
    end
    local initial = must(server:snapshot():await())
    local live = must(server:handle(initial, assert(initial.panes:first())))
    local session = must(server:handle(initial, assert(initial.sessions:first())))
    local live_id = live:reference().id
    command({ "set-option", "-g", "remain-on-exit", "on" })
    -- Wait for tmux's exit status before reading any snapshot.
    command({ "set-hook", "-g", "pane-died", "wait-for -S retained-exited" })
    local dead = must(live:split({ argv = { "/bin/sh", "-c", "exit 23" } }):await()).pane
    local dead_id = dead:reference().id
    command({ "wait-for", "retained-exited" })
    local function native_pid(id)
        return tonumber(command({ "display-message", "-p", "-t", id, "#{pane_pid}" })) or null
    end
    local live_pid, dead_pid = native_pid(live_id), native_pid(dead_id)
    assert(type(live_pid) == "number" and live_pid > 0)
    assert(command({ "display-message", "-p", "-t", dead_id, "#{pane_dead_status}" }) == "23\n")
    local projected =
        must(server:snapshot({ fields = { panes = { "id", "dead_status" } } }):await())
    assert(projected.panes:where({ id = dead_id }):first().dead_status == 23)
    local snapshot, err = server:snapshot():await()
    assert(
        snapshot,
        err
            and ("%s on %s: %s"):format(
                err.code,
                tostring(err.cause and err.cause.field),
                err.message
            )
    )
    local session_snapshot = must(session:snapshot():await())
    assert(session_snapshot.id == session:reference().id)
    for _, panes in ipairs({ snapshot.panes, session_snapshot.window_links[1].window.panes }) do
        local rows = {}
        for _, pane in ipairs(panes) do
            rows[pane.id] = pane
        end
        assert(rows[live_id].pid == live_pid)
        assert(rows[dead_id].pid == dead_pid and rows[dead_id].dead_status == 23)
    end
    assert(must(live:snapshot():await()).pid == live_pid)
    local retained = must(dead:snapshot():await())
    assert(retained.pid == dead_pid and retained.dead_status == 23)
    local matched =
        must(server:query_panes({ where = { pid = live_pid }, pushdown = "require" }):await())
    assert(matched.plan.exact and #matched.rows == 1 and matched.rows[1].id == live_id)
    local zero = must(server:query_panes({ where = { pid = 0 }, pushdown = "require" }):await())
    assert(zero.plan.exact and #zero.rows == 0)
    local missing = must(server:query_panes({ where = { pid = null } }):await())
    assert(not missing.plan.exact)
    if dead_pid == null then
        assert(#missing.rows == 1 and missing.rows[1].id == dead_id)
    else
        assert(#missing.rows == 0)
    end
end

local function work(runtime)
    local server = must(runtime
        :connect({
            binary = assert(os.getenv("TMUX_BIN")),
            socket_path = assert(os.getenv("TMUX_SOCKET")),
            config_path = "/dev/null",
        })
        :await())
    if mode == "retained" then
        check_retained(server)
        must(server:close():await())
        return "public snapshot " .. mode .. " PASS"
    end
    local snapshot = must(server:snapshot({ strict = true }):await())
    assert(snapshot.complete and snapshot.verification.passes == 1)
    assert(snapshot.capabilities.version == os.getenv("TMUX_DAEMON_VERSION"))
    assert(snapshot.acquisition.finished >= snapshot.acquisition.started)
    assert(#snapshot.projections.client > 0)
    if mode == "empty" then
        assert(#snapshot.sessions == 0 and #snapshot.panes == 0)
        assert(#snapshot.buffers == 1 and snapshot.buffers[1].name == "retained")
    else
        assert(#snapshot.sessions == 1 and #snapshot.windows == 1 and #snapshot.panes == 1)
        assert(#snapshot.window_links == 2 and #snapshot.raw.windows == 2)
        assert(#snapshot.raw.panes == 2)
        local pane = snapshot.panes[1]
        assert(#pane.window.window_links == 2)
        local original = pane.id
        local refreshed = must(server:snapshot({ fields = { panes = { "id" } } }):await())
        assert(refreshed.panes[1] ~= pane)
        pane.id, pane.ref.id = "%999", "%998"
        assert(refreshed.panes[1].id == original)
        local handle = must(server:handle(snapshot, pane))
        assert(handle:reference().id == original)
        local live = must(handle:snapshot():await())
        assert(live.id == original)
        assert(refreshed.panes[1].window_id == "@0")
        assert(#refreshed.requested_projections.pane == 1)
        assert(#refreshed.projections.pane == 3)
        local ok, err = pcall(function()
            refreshed.panes:where({ title = "unloaded" })
        end)
        assert(not ok and type(err) == "table" and rawget(err, "code") == "unloaded_field")
    end
    must(server:close():await())
    local closed, err = server:snapshot():await()
    assert(closed == nil and err.code == "closed")
    return "public snapshot " .. mode .. " PASS"
end

if host then
    adapter.start(work, function(result, err)
        if not result then
            io.stderr:write(tostring(err) .. "\n")
            host.cmd("cquit 1")
        else
            io.stdout:write(result .. "\n")
            host.cmd("qa!")
        end
    end)
else
    print(must(adapter.run(work)))
end
