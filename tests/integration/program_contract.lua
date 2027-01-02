local test_case = assert(os.getenv("LIBTMUX_PROGRAM_CASE"))
if test_case == "client_directory" then
    package.path = "./lua/?.lua;./lua/?/init.lua;" .. package.path
end
if test_case == "long_output_command" then
    -- The module path is part of the pipe-pane command, so it sets that command's size.
    local pad = assert(tonumber(os.getenv("LIBTMUX_PROGRAM_PAD")))
    package.cpath = package.cpath .. ";/libtmux%absent/" .. ("p"):rep(pad) .. "/?.so"
end
local host = rawget(_G, "vim")
local adapter = require(host and "libtmux.runtime.nvim" or "libtmux.runtime.luv")
---@diagnostic disable-next-line: different-requires
local uv = host and (host.uv or host.loop) or require("luv")

if test_case == "application_directory" and not host then
    local checkout = assert(os.getenv("LIBTMUX_PROGRAM_TEST_CWD"))
    local loader_dir = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR"))
    package.path = checkout .. "/lua/?.lua;" .. checkout .. "/lua/?/init.lua;" .. package.path
    local native_module
    for template in package.cpath:gmatch("[^;]+") do
        native_module = uv.fs_realpath((template:gsub("%?", "luv")))
        if native_module then
            break
        end
    end
    assert(uv.fs_symlink(assert(native_module), loader_dir .. "/luv.so"))
    assert(uv.chdir(loader_dir))
    package.cpath = "./?.so"
end

local function must(value, err)
    if err then
        error(tostring(err), 0)
    end
    return assert(value)
end

local function interactive(server)
    local program = must(server
        :start_program({
            "/bin/sh",
            "-c",
            [[test -t 0 && test -t 1 && test -t 2 || exit 97
IFS= read -r line
printf 'reply=[%s]\n' "$line"
exit 23]],
        })
        :await())
    local reference = program:reference()
    local launch = must(
        server
            :command({ "display-message", "-p", "-t", reference.pane_id, "#{pane_start_command}" })
            :await()
    )
    local directory = assert(launch.stdout:match("(/tmp/libtmux%-lua%-program%-%w+)/status"))
    local stat, _, stat_code = uv.fs_lstat(directory)
    assert(
        not stat and stat_code == "ENOENT",
        "started program retained its private socket directory"
    )

    local early, timeout = program:wait({ timeout = 10 }):await()
    assert(not early and timeout and timeout.code == "deadline_exceeded")
    local detached = program:wait()
    must(server:command({ "display-message", "-p", "active wait" }):await())
    assert(detached:cancel())
    local absent, cancelled = detached:await()
    assert(not absent and cancelled and cancelled.code == "cancelled")
    local scope = reference.cleanup_scope
    assert(scope == "tree" or scope == "direct")
    must(program:send_text("interactive"):await())
    must(program:send_keys({ "Enter" }):await())
    local finished = must(program:wait({ timeout = 2000 }):await())
    assert(finished.kind == "exit" and finished.exit_code == 23)
    assert(finished.output.complete, tostring(finished.output.error))
    assert(finished.output.bytes:find("reply=[interactive]\r\n", 1, true))
    local screen = must(finished.screen, finished.screen_error)
    assert(screen.bytes:find("reply=[interactive]\n", 1, true), ("%q"):format(screen.bytes))
    local saved = must(program:screen():await())
    assert(saved.bytes == finished.screen.bytes)
    assert(finished.cleanup.scope == scope)
    local result, past = program:wait({ deadline = 0, timeout = 500 }):await()
    assert(not result and past and past.code == "deadline_exceeded", "ignored earlier deadline")
    local valid, nan = program:wait({ deadline = 0 / 0, timeout = 500 }):await()
    assert(not valid and nan and nan.code == "invalid_options", "accepted non-finite deadline")
    local _, unknown = program:wait({ patience = 500 }):await()
    assert(unknown and unknown.message == 'unknown program timing option "patience"')
    local remaining, zero =
        program:wait({ deadline = uv.hrtime() / 1e6 + 500, timeout = 0 }):await()
    assert(not remaining and zero and zero.code == "deadline_exceeded", "ignored earlier timeout")
    assert(
        finished.cleanup.pane_closed and not finished.cleanup_error,
        tostring(finished.cleanup_error)
    )
end

local function noninteractive(server)
    local completed = must(server
        :run_program({
            "/bin/sh",
            "-c",
            "printf 'done\\n'; printf 'diagnostic\\n' >&2; exit 42",
        })
        :await())
    assert(completed.kind == "exit" and completed.exit_code == 42)
    assert(completed.output.bytes == "done\r\ndiagnostic\r\n", completed.output.bytes)
    assert(completed.output.complete, tostring(completed.output.error))
    assert(completed.cleanup.pane_closed, tostring(completed.cleanup_error))
    local explicit = must(server:run_program({ "/bin/sh", "-c", "exit 143" }):await())
    local signal = must(server:run_program({ "/bin/sh", "-c", "kill -TERM $$" }):await())
    assert(explicit.kind == "exit" and explicit.exit_code == 143)
    assert(signal.kind == "signal" and signal.signal == 15)
    -- The terminal adds the carriage return, so a program can turn it off.
    local raw =
        must(server:run_program({ "/bin/sh", "-c", "stty -onlcr; printf 'a\\nb\\n'" }):await())
    assert(raw.output.bytes == "a\nb\n", raw.output.bytes)
    local bounded = must(
        server
            :run_program({ "/bin/sh", "-c", "printf '%080d\\n' 0" }, { max_output_bytes = 10 })
            :await()
    )
    assert(bounded.output.bytes == ("0"):rep(10))
    assert(bounded.output.dropped_bytes == 72 and bounded.output.truncated)
    local screen = must(bounded.screen, bounded.screen_error)
    assert(not bounded.output.complete and screen.truncated)
end

local function client_directory(server)
    local previous = assert(uv.cwd())
    local directory = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR"))
    assert(uv.chdir(directory))
    local result, err = server:run_program({ "/bin/true" }):await()
    assert(uv.chdir(previous))
    assert(result and result.exit_code == 0, tostring(err))
end

local function application_directory(server)
    local directory = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR")) .. "/application"
    assert(uv.fs_mkdir(directory, 448))
    local result = must(server:run_program({ "/bin/pwd" }, { cwd = directory }):await())
    assert(result.exit_code == 0 and result.output.complete)
    assert(result.output.bytes == directory .. "\r\n", result.output.bytes)
end

local function admission(server)
    local _, malformed = server:start_program({ [1] = "/bin/false", [3] = "hole" }):await()
    assert(malformed and malformed.code == "invalid_argv" and malformed.effect == "not_sent")
    local none, expired = server:run_program({ "/bin/false" }, { timeout = 0 }):await()
    assert(not none and expired and expired.code == "deadline_exceeded")
    local base = assert(os.getenv("LIBTMUX_PROGRAM_TEST_CWD"))
    local literal = [=[# % "'; $(printf changed)]=] .. "\nfirst=second\n"
    local environment = {
        PROGRAM_LITERAL = literal,
        PROGRAM_EMPTY = "",
        PROGRAM_LARGE = ("L"):rep(65536),
        PROGRAM_AUX = ("A"):rep(16384),
        LUA_INIT = "@/guest-config/unused-by-sh.lua",
    }
    local guest = server:run_program({
        "/bin/sh",
        "-c",
        [[test "$PWD" = "$1" && test "$2" = "$PROGRAM_LITERAL" &&
test -z "$3" && test "$#" -eq 3 &&
test -z "${LIBTMUX_LUA_PROGRAM_TOKEN+x}" && test -z "${LIBTMUX_LUA_PROGRAM_CPATH+x}" &&
test -z "${LIBTMUX_LUA_PROGRAM_TMUX+x}" &&
test -n "$TMUX" && test -n "$TMUX_PANE" && test -n "$TERM" &&
test "${PROGRAM_EMPTY+x}" = x && test -z "$PROGRAM_EMPTY" &&
test "${#PROGRAM_LARGE}" -eq 65536 && test "${#PROGRAM_AUX}" -eq 16384 &&
test "$LUA_INIT" = "@/guest-config/unused-by-sh.lua"
]],
        "sh",
        base,
        literal,
        "",
    }, { cwd = base, environment = environment })
    environment.LUA_INIT, environment.PROGRAM_LITERAL, environment.PROGRAM_EMPTY =
        nil, "changed", "changed"
    local result = must(guest:await())
    assert(result.kind == "exit" and result.exit_code == 0)
    local directory = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR"))
    local executable = directory .. "/program-guest-path"
    local output = assert(io.open(executable, "w"))
    assert(output:write("#!/bin/sh\nprintf 'guest-path\\n'\n"))
    assert(output:close())
    assert(uv.fs_chmod(executable, 448))
    local lookup = must(server
        :run_program({ "program-guest-path" }, {
            environment = { PATH = directory },
        })
        :await())
    assert(lookup.kind == "exit" and lookup.exit_code == 0)
    assert(lookup.output.bytes == "guest-path\r\n")
    local invalid, oversized = server
        :run_program({ "/bin/false" }, {
            environment = { PROGRAM_LARGE = ("L"):rep(65537) },
        })
        :await()
    assert(not invalid and oversized and oversized.code == "invalid_options")
    for _, name in ipairs({ "TOKEN", "CPATH", "TMUX" }) do
        local _, reserved = server
            :run_program(
                { "/bin/true" },
                { environment = { ["LIBTMUX_LUA_PROGRAM_" .. name] = "" } }
            )
            :await()
        assert(reserved and reserved.code == "invalid_options", name .. " is not reserved")
    end
    local entries = {}
    for index = 1, 128 do
        entries["PROGRAM_ENTRY_" .. index] = tostring(index)
    end
    local full = must(server
        :run_program({
            "/bin/sh",
            "-c",
            'test "$PROGRAM_ENTRY_1$PROGRAM_ENTRY_128" = 1128',
        }, { environment = entries })
        :await())
    assert(full.kind == "exit" and full.exit_code == 0)
    entries.PROGRAM_ENTRY_129 = "129"
    local _, many = server:run_program({ "/bin/true" }, { environment = entries }):await()
    assert(many and many.code == "invalid_options")
    local waiting = must(server:start_program({ "/bin/sh", "-c", "IFS= read -r line" }):await())
    local private = must(
        server:command({ "show-environment", "-t", waiting:reference().session_id }):await()
    ).stdout
    assert(not private:find("LIBTMUX_LUA_PROGRAM", 1, true), "the session keeps a private variable")
    must(waiting:stop():await())
    local bad, spawn = server:start_program({ "/missing-libtmux-program-executable" }):await()
    assert(not bad and spawn and spawn.code == "spawn_failed")
end

-- No shell stands between the caller's argv and the program, so each argument
-- arrives as written, including one that tmux would read as a command end.
local function literal_argv(server)
    local argv, expected = { "/usr/bin/printf", "[%s]\\n" }, {}
    for _, value in ipairs({ "two words", "$HOME $(printf changed)", "", "ends;", ";" }) do
        argv[#argv + 1] = value
        expected[#expected + 1] = "[" .. value .. "]\r\n"
    end
    local printed = must(server:run_program(argv):await())
    assert(printed.kind == "exit" and printed.exit_code == 0)
    assert(printed.output.bytes == table.concat(expected), printed.output.bytes)
    -- tmux hands a lone argument to a shell, which would split this name.
    local alone = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR")) .. "/one $word;"
    local script = assert(io.open(alone, "w"))
    assert(script:write("#!/bin/sh\nprintf 'alone:%s\\n' \"$#\"\n"))
    assert(script:close())
    assert(uv.fs_chmod(alone, 448))
    local single = must(server:run_program({ alone }):await())
    assert(single.kind == "exit" and single.exit_code == 0)
    assert(single.output.bytes == "alone:0\r\n", single.output.bytes)
end

-- Reports the size of a refused output command, so the suite can find the limit.
local function long_output_command(server)
    local result, refused = server:run_program({ "/bin/sh", "-c", "printf fits; exit 7" }):await()
    if result then
        assert(result.kind == "exit" and result.exit_code == 7)
        assert(result.output.complete and result.output.bytes == "fits", result.output.bytes)
        io.stdout:write("pipe-command: fits\n")
    else
        assert(refused.code == "invalid_options", tostring(refused))
        assert(refused.effect == "not_sent" and not refused.cleanup_error)
        assert(refused.limit == 8191)
        io.stdout:write("pipe-command: ", refused.bytes, "\n")
    end
end

local function stopping(server)
    local action =
        must(server:start_program({ "/bin/sh", "-c", "IFS= read -r line; exit 91" }):await())
    local stopped = must(action:stop():await())
    assert(stopped.kind == "signal" and (stopped.signal == 15 or stopped.signal == 9))
    assert(stopped.cleanup.pane_closed, tostring(stopped.cleanup_error))
    assert(must(action:wait():await()).signal == stopped.signal)
end

local function poll(check)
    local deadline = uv.hrtime() + 2e9
    repeat
        local value = check()
        if value then
            return value
        end
    until uv.hrtime() >= deadline
    error("program state did not become ready", 0)
end

-- A program that ignores SIGTERM is killed, and not before the 100 ms grace.
local function stop_grace(server)
    local stubborn = must(
        server
            :start_program({ "/bin/sh", "-c", "trap '' TERM; printf armed; IFS= read -r line" })
            :await()
    )
    poll(function()
        return must(stubborn:screen():await()).bytes:find("armed", 1, true)
    end)
    local asked = uv.hrtime()
    local killed = must(stubborn:stop():await())
    assert(killed.kind == "signal" and killed.signal == 9, tostring(killed.signal))
    assert((uv.hrtime() - asked) / 1e6 >= 100, "SIGKILL came before the grace ended")
    assert(killed.cleanup.pane_closed, tostring(killed.cleanup_error))
    -- No option bounds this run, and it outlasts the 1,000 ms startup limit.
    local slow = must(server:run_program({ "/bin/sleep", "1.2" }):await())
    assert(slow.kind == "exit" and slow.exit_code == 0)
end

local function output_witness(server)
    package.path = "scripts/?.lua;" .. package.path
    local files = require("support.files")
    local directory = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR"))
    local label = assert(os.getenv("LIBTMUX_PROGRAM_JOB"))
    local program = must(server
        :start_program({
            "/bin/sh",
            "-c",
            [[stty -echo || exit 99
: > "$1/ready"
IFS= read -r token || exit 98
printf '%s' "$token" > "$1/ack"
printf 'progress %s\r\033[Kdone' "$2"
IFS= read -r finish || exit 97
/bin/sh -c 'test "$1" = A || exit 7' job "$2"
status=$?
printf '%s' "$status" > "$1/exit"
exit "$status"]],
            "job",
            directory,
            label,
        }, { width = 40, height = 8 })
        :await())
    local ref = program:reference()
    files.write(directory .. "/observing.tmp", ref.session_id .. " " .. ref.pane_id)
    assert(uv.fs_rename(directory .. "/observing.tmp", directory .. "/observing"))
    must(server:command({ "wait-for", "witness-listening" }):await())
    must(program:send_text("token-" .. label):await())
    must(program:send_keys({ "Enter" }):await())
    local snapshot = must(server:snapshot():await())
    local row = must(snapshot.panes:where({ id = ref.pane_id }):one())
    local pane = must(server:handle(snapshot, row))
    must(pane:wait_for_text("done", { timeout = 3000 }):await())
    must(server:command({ "wait-for", "witness-captured" }):await())
    must(program:send_keys({ "Enter" }):await())
    local finished = must(program:wait({ timeout = 3000 }):await())
    assert(finished.cleanup.pane_closed and finished.output.complete)
    local screen = must(finished.screen, finished.screen_error)
    assert(
        screen.final and screen.bytes == files.read(directory .. "/screen"),
        "Program screen differs from capture-pane"
    )
    assert(
        finished.output.bytes == files.read(directory .. "/terminal"),
        "Program output differs from tmux -C"
    )
    local expected = tonumber(files.read(directory .. "/exit"))
    assert(
        finished.kind == "exit" and finished.exit_code == expected,
        ("expected exit %s, got %s"):format(expected, finished.exit_code)
    )
end

local function operator_stop(server)
    local mode = assert(os.getenv("LIBTMUX_PROGRAM_OPERATOR_MODE"))
    local receipt = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR")) .. "/operator-exit"
    local program = must(server
        :start_program({
            "/bin/sh",
            "-c",
            [[trap 'printf "31\n" > "$1"; exit 31' HUP
trap 'printf "29\n" > "$1"; exit 29' TERM
printf 'before operator stop\n'
IFS= read -r input
printf '37\n' > "$1"
exit 37]],
            "sh",
            receipt,
        })
        :await())
    poll(function()
        local screen = must(program:screen():await())
        return screen.bytes:find("before operator stop\n", 1, true)
    end)

    local waiting = program:wait({ timeout = 3000 })
    must(server:command({ "display-message", "-p", "wait active" }):await())
    assert(not waiting:is_settled())
    io.stdout:write("operator-wait: ", program:reference().session_id, "\n")
    io.stdout:flush()

    local result = must(waiting:await())
    assert(waiting:is_retired())
    local output = must(result.output)
    local cleanup = must(result.cleanup)
    local cleanup_error = result.cleanup_error and result.cleanup_error.code
    local expected_cleanup_error
    if result.kind == "unknown" then
        expected_cleanup_error = "program_unknown"
    elseif mode == "server" then
        expected_cleanup_error = "stale_generation"
    end
    assert(
        output.complete == false and cleanup_error == expected_cleanup_error,
        ("output.complete=%s, cleanup_error=%s"):format(
            tostring(output.complete),
            tostring(result.cleanup_error)
        )
    )
    assert(output.bytes == "before operator stop\r\n")
    assert(output.error and output.error.code == "output_gap")
    assert(not result.screen)
    assert(cleanup.pane_closed == (mode == "session"))
    if result.kind == "exit" then
        local file = assert(io.open(receipt, "r"))
        local exit = tonumber(file:read("*l"))
        file:close()
        assert(exit == 29 or exit == 31 or exit == 37)
        assert(result.exit_code == exit and not result.signal and not result.error)
    elseif result.kind == "signal" then
        assert(result.signal == 1 or result.signal == 9 or result.signal == 15)
        assert(not result.exit_code and not result.error)
    else
        assert(result.kind == "unknown" and result.error and result.error.code == "program_unknown")
        assert(not result.exit_code and not result.signal)
    end
    local saved = must(program:wait():await())
    assert(
        saved.kind == result.kind
            and saved.exit_code == result.exit_code
            and saved.signal == result.signal
    )
end

local function running_pane(server)
    local listed = must(server
        :command({
            "list-panes",
            "-a",
            "-F",
            "#{pane_id} #{session_name}",
        })
        :await())
    return listed.stdout:match("(%%%d+) libtmux%-program%-%x+\n")
end

local function shell_word(value)
    return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function setup_cancel(server)
    local path = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR"))
    local lua = assert(os.getenv("LIBTMUX_TEST_LUA"))
    local cpath = os.getenv("LIBTMUX_TEST_LUA_CPATH") or package.cpath
    local wrapper, accepted, ran = path .. "/delayed-lua", path .. "/accepted", path .. "/ran"
    local out = assert(io.open(wrapper, "w"))
    assert(
        out:write(
            "#!/bin/sh\n",
            "export LUA_CPATH=",
            shell_word(cpath),
            "\n",
            'if [ "$2" = status ]; then\n',
            "  : > ",
            shell_word(accepted),
            "\n",
            "  /bin/sleep 0.4\n",
            "fi\n",
            "exec ",
            shell_word(lua),
            ' "$@"\n'
        )
    )
    assert(out:close())
    assert(uv.fs_chmod(wrapper, 448))
    local start = server:start_program({
        "/bin/sh",
        "-c",
        'printf "launched" > "$1"',
        "sh",
        ran,
    }, { lua = wrapper, startup_timeout = 2000 })
    poll(function()
        return running_pane(server) and uv.fs_stat(accepted)
    end)
    assert(start:cancel())
    local value, cancelled = start:await()
    assert(not value and cancelled and cancelled.code == "cancelled")
    poll(function()
        running_pane(server)
        return start:is_retired()
    end)
    assert(not uv.fs_stat(ran), "the program received a launch grant after cancellation")
    assert(not running_pane(server), "startup retired before clearing the accepted pane")
    assert(not cancelled.cleanup_error, tostring(cancelled.cleanup_error))
end

local function cancellation(server)
    local run = server:run_program({
        "/bin/sh",
        "-c",
        [[trap '' TERM
printf 'actual-start:%s\n' "$$"
IFS= read -r hold]],
    })
    local child = poll(function()
        local pane_id = running_pane(server)
        if pane_id then
            local capture = must(server:command({ "capture-pane", "-pt", pane_id }):await())
            return tonumber(capture.stdout:match("actual%-start:(%d+)"))
        end
    end)
    assert(run:cancel())
    local value, cancelled = run:await()
    assert(not value and cancelled and cancelled.code == "cancelled")
    assert(not run:is_retired() or not uv.kill(child, 0), "run retired before the program left")
    poll(function()
        must(server:command({ "display-message", "-p", "joining" }):await())
        return run:is_retired()
    end)
    assert(not uv.kill(child, 0), "run retired without reaping its program")
    assert(not running_pane(server), "run retired before closing its owned pane")
    assert(not cancelled.cleanup_error, tostring(cancelled.cleanup_error))
end

local function replacement(server)
    local program = must(server
        :start_program({
            "/bin/sh",
            "-c",
            "IFS= read -r input; exit 91",
        })
        :await())
    local pane_id = program:reference().pane_id
    must(server
        :command({
            "respawn-pane",
            "-k",
            "-t",
            pane_id,
            "--",
            "/bin/sh",
            "-c",
            [[printf 'replacement-ready\n'
IFS= read -r line
printf 'replacement-got:[%s]\n' "$line"
IFS= read -r hold]],
        })
        :await())
    local _, refused = program:send_text("old-owner-input"):await()
    assert(refused and (refused.code == "program_replaced" or refused.code == "program_closed"))
    local finished = must(program:stop({ timeout = 2400 }):await())
    assert(finished.kind ~= "exit" or finished.exit_code == 91)
    assert(not finished.output.complete, "output a replacement can have printed is complete")
    assert(not finished.cleanup.pane_closed)
    assert(finished.cleanup_error)
    local capture = must(server:command({ "capture-pane", "-pt", pane_id }):await())
    assert(capture.stdout:find("replacement-ready", 1, true))
    assert(not capture.stdout:find("old-owner-input", 1, true))
    must(server:command({ "kill-pane", "-t", pane_id }):await())
end

-- The hook holds the new-session reply past the startup limit, so the launch
-- ends before it turns off remain-on-exit for its pane. The hook's own pane
-- must stay, and the caller must not wait for the whole cleanup limit.
local function expired_start(server)
    must(server
        :command({
            "set-hook",
            "-g",
            "after-new-session",
            "split-window -d 'sleep 5'; run-shell 'sleep 1'",
        })
        :await())
    for _, remain in ipairs({ "off", "on" }) do
        must(server:command({ "set-option", "-g", "remain-on-exit", remain }):await())
        local asked = uv.hrtime()
        local program, expired = server
            :start_program({ "/bin/sh", "-c", "exit 91" }, { startup_timeout = 500 })
            :await()
        local took = (uv.hrtime() - asked) / 1e6
        assert(not program and expired and expired.code == "deadline_exceeded", tostring(expired))
        assert(took < 1200, ("a start with a limit of 500 ms took %.0f ms"):format(took))
        assert(not expired.cleanup_error, tostring(expired.cleanup_error))
        local listed = must(
            server
                :command({ "list-panes", "-a", "-F", "#{session_name} #{pane_start_command}" })
                :await()
        ).stdout
        assert(not listed:find("program_supervisor", 1, true), listed)
        local session = listed:match("libtmux%-program%-%x+")
        assert(session, "the launch removed a pane that the hook made: " .. listed)
        must(server:command({ "kill-session", "-t", session }):await())
    end
end

-- Nothing tells the library which pane these starts made: tmux answers the first
-- only after its limit, and the second loses its Server handle.
local function unnamed_start(server, runtime, socket)
    must(server:command({ "set-option", "-g", "remain-on-exit", "on" }):await())
    local function show(format)
        return must(server:command({ "display-message", "-p", format }):await()).stdout
    end
    local function count()
        return show("#{next_session_id}")
    end
    local function removed(before)
        poll(function()
            return count() ~= before
        end)
        poll(function()
            return not running_pane(server)
        end)
    end

    local daemon = tonumber(show("#{pid}"))
    local before = count()
    local asked = uv.hrtime()
    assert(uv.kill(daemon, "sigstop"))
    local program, expired = server
        :start_program({ "/bin/sh", "-c", "exit 91" }, { startup_timeout = 500 })
        :await()
    local took = (uv.hrtime() - asked) / 1e6
    assert(uv.kill(daemon, "sigcont"))
    assert(not program and expired and expired.code == "deadline_exceeded", tostring(expired))
    assert(expired.cleanup_error and expired.program_name)
    assert(took < 1200, ("a start with a limit of 500 ms took %.0f ms"):format(took))
    removed(before)

    must(server:command({ "set-hook", "-g", "after-new-session", "run-shell 'sleep 1'" }):await())
    local other = must(runtime
        :connect({
            binary = assert(os.getenv("TMUX_BIN")),
            socket_path = socket or assert(os.getenv("TMUX_SOCKET")),
        })
        :await())
    before = count()
    local start = other:start_program({ "/bin/sh", "-c", "exit 91" }, { startup_timeout = 5000 })
    poll(function()
        return running_pane(server)
    end)
    other:close():await()
    local _, closed = start:await()
    assert(closed and closed.program_name, tostring(closed))
    removed(before)
end

-- Another client asks tmux to keep the pane, so only the library removes it.
local function kept_pane(server)
    local program = must(
        server
            :start_program(
                { "/bin/sh", "-c", "IFS= read -r go; exit 7" },
                { startup_timeout = 5000 }
            )
            :await()
    )
    local pane_id = program:reference().pane_id
    must(server:command({ "set-option", "-p", "-t", pane_id, "remain-on-exit", "on" }):await())
    must(program:send_keys({ "Enter" }):await())
    local result = must(program:wait({ timeout = 5000 }):await())
    assert(result.exit_code == 7 and result.output.complete)
    assert(result.cleanup.pane_closed, tostring(result.cleanup_error))
    assert(not running_pane(server), "the program's pane stayed")
end

-- tmux passes the path of its socket on as it got it, and its clients read that
-- value only up to a comma.
local function socket_names(server, runtime)
    local directory = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR"))
    local binary = assert(os.getenv("TMUX_BIN"))
    for _, name in ipairs({ "a,b.sock", "rel.sock" }) do
        local path = directory .. "/" .. name
        local relative = name == "rel.sock"
        local started, handle
        handle = assert(uv.spawn(binary, {
            args = {
                "-f",
                "/dev/null",
                "-S",
                relative and "./" .. name or path,
                "new-session",
                "-d",
                "-s",
                "user",
                "/bin/sh",
                "-c",
                "sleep 30; kill $PPID",
            },
            cwd = directory,
        }, function(code)
            started = code
            handle:close()
        end))
        poll(function()
            must(server:command({ "display-message", "-p", "waiting" }):await())
            return started
        end)
        assert(started == 0)
        local second = must(runtime:connect({ binary = binary, socket_path = path }):await())
        kept_pane(second)
        if relative then
            unnamed_start(second, runtime, path)
        end
        -- After a failed check, the session's own command ends the server.
        second:command({ "kill-server" }):await()
        second:close():await()
    end
end

-- Another client takes the pane over while the launch waits behind a slow hook.
-- The supervisor that it ended must leave the new process alone.
local function respawned_start(server)
    must(server:command({ "set-option", "-g", "remain-on-exit", "on" }):await())
    must(server:command({ "set-hook", "-g", "after-new-session", "run-shell 'sleep 1'" }):await())
    local start = server:start_program({ "/bin/sh", "-c", "exit 91" }, { startup_timeout = 800 })
    local pane_id = poll(function()
        return running_pane(server)
    end)
    must(server:command({ "respawn-pane", "-k", "-t", pane_id, "sleep 5" }):await())
    local _, expired = start:await()
    assert(expired and expired.code == "deadline_exceeded", tostring(expired))
    -- The ended supervisor has at most 750 ms for its own cleanup.
    for _ = 1, 50 do
        must(server:command({ "display-message", "-p", "waiting" }):await())
        uv.sleep(20)
    end
    assert(running_pane(server) == pane_id, "the launch removed a pane that runs something else")
    must(server:command({ "kill-pane", "-t", pane_id }):await())
end

-- A user's pane can hold the supervisor's whole command in its own command.
local function quoted_command(server)
    local tmux = ("%s -S %s "):format(
        shell_word(assert(os.getenv("TMUX_BIN"))),
        shell_word(assert(os.getenv("TMUX_SOCKET")))
    )
    must(server:command({ "set-option", "-g", "remain-on-exit", "on" }):await())
    local function audit()
        return must(server
            :command({
                "list-panes",
                "-a",
                "-f",
                "#{==:#{window_name},audit}",
                "-F",
                "#{pane_dead} #{remain-on-exit}",
            })
            :await()).stdout
    end
    for _, case in ipairs({
        { rest = "; sleep 5", state = "0 on\n" },
        { rest = "", state = "1 on\n" },
    }) do
        local open = tmux
            .. 'new-window -d -t fixture: -n audit ": #{q:pane_start_command}'
            .. case.rest
            .. '"; sleep 1'
        local hook = "run-shell " .. shell_word(open)
        must(server:command({ "set-hook", "-g", "after-new-session", hook }):await())
        local program, expired = server
            :start_program({ "/bin/sh", "-c", "exit 91" }, { startup_timeout = 500 })
            :await()
        assert(not program and expired and expired.code == "deadline_exceeded", tostring(expired))
        assert(not running_pane(server), "the launch left its pane behind")
        poll(function()
            return audit() == case.state
        end)
        must(server:command({ "kill-window", "-t", "fixture:audit" }):await())
    end
    must(server:command({ "set-hook", "-gu", "after-new-session" }):await())

    -- Another client's process can have the command in the program's own pane.
    local program = must(server:start_program({ "/bin/sh", "-c", "IFS= read -r line" }):await())
    local pane_id = program:reference().pane_id
    local respawn = tmux
        .. ("set-option -p -t %s remain-on-exit on \\; respawn-pane -k -t %s "):format(
            pane_id,
            pane_id
        )
        .. '": #{q:pane_start_command}"'
    must(server:command({ "run-shell", "-t", pane_id, respawn }):await())
    local finished = must(program:wait({ timeout = 4000 }):await())
    assert(not finished.cleanup.pane_closed and finished.cleanup_error)
    assert(running_pane(server) == pane_id, "the library removed a respawned pane")
    must(server:command({ "kill-pane", "-t", pane_id }):await())
end

-- The supervisor leaves two seconds after it reports the exit. What it has put
-- into tmux's pipe by then still belongs to the program. The small writes come
-- from one process that pauses, because tmux would join them otherwise.
local function busy_caller(server)
    local directory = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR"))
    local small = [[local uv = require("luv")
for line = 1, 600 do
    io.write(line, "\n")
    io.flush()
    uv.sleep(1)
end
assert(io.open(arg[1], "w")):close()
os.exit(7)]]
    local started = {}
    for _, case in ipairs({
        {
            name = "one large burst",
            lines = 60000,
            argv = { "/bin/sh", "-c", 'seq 1 60000; : > "$1"; exit 7', "sh" },
        },
        {
            name = "many small writes",
            lines = 600,
            argv = { assert(os.getenv("LIBTMUX_TEST_LUA")), directory .. "/small.lua" },
        },
    }) do
        case.ended = ("%s/ended-%d"):format(directory, case.lines)
        case.argv[#case.argv + 1] = case.ended
        started[#started + 1] = case
    end
    local script = assert(io.open(directory .. "/small.lua", "w"))
    assert(script:write(small))
    assert(script:close())
    local cpath = os.getenv("LIBTMUX_TEST_LUA_CPATH") or package.cpath
    for _, case in ipairs(started) do
        case.program =
            must(server:start_program(case.argv, { environment = { LUA_CPATH = cpath } }):await())
    end
    -- Nothing here runs the event loop, so the library reads no output.
    for _, case in ipairs(started) do
        while not uv.fs_stat(case.ended) do
            uv.sleep(5)
        end
    end
    uv.sleep(2500)
    for _, case in ipairs(started) do
        -- Under Neovim a limit would count the time this caller was blocked.
        local result = must(case.program:wait():await())
        local expected = {}
        for line = 1, case.lines do
            expected[line] = line .. "\r\n"
        end
        assert(result.kind == "exit" and result.exit_code == 7)
        assert(
            result.output.complete and result.output.bytes == table.concat(expected),
            ("%s: %d bytes, complete=%s"):format(
                case.name,
                #result.output.bytes,
                tostring(result.output.complete)
            )
        )
    end
end

-- While a child writes without a pause, the terminal always has unread bytes.
-- tmux then shows the pane as alive, and from 3.7 does not remove it. Without
-- other panes that write, tmux sometimes reads all of it in time.
local function loud_child(server)
    for _ = 1, 3 do
        must(server:command({ "new-window", "-d", "timeout -s KILL 8 yes busy" }):await())
    end
    local result = must(server
        :run_program({
            "/bin/sh",
            "-c",
            "timeout -s KILL 8 yes bg & sleep 0.3; exit 7",
        }, { timeout = 5000 })
        :await())
    assert(result.kind == "exit" and result.exit_code == 7)
    assert(result.cleanup.pane_closed, tostring(result.cleanup_error))
    assert(not result.cleanup_error, tostring(result.cleanup_error))
end

local function status(result)
    return ("%s, exit %s, signal %s"):format(
        result.kind,
        tostring(result.exit_code),
        tostring(result.signal)
    )
end

-- Another client's hook respawns the pane while the library reads the screen.
local function swapped_screen(server)
    local events = { "after-display-message", "after-capture-pane" }
    for _, live in ipairs({ true, false }) do
        local program = must(server
            :start_program({
                "/bin/sh",
                "-c",
                "head -c 150000 /dev/zero | tr '\\0' x; IFS= read -r go; exit 7",
            }, { max_output_bytes = 10 })
            :await())
        local pane_id = program:reference().pane_id
        -- Also read a screen that is far over the limit.
        must(server:command({ "resize-window", "-t", pane_id, "-x", "400", "-y", "400" }):await())
        poll(function()
            local screen = must(program:screen():await())
            return screen.truncated and screen.rows == 400 and screen.bytes == ("x"):rep(10)
        end)
        for _, event in ipairs(events) do
            local swap = ("respawn-pane -k -t %s 'exec sleep 60'"):format(pane_id)
            must(server:command({ "set-hook", "-g", event, swap }):await())
        end
        if not live then
            must(program:send_keys({ "Enter" }):await())
            local result = must(program:wait({ timeout = 5000 }):await())
            assert(result.exit_code == 7 and not result.cleanup.pane_closed, status(result))
            assert(not result.screen, "the result has another program's screen")
        end
        local screen, err = program:screen():await()
        assert(not screen and err.code == "program_replaced", tostring(err))
        for _, event in ipairs(events) do
            must(server:command({ "set-hook", "-gu", event }):await())
        end
        must(server:command({ "kill-pane", "-t", pane_id }):await())
    end
end

-- The supervisor shares the program's process group, so it gets these signals
-- too. The results are those of a program that tmux starts directly.
local function group_signal(server)
    local numbers = {}
    local names = "HUP QUIT TERM USR1 USR2 ALRM ABRT VTALRM PROF XCPU XFSZ SYS TRAP IO PWR STKFLT"
    for name in names:gmatch("%S+") do
        numbers[#numbers + 1] = uv.constants["SIG" .. name]
    end
    local signals = table.concat(numbers, " ")
    local ignores = ("trap '' %s; for s in %s; do kill -$s 0; done; sleep 0.3; exit 4"):format(
        signals,
        signals
    )
    local result =
        must(server:run_program({ "/bin/sh", "-c", ignores }, { timeout = 5000 }):await())
    assert(result.exit_code == 4, status(result))
    assert(result.output.complete and result.cleanup.pane_closed)
    for _ = 1, 3 do
        result = must(
            server
                :run_program({ "/bin/sh", "-c", "trap 'kill 0' EXIT; exit 9" }, { timeout = 5000 })
                :await()
        )
        assert(result.signal == 15, status(result))
    end
end

-- The program ignores the hangup that another client causes with kill-pane.
local function lost_terminal(server)
    local file = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR")) .. "/pid"
    local program = must(server
        :start_program({
            "/bin/sh",
            "-c",
            'trap \'\' HUP TERM; echo $$ > "$1.new"; mv "$1.new" "$1"; '
                .. "for i in $(seq 1 100); do sleep 0.1; done",
            "sh",
            file,
        })
        :await())
    poll(function()
        return uv.fs_stat(file)
    end)
    local written = assert(io.open(file))
    local pid = assert(tonumber(written:read("*l")))
    written:close()
    must(server:command({ "kill-pane", "-t", program:reference().pane_id }):await())
    local result = must(program:wait({ timeout = 3000 }):await())
    assert(result.signal == 9, status(result))
    assert(not uv.kill(pid, 0), "the program outlived its pane")
end

-- Another client logs the pane with a command that starts to read late. The
-- known exit must arrive in time, and the log must still get every line.
local function other_pipe(server)
    local lines = {}
    for line = 1, 100000 do
        lines[line] = line .. "\r\n"
    end
    local expected = table.concat(lines)
    local log = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR")) .. "/log"
    local program = must(server
        :start_program({
            "/bin/sh",
            "-c",
            "stty -echo; echo ready; IFS= read -r go; seq 1 100000; exit 7",
        })
        :await())
    poll(function()
        return must(program:screen():await()).bytes:find("ready", 1, true)
    end)
    local pipe = "sleep 2; exec cat > " .. shell_word(log)
    must(server:command({ "pipe-pane", "-t", program:reference().pane_id, pipe }):await())
    must(program:send_keys({ "Enter" }):await())
    local result = must(program:wait({ timeout = 5000 }):await())
    assert(result.kind == "exit" and result.exit_code == 7)
    assert(not result.output.complete)
    assert(not result.cleanup.pane_closed, "the library removed a pane that another client logs")
    assert(result.cleanup_error)
    local size
    for _ = 1, 300 do
        must(server:command({ "display-message", "-p", "waiting" }):await())
        size = (uv.fs_stat(log) or { size = 0 }).size
        if size >= #expected and not running_pane(server) then
            break
        end
        uv.sleep(20)
    end
    assert(not running_pane(server), "tmux did not remove the pane after the log was written")
    local written = assert(io.open(log, "rb"))
    local bytes = written:read("*a")
    written:close()
    -- The library's end marker follows what the program printed.
    assert(
        bytes:sub(1, #expected) == expected,
        ("the log has %d of %d bytes"):format(size, #expected)
    )
end

-- tmux 3.5 to 3.7 crash when a hook prints for a client that has been stopped.
-- A kill-pane client waits for this hook longer than the library waits for the
-- pane, so stopping that client would end the user's server.
-- No limit of the caller is reached, but those of the library are.
local function slow_hooks(server)
    local function show(format)
        return must(server:command({ "display-message", "-p", format }):await()).stdout
    end
    local function hook(event, job)
        must(server:command({ "set-hook", "-g", event, "run-shell '" .. job .. "'" }):await())
    end
    local daemon = show("#{pid}")
    local go = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR")) .. "/go"
    hook("after-set-option", "sleep 2.3; echo saved")
    local program = must(
        server
            :start_program(
                { "/bin/sh", "-c", 'until [ -e "$1" ]; do sleep 0.05; done; exit 7', "sh", go },
                { startup_timeout = 9000 }
            )
            :await()
    )
    must(server:command({ "set-hook", "-gu", "after-set-option" }):await())
    hook("after-capture-pane", "sleep 1; echo saved")
    local screen, err = program:screen():await()
    assert(not screen and err.code == "deadline_exceeded", tostring(err))
    assert(io.open(go, "w")):close()
    local result = must(program:wait({ timeout = 9000 }):await())
    assert(result.exit_code == 7 and result.cleanup.pane_closed, tostring(result.cleanup_error))
    assert(result.screen_error.code == "deadline_exceeded", tostring(result.screen_error))
    must(server:command({ "set-hook", "-gu", "after-capture-pane" }):await())
    for _, job in ipairs({ "sleep 1; echo saved", "sleep 1; exit 1" }) do
        hook("after-display-message", job)
        result = must(
            server:run_program({ "/bin/sh", "-c", "exit 7" }, { startup_timeout = 9000 }):await()
        )
        assert(result.exit_code == 7)
        must(server:command({ "set-hook", "-gu", "after-display-message" }):await())
    end
    uv.sleep(1200)
    assert(show("#{pid}") == daemon, "the user's tmux server was replaced")
end

local function printing_hook(server)
    local function show(format)
        return must(server:command({ "display-message", "-p", format }):await()).stdout
    end
    local daemon = show("#{pid}")
    must(server:command({ "new-session", "-d", "-s", "second", "sleep 30" }):await())
    local ran = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR")) .. "/hook-ran"
    local hook = "run-shell " .. shell_word(": > " .. shell_word(ran) .. "; sleep 1; echo saved")
    must(server:command({ "set-hook", "-g", "after-kill-pane", hook }):await())
    -- This one holds each launch between its pane and its program.
    must(
        server
            :command({ "set-hook", "-g", "after-new-session", "run-shell 'sleep 1; echo held'" })
            :await()
    )
    for _, remain in ipairs({ "off", "on" }) do
        must(server:command({ "set-option", "-g", "remain-on-exit", remain }):await())
        local cancelled = server:start_program({ "/bin/sh", "-c", "exit 91" })
        poll(function()
            return running_pane(server)
        end)
        assert(cancelled:cancel())
        cancelled:await()
        local _, expired = server
            :start_program({ "/bin/sh", "-c", "exit 91" }, { startup_timeout = 500 })
            :await()
        assert(expired and expired.code == "deadline_exceeded", tostring(expired))
        poll(function()
            return not running_pane(server)
        end)
        -- Without the option tmux removes an ended pane itself.
        assert((uv.fs_stat(ran) ~= nil) == (remain == "on"), "remain-on-exit " .. remain)
    end
    must(server:command({ "set-hook", "-gu", "after-new-session" }):await())
    for _ = 1, 3 do
        must(
            server
                :command({ "new-window", "-d", "-t", "second:", "timeout -s KILL 8 yes busy" })
                :await()
        )
    end
    local loud = must(server
        :run_program({ "/bin/sh", "-c", "timeout -s KILL 8 yes bg & sleep 0.3; exit 7" }, {
            startup_timeout = 5000,
        })
        :await())
    assert(loud.kind == "exit" and loud.exit_code == 7)
    assert(loud.cleanup.pane_closed, tostring(loud.cleanup_error))
    uv.sleep(1500)
    assert(show("#{pid}") == daemon, "the user's tmux server was replaced")
    must(server:command({ "kill-session", "-t", "second" }):await())
    local listed = must(
        server
            :command({ "list-panes", "-a", "-F", "#{session_name} #{pane_start_command}" })
            :await()
    ).stdout
    assert(not listed:find("libtmux-program", 1, true), listed)
end

local function pressure(server)
    local program = must(server
        :start_program({
            "/bin/sh",
            "-c",
            [[IFS= read -r key
/usr/bin/head -c 524288 /dev/zero
printf 'app-end\n'
exit 17]],
        }, { max_output_bytes = 32768 })
        :await())
    local wait = program:wait({ timeout = 2000 })
    must(program:send_keys({ "Enter" }):await())
    local other = must(server:command({ "display-message", "-p", "other work" }):await())
    assert(other.stdout == "other work\n")
    local result = must(wait:await())
    assert(result.exit_code == 17)
    assert(result.output.bytes == "\r\n" .. ("\000"):rep(32766))
    assert(result.output.truncated and not result.output.complete and not result.output.error)
    assert(result.output.dropped_bytes == 524288 + 2 + #"app-end\r\n" - 32768)
    local sample = must(result.screen, result.screen_error)
    assert(sample.bytes:find("app-end", 1, true))
    assert(result.cleanup.pane_closed)
end

local function closing(server)
    local argv = { "/bin/sh", "-c", "IFS= read -r input" }
    local one = must(server:start_program(argv):await())
    local two = must(server:start_program(argv):await())
    must(server:close():await())
    assert(must(one:wait():await()).cleanup.pane_closed)
    assert(must(two:wait():await()).cleanup.pane_closed)
end

local function tree_requirement(server)
    local path = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR")) .. "/tree-launched"
    local run, refusal = server
        :run_program({
            "/bin/sh",
            "-c",
            'printf "tree-run" > "$1"; exit 37',
            "sh",
            path,
        }, { require_tree = true })
        :await()
    if refusal then
        assert(refusal.code == "unsupported" and refusal.cleanup_scope == "direct")
        assert(not uv.fs_stat(path), "the program ran before tree cleanup was verified")
        assert(not refusal.cleanup_error, tostring(refusal.cleanup_error))
    else
        assert(run and run.exit_code == 37 and run.cleanup.scope == "tree")
        assert(uv.fs_stat(path))
    end
end

-- A command-error hook can expand hook_flag_F on a foreign pane with exit 1 or
-- exit 0 ("; run-shell 'true'"). The refused launch must not adopt that pane,
-- poll it, or report program_replaced.
local function refused_start(server, runtime)
    local directory = assert(os.getenv("LIBTMUX_PROGRAM_TEST_DIR"))
    local real_tmux = assert(os.getenv("TMUX_BIN"))
    local socket = assert(os.getenv("TMUX_SOCKET"))
    local flag = directory .. "/refuse-flag"
    local shim = directory .. "/refuse-tmux.sh"
    local out = assert(io.open(shim, "w"))
    assert(
        out:write(
            "#!/bin/sh\n",
            "if [ -e ",
            shell_word(flag),
            " ]; then\n",
            "  next=0\n",
            '  for arg in "$@"; do\n',
            '    if [ "$next" = 1 ]; then set -- "$@" 100000; next=0\n',
            '    else set -- "$@" "$arg"; [ "$arg" = -x ] && next=1; fi\n',
            "    shift\n",
            "  done\n",
            "fi\n",
            "exec ",
            shell_word(real_tmux),
            ' "$@"\n'
        )
    )
    assert(out:close())
    assert(uv.fs_chmod(shim, 448))
    local shimmed = must(runtime:connect({ binary = shim, socket_path = socket }):await())
    local first = must(server
        :start_program({ "/bin/sh", "-c", "echo FIRST; exec sleep 60" }, {
            startup_timeout = 9000,
        })
        :await())
    local first_pane = first:reference().pane_id
    local fields = require("libtmux._internal.fields")
    local version = must(server:capabilities():await()).version
    local exit_zero_masks = fields.at_least(version, "3.5") == true
    for _, case in ipairs({
        { suffix = "", code = "exit_failed" },
        {
            suffix = " ; run-shell 'true'",
            code = exit_zero_masks and "invalid_result" or "exit_failed",
        },
    }) do
        for _, target in ipairs({ "fixture:", first_pane }) do
            local hook = ("display-message -p -t %s '#{E:hook_flag_F}'%s"):format(
                target,
                case.suffix
            )
            must(server:command({ "set-hook", "-g", "command-error", hook }):await())
            assert(io.open(flag, "w")):close()
            local second, err = shimmed
                :start_program(
                    { "/bin/sh", "-c", "exec sleep 61" },
                    { startup_timeout = 9000, width = 81 }
                )
                :await()
            os.remove(flag)
            must(server:command({ "set-hook", "-gu", "command-error" }):await())
            assert(not second and err, "refused start unexpectedly succeeded")
            assert(err.code == case.code, ("expected %s, got %s"):format(case.code, tostring(err)))
            assert(
                not tostring(err.message):find(first_pane, 1, true),
                "error named foreign program pane: " .. tostring(err.message)
            )
            local listed = must(
                server:command({ "list-panes", "-a", "-F", "#{session_name}:#{pane_id}" }):await()
            ).stdout
            assert(listed:find("fixture:", 1, true), "user session disappeared")
            assert(listed:find(first_pane, 1, true), "existing program pane disappeared")
        end
    end
    must(shimmed:close():await())
    local stopped = must(first:stop():await())
    assert(stopped.cleanup.pane_closed, tostring(stopped.cleanup_error))
end

-- Raw PTY bytes, invalid UTF-8, wide CJK/emoji, combining marks, newlines in
-- argv, and byte-level truncation that splits a UTF-8 sequence.
local function unicode_and_bytes(server)
    local fields = require("libtmux._internal.fields")
    local version = must(server:capabilities():await()).version
    local replace_invalid = fields.at_least(version, "3.6") == true
    local invalid = "\128\255\195"
    local wide = "\230\188\162\240\159\152\128" -- U+6F22 U+1F600
    local combining = "e\204\129" -- e + U+0301
    local raw = must(server
        :run_program({
            "/usr/bin/printf",
            "A" .. invalid .. "B " .. wide .. " " .. combining .. "\n",
        })
        :await())
    assert(raw.kind == "exit" and raw.exit_code == 0 and raw.output.complete)
    assert(raw.output.bytes == "A" .. invalid .. "B " .. wide .. " " .. combining .. "\r\n")
    local first_row = must(raw.screen, raw.screen_error).bytes:match("^[^\n]*")
    local replaced = replace_invalid and ("\239\191\189"):rep(3) or ""
    assert(
        first_row == "A" .. replaced .. "B " .. wide .. " " .. combining,
        ("tmux %s screen row mismatch: %d bytes"):format(version, #first_row)
    )

    local arg_raw = "x\128\255\230\188\162" .. combining .. "\ny"
    local echoed = must(server:run_program({ "/usr/bin/printf", "[%s]", arg_raw }):await())
    assert(echoed.kind == "exit" and echoed.exit_code == 0 and echoed.output.complete)
    assert(echoed.output.bytes == "[" .. arg_raw:gsub("\n", "\r\n") .. "]")

    -- A 2-byte malformed sequence (0xE0 0x80) becomes one U+FFFD from tmux 3.6.
    local seq = must(server:run_program({ "/usr/bin/printf", "A\224\128B\n" }):await())
    assert(seq.kind == "exit" and seq.exit_code == 0 and seq.output.complete)
    assert(seq.output.bytes == "A\224\128B\r\n")
    local seq_row = must(seq.screen, seq.screen_error).bytes:match("^[^\n]*")
    local one_fffd = replace_invalid and "\239\191\189" or ""
    assert(
        seq_row == "A" .. one_fffd .. "B",
        ("tmux %s malformed sequence row mismatch: %d bytes"):format(version, #seq_row)
    )

    local cut = must(
        server
            :run_program({ "/usr/bin/printf", "a\230\188\162b\n" }, { max_output_bytes = 3 })
            :await()
    )
    assert(cut.output.bytes == "a\230\188" and cut.output.truncated and not cut.output.complete)
    local cut_screen = must(cut.screen, cut.screen_error)
    assert(cut_screen.bytes == "a\230\188" and cut_screen.truncated)
end

local cases = {
    client_directory = client_directory,
    application_directory = application_directory,
    interactive = interactive,
    noninteractive = noninteractive,
    admission = admission,
    literal_argv = literal_argv,
    unicode_and_bytes = unicode_and_bytes,
    long_output_command = long_output_command,
    stopping = stopping,
    stop_grace = stop_grace,
    output_witness = output_witness,
    operator_stop = operator_stop,
    cancellation = cancellation,
    replacement = replacement,
    expired_start = expired_start,
    unnamed_start = unnamed_start,
    kept_pane = kept_pane,
    socket_names = socket_names,
    respawned_start = respawned_start,
    quoted_command = quoted_command,
    busy_caller = busy_caller,
    setup_cancel = setup_cancel,
    loud_child = loud_child,
    swapped_screen = swapped_screen,
    group_signal = group_signal,
    lost_terminal = lost_terminal,
    other_pipe = other_pipe,
    slow_hooks = slow_hooks,
    refused_start = refused_start,
    printing_hook = printing_hook,
    pressure = pressure,
    closing = closing,
    tree_requirement = tree_requirement,
}

local function work(runtime)
    local server = must(runtime
        :connect({
            binary = assert(os.getenv("TMUX_BIN")),
            socket_path = assert(os.getenv("TMUX_SOCKET")),
        })
        :await())
    assert(cases[test_case])(server, runtime)
    must(server:close():await())
    return "public owned program passed"
end

if host then
    adapter.start(work, function(value, err)
        if err then
            io.stderr:write(tostring(err), "\n")
            host.cmd("cquit 1")
        else
            print(value)
            host.cmd("qall!")
        end
    end)
else
    print(must(adapter.run(work)))
end
