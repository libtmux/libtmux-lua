local luv = require("libtmux.runtime.luv")
local nvim = require("libtmux.runtime.nvim")

local editor = rawget(_G, "vim")
---@diagnostic disable-next-line: different-requires
local uv = editor and editor.uv or require("luv")
local default_tmux = editor and editor.fn.exepath("tmux") or "/usr/bin/tmux"
local binary = os.getenv("TMUX_BIN") or default_tmux
assert(binary ~= "", "put tmux on PATH or set TMUX_BIN")

local expression = ... or "19 + 23"
local left, right = expression:match("^(%d%d?%d?)%s*%+%s*(%d%d?%d?)$")
assert(left and right, "add two integers from 0 to 999, for example '19 + 23'")
local a, b = assert(tonumber(left)), assert(tonumber(right))
local question = ("%d + %d"):format(a, b)
local expected = tostring(a + b)

local calculator = [[
while read -r left plus right; do
    printf 'answer: %d\n' "$((left + right))"
done
]]

local function must(value, err)
    if err ~= nil then
        error(tostring(err), 0)
    end
    return value
end

local function read_answer(watch, deadline)
    local output = ""
    while true do
        local event, err = watch:next({ deadline = deadline }):await()
        assert(event, "calculator reply: " .. tostring(err))
        local bytes = assert(event.data)
        assert(#output + #bytes <= 256, "calculator output exceeded 256 bytes")
        output = output .. bytes
        local answer = ("\n" .. output):match("\nanswer: ([^\r\n]*)\r?\n")
        if answer then
            return answer
        end
    end
end

local function run(runtime)
    local owned = must(runtime:start_server({ binary = binary }):await())
    local argv = { "/bin/sh", "-c", calculator }
    local options = { name = "calculator", argv = argv }
    local created = must(owned.server:new_session(options):await())
    local pane = created.pane
    local observation = must(owned.server:observe(created.session):await())
    local watch = must(observation:watch_pane(pane):await())

    local deadline = uv.hrtime() / 1e6 + 5000
    local send = { process = { deadline = deadline } }
    must(pane:send_text(question, send):await())
    must(pane:send_keys({ "Enter" }, send):await())
    local answer = read_answer(watch, deadline)
    local mismatch = "expected %s, calculator replied %s"
    assert(answer == expected, mismatch:format(expected, answer))

    must(observation:close():await())
    must(owned:stop():await())
    return question .. " = " .. answer
end

if editor then
    local started, failure = nvim.start(run, function(answer, err)
        if err then
            editor.notify(tostring(err), editor.log.levels.ERROR)
        else
            print(answer)
        end
    end)
    assert(started, tostring(failure))
else
    print(must(luv.run(run)))
end
