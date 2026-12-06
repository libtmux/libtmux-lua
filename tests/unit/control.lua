local t = require("luaunit")
local runtimes = require("libtmux._internal.runtime")
local drivers = require("tests.support.runtime_driver")
local identity = require("libtmux._internal.identity")
local available, control = pcall(require, "libtmux._internal.control")
local M = {}

local function fixture(body, options, public_observation, refuse_fence)
    t.assertTrue(available, "observation control connection is missing")
    local driver, uv = drivers.new(), { pipes = {}, lines = {}, replies = {}, number = 1 }
    local rt = runtimes.new(driver, options)
    driver.uv = uv
    local bound = {
        token = assert(identity.generation({
            pid = "123",
            started = "100",
            version = "3.7c",
            socket = "/owned/socket",
        })),
    }
    function bound:generation()
        return self.token
    end
    function bound.evidence()
        return { pid = "123", started = "100", version = "3.7c", socket = "/owned/socket" }
    end
    function bound._client(_, open, close)
        return rt:_operation(function(runtime, operation)
            local lease = assert(runtime:_resource(close))
            bound.lease = lease
            return open(
                runtime,
                { binary = "/tmux", socket = "/owned/pin", no_start = true },
                lease,
                operation
            )
        end)
    end
    function uv:reply(data)
        self.number = self.number + 1
        local tuple = "1 " .. self.number .. " 1"
        self.pipes[2].read(nil, "%begin " .. tuple .. "\n" .. data .. "%end " .. tuple .. "\n")
    end
    function uv.new_pipe()
        local pipe = {}
        uv.pipes[#uv.pipes + 1] = pipe
        function pipe:read_start(fn)
            self.read = fn
            return true
        end
        function pipe.write(_, data, done)
            uv.lines[#uv.lines + 1] = data
            local decoded = data:gsub("\\([0-7][0-7][0-7])", function(octal)
                return string.char(tonumber(octal, 8))
            end)
            driver.defer(function()
                done()
                local value
                if decoded:find("list-panes", 1, true) then
                    value = "LQ1\r$a;%0;@0;.\n"
                elseif decoded:find("display-message", 1, true) then
                    value = "LQ1\r$a;123;100;3.7c;/owned/socket;.\n"
                else
                    value = ""
                end
                if uv.hold then
                    uv.replies[#uv.replies + 1] = value
                else
                    uv:reply(value)
                end
            end)
            return true
        end
        function pipe:close(done)
            if self == uv.pipes[1] and not uv.ended then
                uv.ended = true
                driver.defer(function()
                    uv.pipes[2].read(nil, nil)
                    uv.pipes[3].read(nil, nil)
                    uv.exit(0, 0)
                end)
            end
            driver.defer(done)
        end
        return pipe
    end
    function uv.spawn(_, spec, exited)
        uv.spawns = (uv.spawns or 0) + 1
        uv.exit, uv.spawn_args = exited, spec.args
        local child = {}
        function child.close(_, done)
            driver.defer(done)
        end
        function child.kill()
            return true
        end
        driver.defer(function()
            if refuse_fence then
                for _, word in ipairs(uv.spawn_args) do
                    if word:match("^libtmux%-version%-%x+%-$") then
                        uv.pipes[2].read(
                            nil,
                            "%begin 1 1 0\nunknown command: " .. word .. "\n%error 1 1 0\n"
                        )
                    end
                end
                uv.pipes[2].read(nil, nil)
                uv.pipes[3].read(nil, nil)
                uv.exit(1, 0)
                return
            end
            -- The fence answers with its own empty block, then attach-session with another.
            uv.pipes[2].read(
                nil,
                "%begin 1 1 0\n%end 1 1 0\n%begin 1 1 0\n%end 1 1 0\n%session-changed $0 fixture\n"
            )
        end)
        return child, 123
    end
    local f = { runtime = rt, driver = driver, uv = uv, bound = bound }
    f.root = rt:start(function(runtime)
        if public_observation then
            local entities = require("libtmux._internal.entity")
            local observation = require("libtmux._internal.observation")
            local state = { runtime = runtime, bound = bound, version = "3.7c" }
            local session = assert(entities.from_reference(state, {
                kind = "session",
                id = "$0",
                generation = bound.token,
            }))
            f.state, f.session = state, session
            f.pane = assert(entities.from_reference(state, {
                kind = "pane",
                id = "%0",
                generation = bound.token,
            }))
            f.observer = assert(observation.open(state, session):await())
        elseif refuse_fence then
            f.connection, f.open_error = control.open(runtime, bound, { session_id = "$0" }):await()
        else
            f.connection = assert(control.open(runtime, bound, { session_id = "$0" }):await())
        end
        return body(f)
    end)
    driver:drain()
    return f
end

function M.test_attachment_is_fenced_on_the_checked_daemon_and_runs_no_display_message()
    local f = fixture(function() end)
    local args = f.uv.spawn_args
    local at = 1
    while args[at] ~= "-C" do
        at = at + 1
    end
    t.assertEquals(args[at + 1], "if-shell")
    t.assertEquals(args[at + 2], "-F")
    t.assertEquals(
        args[at + 3],
        "#{&&:#{==:#{pid},123},#{&&:#{==:#{start_time},100},#{==:#{version},3.7c}}}"
    )
    t.assertEquals(args[at + 4], "")
    t.assertNotNil(args[at + 5]:match("^libtmux%-version%-%x+%-$"))
    t.assertEquals(args[at + 6], ";")
    t.assertEquals(args[at + 7], "attach-session")
    for _, line in ipairs(f.uv.lines) do
        t.assertNil(line:find("display%-message"))
    end
end

function M.test_refused_fence_reports_a_replaced_daemon_without_attaching()
    local f = fixture(function() end, nil, false, true)
    t.assertNil(f.connection)
    t.assertEquals(assert(f.open_error).code, "stale_generation")
    t.assertEquals(f.open_error.effect, "not_sent")
    t.assertEquals(#f.uv.lines, 0)
end

function M.test_readiness_covers_requested_pane_and_bytes_arrive_without_process_slots()
    local f = fixture(function(state)
        local watch = assert(state.connection:watch_pane("%0"):await())
        state.driver.defer(function()
            state.uv.pipes[2].read(nil, "%output %0 raw\\000\\377\n")
        end)
        local event = assert(watch:next():await())
        t.assertEquals(event.kind, "output")
        t.assertEquals(event.pane, "%0")
        t.assertEquals(event.data, "raw\000\255")
        t.assertEquals(state.runtime:stats().active, 0)
        t.assertEquals(state.connection:coverage().panes, { "%0" })
        watch:close():await()
        t.assertNil(watch:next():await())
    end)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertTrue(f.root:is_retired())
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_cancelled_written_barrier_keeps_fifo_tombstone_for_next_caller()
    local f = fixture(function(state)
        state.uv.hold = true
        state.first = state.connection:watch_pane("%0")
        state.second = state.connection:watch_pane("%999")
        state.first:await()
    end)
    t.assertEquals(#f.uv.replies, 2)
    f.first:cancel()
    f.driver:drain()
    local _, cancelled = f.first:result()
    t.assertEquals(assert(cancelled).effect, "unknown")
    t.assertFalse(f.second:is_settled())
    f.uv:reply(table.remove(f.uv.replies, 1))
    f.driver:drain()
    t.assertFalse(f.second:is_settled())
    f.uv:reply(table.remove(f.uv.replies, 1))
    f.driver:drain()
    local _, err = f.second:result()
    t.assertEquals(assert(err).code, "uncovered_pane")
    t.assertTrue(f.root:is_retired())
end

function M.test_slow_watch_overflow_is_visible_and_does_not_block_other_watch()
    local f = fixture(function(state)
        local slow = assert(state.connection:watch_pane("%0", { max_bytes = 100 }):await())
        local fast = assert(state.connection:watch_pane("%0"):await())
        local pending = fast:next()
        state.driver.defer(function()
            state.uv.pipes[2].read(nil, "%output %0 " .. string.rep("x", 128) .. "\n")
        end)
        t.assertEquals(assert(pending:await()).data, string.rep("x", 128))
        local value, err = slow:next():await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "observation_gap")
        t.assertEquals(assert(err).partial.dropped_bytes, 128)
    end)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertTrue(f.root:is_retired())
end

function M.test_only_one_pending_next_and_cancellation_detaches_without_closing_watch()
    local f = fixture(function(state)
        local watch = assert(state.connection:watch_pane("%0"):await())
        local pending = watch:next()
        local value, err = watch:next():await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "concurrent_read")
        pending:cancel()
        state.driver.defer(function()
            state.uv.pipes[2].read(nil, "%extended-output %0 4 future : ok\n")
        end)
        local event = assert(watch:next():await())
        t.assertEquals(event.data, "ok")
        t.assertEquals(event.age, "4")
        t.assertEquals(event.metadata, "future")
    end)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertTrue(f.root:is_retired())
end

function M.test_pending_raw_read_keeps_late_events_for_the_next_read()
    for _, arrival in ipairs({ 4, 5, 6 }) do
        local f = fixture(function(state)
            local watch = assert(state.observer:watch_pane(state.pane):await())
            state.pending = watch:next({ deadline = 5 })
            local event, err = state.pending:await()
            if arrival >= 5 then
                t.assertNil(event, "a pending read consumed data at or after its deadline")
                t.assertEquals(assert(err).code, "deadline_exceeded")
                t.assertEquals(err.operation, "watch.next")
                t.assertEquals(err.effect, "not_sent")
                event = assert(watch:next():await())
            else
                t.assertNil(err)
            end
            t.assertEquals(assert(event).data, "first")
            t.assertEquals(assert(watch:next():await()).data, "second")
        end, nil, true)
        t.assertFalse(assert(f.pending):is_settled())
        -- Process output before the host delivers the due timer.
        f.driver.time = arrival
        f.uv.pipes[2].read(nil, "%output %0 first\n%output %0 second\n")
        f.driver:drain()
        f.driver:advance(10)
        local _, err = f.root:result()
        t.assertNil(err, tostring(err))
        t.assertTrue(f.root:is_retired())
        t.assertEquals(f.runtime:stats().bytes, 0)
    end
end

function M.test_pending_raw_read_expires_before_late_output_overflows_the_watch()
    local f = fixture(function(state)
        local watch = assert(state.observer:watch_pane(state.pane, { max_bytes = 1 }):await())
        state.pending = watch:next({ timeout = 5 })
        local event, err = state.pending:await()
        t.assertNil(event)
        t.assertEquals(assert(err).code, "deadline_exceeded")
        event, err = watch:next():await()
        t.assertNil(event)
        t.assertEquals(assert(err).code, "observation_gap")
        t.assertEquals(err.partial.dropped_events, 1)
    end, nil, true)
    t.assertFalse(assert(f.pending):is_settled())
    f.driver.time = 5
    f.uv.pipes[2].read(nil, "%output %0 late\n")
    f.driver:drain()
    local _, err = f.root:result()
    t.assertNil(err, tostring(err))
    t.assertTrue(f.root:is_retired())
    t.assertEquals(f.runtime:stats().bytes, 0)
end

local function watch_lines(state, options)
    t.assertNotNil(state.observer.watch_pane_lines, "public pane line watch is missing")
    return assert(state.observer:watch_pane_lines(state.pane, options):await())
end

function M.test_pane_lines_span_events_and_leave_the_raw_watch_in_order()
    local f = fixture(function(state)
        local raw = assert(state.observer:watch_pane(state.pane):await())
        local lines = watch_lines(state, { max_line_bytes = 24 })
        local read = lines:next({ prefix = "result=", timeout = 100 })
        state.uv.pipes[2].read(
            nil,
            "%output %0 request\\015\\012working\\012result=\\303\n"
                .. "%output %1 result=other\\012\n"
                .. "%extended-output %0 4 future : \\251\\015\\012next\\015row\\012\\012\n"
        )
        t.assertEquals(assert(read:await()), "result=\195\169")
        t.assertEquals(assert(lines:next():await()), "next\rrow")
        t.assertEquals(assert(lines:next():await()), "")
        local first, second = assert(raw:next():await()), assert(raw:next():await())
        t.assertEquals(first.data, "request\r\nworking\nresult=\195")
        t.assertEquals(second.data, "\169\r\nnext\rrow\n\n")
        t.assertTrue(first.sequence < second.sequence)
    end, { max_logical = 1 }, true)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_deadline_spans_chatter_and_retains_a_partial_reply()
    local f = fixture(function(state)
        local lines = watch_lines(state)
        state.read = lines:next({ prefix = "result=", timeout = 40 })
        local value, err = state.read:await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "deadline_exceeded")
        state.retry = lines:next({ prefix = "result=", deadline = 60 })
        t.assertEquals(assert(state.retry:await()), "result=\195\169")
    end, nil, true)
    t.assertNotNil(f.read, tostring(select(2, f.root:result())))
    for _ = 1, 3 do
        f.driver:advance(10)
        f.uv.pipes[2].read(nil, "%output %0 still working\\012\n")
        f.driver:drain()
        t.assertFalse(f.read:is_settled())
    end
    f.uv.pipes[2].read(nil, "%output %0 result=\\303\n")
    f.driver:advance(10)
    t.assertTrue(f.read:is_settled())
    t.assertFalse(assert(f.retry):is_settled())
    f.uv.pipes[2].read(nil, "%output %0 \\251\\015\\012\n")
    f.driver:drain()
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_completed_after_deadline_is_available_to_a_retry()
    local f = fixture(function(state)
        local lines = watch_lines(state)
        state.read = lines:next({ deadline = 5 })
        local value, err = state.read:await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "deadline_exceeded")
        t.assertEquals(assert(lines:next():await()), "late")
    end, nil, true)
    t.assertFalse(assert(f.read):is_settled())
    -- The pipe callback runs before the ready timer callback.
    f.driver.time = 5
    f.uv.pipes[2].read(nil, "%output %0 late\\012\n")
    f.driver:drain()
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_read_checks_deadline_before_installing_a_waiter()
    local f = fixture(function(state)
        local lines = watch_lines(state)
        local read = lines:next({ timeout = 5 })
        -- Dispatch starts this read before the host fires its due timer.
        state.driver.time = 5
        local value, err = read:await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "deadline_exceeded")
        state.uv.pipes[2].read(nil, "%output %0 next\\012\n")
        t.assertEquals(assert(lines:next():await()), "next")
    end, nil, true)
    t.assertTrue(f.root:is_retired(), "expired line read installed a waiter")
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_already_queued_at_expiry_remains_available_to_retry()
    local f = fixture(function(state)
        local lines = watch_lines(state)
        state.uv.pipes[2].read(nil, "%output %0 result=42\\012\n")
        local read = lines:next({ prefix = "result=", deadline = 5 })
        state.driver.time = 5
        local value, err = read:await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "deadline_exceeded")
        t.assertEquals(assert(lines:next():await()), "result=42")
    end, { dispatch_budget = 1 }, true)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_waiter_checks_expiry_after_one_dispatch_turn()
    local f = fixture(function(state)
        local lines = watch_lines(state)
        t.assertEquals(assert(lines:next():await()), "warmup")
        state.read = lines:next({ prefix = "result=", deadline = 5 })
        local value, err = state.read:await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "deadline_exceeded")
        t.assertEquals(assert(lines:next():await()), "result=42")
    end, { dispatch_budget = 1 }, true)
    f.uv.pipes[2].read(nil, "%output %0 warmup\\012result=42\\012\n")
    t.assertTrue(f.driver:step())
    t.assertTrue(f.driver:step())
    t.assertFalse(assert(f.read):is_settled())
    t.assertTrue(f.driver:step()) -- The read starts and queues its scan.
    f.driver.time = 5 -- The host has not dispatched the timer yet.
    f.driver:drain()
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_cancellation_leaves_the_partial_and_next_line_available()
    local f = fixture(function(state)
        local lines = watch_lines(state)
        local pending = lines:next()
        local value, err = lines:next():await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "concurrent_read")

        state.uv.pipes[2].read(nil, "%output %0 fir\n")
        t.assertTrue(pending:cancel())
        value, err = pending:await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "cancelled")
        state.uv.pipes[2].read(nil, "%output %0 st\\012second\\012\n")
        t.assertEquals(assert(lines:next():await()), "first")
        t.assertEquals(assert(lines:next():await()), "second")
        local ending = lines:next()
        assert(lines:close():await())
        value, err = ending:await()
        t.assertNil(value)
        t.assertNil(err)
    end, nil, true)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_overflow_closes_only_its_own_watch()
    local f = fixture(function(state)
        local raw = assert(state.observer:watch_pane(state.pane):await())
        local lines = watch_lines(state, { max_line_bytes = 4 })
        local read = lines:next()
        state.uv.pipes[2].read(nil, "%output %0 1234\n")
        state.uv.pipes[2].read(nil, "%output %0 5\\012\n")
        local value, err = read:await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "observation_gap")
        value, err = lines:next():await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "observation_gap")
        t.assertEquals(assert(raw:next():await()).data, "1234")
        t.assertEquals(assert(raw:next():await()).data, "5\n")
    end, nil, true)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_watch_yields_before_joining_a_configured_long_line()
    local part = ("x"):rep(20 * 1024)
    local f = fixture(function(state)
        local lines = watch_lines(state, { max_line_bytes = 96 * 1024 })
        state.read = lines:next({ prefix = "result=", timeout = 100 })
        local line = assert(state.read:await())
        t.assertTrue(line == "result=" .. part:rep(4), "long reply changed during framing")
    end, { dispatch_budget = 1 }, true)
    t.assertNotNil(f.read, tostring(select(2, f.root:result())))
    f.uv.pipes[2].read(nil, "%output %0 result=" .. part .. "\n")
    f.uv.pipes[2].read(nil, "%output %0 " .. part .. "\n")
    f.uv.pipes[2].read(nil, "%output %0 " .. part:rep(2) .. "\\012\n")

    local callback_ran
    f.driver.defer(function()
        callback_ran = true
    end)
    t.assertTrue(f.driver:step())
    t.assertFalse(f.read:is_settled(), "one slice joined a long line after framing its partials")
    t.assertTrue(f.driver:step())
    t.assertTrue(callback_ran)
    f.driver:drain()
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_buffer_bounds_complete_lines_and_unterminated_bytes()
    local f = fixture(function(state)
        local queued = watch_lines(state, { max_lines = 1 })
        local partial = watch_lines(state, { max_bytes = 80 })
        state.uv.pipes[2].read(nil, "%output %0 a\\012b\\012\n")
        local value, err = queued:next():await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "observation_gap")
        t.assertEquals(err.partial.dropped_lines, 2)
        t.assertEquals(assert(partial:next():await()), "a")
        t.assertEquals(assert(partial:next():await()), "b")
        state.uv.pipes[2].read(nil, "%output %0 " .. string.rep("x", 81) .. "\n")
        value, err = partial:next():await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "observation_gap")
        t.assertEquals(err.partial.dropped_bytes, 81)
    end, nil, true)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_gap_discards_the_unterminated_suffix()
    local f = fixture(function(state)
        local lines = watch_lines(state)
        local read = lines:next()
        state.uv.pipes[2].read(nil, "%output %0 old:\n%pause %0\n")
        local value, err = read:await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "observation_gap")
        local reopened = watch_lines(state)
        state.uv.pipes[2].read(nil, "%output %0 fresh\\012\n")
        t.assertEquals(assert(reopened:next():await()), "fresh")
    end, nil, true)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_framing_yields_during_one_noisy_output_event()
    local f = fixture(function(state)
        local lines = watch_lines(state)
        state.read = lines:next({ prefix = "result=", timeout = 100 })
        t.assertEquals(assert(state.read:await()), "result=42")
    end, { dispatch_budget = 1 }, true)
    f.uv.pipes[2].read(nil, "%output %0 " .. ("working\\012"):rep(512) .. "result=42\\012\n")
    t.assertFalse(f.read:is_settled(), "the pipe callback processed the entire output event")
    local callback_ran
    f.driver.defer(function()
        callback_ran = true
    end)
    t.assertTrue(f.driver:step())
    t.assertFalse(f.read:is_settled(), "one dispatch framed the entire output event")
    t.assertTrue(f.driver:step())
    t.assertTrue(callback_ran)
    f.driver:drain()
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_pane_line_prefix_scan_yields_and_can_be_cancelled()
    local f = fixture(function(state)
        state.lines = watch_lines(state)
        state.hold = state.runtime:_logical_request({
            start = function(_, retire)
                return function()
                    retire()
                end
            end,
        })
        state.hold:await()
    end, { dispatch_budget = 1 }, true)
    f.uv.pipes[2].read(
        nil,
        "%output %0 " .. ("working\\012"):rep(512) .. "result=42\\012following\\012\n"
    )
    f.driver:drain()
    local first = f.lines:next({ prefix = "result=", timeout = 100 })
    local callback_ran
    f.driver.defer(function()
        callback_ran = true
    end)
    t.assertTrue(f.driver:step())
    t.assertFalse(first:is_settled(), "one dispatch scanned all buffered lines")
    t.assertTrue(f.driver:step())
    t.assertTrue(callback_ran)
    t.assertTrue(f.driver:step())
    t.assertFalse(first:is_settled(), "one scan slice consumed all buffered lines")
    t.assertTrue(first:cancel())
    local retry = f.lines:next({ prefix = "result=", timeout = 100 })
    f.driver:drain()
    t.assertEquals(assert(retry:result()), "result=42")
    local following = f.lines:next()
    f.driver:drain()
    t.assertEquals(assert(following:result()), "following")
    f.hold:cancel()
    f.driver:drain()
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_live_opaque_results_keep_their_closed_state_after_collection()
    local function returned()
        local f = fixture(function(state)
            return {
                connection = state.connection,
                watch = assert(state.connection:watch_pane("%0"):await()),
            }
        end)
        return assert(f.root:result())
    end
    local value = returned()
    collectgarbage("collect")
    collectgarbage("collect")
    local coverage, err = value.connection:coverage()
    t.assertNil(coverage)
    t.assertEquals(assert(err).code, "observation_gap")
    t.assertTrue(value.connection:close():is_retired())
    t.assertEquals(type(value.watch.next), "function")
end

function M.test_protocol_failure_fails_pending_callers_and_retires_all_owned_bytes()
    local f = fixture(function(state)
        local watch = assert(state.connection:watch_pane("%0"):await())
        state.pending = watch:next()
        state.pending:await()
    end)
    f.uv.pipes[2].read(nil, "%end 99 99 99\n")
    f.driver:drain()
    local _, err = f.pending:result()
    t.assertEquals(assert(err).code, "protocol_error")
    t.assertTrue(f.root:is_retired())
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_typed_native_subscription_keeps_context_and_unregisters_on_close()
    local f = fixture(function(state)
        t.assertEquals(
            type(state.connection.subscribe_format),
            "function",
            "typed format subscription is missing"
        )
        local before = #state.uv.lines
        local invalid, err = state.connection:subscribe_format("%0", { "title;#{pid}" }):await()
        t.assertNil(invalid)
        t.assertEquals(assert(err).code, "unknown_field")
        t.assertEquals(#state.uv.lines, before)
        local watch = assert(state.connection:subscribe_format("%0", { "title", "dead" }):await())
        state.driver.defer(function()
            state.uv.pipes[2].read(
                nil,
                "%subscription-changed libtmux_1 $0 @0 0 %0 : LQ1\r$a;title\\;raw;0;.\n"
            )
        end)
        local event = assert(watch:next():await())
        t.assertEquals(event.kind, "format")
        t.assertEquals(event.pane, "%0")
        t.assertEquals(event.session_id, "$0")
        t.assertEquals(event.window_id, "@0")
        t.assertEquals(event.index, 0)
        t.assertEquals(event.value, { title = "title;raw", dead = false })
        before = #state.uv.lines
        assert(watch:close():await())
        t.assertEquals(#state.uv.lines, before + 1)
    end)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertTrue(f.root:is_retired())
end

function M.test_topology_change_invalidates_reported_coverage_until_a_new_barrier()
    local f = fixture(function(state)
        local watch = assert(state.connection:watch_pane("%0"):await())
        state.uv.pipes[2].read(nil, "%layout-change @1 new-layout old-layout *\n")
        local value, err = watch:next():await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "observation_gap")
        t.assertStrContains(assert(err).message, "open a new watch")
        value, err = state.connection:coverage()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "observation_gap")
        assert(state.connection:watch_pane("%0"):await())
        t.assertTrue(state.connection:coverage().ready)
    end)
    local _, err = f.root:result()
    t.assertNil(err)
end

function M.test_queued_subscription_projection_is_charged_before_any_deferred_io()
    local f = fixture(function(state)
        local before = state.runtime:stats().resource_bytes
        local lines = #state.uv.lines
        local request = state.connection:subscribe_format("%0", { "title", "dead" })
        t.assertTrue(state.runtime:stats().resource_bytes > before)
        t.assertEquals(#state.uv.lines, lines)
        request:cancel()
    end)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertTrue(f.root:is_retired())
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_public_subscription_names_require_bytes_before_any_deferred_io()
    local f = fixture(function(state)
        local runtime = state.runtime
        local previous_limit = runtime._limits.max_bytes
        local before, lines = runtime:stats().bytes, #state.uv.lines
        local names = { "title", "dead" }
        local cost = 32 + 8 + #names[1] + 8 + #names[2]
        runtime._limits.max_bytes = before + cost - 1
        local request = state.observer:subscribe_format(state.pane, names)
        local settled = request:is_settled()
        runtime._limits.max_bytes = previous_limit
        t.assertTrue(settled, "queued field names must be admitted before deferred native work")
        local value, err = request:await()
        t.assertNil(value)
        t.assertEquals(assert(err).code, "queue_full")
        t.assertEquals(err.effect, "not_sent")
        t.assertEquals(#state.uv.lines, lines)
        t.assertTrue(request:is_retired())
        t.assertTrue(state.observer:close():await())
    end, nil, true)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertTrue(f.root:is_retired())
    t.assertEquals(f.runtime:stats().bytes, 0)
    t.assertEquals(f.runtime:stats().resources, 0)
end

function M.test_public_acquisition_rejects_a_failed_shared_connection()
    local f = fixture(function(state)
        local observation = require("libtmux._internal.observation")
        local watch = assert(state.observer:watch_pane(state.pane):await())
        local pending = watch:next()
        state.driver.defer(function()
            state.uv.pipes[2].read(nil, nil)
        end)
        local event, loss = pending:await()
        t.assertNil(event)
        t.assertEquals(assert(loss).code, "connection_lost")
        local acquired, err = observation.open(state.state, state.session):await()
        t.assertNil(acquired, "failed shared connection published a new observation")
        t.assertIs(err, loss)
        local next_event, next_error = watch:next():await()
        t.assertNil(next_event)
        t.assertIs(next_error, loss)
        t.assertEquals(state.uv.spawns, 1)
        assert(state.observer:close():await())
    end, nil, true)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertTrue(f.root:is_retired())
    t.assertEquals(f.runtime:stats().resources, 0)
    t.assertEquals(f.runtime:stats().bytes, 0)
end

function M.test_idle_public_watch_close_does_not_require_a_free_read_slot()
    local f = fixture(function(state)
        local idle = assert(state.observer:watch_pane(state.pane):await())
        local busy = assert(state.observer:watch_pane(state.pane):await())
        local pending = busy:next()
        local closed, err = idle:close():await()
        t.assertTrue(closed, tostring(err))
        t.assertFalse(pending:is_settled(), "closing an idle watch canceled another watch's read")
        pending:cancel()
        local event, cancelled = pending:await()
        t.assertNil(event)
        t.assertEquals(assert(cancelled).code, "cancelled")
        assert(busy:close():await())
        assert(state.observer:close():await())
    end, { max_logical = 1 }, true)
    local _, err = f.root:result()
    t.assertNil(err)
    t.assertTrue(f.root:is_retired())
    t.assertTrue(f.uv.ended)
    local stats = f.runtime:stats()
    t.assertEquals(stats.resources, 0)
    t.assertEquals(stats.resources_failed, 0)
    t.assertEquals(stats.logical, 0)
    t.assertEquals(stats.bytes, 0)
end

function M.test_malformed_coverage_response_fails_the_connection_and_other_waiters()
    local f = fixture(function(state)
        local watch = assert(state.connection:watch_pane("%0"):await())
        state.uv.hold = true
        state.opening = state.connection:watch_pane("%0")
        state.pending = watch:next()
        state.pending:await()
    end)
    f.uv:reply("not an encoded metadata row\n")
    f.driver:drain()
    local _, err = f.pending:result()
    t.assertNotNil(err)
    t.assertEquals(assert(err).code, "protocol_error")
    t.assertTrue(f.root:is_retired())
    t.assertEquals(f.runtime:stats().resource_bytes, 0)
end

function M.test_parent_endpoint_lease_teardown_reports_a_gap_to_pending_watch()
    local f = fixture(function(state)
        local watch = assert(state.connection:watch_pane("%0"):await())
        state.pending = watch:next()
        state.pending:await()
    end)
    f.bound.lease:close()
    f.driver:drain()
    local value, err = f.pending:result()
    t.assertNil(value)
    t.assertNotNil(err)
    t.assertEquals(assert(err).code, "observation_gap")
    t.assertTrue(f.root:is_retired())
end

function M.test_layout_change_retires_removed_watch_with_public_callback_at_capacity()
    local f = fixture(function(state)
        local watch = assert(state.connection:subscribe_format("%0", { "title" }):await())
        local other = assert(state.connection:watch_notifications():await())
        state.pending, state.other = watch:next(), other:next()
        state.pending:await()
        state.other:await()
    end, { max_callbacks = 1 })
    local completed = 0
    f.root:on_complete(function(_, err)
        t.assertNil(err)
        completed = completed + 1
    end)
    f.uv.pipes[2].read(nil, "%layout-change @0 ignored ignored *\n")
    f.driver:drain()
    local retired = f.pending:is_retired()
    local _, err = f.pending:result()
    local other_event, other_error = f.other:result()
    local stats = f.runtime:stats()
    if not retired then
        f.runtime:close()
        f.driver:drain()
    end
    t.assertTrue(retired, "removed format watch must retire its pending read")
    t.assertEquals(assert(err).code, "observation_gap")
    t.assertNil(other_error)
    t.assertEquals(assert(other_event).name, "layout-change")
    t.assertTrue(f.other:is_retired())
    t.assertTrue(f.root:is_retired())
    t.assertEquals(completed, 1)
    t.assertEquals(stats.logical, 0)
    t.assertEquals(stats.resources, 0)
    t.assertEquals(stats.callbacks, 0)
    t.assertEquals(stats.bytes, 0)
end

function M.test_public_subscription_close_can_register_its_only_completion_slot()
    local callbacks = 0
    local f = fixture(function(state)
        local formats = assert(state.observer:subscribe_format(state.pane, { "title" }):await())
        local bytes = assert(state.observer:watch_pane(state.pane):await())
        local closing = formats:close()
        closing:on_complete(function(value, err)
            t.assertNil(err, tostring(err))
            t.assertTrue(value)
            callbacks = callbacks + 1
        end)
        local value, err = closing:await()
        t.assertNil(err, tostring(err))
        t.assertTrue(value)
        state.uv.pipes[2].read(nil, "%output %0 still watching\n")
        t.assertEquals(assert(bytes:next():await()).data, "still watching")
    end, { max_callbacks = 1 }, true)
    local _, err = f.root:result()
    t.assertNil(err, tostring(err))
    t.assertEquals(callbacks, 1)
    t.assertEquals(f.runtime:stats().bytes, 0)
end

function M.test_unlinked_covered_window_reports_loss_but_unrelated_window_does_not()
    local f = fixture(function(state)
        local watch = assert(state.connection:watch_pane("%0"):await())
        state.pending = watch:next()
        state.pending:await()
        local _, err = state.connection:coverage()
        state.coverage_error = err
    end)
    f.uv.pipes[2].read(nil, "%unlinked-window-close @9\n")
    f.driver:drain()
    t.assertFalse(f.pending:is_settled())
    t.assertEquals(assert(f.connection:coverage()).panes, { "%0" })
    f.uv.pipes[2].read(nil, "%session-window-changed $0 @1\n%unlinked-window-close @0\n")
    f.driver:drain()
    local retired = f.pending:is_retired()
    local _, err = f.pending:result()
    if not retired then
        f.runtime:close()
        f.driver:drain()
    end
    t.assertTrue(retired, "unlinking a covered window must finish its pending pane read")
    t.assertEquals(assert(err).code, "observation_gap")
    t.assertEquals(assert(f.coverage_error).code, "observation_gap")
    t.assertTrue(f.root:is_retired())
    t.assertEquals(f.runtime:stats().bytes, 0)
end

return M
