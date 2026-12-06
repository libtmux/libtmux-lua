local adapter = require("libtmux.runtime.luv")
---@diagnostic disable-next-line: different-requires
local uv = require("luv")

local function must(value, err)
    if err ~= nil then
        error(tostring(err), 0)
    end
    return value
end

local votes = { ... }
if #votes == 0 then
    votes = { "yes", "no", "yes" }
end
for _, vote in ipairs(votes) do
    if vote ~= "yes" and vote ~= "no" then
        io.stderr:write("usage: lua ", arg[0], " [yes|no ...]\n")
        os.exit(2)
    end
end

local counter = [[
$0 == "yes" { yes++ }
$0 == "no"  { no++ }
{ printf "yes=%d no=%d\n", yes, no; fflush() }
]]

local binary = os.getenv("TMUX_BIN")
must(adapter.run(function(runtime)
    local owned = must(runtime:start_server({ binary = binary }):await())
    local session = { name = "votes", argv = { "awk", counter } }
    local created = must(owned.server:new_session(session):await())
    local pane = created.pane
    local observation = must(owned.server:observe(created.session):await())
    local watch = must(observation:watch_pane(pane):await())

    for _, vote in ipairs(votes) do
        local deadline = uv.hrtime() / 1e6 + 5000
        local send = { process = { deadline = deadline } }
        must(pane:send_text(vote, send):await())
        must(pane:send_keys({ "Enter" }, send):await())

        -- A tally can span events, and the terminal also echoes the vote.
        local output = ""
        local tally
        repeat
            local event = must(watch:next({ deadline = deadline }):await())
            local bytes = assert(event.data)
            assert(#output + #bytes <= 256, "tally exceeded 256 bytes")
            output = output .. bytes
            tally = ("\n" .. output):match("\n(yes=%d+ no=%d+)\r?\n")
        until tally
        print(vote .. " -> " .. tally)
    end

    must(observation:close():await())
    must(owned:stop():await())
    return true
end))
