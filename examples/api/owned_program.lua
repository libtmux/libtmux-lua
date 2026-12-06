local adapter = require("libtmux.runtime.luv")

local function must(value, err)
    if err then
        error(tostring(err), 0)
    end
    return assert(value)
end

local binary = os.getenv("TMUX_BIN")

---@param server libtmux.Server
local function run_programs(server)
    local batch_argv = { "/bin/sh", "-c", [[printf 'batch\n'; exit 3]] }
    local batch = must(server:run_program(batch_argv):await())
    assert(batch.exit_code == 3 and batch.output.bytes == "batch\r\n")

    local program = must(server
        :start_program({
            "/usr/bin/awk",
            [[NF == 3 && $2 == "+" { printf "answer=%d\n", $1 + $3; exit 7 }]],
        })
        :await())
    local ready, expired = program:wait({ timeout = 0 }):await()
    assert(not ready and expired and expired.code == "deadline_exceeded")
    must(program:send_text("19 + 23"):await())
    must(program:send_keys({ "Enter" }):await())
    local result = must(program:wait({ timeout = 2000 }):await())
    assert(result.kind == "exit" and result.output.complete)
    local answer = assert(result.output.bytes:match("(answer=%d+)\r\n"))
    local final = must(result.screen, result.screen_error)
    assert(final.bytes:find(answer, 1, true) and result.cleanup.pane_closed)
    io.write(("%s (exit %d)\n"):format(answer, result.exit_code))

    local draft = must(server
        :start_program({
            "/usr/bin/awk",
            [[{ print "received: [" $0 "]"; fflush() }]],
        })
        :await())
    must(draft:send_text("draft"):await())
    must(draft:send_keys({ "Enter" }):await())

    local snapshot = must(server:snapshot():await())
    local pane_id = draft:reference().pane_id
    local row = must(snapshot.panes:where({ id = pane_id }):one())
    local pane = must(server:handle(snapshot, row))
    local reply = "received: [draft]"
    must(pane:wait_for_text(reply, { timeout = 2000 }):await())

    local cancelled = must(draft:stop():await())
    assert(cancelled.kind == "signal" and cancelled.signal == 15)
    local output = cancelled.output
    assert(output.complete and output.bytes == "draft\r\n" .. reply .. "\r\n")
    local screen = must(draft:screen():await())
    assert(screen.final and screen.bytes:find(reply .. "\n", 1, true))
    assert(not cancelled.cleanup_error, tostring(cancelled.cleanup_error))
    assert(cancelled.cleanup.pane_closed)
    io.write(("%s (signal %d, pane closed)\n"):format(reply, cancelled.signal))

    local bounded = server:run_program({ "/bin/cat" }, { timeout = 1000 })
    local idle, timeout = bounded:await()
    assert(not idle and timeout and timeout.code == "deadline_exceeded")
    local stopped = assert(timeout.partial.result)
    assert(stopped.kind == "signal" and stopped.cleanup.pane_closed)
    io.write("deadline_exceeded, pane closed\n")
    return true
end

---@param runtime libtmux.Runtime
local function run(runtime)
    return runtime:with_server({ binary = binary }, run_programs):await()
end

local host = rawget(_G, "vim")
if not host then
    must(adapter.run(run))
    return
end

local done, value, failure
local nvim = require("libtmux.runtime.nvim")
local runtime, start_error = nvim.start(run, function(result, err)
    done, value, failure = true, result, err
end)
assert(runtime, tostring(start_error))
local function finished()
    return done == true
end
if not host.wait(15000, finished) then
    runtime:close("example timed out")
    assert(host.wait(6000, finished), "example cleanup timed out")
end
must(value, failure)
