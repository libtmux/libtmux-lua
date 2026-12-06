---@type any
---@diagnostic disable-next-line: different-requires
local uv = require("luv")
local adapter = dofile("examples/concepts/program_exit/adapter.lua")

local function must(value, err)
    if value == nil then
        error(tostring(err), 0)
    end
    return value
end

local function deadline(ms)
    return tonumber(uv.hrtime()) / 1e6 + ms
end

local function retained(server, pane, expected)
    local limit = deadline(750)
    repeat
        local id = pane:reference().id
        local current = must(server
            :command({
                "display-message",
                "-pt",
                id,
                "#{pane_id} #{pane_dead} #{pane_dead_status}",
            }, { deadline = limit })
            :await())
        if current.stdout == ("%s 1 %d\n"):format(id, expected) then
            return
        end
    until deadline(0) >= limit
    error("pane did not retain exit " .. expected)
end

local startup_probe = os.getenv("LIBTMUX_JOB_STARTUP_TEST")
if startup_probe then
    local gate = startup_probe .. "/initial"
    local marker = startup_probe .. "/child"
    local init = ([=[
        local uv = require("luv")
        local gate = uv.fs_open(%q, "wx", 384)
        if gate then
            uv.fs_write(gate, tostring(uv.os_getpid()), -1)
            uv.fs_close(gate)
            local hold = uv.new_timer()
            hold:start(5000, 0, function() hold:close() end)
            uv.run("default")
        end
    ]=]):format(gate)
    must(adapter.run(function(runtime)
        local owned = must(runtime
            :start_server({
                binary = assert(os.getenv("TMUX_BIN")),
                environment = {
                    LUA_INIT = init,
                    ["LUA_INIT_" .. _VERSION:sub(5):gsub("%.", "_")] = init,
                },
            })
            :await())
        local server = owned.server
        local session =
            must(server:new_session({ name = "build", argv = { "/bin/cat" } }):await()).session
        local resources = runtime:stats().resources
        local start_time = deadline(0)
        local active = runtime:spawn(function()
            local job, err = adapter.launch(runtime, session, {
                "/bin/sh",
                "-c",
                'printf "%s\n" "$PPID" > "$1"; exit 71',
                "sh",
                marker,
            })
            return { job = job, err = err }
        end)

        local pane
        local limit = deadline(650)
        repeat
            local fd = uv.fs_open(gate, "r", 0)
            local pid
            if fd then
                pid = tonumber(uv.fs_read(fd, 32, 0))
                uv.fs_close(fd)
            end
            local snapshot = must(server:snapshot():await())
            for _, candidate in ipairs(snapshot.panes) do
                if pid and candidate.pid == pid then
                    pane = must(server:handle(snapshot, candidate))
                    break
                end
            end
        until pane or deadline(0) >= limit
        assert(pane, "initial supervisor never reached the test gate")
        assert(not uv.fs_lstat(marker), "command started before the gate")
        if os.getenv("LIBTMUX_JOB_STARTUP_RESPAWN") == "yes" then
            must(pane:respawn({ kill = true }):await())
        end

        local launch = must(active:await())
        if launch.job then
            local result = must(launch.job:wait(deadline(750)):await())
            error(
                "unacknowledged supervisor escaped launch as "
                    .. result.kind
                    .. " "
                    .. tostring(result.number)
            )
        end
        assert(launch.err and launch.err.code == "launch_unknown", tostring(launch.err))
        assert(launch.err.cause and launch.err.cause.code == "deadline_exceeded")
        local elapsed = deadline(0) - start_time
        assert(
            elapsed >= 700 and elapsed < 1500,
            ("unacknowledged startup took %.0f ms"):format(elapsed)
        )
        assert(not uv.fs_lstat(marker), "respawn replayed the command")
        local _, pane_error = pane:snapshot():await()
        assert(pane_error and pane_error.code == "target_missing", tostring(pane_error))
        assert(runtime:stats().resources == resources, "startup left a channel lease")
        return true
    end))
    return
end

local dirs = {}
local socket
must(adapter.run(function(runtime)
    local owned = must(runtime:start_server({ binary = assert(os.getenv("TMUX_BIN")) }):await())
    local server = owned.server
    socket = owned.socket_path
    local settings = must(server
        :command({
            "set-option",
            "-gw",
            "remain-on-exit",
            "on",
        })
        :await())
    assert(settings.exit_code == 0, settings.stderr)
    local session = must(server
        :new_session({
            name = "build",
            argv = { "/bin/cat" },
        })
        :await()).session

    local resources = runtime:stats().resources
    local function retired(job)
        must(job:close():await())
        assert(not uv.fs_lstat(job.directory))
        assert(runtime:stats().resources == resources, "the job lease survived")
    end

    local before = must(server:command({ "list-panes", "-a", "-F", "#{pane_id}" }):await())
    local truncated, argv_error = adapter.launch(runtime, session, {
        "/bin/sh",
        "-c",
        "exit 89",
        [5] = "missing argument before this",
    })
    if truncated then
        local receipt = must(truncated:wait(deadline(750)):await())
        error("invalid argv launched the command with exit " .. tostring(receipt.number))
    end
    assert(argv_error and argv_error.code == "invalid_argv", tostring(argv_error))
    assert(argv_error.effect == "not_sent")
    assert(runtime:stats().resources == resources, "invalid argv created a channel lease")

    local failed, spawn_error = adapter.launch(runtime, session, { "/no-libtmux-executable" })
    assert(not failed and spawn_error and spawn_error.code == "spawn_failed", tostring(spawn_error))
    local after = must(server:command({ "list-panes", "-a", "-F", "#{pane_id}" }):await())
    assert(after.stdout == before.stdout, "spawn failure left an unpublished pane")
    assert(runtime:stats().resources == resources, "spawn failure left a channel lease")

    local function launch(body)
        local job = must(adapter.launch(runtime, session, { "/bin/sh", "-c", body }))
        dirs[#dirs + 1] = job.directory
        must(job.pane:wait_for_text("ready", { timeout = 750, interval = 10 }):await())
        return job
    end

    local typed = launch("printf 'ready\\n'; IFS= read -r line; test \"$line\" = passed || exit 21")
    local _, expired = typed:wait(deadline(25)):await()
    assert(expired and expired.code == "deadline_exceeded")
    local canceled = typed:wait(deadline(750))
    must(server:command({ "list-panes" }):await())
    assert(canceled:cancel())
    local _, stopped = canceled:await()
    assert(stopped and stopped.code == "cancelled")
    must(typed.pane:send_text("passed"):await())
    must(typed.pane:send_keys({ "Enter" }):await())
    local completed = must(typed:wait(deadline(750)):await())
    assert(completed.kind == "exit" and completed.number == 0)
    retired(typed)
    must(typed.pane:respawn({ kill = true, argv = { "/bin/sh", "-c", "exit 57" } }):await())
    retained(server, typed.pane, 57)
    assert(must(typed:wait(deadline(750)):await()).number == 0)

    local lost = launch([[printf 'ready\n'; IFS= read -r line; kill -KILL 0]])
    local id = lost.pane:reference().id
    must(lost.pane:send_keys({ "Enter" }):await())
    assert(must(lost:wait(deadline(750)):await()).kind == "unknown")
    must(lost.pane:respawn({ kill = true, argv = { "/bin/sh", "-c", "exit 41" } }):await())
    assert(lost.pane:reference().id == id)
    retained(server, lost.pane, 41)
    assert(must(lost:wait(deadline(750)):await()).kind == "unknown")
    retired(lost)

    local replay = must(adapter.launch(runtime, session, {
        "/bin/sh",
        "-c",
        "IFS= read -r line; exit 31",
    }))
    dirs[#dirs + 1] = replay.directory
    must(replay.pane:respawn({ kill = true }):await())
    assert(must(replay:wait(deadline(750)):await()).kind == "unknown")
    retained(server, replay.pane, 0)
    retired(replay)

    local interrupted = launch("printf 'ready\\n'; IFS= read -r line; exit 29")
    must(interrupted.pane:send_keys({ "C-c" }):await())
    local signal = must(interrupted:wait(deadline(750)):await())
    assert(signal.kind == "signal" and signal.number == 2, signal.kind)
    retired(interrupted)

    must(server:command({ "set-option", "-gw", "remain-on-exit", "off" }):await())
    for _, case in ipairs({ { "lua/libtmux/init.lua", 0 }, { "README.md", 23 } }) do
        local visible = must(adapter.launch(runtime, session, {
            "/bin/sh",
            "-c",
            '"$1" "$2" "$3"; status=$?; IFS= read -r line; exit "$status"',
            "sh",
            uv.exepath(),
            "examples/concepts/program_exit/check.lua",
            case[1],
        }))
        dirs[#dirs + 1] = visible.directory
        must(visible.pane:wait_for_text("done", { timeout = 750, interval = 10 }):await())
        local capture = must(visible.pane:capture({ start_line = 0, end_line = 0 }):await())
        assert(capture.bytes == "done\n", capture.bytes)
        local visible_id = visible.pane:reference().id
        must(visible.pane:send_keys({ "Enter" }):await())
        local gone
        local limit = deadline(750)
        repeat
            local state = must(server
                :command({
                    "display-message",
                    "-pt",
                    visible_id,
                    "#{pane_id}",
                }, { deadline = limit })
                :await())
            gone = state.stdout == "\n"
        until gone or deadline(0) >= limit
        assert(gone, "pane still exists")
        local result = must(visible:wait(deadline(750)):await())
        assert(result.kind == "exit" and result.number == case[2])
        retired(visible)
    end

    must(owned:stop():await())
    local later = must(typed:wait(deadline(750)):await())
    assert(later.kind == "exit" and later.number == 0)
    return true
end, { max_resources = 3 }))
assert(not uv.fs_lstat(socket))
for _, directory in ipairs(dirs) do
    assert(not uv.fs_lstat(directory), "job directory survived: " .. directory)
end
