-- Parse captured control bytes from one explicitly owned tmux server.
local test = require("luaunit")
local child = require("tests.support.child")
local fixture = require("tests.support.fixture")
local repo = require("support.repo")
local M = {}

local OUTPUT = repo.root .. "/tests/support/programs/output.lua"

function M.test_checkpoint_sees_output_already_buffered_by_the_child()
    local process = child.spawn({ "/bin/sh", "-c", "printf 'first\\nsecond\\n'" })
    test.assertTrue(process:wait(fixture.DEADLINE))
    test.assertEquals(process:output(), "first\nsecond\n")
    local function second(fresh)
        return fresh == "second\n"
    end
    test.assertTrue(process:expect(second, 0, #"first\n"), process:output())
    test.assertFalse(process:expect(second, 0))
    test.assertFalse(process:expect(function(fresh)
        return fresh:find("third\n", 1, true) ~= nil
    end, 0, 0))
end

local function contains(text, ...)
    for _, needle in ipairs({ ... }) do
        if not text:find(needle, 1, true) then
            return false
        end
    end
    return true
end

function M.test_live_guards_notifications_and_wait_continuation()
    fixture.with(function(f)
        local client = f:spawn({ "-C", "attach-session", "-t", "fixture" }, { stdin = "pipe" })
        local function command(value)
            local after = #client:output()
            client:write(value .. "\n")
            return after
        end
        local function respawn(label)
            local after = #client:output()
            f:run("respawn-pane", "-k", "-t", "fixture:0.0", fixture.lua(), OUTPUT, "bytes", label)
            return after
        end
        local function until_seen(after, ...)
            local needles = { ... }
            local seen = client:expect(function(fresh)
                return contains(fresh, unpack(needles))
            end, fixture.DEADLINE, after)
            test.assertTrue(seen, client:output())
        end
        local function boundary(marker)
            until_seen(command('display-message -p "' .. marker .. '"'), marker .. "\n%end ")
        end
        boundary("PARSER_READY")
        until_seen(
            command(
                'display-message -p "%%output %%0 body\\n%%begin 1 2 3\\n%%end 1 2 3\\nBODY_END"'
            ),
            "BODY_END\n%end "
        )
        until_seen(respawn("PLAIN"), "%output ", "DONE\n")
        until_seen(command("refresh-client -f pause-after=5"), "\n%end ")
        local after = respawn("EXTENDED")
        local function extended_done(output)
            return output:find("%%extended%-output [^\n]*DONE\n") ~= nil
        end
        -- The notification must be buffered before expect is called.
        local buffered = child.pump(function()
            return extended_done(client:output())
        end, fixture.DEADLINE)
        test.assertTrue(buffered, client:output())
        test.assertTrue(client:expect(extended_done, 0, after), client:output())
        -- An explicit pane target keeps job output routing stable across tmux versions.
        command('run-shell -t fixture:0.0 "printf PANE_ONLY"')
        boundary("WAIT_DONE")
        command("detach-client")
        test.assertTrue(client:wait(fixture.DEADLINE), client:output())
        test.assertEquals(client.code, 0)
        local result = child.run({ fixture.lua(), "tests/integration/control_parser.lua" }, {
            input = client:output(),
            cwd = repo.root,
            env = f.env,
            timeout = fixture.DEADLINE,
        })
        test.assertEquals(result.code, 0, result.stderr)
        test.assertStrContains(result.stdout, "control parser capture passed")
    end)
end

return M
