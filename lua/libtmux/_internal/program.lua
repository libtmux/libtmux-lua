local capabilities = require("libtmux._internal.support.capabilities")
local channel = require("libtmux._internal.program_channel")
local codec = require("libtmux._internal.codec")
local command = require("libtmux._internal.command")
local domain = require("libtmux._internal.domain")
local errors = require("libtmux._internal.error")
local fields = require("libtmux._internal.fields")
local pane = require("libtmux._internal.pane")
local process = require("libtmux._internal.process")
local M, Program = {}, {}
local programs = setmetatable({}, { __mode = "kv" })

local TOKEN = "LIBTMUX_LUA_PROGRAM_TOKEN"
local CPATH = "LIBTMUX_LUA_PROGRAM_CPATH"
local TMUX = "LIBTMUX_LUA_PROGRAM_TMUX"
local CLEANUP_MS = 750
local CONFIRM_MS = 500
local STOP_MS = 3200
local MAX_OUTPUT = 16 * 1024 * 1024
local CAPTURE_READ_SIZE = 64 * 1024
local MAX_SCREEN_CELLS = 1024 * 1024
local PIPE_COMMAND_BYTES = 8191
local format = assert(codec.format({ "session_id", "window_id", "pane_id", "pane_pid" }))
    .. "#{n:pane_start_command}"
local function launch_format(name, fence_token)
    return ("%s:#{&&:#{==:#{session_name},%s},#{m:*%s*,#{pane_start_command}}}"):format(
        format,
        name,
        fence_token
    )
end
local source = debug.getinfo(1, "S").source:sub(2)
local supervisor = (source:gsub("program%.lua$", "program_supervisor.lua"))

function M.bind(runtime)
    local uv = runtime._driver.uv
    if supervisor:sub(1, 1) == "/" or not uv or type(uv.cwd) ~= "function" then
        return
    end
    local cwd = uv.cwd()
    if cwd then
        supervisor = cwd:gsub("/$", "") .. "/" .. supervisor
    end
end

local function failure(code, message, operation, details)
    details = details or {}
    details.operation = "program." .. operation
    details.effect = details.effect or "not_sent"
    return errors.new(code, message, details)
end

local function plain(value)
    return type(value) == "table" and getmetatable(value) == nil
end

local function finite(value)
    return type(value) == "number" and math.abs(value) < math.huge
end

local function default(value, fallback)
    if value == nil then
        return fallback
    end
    return value
end

local function copy(value)
    local result = {}
    for key, item in pairs(value) do
        result[key] = item
    end
    return result
end

local function copy_result(value)
    local result = copy(value)
    for _, key in ipairs({ "output", "screen", "cleanup" }) do
        if value[key] then
            result[key] = copy(value[key])
        end
    end
    return result
end

-- A caller can use any value as a table key, so only a string is quoted.
local function unknown(kind, key)
    if type(key) == "string" then
        return ("unknown %s option %q"):format(kind, key)
    end
    return ("unknown %s option: a %s key"):format(kind, type(key))
end

local function reject(state, err, operation)
    return state.runtime:_operation(function()
        return nil, err
    end, { operation = "program." .. operation, effect = "not_sent" })
end

local function deadline(owner, options, operation, fallback)
    options = default(options, {})
    if not plain(options) then
        return nil, failure("invalid_options", "program timing must be a plain table", operation)
    end
    for key in next, options do
        if key ~= "timeout" and key ~= "deadline" then
            return nil, failure("invalid_options", unknown("program timing", key), operation)
        end
    end
    local timeout = options.timeout
    if timeout == nil and options.deadline == nil then
        timeout = fallback
    end
    local limit, reason = owner.server.runtime:_deadline(timeout, options.deadline)
    if reason then
        return nil, failure("invalid_options", reason, operation)
    end
    return limit
end

local function absolute(value)
    return type(value) == "string"
        and value:sub(1, 1) == "/"
        and #value <= 4096
        and not value:find("\000", 1, true)
end

local function launch_argv(plan, mode, ...)
    local argv = { plan.executable }
    if plan.nvim then
        for _, flag in ipairs({ "--headless", "-u", "NONE", "-i", "NONE", "-l" }) do
            argv[#argv + 1] = flag
        end
    end
    argv[#argv + 1] = plan.script
    argv[#argv + 1] = mode
    for i = 1, select("#", ...) do
        argv[#argv + 1] = select(i, ...)
    end
    return argv
end

-- The supervisor gets both paths in one variable. The path in its TMUX is
-- relative if the server was started with a relative one.
local function tmux_address(binary, socket)
    return ("%d:%s%s"):format(#binary, binary, socket or "")
end

local option_names = {
    cwd = true,
    environment = true,
    width = true,
    height = true,
    lua = true,
    startup_timeout = true,
    timeout = true,
    max_output_bytes = true,
    require_tree = true,
}

local function unavailable_tree(operation)
    return failure("unsupported", "the program host does not provide tree cleanup", operation, {
        cleanup_scope = "direct",
        required = "tree",
    })
end

local function resolve_supervisor(runtime, path, limit)
    local uv = runtime._driver.uv
    return runtime:_request({
        bytes = #path,
        deadline = limit,
        operation = "program.supervisor",
        effect = "not_sent",
        start = function(settle, retire)
            local function done(err, script)
                if script then
                    settle(script)
                else
                    settle(
                        nil,
                        failure(
                            "invalid_options",
                            "program supervisor could not be found in the installation",
                            "start",
                            { cause = err }
                        )
                    )
                end
                retire()
            end
            local work, err = uv.fs_realpath(path, done)
            if not work then
                done(err)
                return
            end
            return function()
                uv.cancel(work)
            end
        end,
    })
end

local function prepare(state, argv, options, operation)
    local function invalid(message)
        error(failure("invalid_options", message, "start"), 0)
    end
    options = default(options, {})
    if not plain(options) then
        invalid("program options must be a plain table")
    end
    for name in next, options do
        if not option_names[name] then
            invalid(unknown("program", name))
        end
    end
    if options.require_tree ~= nil and type(options.require_tree) ~= "boolean" then
        invalid("require_tree must be boolean")
    end
    local arguments, err = process.prepare(argv)
    if not arguments then
        error(err, 0)
    end
    local driver = state.runtime._driver
    local uv = driver.uv
    if
        not uv
        or type(uv.random) ~= "function"
        or type(uv.new_pipe) ~= "function"
        or type(uv.fs_realpath) ~= "function"
    then
        error(
            failure("unsupported", "runtime does not expose the program host operations", "start"),
            0
        )
    end
    local executable = default(options.lua, uv.exepath())
    if not absolute(executable) then
        invalid("lua must name an absolute executable")
    end
    if supervisor:sub(1, 1) ~= "/" then
        invalid("program supervisor could not be found in the installation")
    end
    local startup =
        default(options.startup_timeout, operation == "start" and options.timeout or 1000)
    local timeout = options.timeout
    local limit = default(options.max_output_bytes, 1048576)
    local width, height = default(options.width, 80), default(options.height, 24)
    local _, startup_error = state.runtime:_deadline(startup)
    local _, timeout_error = state.runtime:_deadline(timeout)
    if startup_error or timeout_error then
        invalid(startup_error or timeout_error)
    end
    if type(limit) ~= "number" or limit % 1 ~= 0 or limit < 1 or limit > MAX_OUTPUT then
        invalid("max_output_bytes must be an integer from 1 through 16777216")
    end
    if
        not finite(width)
        or not finite(height)
        or width < 1
        or height < 1
        or width * height > MAX_SCREEN_CELLS
    then
        invalid("program dimensions cannot exceed 1048576 cells")
    end
    local environment = default(options.environment, {})
    if
        not plain(environment)
        or environment[TOKEN] ~= nil
        or environment[CPATH] ~= nil
        or environment[TMUX] ~= nil
    then
        invalid("program environment uses a reserved name or is not a plain table")
    end
    local embedded = rawget(_G, "vim") ~= nil
    if options.require_tree and options.lua == nil and not rawget(_G, "jit") then
        error(unavailable_tree(operation), 0)
    end
    local plan = {
        executable = executable,
        script = supervisor,
        nvim = embedded and options.lua == nil,
        explicit_lua = options.lua ~= nil,
        tmux = tmux_address(state.bound:_binary()),
        cpath = not embedded and options.lua == nil and driver.module_cpath or nil,
        startup = startup,
        timeout = timeout,
        limit = limit,
        require_tree = options.require_tree == true,
        launch = {
            cwd = options.cwd,
            width = width,
            height = height,
        },
        argv = arguments.argv,
    }
    local proxy = launch_argv(plan, "status", "/" .. ("x"):rep(106), ("x"):rep(32))
    for _, value in ipairs(plan.argv) do
        proxy[#proxy + 1] = value
    end
    local validation = copy(plan.launch)
    validation.argv = proxy
    validation.environment = copy(environment)
    -- Keep the original environment and argv admission limits.
    local proxy_format = launch_format("libtmux-program-" .. ("x"):rep(32), ("x"):rep(32))
    local prepared = domain.prepare(state.runtime, "session", nil, validation, proxy_format)
    local entries = {}
    for name, value in pairs(environment) do
        entries[#entries + 1] = name .. "=" .. value .. "\000"
    end
    plan.environment = table.concat(entries)
    plan.bytes = prepared.bytes
    return plan
end

local function quoted(value)
    return "'" .. value:gsub("'", "'\\''") .. "'"
end

-- pipe-pane expands tmux formats and strftime before its shell sees the command.
local function shell_word(value)
    return quoted((value:gsub("#", "##"):gsub("%%", "%%%%")))
end

local function output_command(owner)
    local channel_state, plan = owner.channel, owner.plan
    local argv = launch_argv(plan, "output", channel_state.output_path, channel_state.output_token)
    local words = {}
    if plan.cpath then
        words[#words + 1] = CPATH .. "=" .. shell_word(plan.cpath)
    end
    words[#words + 1] = "exec"
    for _, value in ipairs(argv) do
        words[#words + 1] = shell_word(value)
    end
    local text = table.concat(words, " ")
    -- tmux expands a command holding "%" through strftime into 8192 bytes and
    -- runs an empty command when the result does not fit.
    local _, doubled = text:gsub("%%%%", "")
    if doubled > 0 and #text - doubled > PIPE_COMMAND_BYTES then
        return nil,
            failure(
                "invalid_options",
                (
                    "the pipe-pane command for program output is %d bytes and holds '%%'; "
                    .. "tmux expands at most %d: shorten package.cpath or the Lua and "
                    .. "library paths, or remove '%%' from them"
                ):format(#text - doubled, PIPE_COMMAND_BYTES),
                "start",
                { bytes = #text - doubled, limit = PIPE_COMMAND_BYTES }
            )
    end
    return text
end

-- A command that quotes this launch's command also holds its fence, but is longer.
local function own_command(owner)
    return ("#{&&:#{==:#{n:pane_start_command},%s},#{m:*%s*,#{pane_start_command}}}"):format(
        owner.command_bytes,
        owner.channel.fence_token
    )
end

-- tmux prints the new pane's identity before it runs the user's hooks, so the
-- line is there even when a hook held the reply past the deadline. Reject any
-- reply that does not match this launch's session and fence token, such as a
-- command-error hook expanding hook_flag_F on another pane.
local function identify(owner, output)
    local row, size, own, rest = output:match("^(.-;%.)(%d+):([01])\n(.*)$")
    if own ~= "1" then
        return false
    end
    local rows = row and codec.decode(row .. "\n", 4, { max_rows = 1, max_bytes = 4096 })
    local ids = rows and rows[1]
    if
        ids
        and ids[1]:match("^%$%d+$")
        and ids[2]:match("^@%d+$")
        and ids[3]:match("^%%%d+$")
        and ids[4]:match("^[1-9]%d*$")
    then
        owner.session_id, owner.window_id, owner.pane_id, owner.pid = ids[1], ids[2], ids[3], ids[4]
        owner.command_bytes = size
        return rest == ""
    end
end

local function guarded(owner, commands, limit, operation, maximum, before)
    local source_text, err = command.prepare_program({ commands = commands }, true)
    if not source_text then
        return nil, err
    end
    local condition = "#{&&:#{==:#{pane_pid}," .. owner.pid .. "}," .. own_command(owner) .. "}"
    local missing = "libtmux-program-missing-" .. owner.channel.token
    local group = { before }
    group[#group + 1] = {
        "if-shell",
        "-F",
        "-t",
        owner.pane_id,
        condition,
        source_text,
        "display-message -p " .. missing,
    }
    local result
    result, err = owner.server.bound
        :group(group, { deadline = limit, max_output_bytes = maximum }, true)
        :await()
    if not result then
        return nil, err
    end
    if result.stdout:find(missing, 1, true) or result.stderr:find("can't find pane", 1, true) then
        return nil, failure("program_replaced", "the program's pane changed or closed", operation)
    elseif result.exit_code ~= 0 then
        return nil,
            failure("exit_failed", "tmux could not " .. operation, operation, {
                effect = "unknown",
                partial = result,
            })
    end
    return result
end

-- A hook can run between two tmux commands and respawn the pane, so the check
-- follows the capture. A capture over the limit ends before the check.
local function screen(owner, limit)
    local pane_id, token = owner.pane_id, owner.channel.token
    local size = { "display-message", "-pt", pane_id, token .. ":#{pane_height}:#{pane_width}" }
    local result, err = guarded(
        owner,
        { size },
        limit,
        "capture",
        owner.plan.limit + CAPTURE_READ_SIZE,
        { "capture-pane", "-pt", pane_id }
    )
    local cut = err and err.code == "output_limit" and err.partial and err.partial.stdout
    if cut then
        result, err = guarded(owner, { size }, limit, "capture")
    end
    if not result then
        return nil, err
    end
    local content, rows, columns = result.stdout:match("^(.*)" .. token .. ":(%d+):(%d+)\n")
    content = content and cut or content
    if not content then
        return nil, failure("invalid_result", "tmux returned no screen dimensions", "capture")
    end
    local bytes = content:sub(1, owner.plan.limit)
    return {
        bytes = bytes,
        rows = tonumber(rows),
        columns = tonumber(columns),
        source = "tmux_capture_pane",
        truncated = #bytes < #content,
    }
end

local function pause(runtime, milliseconds)
    return runtime:_logical_request({
        start = function(settle, retire)
            local cancel = runtime._driver.timer(milliseconds, function()
                settle(true)
                retire()
            end)
            return function()
                cancel()
                retire()
            end
        end,
    })
end

local function remove_ended(owner, ended)
    local condition = ("#{&&:%s,#{!=:%s,}}"):format(own_command(owner), ended)
    if owner.pipe_replaced then
        condition = "#{&&:#{!=:#{pane_pipe},1}," .. condition .. "}"
    end
    return owner.server.bound:_detach({
        "if-shell",
        "-F",
        "-t",
        owner.pane_id,
        condition,
        "kill-pane -t " .. owner.pane_id,
    })
end

local function pane_closed(owner, limit)
    local state = owner.server
    local runtime = state.runtime
    local ended = "#{pane_dead_status}#{pane_dead_signal}"
    local identity = "#{pane_id} #{pane_pid} #{pane_pipe} " .. ended
    local asked = false
    while runtime._driver.now() < limit do
        local probe, err = state.bound
            :execute({ "display-message", "-pt", owner.pane_id, identity }, {
                deadline = limit,
                max_output_bytes = 128,
            }, true)
            :await()
        if not probe then
            return nil, err
        end
        if probe.stdout == "   \n" then
            return true
        end
        local pane_id, pid, piped, status = probe.stdout:match("^(%%%d+) (%d*) ([01]) (%S*)\n$")
        if pane_id ~= owner.pane_id or (pid ~= "" and pid ~= owner.pid) then
            return nil, failure("program_replaced", "the program's pane identity changed", "close")
        end
        -- From 3.7 tmux keeps the pane of an exited supervisor while a child of
        -- the program writes to the terminal without a pause. Removing the pane
        -- would cut what another client's pipe has not written yet. Before 3.8
        -- the library's own pipe can still be listed after it was closed.
        if status ~= "" and not asked and (piped == "0" or not owner.pipe_replaced) then
            asked = true
            if remove_ended(owner, ended) then
                limit = math.max(limit, runtime._driver.now() + CONFIRM_MS)
            end
        end
        local waited
        waited, err = pause(runtime, 15):await()
        if not waited then
            return nil, err
        end
    end
    return nil, failure("cleanup_failed", "tmux did not remove the program pane", "close")
end

local function final_result(owner)
    local state, peer = owner.server, owner.channel
    local runtime = state.runtime
    local raw_deadline = runtime._driver.now() + CLEANUP_MS
    if not peer.fenced and not peer.output_ended then
        peer:wait_until(function()
            return peer.fenced or peer.output_ended
        end, raw_deadline):await()
    end
    owner.pipe_replaced = peer.output_ended
    peer:_end_output("the output deadline passed or the peer closed")
    local result = peer.result and copy(peer.result)
        or { kind = "unknown", error = peer.start_error }
    result.output = peer:output_result()
    result.cleanup = { scope = peer.scope }
    result.cleanup_error = peer.cleanup_error or (not peer.result and peer.start_error) or nil
    peer.terminal_error_observed = not peer.result

    local native_deadline = runtime._driver.now() + CLEANUP_MS
    if peer.result then
        result.screen, result.screen_error = screen(owner, native_deadline)
        if result.screen then
            result.screen.final = peer.fenced
        end
        -- The receipt carries cleanup status. Channel closure also releases a
        -- supervisor waiting for acknowledgment.
        peer:send("A")
    end
    local removed, removal_error = pane_closed(owner, runtime._driver.now() + CLEANUP_MS)
    result.cleanup.pane_closed = removed == true
    result.cleanup_error = result.cleanup_error or removal_error
    local _, close_error = peer.lease:close():await()
    result.cleanup_error = result.cleanup_error or close_error
    owner.result = result
    peer.updated = nil
    state.programs[owner] = nil
    peer:_notify()
end

local function schedule_finish(owner)
    local peer, runtime = owner.channel, owner.server.runtime
    if
        owner.published
        and not owner.finishing
        and (peer.result or peer.status_ended)
        and not runtime._closing
    then
        owner.finishing = runtime:_root_operation(function()
            final_result(owner)
            return true
        end, { operation = "program.finish" })
        owner.finishing:_on_retire(function()
            local _, err = owner.finishing:result()
            if err and not owner.result then
                local result = peer.result and copy(peer.result)
                    or { kind = "unknown", error = peer.start_error }
                if not peer.fenced then
                    peer:_end_output(err)
                end
                result.output, result.screen_error, result.cleanup_error =
                    peer:output_result(), err, err
                result.cleanup = { scope = peer.scope, pane_closed = false }
                owner.result = result
                owner.server.programs[owner] = nil
                peer.lease:close()
                peer:_notify()
            end
        end)
    end
end

local function wait_result(owner, limit, launch)
    if launch and launch.cancelled then
        return nil, launch.cancelled
    end
    if limit and owner.server.runtime._driver.now() >= limit then
        return nil, failure("deadline_exceeded", "request deadline expired", "wait")
    end
    if not owner.result then
        local ok, err = owner.channel
            :wait_until(function()
                return owner.result ~= nil or (launch and launch.cancelled)
            end, limit)
            :await()
        if not ok then
            return nil, (launch and launch.cancelled) or err
        end
    end
    if launch and launch.cancelled then
        return nil, launch.cancelled
    end
    return copy_result(owner.result)
end

local function start(state, operation, plan, store, limit)
    local runtime = state.runtime
    local environment = plan.environment
    plan.environment = nil
    if runtime._driver.now() >= limit then
        return nil, failure("deadline_exceeded", "request deadline expired", "start")
    end
    local script, path_error = resolve_supervisor(runtime, plan.script, limit):await()
    if not script then
        return nil, path_error
    end
    plan.script = script
    if plan.launch.cwd then
        local valid, cause = domain.directory(state, plan.launch.cwd, "program.cwd", limit):await()
        if not valid then
            return nil, cause
        end
    end
    if plan.explicit_lua then
        local capable, cause = process
            .execute(runtime, {
                plan.executable,
                "-e",
                'assert(require("luv"))',
            }, { deadline = limit, max_output_bytes = 4096 })
            :await()
        if not capable and cause and cause.code == "deadline_exceeded" then
            return nil, cause
        elseif not capable then
            return nil,
                failure("unsupported", "the selected Lua interpreter could not load luv", "start", {
                    cause = cause,
                })
        end
    end
    if store.cancelled then
        return nil, store.cancelled
    end
    if runtime._driver.now() >= limit then
        return nil, failure("deadline_exceeded", "request deadline expired", "start")
    end
    local peer, err = channel.open(runtime, plan.limit)
    if not peer then
        return nil, err
    end
    local owner = {
        channel = peer,
        server = state,
        plan = plan,
    }
    store.owner = owner
    state.programs = state.programs or {}
    state.programs[owner] = true
    local output
    output, err = output_command(owner)
    if not output then
        return nil, err
    end
    local options = plan.launch
    options.name = "libtmux-program-" .. peer.token
    owner.session_name = options.name
    options.argv = launch_argv(plan, "status", peer.status_path, peer.fence_token)
    for _, value in ipairs(plan.argv) do
        options.argv[#options.argv + 1] = value
    end
    options.environment = { [TOKEN] = peer.token, [CPATH] = plan.cpath, [TMUX] = plan.tmux }
    options.process = { deadline = limit }
    local prepared = domain.prepare(
        runtime,
        "session",
        nil,
        options,
        launch_format(options.name, peer.fence_token)
    )
    operation:_set_effect("unknown")
    local launch
    launch, err = state.bound:execute(prepared.argv, prepared.options, true):await()
    local reply = launch or err.partial
    local identified = identify(owner, reply and reply.stdout or "")
    if not launch then
        return nil, err
    elseif not identified then
        return nil,
            failure("invalid_result", "tmux did not return the new program identity", "start", {
                effect = "unknown",
            })
    end
    local prepared_program
    prepared_program, err = guarded(owner, {
        { "set-option", "-p", "-t", owner.pane_id, "remain-on-exit", "off" },
        { "pipe-pane", "-O", "-t", owner.pane_id, output },
        { "set-environment", "-u", "-t", owner.session_id, TOKEN },
        { "set-environment", "-u", "-t", owner.session_id, CPATH },
        { "set-environment", "-u", "-t", owner.session_id, TMUX },
    }, limit, "prepare")
    if not prepared_program then
        return nil, err
    end
    local ready
    ready, err = peer:wait_until(function()
        return state.closed
            or store.cancelled
            or (peer.pid and peer.output_ready)
            or peer.status_ended
            or peer.output_ended
    end, limit):await()
    if store.cancelled then
        return nil, store.cancelled
    end
    if runtime._driver.now() >= limit then
        return nil,
            failure("deadline_exceeded", "request deadline expired", "start", {
                effect = "unknown",
            })
    end
    if
        not ready
        or state.closed
        or peer.pid ~= owner.pid
        or not peer.output_ready
        or peer.status_ended
    then
        return nil,
            peer.start_error or failure(
                "program_start_failed",
                "program launch identity or output stream was unavailable",
                "start",
                {
                    cause = err or peer.output_cause,
                    effect = "unknown",
                }
            )
    end
    if plan.require_tree and peer.scope ~= "tree" then
        return nil, unavailable_tree("start")
    end
    peer.granted = true
    local sent
    sent, err = peer:send(("S%07d"):format(#environment) .. environment)
    if not sent then
        return nil, err
    end
    ready, err = peer:wait_until(function()
        return peer.started or peer.status_ended
    end, limit):await()
    if not ready or not peer.started then
        return nil, peer.start_error or err
    end
    if state.closed or runtime._driver.now() >= limit then
        local code = state.closed and "closed" or "deadline_exceeded"
        local message = state.closed and "server handle is closed" or "request deadline expired"
        return nil, failure(code, message, "start", { effect = "unknown" })
    end
    local object = setmetatable({}, {
        __metatable = "libtmux.Program",
        __index = function(_, key)
            return owner.methods[key]
        end,
    })
    owner.methods = Program
    programs[object] = owner
    owner.object = object
    owner.published = true
    peer.updated = function()
        schedule_finish(owner)
    end
    schedule_finish(owner)
    operation:_set_effect("completed")
    return object
end

local function plan_for(state, argv, options, operation)
    if state.closed then
        return nil, failure("closed", "server handle is closed", "start")
    end
    for _, id in ipairs({ "program-argv", "program-owned" }) do
        local required = capabilities.since(id)
        if not fields.at_least(state.version, required) then
            return nil,
                failure("unsupported", "owned programs require tmux " .. required, "start", {
                    required = required,
                    version = state.version,
                })
        end
    end
    local valid, plan = pcall(prepare, state, argv, options, operation)
    if not valid then
        return nil, errors.wrap(plan, "invalid_options")
    end
    return plan
end

local function retain_request(request, bytes)
    if not request:is_settled() then
        local retained, err = request:_retain(bytes)
        if not retained then
            request:cancel(err)
        end
    end
end

local function ask_stop(owner)
    if owner.result or owner.channel.result or owner.stop_requested then
        return true
    end
    owner.stop_requested = true
    return owner.channel:send("X")
end

local function recoverable(err, owner)
    if err.cleanup_error then
        err.program = owner.object
        err.program_name = owner.session_name
    end
    return err
end

local function failed_start(owner, err)
    local runtime = owner.server.runtime
    owner.pipe_replaced = owner.channel.output_ended
    local _, transport_error = owner.channel.lease:close():await()
    local removal_error
    if owner.pane_id then
        local _
        _, removal_error = pane_closed(owner, runtime._driver.now() + CLEANUP_MS)
    elseif owner.session_name and err.effect ~= "not_sent" then
        removal_error =
            failure("cleanup_failed", "tmux returned no program pane to verify", "close")
    end
    owner.server.programs[owner] = nil
    err.cleanup_error = transport_error or removal_error
    return recoverable(err, owner)
end

local function stop_and_collect(owner, reason)
    ask_stop(owner)
    local result, err = wait_result(owner, owner.server.runtime._driver.now() + STOP_MS)
    reason.partial = { result = result }
    reason.cleanup_error = err or (result and result.cleanup_error)
    return recoverable(reason, owner)
end

local function retain_result(request, result, operation)
    local bytes = (result.output and #result.output.bytes or 0)
        + (result.screen and #result.screen.bytes or 0)
    local kept, err = request:_retain(bytes)
    if not kept then
        return nil,
            failure("queue_full", "runtime cannot retain the program result", operation, {
                cause = err,
                effect = "completed",
            })
    end
    return result
end

local function submit(state, argv, options, kind)
    local plan, err = plan_for(state, argv, options, kind)
    if not plan then
        return reject(state, err, kind)
    end
    local runtime = state.runtime
    local now = runtime._driver.now()
    local limit = kind == "run" and plan.timeout and now + plan.timeout or nil
    local startup_limit = math.min(limit or math.huge, now + plan.startup)
    local operation = "program." .. kind
    return runtime:_logical_request({
        bytes = plan.bytes,
        operation = operation,
        effect = "not_sent",
        start = function(settle, retire, request)
            local launch = {}
            local worker = runtime:_root_operation(function()
                if launch.cancelled then
                    return nil, launch.cancelled
                elseif state.closed then
                    return nil, failure("closed", "server handle is closed", kind)
                end
                local object, cause = start(state, request, plan, launch, startup_limit)
                local owner = launch.owner
                if not object then
                    cause = launch.cancelled
                        or cause
                        or failure("program_start_failed", "startup ended without a receipt", kind)
                    if owner then
                        cause = failed_start(owner, cause)
                    end
                    return nil, cause
                end
                if kind == "start" and not launch.cancelled then
                    return object
                end
                request:_set_effect("unknown")
                local value, wait_error = wait_result(owner, limit, launch)
                if not value then
                    return nil, stop_and_collect(owner, wait_error)
                end
                request:_set_effect("completed")
                return retain_result(request, value, kind)
            end, { operation = operation })
            worker:_on_retire(function()
                local value, cause = worker:result()
                local owner = launch.owner
                local function finish()
                    settle(value, cause)
                    retire()
                end
                if not value and owner and state.programs[owner] then
                    local close = owner.channel.lease:close()
                    close:_on_retire(function()
                        local _, cleanup_error = close:result()
                        state.programs[owner] = nil
                        local primary = launch.cancelled or cause
                        if primary then
                            primary.cleanup_error = primary.cleanup_error or cleanup_error
                            if not primary.cleanup_error and primary.effect ~= "not_sent" then
                                primary.cleanup_error = failure(
                                    "cleanup_failed",
                                    "program pane removal was not confirmed",
                                    "close"
                                )
                            end
                            recoverable(primary, owner)
                        end
                        finish()
                    end)
                else
                    finish()
                end
            end)
            return function(reason)
                launch.cancelled = reason
                local owner = launch.owner
                if owner then
                    if owner.channel.granted then
                        ask_stop(owner)
                    end
                    owner.channel:_notify()
                end
            end
        end,
    })
end

function M.start(state, argv, options)
    return submit(state, argv, options, "start")
end

function M.run(state, argv, options)
    return submit(state, argv, options, "run")
end

function Program:wait(options)
    local owner = assert(programs[self], "invalid program")
    local limit, err = deadline(owner, options, "wait")
    if err then
        return reject(owner.server, err, "wait")
    end
    return owner.server.runtime:_operation(function(_, operation)
        local result, cause = wait_result(owner, limit)
        if not result then
            return nil, cause
        end
        return retain_result(operation, result, "wait")
    end, { operation = "program.wait", effect = "not_sent" })
end

function Program:stop(options)
    local owner = assert(programs[self], "invalid program")
    local limit, err = deadline(owner, options, "stop", STOP_MS)
    if err then
        return reject(owner.server, err, "stop")
    end
    return owner.server.runtime:_operation(function(_, operation)
        if limit and owner.server.runtime._driver.now() >= limit then
            return nil, failure("deadline_exceeded", "request deadline expired", "stop")
        end
        local sent, cause = ask_stop(owner)
        if not sent and not owner.channel.status_ended then
            return nil, cause
        end
        operation:_set_effect("unknown")
        local result, wait_error = wait_result(owner, limit)
        if not result then
            return nil, wait_error
        end
        operation:_set_effect("completed")
        return retain_result(operation, result, "stop")
    end, { operation = "program.stop", effect = "not_sent" })
end

local function send(owner, kind, data, options)
    local state = owner.server
    local limit, err = deadline(owner, options, kind, CLEANUP_MS)
    if err then
        return reject(state, err, kind)
    end
    local valid, prepared = pcall(pane.prepare, state, { id = owner.pane_id }, kind, data, {})
    if not valid then
        return reject(state, errors.wrap(prepared, "invalid_input"), kind)
    end
    local request = state.runtime:_operation(function(_, operation)
        if limit and state.runtime._driver.now() >= limit then
            return nil, failure("deadline_exceeded", "request deadline expired", kind)
        end
        if owner.channel.result or owner.channel.status_ended or owner.stop_requested then
            return nil, failure("program_closed", "the program has ended or is stopping", kind)
        end
        operation:_set_effect("unknown")
        local result, cause = guarded(owner, { prepared.argv }, limit, kind)
        if not result then
            return nil, cause
        end
        operation:_set_effect("completed")
        return true
    end, { operation = "program." .. kind, effect = "not_sent" })
    retain_request(request, prepared.bytes)
    return request
end

function Program:send_text(text, options)
    return send(assert(programs[self], "invalid program"), "send_text", text, options)
end

function Program:send_keys(keys, options)
    return send(assert(programs[self], "invalid program"), "send_keys", keys, options)
end

function Program:screen(options)
    local owner = assert(programs[self], "invalid program")
    local limit, err = deadline(owner, options, "screen", CLEANUP_MS)
    if err then
        return reject(owner.server, err, "screen")
    end
    return owner.server.runtime:_operation(function(_, operation)
        if limit and owner.server.runtime._driver.now() >= limit then
            return nil, failure("deadline_exceeded", "request deadline expired", "screen")
        end
        local value, cause
        if owner.result then
            if owner.result.screen then
                value = copy(owner.result.screen)
            else
                cause = owner.result.screen_error
                    or failure("program_closed", "no final screen is available", "screen")
            end
        else
            value, cause = screen(owner, limit)
        end
        if not value then
            return nil, cause
        end
        local kept
        kept, cause = operation:_retain(#value.bytes)
        if not kept then
            return nil, cause
        end
        return value
    end, { operation = "program.screen", effect = "not_sent" })
end

function Program:reference()
    local owner = assert(programs[self], "invalid program")
    return {
        pane_id = owner.pane_id,
        window_id = owner.window_id,
        session_id = owner.session_id,
        cleanup_scope = owner.channel.scope,
    }
end

function M.close_server(state)
    if state.program_close then
        return state.program_close
    end
    if not state.programs or not next(state.programs) then
        return state.bound:close()
    end
    state.program_close = state.runtime:_operation(function()
        local limit = state.runtime._driver.now() + STOP_MS
        local owners = {}
        for owner in pairs(state.programs) do
            owners[#owners + 1] = owner
            if owner.published then
                ask_stop(owner)
            else
                owner.channel:_notify()
            end
        end
        local cleanup_error
        for _, owner in ipairs(owners) do
            if owner.published then
                local result, err = wait_result(owner, limit)
                cleanup_error = cleanup_error or err or (result and result.cleanup_error)
            end
            if state.programs[owner] then
                local _, err = owner.channel.lease:close():await()
                cleanup_error = cleanup_error or err
                state.programs[owner] = nil
            end
        end
        local closed, err = state.bound:close():await()
        if cleanup_error then
            return nil, cleanup_error
        end
        return closed, err
    end, { operation = "close" })
    return state.program_close
end

---@class libtmux.ProgramOptions
---@field cwd? string Absolute working directory.
---@field environment? table<string,string> Initial program environment overlay.
---@field width? integer Terminal width, default 80.
---@field height? integer Terminal height, default 24.
---@field lua? string Absolute alternate standalone Lua executable with luv.
---@field startup_timeout? number Time to acknowledge launch, in milliseconds.
---@field timeout? number Startup limit for start_program, or whole-run limit for run_program.
---@field max_output_bytes? integer Per-representation cap for PTY and screen bytes.
---@field require_tree? boolean Refuse before running argv unless tree cleanup has been verified.

---@class libtmux.ProgramTiming
---@field timeout? number Milliseconds from submission.
---@field deadline? number Absolute monotonic milliseconds. The earlier bound applies.

---@class libtmux.ProgramOutput
---@field source "tmux_pipe_pane"
---@field bytes string Merged terminal byte prefix, including terminal echo.
---@field complete boolean The supervisor fence arrived and all preceding bytes fit.
---@field truncated boolean Some bytes read from the pipe did not fit.
---@field dropped_bytes integer Number of bytes the pipe delivered beyond the retained prefix.
---@field error? libtmux.Error The stream ended without the supervisor fence.

---@class libtmux.ProgramScreen
---@field source "tmux_capture_pane"
---@field bytes string Rendered visible rows.
---@field rows integer
---@field columns integer
---@field truncated boolean Some captured bytes did not fit.
---@field final? boolean Capture followed the supervisor output fence.

---@class libtmux.ProgramCleanup
---@field scope "direct"|"tree"
---@field pane_closed boolean

---@class libtmux.ProgramResult
---@field kind "exit"|"signal"|"unknown"
---@field exit_code? integer
---@field signal? integer
---@field output? libtmux.ProgramOutput
---@field screen? libtmux.ProgramScreen
---@field cleanup? libtmux.ProgramCleanup
---@field error? libtmux.Error Cause of an unknown outcome.
---@field screen_error? libtmux.Error
---@field cleanup_error? libtmux.Error

---@class libtmux.ProgramReference
---@field session_id string
---@field window_id string
---@field pane_id string
---@field cleanup_scope "direct"|"tree"

---@class libtmux.Program
---@field wait fun(self:libtmux.Program,
--- options?:libtmux.ProgramTiming):libtmux.Request<libtmux.ProgramResult>
---@field stop fun(self:libtmux.Program,
--- options?:libtmux.ProgramTiming):libtmux.Request<libtmux.ProgramResult>
---@field send_text fun(self:libtmux.Program,text:string,
--- options?:libtmux.ProgramTiming):libtmux.Request<boolean>
---@field send_keys fun(self:libtmux.Program,keys:string[],
--- options?:libtmux.ProgramTiming):libtmux.Request<boolean>
---@field screen fun(self:libtmux.Program,
--- options?:libtmux.ProgramTiming):libtmux.Request<libtmux.ProgramScreen>
---@field reference fun(self:libtmux.Program):libtmux.ProgramReference

return M
