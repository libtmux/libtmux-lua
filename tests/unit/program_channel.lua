local t = require("luaunit")
local channel = require("libtmux._internal.program_channel")

local function fake_uv(random_bytes)
    local listeners = {}
    local uv = { listeners = listeners }
    function uv.random(n)
        return random_bytes:sub(1, n)
    end
    function uv.fs_mkdtemp()
        return "/tmp/libtmux-test-chan"
    end
    function uv.fs_rmdir()
        return true
    end
    function uv.new_pipe()
        local pipe = { closed = false }
        function pipe:bind(path)
            self.path = path
            return true
        end
        function pipe:listen(_, on_connect)
            self.on_connect = on_connect
            listeners[self.path] = self
            return true
        end
        function pipe:accept(peer)
            self.accepted = peer
            return true
        end
        function pipe:read_start(cb)
            self.on_read = cb
            return true
        end
        function pipe.write(_, _, cb)
            if cb then
                cb()
            end
            return true
        end
        function pipe:is_closing()
            return self.closed
        end
        function pipe:close(cb)
            self.closed = true
            if cb then
                cb()
            end
        end
        return pipe
    end
    return uv
end

local function make_channel(limit, max_budget)
    local random_bytes = string.rep(string.char(170), 16)
        .. string.rep(string.char(187), 16)
        .. string.rep(string.char(204), 16)
    local uv = fake_uv(random_bytes)
    local used = 0
    local budget = {}
    function budget.retain(_, bytes)
        if used + bytes > (max_budget or math.huge) then
            return false
        end
        used = used + bytes
        return true
    end
    function budget.release(_, bytes)
        used = used - bytes
    end
    local lease = {}
    function lease._budget()
        return budget
    end
    function lease.close()
        return {
            await = function()
                return true
            end,
        }
    end
    local rt = {
        _driver = { uv = uv },
        _resource = function()
            return lease
        end,
    }
    local ch = assert(channel.open(rt, limit or 1024))
    return ch, uv
end

local M = {}

function M.test_status_line_accepts_valid_transitions_and_rejects_bad_frames()
    local ch = make_channel()
    ch:_status_line("hello " .. ch.token .. " 4242 tree")
    t.assertEquals(ch.pid, "4242")
    t.assertEquals(ch.scope, "tree")
    t.assertFalse(ch.status_ended == true)

    ch.granted = true
    ch:_status_line("started")
    t.assertTrue(ch.started)

    ch:_status_line("cleanup_failed ETIMEDOUT")
    t.assertEquals(ch.cleanup_error.code, "cleanup_failed")

    ch:_status_line("exit 0")
    t.assertEquals(ch.result, { kind = "exit", exit_code = 0 })

    -- Unexpected extra frame after result ends the status stream.
    ch:_status_line("exit 7")
    t.assertTrue(ch.status_ended)
end

function M.test_status_line_validates_token_scope_spawn_and_ranges()
    local bad_token = make_channel()
    bad_token:_status_line("hello " .. string.rep("00", 16) .. " 99 tree")
    t.assertTrue(bad_token.status_ended)
    t.assertEquals(bad_token.start_error.code, "program_unknown")

    local bad_scope = make_channel()
    bad_scope:_status_line("hello " .. bad_scope.token .. " 99 orphan")
    t.assertTrue(bad_scope.status_ended)

    local spawn = make_channel()
    spawn:_status_line("hello " .. spawn.token .. " 99 direct")
    spawn.granted = true
    spawn:_status_line("spawn_failed ENOENT")
    t.assertTrue(spawn.spawn_failed)
    t.assertEquals(spawn.start_error.code, "spawn_failed")
    t.assertEquals(spawn.start_error.message, "ENOENT")
    t.assertTrue(spawn.status_ended)

    local bad_exit = make_channel()
    bad_exit:_status_line("hello " .. bad_exit.token .. " 99 direct")
    bad_exit.granted = true
    bad_exit:_status_line("started")
    bad_exit:_status_line("exit 256")
    t.assertNil(bad_exit.result)
    t.assertTrue(bad_exit.status_ended)

    local ok_sig = make_channel()
    ok_sig:_status_line("hello " .. ok_sig.token .. " 99 direct")
    ok_sig.granted = true
    ok_sig:_status_line("started")
    ok_sig:_status_line("signal 127")
    t.assertEquals(ok_sig.result, { kind = "signal", signal = 127 })

    local bad_sig = make_channel()
    bad_sig:_status_line("hello " .. bad_sig.token .. " 99 direct")
    bad_sig.granted = true
    bad_sig:_status_line("started")
    bad_sig:_status_line("signal 0")
    t.assertNil(bad_sig.result)
    t.assertTrue(bad_sig.status_ended)
end

function M.test_raw_handles_split_fence_bytes_and_ignores_trailing_data()
    local ch = make_channel(1024)
    local payload = "a\000\128\255漢b" .. ch.fence .. "after-fence"
    for i = 1, #payload do
        ch:_raw(payload:sub(i, i))
    end
    local out = ch:output_result()
    t.assertEquals(out.bytes, "a\000\128\255漢b")
    t.assertTrue(out.complete)
    t.assertFalse(out.truncated)
    t.assertEquals(out.dropped_bytes, 0)
    t.assertNil(out.error)
end

function M.test_raw_reports_truncation_budget_loss_and_missing_fence()
    local capped = make_channel(5)
    capped:_raw("12345678" .. capped.fence)
    local out = capped:output_result()
    t.assertEquals(out.bytes, "12345")
    t.assertFalse(out.complete)
    t.assertTrue(out.truncated)
    t.assertEquals(out.dropped_bytes, 3)
    t.assertNil(out.error)

    local tight = make_channel(1024, 34)
    tight:_retain("ab")
    tight:_retain("cdef")
    tight:_raw(tight.fence)
    local lost = tight:output_result()
    t.assertEquals(lost.bytes, "ab")
    t.assertFalse(lost.complete)
    t.assertTrue(lost.truncated)
    t.assertEquals(lost.dropped_bytes, 4)

    local gap = make_channel(1024)
    gap:_raw("partial")
    gap:_end_output("closed early")
    local incomplete = gap:output_result()
    t.assertEquals(incomplete.bytes, "partial")
    t.assertFalse(incomplete.complete)
    t.assertEquals(assert(incomplete.error).code, "output_gap")
end

function M.test_listen_enforces_output_token_frame_limit_and_hands_off_raw()
    local ch, uv = make_channel(1024)
    local listener = uv.listeners[ch.output_path]
    listener.on_connect(nil)
    listener.accepted.on_read(nil, "output wrong\n")
    t.assertFalse(ch.output_ready == true)
    t.assertTrue(ch.output_ended)

    local over, uv2 = make_channel(1024)
    local l2 = uv2.listeners[over.output_path]
    l2.on_connect(nil)
    l2.accepted.on_read(nil, string.rep("x", 129))
    t.assertTrue(over.output_ended)
    t.assertEquals(over.output_cause, "program frame exceeds its byte limit")

    local good, uv3 = make_channel(1024)
    local l3 = uv3.listeners[good.output_path]
    l3.on_connect(nil)
    l3.accepted.on_read(nil, "output " .. good.output_token .. "\nhello" .. good.fence)
    t.assertTrue(good.output_ready)
    local out = good:output_result()
    t.assertEquals(out.bytes, "hello")
    t.assertTrue(out.complete)
end

return M
