---@type any
---@diagnostic disable-next-line: different-requires
local uv = require("luv")

local function must(value, err)
    if value == nil then
        error(tostring(err), 0)
    end
    return value
end

local here = debug.getinfo(1, "S").source:match("^@(.*[/])")
local adapter = dofile(assert(here) .. "adapter.lua")
local argv = { ... }
local screen, line, timeout = false, nil, 30000
local usage =
    "usage: run.lua [--screen] [--input LINE] [--timeout-ms N] -- COMMAND [ARG ...]"
while argv[1] and argv[1] ~= "--" do
    local flag = table.remove(argv, 1)
    if flag == "--screen" then
        screen = true
    elseif flag == "--input" then
        line = assert(table.remove(argv, 1), usage)
        assert(not line:find("[\r\n]"), usage)
    elseif flag == "--timeout-ms" then
        local value = tonumber(table.remove(argv, 1))
        assert(
            value and value >= 1 and value <= 2147483647 and value % 1 == 0,
            usage
        )
        timeout = math.floor(value)
    else
        error(usage, 0)
    end
end
assert(table.remove(argv, 1) == "--" and #argv > 0, usage)

local function deadline(ms)
    return tonumber(uv.hrtime()) / 1e6 + ms
end

local report, problem = adapter.run(function(runtime)
    local server = must(runtime
        :start_server({
            binary = os.getenv("TMUX_BIN"),
        })
        :await()).server
    if screen then
        local configured = must(server
            :command({
                "set-option",
                "-gw",
                "remain-on-exit",
                "on",
            })
            :await())
        assert(configured.exit_code == 0, configured.stderr)
    end
    local session = must(server
        :new_session({
            name = "build",
            width = 80,
            height = 24,
            argv = { "/bin/cat" },
        })
        :await()).session
    local job, launch_error = adapter.launch(runtime, session, argv)
    if not job then
        return nil, launch_error
    end
    local pane = job.pane
    if line then
        local sent, input_error = pane:send_text(line):await()
        if sent then
            local _, key_error = pane:send_keys({ "Enter" }):await()
            input_error = key_error
        end
        if input_error then
            io.stderr:write(
                "tmux could not confirm input delivery: ",
                tostring(input_error),
                "\n"
            )
        end
    end

    local result, err = job:wait(deadline(timeout)):await()
    must(job:close():await())
    if not result then
        return nil, err
    end
    if result.kind == "unknown" then
        return result
    end

    local id = pane:reference().id
    local screen_deadline = deadline(750)
    repeat
        local state = server
            :command({
                "display-message",
                "-pt",
                id,
                "#{pane_id} #{pane_dead}",
            }, { deadline = screen_deadline })
            :await()
        if not state or state.exit_code ~= 0 then
            break
        end
        local present, dead = state.stdout:match("^(%%%d+) (%d)\n$")
        if present ~= id then
            result.pane = "closed"
        elseif screen and dead == "1" then
            result.pane = "retained"
            local sample = pane:capture({
                start_line = 0,
                end_line = 3,
                process = {
                    deadline = screen_deadline,
                    max_output_bytes = 1024,
                },
            }):await()
            result.screen = sample and sample.bytes
        end
    until result.pane or deadline(0) >= screen_deadline
    return result
end)

if not report then
    if problem and problem.code == "spawn_failed" then
        print("job could not start (" .. tostring(problem) .. ")")
        os.exit(125)
    end
    local message = "job runner failed"
    if problem and problem.code == "deadline_exceeded" then
        message = "completion wait timed out"
    elseif problem and problem.code == "launch_unknown" then
        message = "job startup unknown"
    end
    io.stderr:write(message, ": ", tostring(problem), "\n")
    os.exit(125)
end
if report.pane then
    print("pane " .. report.pane)
end
if report.kind == "exit" then
    print("job exited " .. report.number)
elseif report.kind == "signal" then
    print("job killed by signal " .. report.number)
else
    print("job exit unknown")
end
if report.screen then
    io.write("screen sample\n", report.screen)
else
    print("screen unavailable")
end
if report.kind == "exit" then
    os.exit(report.number)
elseif report.kind == "signal" then
    os.exit(128 + report.number)
end
os.exit(125)
