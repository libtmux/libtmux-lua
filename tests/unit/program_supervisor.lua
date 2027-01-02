local t = require("luaunit")
local supervisor = require("libtmux._internal.program_supervisor")

local M = {}

function M.test_grant_parser_handles_split_header_payload_and_trailing_commands()
    local received = {}
    local parse = supervisor._grant_parser(function(payload)
        received[#received + 1] = payload
        return true
    end)
    local payload = "FOO=bar\000BAZ=1\000"
    local frame = ("S%07d"):format(#payload) .. payload .. "X"
    t.assertEquals(parse(frame:sub(1, 3)), "")
    t.assertEquals(parse(frame:sub(4, 10)), "")
    t.assertEquals(received, {})
    t.assertEquals(parse(frame:sub(11)), "X")
    t.assertEquals(received, { payload })
end

function M.test_grant_parser_accepts_empty_payload_with_trailing_byte()
    local received
    local parse = supervisor._grant_parser(function(payload)
        received = payload
        return true
    end)
    t.assertEquals(parse("S0000000A"), "A")
    t.assertEquals(received, "")
end

function M.test_grant_parser_rejects_bad_prefix_length_and_callback_refusal()
    local called = false
    local function record()
        called = true
        return true
    end
    t.assertNil(supervisor._grant_parser(record)("Z0000000"))
    t.assertNil(supervisor._grant_parser(record)("S000000x"))
    t.assertNil(supervisor._grant_parser(record)("S1048577"))
    t.assertFalse(called)

    local refusing = supervisor._grant_parser(function()
        return false
    end)
    t.assertNil(refusing("S0000002ab"))
end

return M
