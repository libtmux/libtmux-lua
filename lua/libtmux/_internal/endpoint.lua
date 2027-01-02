local command = require("libtmux._internal.command")
local errors = require("libtmux._internal.error")
local features = require("libtmux._internal.features")
local fields = require("libtmux._internal.fields")
local identity = require("libtmux._internal.identity")
local versions = require("libtmux._internal.support.versions")
local process = require("libtmux._internal.process")
local unpack_values = rawget(table, "unpack") or unpack
local M, Bound = {}, {}
local PIN_DIRECTORY, PIN_SOCKET = "/libtmux-lua-pin-XXXXXX", "/socket"
-- What pinning a socket adds to the directory that holds it. The pinned alias is
-- the longest socket path libtmux makes, so it bounds a directory's length.
M.PIN_BYTES = #PIN_DIRECTORY + #PIN_SOCKET
local bindings = setmetatable({}, { __mode = "kv" })

local function failure(code, message, cause, reason, effect)
    return errors.new(code, message, {
        operation = "endpoint",
        effect = effect or "not_sent",
        cause = cause,
        reason = reason,
    })
end

local function plain(value)
    return type(value) == "table" and getmetatable(value) == nil
end

local function absolute(value)
    return type(value) == "string"
        and value:sub(1, 1) == "/"
        and #value <= 4096
        and not value:find("\000", 1, true)
end

local function options_copy(options, captured)
    if not plain(options) then
        return nil, failure("invalid_endpoint", "endpoint options must be a plain table")
    end
    local copied = {}
    for key, value in next, options do
        if key ~= "binary" and key ~= "socket" and key ~= "config" then
            return nil, failure("invalid_endpoint", "unknown endpoint option")
        end
        if not absolute(value) then
            return nil, failure("invalid_endpoint", "endpoint paths must be absolute and NUL-free")
        end
        copied[key] = value
    end
    if copied.binary == nil and not captured then
        return nil, failure("invalid_endpoint", "endpoint needs an explicit executable path")
    end
    if copied.socket and copied.socket:sub(-1) == "/" then
        return nil, failure("invalid_endpoint", "endpoint socket path must name a file")
    end
    return copied
end

local function blank(value)
    return value == nil or value:find("^%s*$") ~= nil
end

-- A caller that names no socket leaves the choice to the environment, as
-- libtmux for Python does: LIBTMUX_SOCKET_PATH (-S), else LIBTMUX_SOCKET (-L),
-- else none, and tmux picks the server in TMUX or its default socket. A blank
-- value counts as unset, each variable on its own. Explicit options are never
-- combined with the variables, so they are not read at all.
local function choose_socket(copied, getenv)
    if copied.socket then
        return copied
    end
    local path = getenv("LIBTMUX_SOCKET_PATH")
    if not blank(path) then
        if not absolute(path) or path:sub(-1) == "/" then
            return nil,
                failure(
                    "invalid_endpoint",
                    "LIBTMUX_SOCKET_PATH must be an absolute, NUL-free path to a socket file"
                )
        end
        copied.socket = path
    else
        local name = getenv("LIBTMUX_SOCKET")
        if not blank(name) then
            copied.name = name
        end
    end
    return copied
end

local function invalidate(state, message, reason)
    state.invalid = reason
    if state.generation then
        identity.invalidate(state.generation, message)
    end
    for lease in pairs(state.clients or {}) do
        lease:close()
    end
end

local function native(uv, method, args, callback)
    local called = false
    args[#args + 1] = function(err, value)
        if not called then
            called = true
            callback(err, value)
        end
    end
    local ok, result, err = pcall(function()
        return uv[method](unpack_values(args))
    end)
    if not called and (not ok or not result) then
        called = true
        callback(ok and err or result, nil, true)
    end
    if not called then
        return result
    end
end

---@class libtmux._internal.ExecutableSearch
---@field path string
---@field cwd? string
---@field cwd_error? string

--- Record the caller's search context before another task can change it.
---@return libtmux._internal.ExecutableSearch
function M.capture_executable(runtime)
    local uv = runtime._driver.uv
    local cwd, cause
    if uv and uv.cwd then
        cwd, cause = uv.cwd()
    end
    return { path = os.getenv("PATH") or "/usr/bin:/bin", cwd = cwd, cwd_error = cause }
end

local function lookup_failure(code, message, operation, cause)
    return errors.new(code, message, { operation = operation, effect = "not_sent", cause = cause })
end

local function inspect_executable(runtime, operation, path, method, ...)
    local uv, args = runtime._driver.uv, { path, ... }
    return runtime
        :_request({
            bytes = #path,
            operation = operation,
            effect = "not_sent",
            start = function(settle, retire)
                local pending = native(uv, method, args, function(err, value, failed_to_start)
                    if failed_to_start then
                        settle(
                            nil,
                            lookup_failure(
                                "filesystem_error",
                                "cannot inspect tmux executable",
                                operation,
                                err
                            )
                        )
                    else
                        settle(not err and value or false)
                    end
                    retire()
                end)
                if pending and uv.cancel then
                    -- The native callback retires the request even if cancellation loses the race.
                    return function()
                        pcall(uv.cancel, pending)
                    end
                end
            end,
        })
        :await()
end

local function child_path(directory, name)
    return directory .. (directory:sub(-1) == "/" and "" or "/") .. name
end

--- Search one candidate at a time. stat follows links and access checks executability.
---@param captured libtmux._internal.ExecutableSearch
---@param operation string
---@return string?, libtmux.Error?
function M.find_executable(runtime, captured, operation)
    local uv = runtime._driver.uv
    if not (uv and uv.fs_stat and uv.fs_access) then
        return nil,
            lookup_failure("unsupported", "runtime cannot look up tmux executables", operation)
    end
    for entry in (captured.path .. ":"):gmatch("(.-):") do
        local directory = entry
        if entry:sub(1, 1) ~= "/" then
            if not captured.cwd then
                return nil,
                    lookup_failure(
                        "invalid_endpoint",
                        "cannot resolve a relative PATH entry",
                        operation,
                        captured.cwd_error
                    )
            end
            directory = entry == "" and captured.cwd or child_path(captured.cwd, entry)
        end
        local candidate = child_path(directory, "tmux")
        local stat, err = inspect_executable(runtime, operation, candidate, "fs_stat")
        if err then
            return nil, err
        end
        if stat and stat.type == "file" then
            local accepted
            accepted, err = inspect_executable(runtime, operation, candidate, "fs_access", "X")
            if err then
                return nil, err
            end
            if accepted then
                return candidate
            end
        end
    end
    return nil,
        lookup_failure("invalid_endpoint", "cannot find an executable tmux on PATH", operation)
end

local cleanup
local function fs(state, method, args, allocated)
    return state.runtime:_request({
        bytes = 0,
        effect = "not_sent",
        operation = "endpoint",
        start = function(settle, retire)
            state.pending = state.pending + 1
            native(state.uv, method, args, function(err, value)
                if not err and allocated then
                    allocated(value)
                end
                if err then
                    settle(
                        nil,
                        failure("filesystem_error", "endpoint filesystem operation failed", err)
                    )
                else
                    settle(value == nil and true or value)
                end
                state.pending = state.pending - 1
                retire()
                cleanup(state)
            end)
            -- A cancelled filesystem waiter still owns its late allocation callback.
            return function() end
        end,
    })
end

cleanup = function(state)
    if not state.closing or state.cleaning then
        return
    end
    for lease in pairs(state.clients or {}) do
        lease:close()
    end
    if state.active > 0 or state.pending > 0 or (state.client_count or 0) > 0 then
        return
    end
    state.cleaning = true
    local first_error
    local function checked(err)
        if err and not tostring(err):match("^ENOENT") and not first_error then
            first_error = failure("cleanup_failed", "endpoint pin cleanup failed", err)
        end
    end
    local function directory()
        if not state.directory then
            state.done(first_error)
            return
        end
        native(state.uv, "fs_rmdir", { state.directory }, function(err)
            checked(err)
            state.done(first_error)
        end)
    end
    if state.alias then
        native(state.uv, "fs_unlink", { state.alias }, function(err)
            checked(err)
            directory()
        end)
    else
        directory()
    end
end

local function same_socket(stat, expected)
    return stat and stat.type == "socket" and stat.dev == expected.dev and stat.ino == expected.ino
end

local function precise_integer(value)
    return type(value) == "number" and value >= 0 and value <= 9007199254740991 and value % 1 == 0
end

local function verify(state, probe_alias)
    local function invalidated()
        if state.invalid and not (probe_alias and state.invalid == "socket_changed") then
            return failure(
                "stale_generation",
                "endpoint generation is no longer current",
                nil,
                state.invalid
            )
        end
    end
    local stale = invalidated()
    if stale then
        return nil, stale
    end
    if not state.stat then
        return true
    end
    local paths = probe_alias and { state.alias } or { state.options.socket, state.alias }
    for _, path in ipairs(paths) do
        local stat, err = fs(state, "fs_lstat", { path }):await()
        stale = invalidated()
        if stale then
            return nil, stale
        end
        if not same_socket(stat, state.stat) then
            local message = "endpoint socket identity changed or became uncertain"
            invalidate(state, message, "socket_changed")
            return nil, failure("stale_generation", message, err, "socket_changed")
        end
    end
    return true
end

local function parse_probe(prefix, err)
    local partial = type(err) == "table" and rawget(err, "partial") or nil
    if type(partial) ~= "table" or partial.exit_code ~= 1 or partial.stdout ~= "" then
        return nil
    end
    return versions.report(prefix, partial.stderr)
end

local function connection_loss(report)
    local output = type(report) == "table" and (report.partial or report) or nil
    local stderr = type(output) == "table" and rawget(output, "stderr") or nil
    if type(stderr) ~= "string" or rawget(output, "exit_code") ~= 1 then
        return nil
    end
    for line in stderr:gmatch("[^\n]+") do
        if line:find("^no server running on ") then
            return "server_gone", "not_sent"
        elseif line == "server exited unexpectedly" or line == "server exited" then
            return "server_gone", "unknown"
        elseif line:find("^error connecting to ") then
            return "socket_unreachable", "not_sent"
        end
    end
end

local REMEDY = "upgrade tmux to "
    .. fields.support_floor
    .. " or newer and restart the server, or install the previous libtmux release"

local function unsupported(message, cause)
    return failure("unsupported_version", message .. "; " .. REMEDY, cause)
end

local function read_evidence(state, operation)
    local prefix = versions.marker(state.uv)
    local result, err = command
        .execute(
            state.runtime,
            state.endpoint,
            versions.argv(prefix),
            { timeout = 750, max_output_bytes = 16384 },
            true
        )
        :await()
    local observed = not result and parse_probe(prefix, err) or nil
    if not observed then
        local absent = connection_loss(result or err)
        local _, retained_error = process.retain_output(operation, result, err, "endpoint")
        -- A socket path was checked by the pin; a name or none was not, and
        -- tmux alone knows the socket it would have used.
        if absent and not state.options.socket then
            return nil,
                failure(
                    "invalid_endpoint",
                    "no tmux server is running on the socket tmux selected; none is started",
                    retained_error
                )
        end
        local partial = type(err) == "table" and rawget(err, "partial") or nil
        local side = type(partial) == "table"
                and partial.exit_code == 1
                and partial.stdout == ""
                and versions.too_old(partial.stderr)
            or nil
        if side then
            return nil,
                unsupported(
                    "the tmux " .. side .. " is older than 3.2 and cannot be version-checked",
                    retained_error
                )
        end
        return nil,
            failure("uncertain_generation", "cannot read pinned daemon evidence", retained_error)
    end
    local ranked = fields.at_least(observed.version, fields.support_floor)
    if ranked == nil then
        return nil,
            unsupported(
                "tmux server reports "
                    .. string.format("%q", observed.version)
                    .. ", which names no release this library recognizes",
                nil
            )
    elseif not ranked then
        return nil,
            unsupported(
                "tmux server " .. observed.version .. " is older than " .. fields.support_floor,
                nil
            )
    end
    local schema
    schema, err = fields.schema("server", observed.version)
    if not schema then
        return nil, unsupported("pinned daemon version is unsupported", err)
    end
    return observed
end

function Bound:evidence()
    local state = bindings[self]
    if not state or state.invalid or not state.generation then
        return nil,
            failure(
                "stale_generation",
                "endpoint generation is no longer current",
                nil,
                state and state.invalid
            )
    end
    return identity.evidence(state.generation)
end

function Bound:generation()
    local evidence, err = self:evidence()
    if not evidence then
        return nil, err
    end
    return bindings[self].generation
end

function Bound:_checked_evidence()
    local state = assert(bindings[self], "invalid endpoint")
    local valid, err = verify(state)
    if not valid then
        return nil, err
    end
    return self:evidence()
end

-- A program's supervisor runs the same executable from its own pane. The pinned
-- socket can be gone by then, so it gets the path the caller named, if any.
function Bound:_binary()
    local state = assert(bindings[self], "invalid endpoint")
    return state.endpoint.binary, state.options.socket
end

function Bound:close()
    local state = assert(bindings[self], "invalid endpoint")
    invalidate(state, "endpoint closed", "endpoint_closed")
    return state.lease:close()
end

local function fence_refused(report, fence)
    local output = type(report) == "table" and (report.partial or report) or nil
    local stderr = type(output) == "table" and rawget(output, "stderr") or nil
    if type(stderr) ~= "string" then
        return false
    end
    local refusal = "unknown command: " .. fence.marker
    for line in stderr:gmatch("[^\n]+") do
        if line == refusal then
            return true
        end
    end
    return false
end

local function daemon_fence(state)
    return { condition = versions.condition(state.evidence), marker = versions.marker(state.uv) }
end

local function execute(state, commands, options, mode, outlive)
    local fence = daemon_fence(state)
    local prepared, preparation_error = command.prepare(state.endpoint, commands, fence)
    local plan
    if not preparation_error then
        -- Refuse unsafe literal commands for the checked release before any probe.
        preparation_error = features.commands(state.evidence.version, commands)
    end
    if not preparation_error then
        plan, preparation_error = process.prepare(prepared, options)
    end
    state.active = state.active + 1
    local request = state.runtime:_operation(function(rt, operation)
        if preparation_error then
            return nil, preparation_error
        end
        assert(plan)
        local valid, err = verify(state, mode == "probe")
        if not valid then
            return nil, err
        end
        operation:_set_effect("unknown")
        local result
        result, err = process.execute(rt, plan.argv, plan.options, outlive):await()
        if fence_refused(result or err, fence) then
            invalidate(state, "daemon identity changed after the version check", "daemon_replaced")
            return nil,
                failure(
                    "stale_generation",
                    "pinned daemon identity changed before dispatch",
                    err,
                    "daemon_replaced"
                )
        end
        local loss, effect = connection_loss(result or err)
        if loss then
            local message = loss == "server_gone" and "pinned daemon is no longer listening"
                or "tmux could not connect to the pinned daemon"
            invalidate(state, message, loss)
            local _, kept = process.retain_output(operation, result, err, "endpoint")
            local stale = failure("stale_generation", message, kept or err, loss, effect)
            if loss == "server_gone" then
                stale.partial = kept and kept.partial
            end
            return nil, stale
        end
        result, err = process.retain_output(operation, result, err, "endpoint")
        if mode and err and err.code == "exit_failed" and err.effect == "completed" then
            return err.partial
        end
        return result, err
    end, { operation = "endpoint", effect = "not_sent" })
    request:_on_retire(function()
        state.active = state.active - 1
        cleanup(state)
    end)
    if plan and not request:is_settled() then
        local retained, cause = request:_retain(plan.bytes)
        if not retained then
            request:cancel(failure("queue_full", "endpoint input byte limit reached", cause))
        end
    end
    return request
end

-- With outlive, a limit or a cancellation ends the wait and not the client: tmux
-- 3.5 to 3.7 crash when a hook's job prints or fails for a stopped client.
function Bound:execute(argv, options, outlive)
    local state = assert(bindings[self], "invalid endpoint")
    return execute(state, { argv }, options, nil, outlive)
end

-- A group yields one client result; tmux does not attribute it to each member.
function Bound:group(commands, options, outlive)
    local state = assert(bindings[self], "invalid endpoint")
    return execute(state, commands, options, "group", outlive)
end

-- Sends one command through a client that nothing stops. Nobody reads the
-- client, so the caller has to look for the effect.
function Bound:_detach(argv)
    local state = assert(bindings[self], "invalid endpoint")
    if state.invalid then
        return nil, failure("stale_generation", "endpoint generation is no longer current")
    end
    local args, err = command.prepare(state.endpoint, { argv }, daemon_fence(state))
    if not args then
        return nil, err
    end
    local handle
    local called, spawned, cause = pcall(state.uv.spawn, table.remove(args, 1), {
        args = args,
        detached = true,
    }, function()
        handle:close()
    end)
    if not called or not spawned then
        return nil, failure("spawn_failed", "process spawn failed", called and cause or spawned)
    end
    handle = spawned
    handle:unref()
    return true
end

-- Only this read may use the verified private link after the public path changes.
function Bound:_confirm_daemon(options)
    local state = assert(bindings[self], "invalid endpoint")
    local marker = versions.marker(state.uv)
    return state.runtime:_operation(function()
        local result, err = execute(
            state,
            { versions.argv(marker) },
            options or { timeout = 750 },
            "probe",
            true
        ):await()
        if result and result.exit_code == 1 and versions.report(marker, result.stderr) then
            return true
        end
        return nil,
            err or failure("uncertain_generation", "tmux did not confirm its daemon identity")
    end, { operation = "endpoint", effect = "not_sent" })
end

-- Only the private observation transport receives the pinned endpoint and lease.
function Bound:_client(open, close)
    local state = assert(bindings[self], "invalid endpoint")
    local lease
    -- The daemon release decides before a control client or lease exists.
    local refusal = features.control(state.evidence.version)
    if refusal then
        refusal.operation = "endpoint.observe"
    end
    state.active = state.active + 1
    local request = state.runtime:_operation(function(rt, operation)
        if refusal then
            return nil, refusal
        end
        if state.invalid then
            return nil, failure("stale_generation", "endpoint generation is no longer current")
        end
        if state.client_count >= 8 then
            return nil, failure("queue_full", "endpoint observation client limit reached")
        end
        local err
        lease, err = rt:_resource(function(done)
            close(function(cleanup_error)
                state.clients[lease] = nil
                state.client_count = state.client_count - 1
                done(cleanup_error)
                cleanup(state)
            end)
        end)
        if not lease then
            return nil, err
        end
        state.clients[lease], state.client_count = true, state.client_count + 1
        local valid
        valid, err = verify(state)
        if not valid then
            return nil, err
        end
        local endpoint = {}
        for key, value in pairs(state.endpoint) do
            endpoint[key] = value
        end
        return open(rt, endpoint, lease, operation)
    end, { operation = "endpoint.observe", effect = "not_sent" })
    request:_on_retire(function()
        local value = request:result()
        if lease and not value then
            lease:close()
        end
        state.active = state.active - 1
        cleanup(state)
    end)
    -- Startup retirement can precede native cleanup or discard a delivered connection.
    local function finish_cleanup()
        if not request:is_retired() then
            return nil, failure("pending", "persistent client startup has not retired")
        end
        return lease and lease:close() or nil
    end
    return request, finish_cleanup
end

-- Hard-links the socket into a private directory beside it, so every later
-- command reaches the daemon whose socket was checked even if the path is
-- replaced. Only a socket the caller named can be pinned.
local function pin(state)
    local socket = state.options.socket
    local stat, err = fs(state, "fs_lstat", { socket }):await()
    if not stat or stat.type ~= "socket" then
        return nil, failure("invalid_endpoint", "endpoint path is not an accessible socket", err)
    end
    if not precise_integer(stat.dev) or not precise_integer(stat.ino) then
        return nil, failure("uncertain_generation", "socket identity is not represented precisely")
    end
    state.stat = { dev = stat.dev, ino = stat.ino }
    local parent = socket:match("^(.*)/[^/]+$")
    local directory
    directory, err = fs(state, "fs_mkdtemp", { parent .. PIN_DIRECTORY }, function(value)
        state.directory = value
    end):await()
    if not directory then
        return nil, err
    end
    stat, err = fs(state, "fs_lstat", { directory }):await()
    if not stat or stat.type ~= "directory" or stat.mode % 512 ~= 448 then
        return nil, failure("filesystem_error", "endpoint pin directory must have mode 0700", err)
    end
    state.alias = directory .. PIN_SOCKET
    local linked
    linked, err = fs(state, "fs_link", { socket, state.alias }):await()
    if not linked then
        return nil, err
    end
    return verify(state)
end

---@param getenv? fun(name: string): string? Reads the process environment; tests replace it.
---@param context? {operation: string, executable?: libtmux._internal.ExecutableSearch}
function M.bind(runtime, options, getenv, context)
    local captured = context and context.executable
    local operation_name = context and context.operation or "endpoint.bind"
    local copied, validation_error = options_copy(options, captured)
    if copied then
        copied, validation_error = choose_socket(copied, getenv or os.getenv)
    end
    if context and validation_error then
        validation_error.operation = operation_name
    end
    local state = {
        runtime = runtime,
        uv = runtime._driver.uv,
        options = copied,
        pending = 0,
        active = 0,
        clients = {},
        client_count = 0,
    }
    local request = runtime:_operation(function(rt, operation)
        if not copied then
            return nil, validation_error
        end
        local binary = copied.binary
        if captured then
            local err
            binary, err = M.find_executable(rt, captured, operation_name)
            if not binary then
                return nil, err
            end
        elseif not state.uv then
            return nil,
                lookup_failure(
                    "unsupported",
                    "endpoint requires asynchronous filesystem support",
                    operation_name
                )
        end
        local lease, err = rt:_resource(function(done)
            invalidate(state, "endpoint resource closed", "endpoint_closed")
            state.closing, state.done = true, done
            cleanup(state)
        end)
        if not lease then
            return nil, err
        end
        state.lease = lease
        local valid
        if copied.socket then
            valid, err = pin(state)
            if not valid then
                return nil, err
            end
        end
        state.endpoint = {
            binary = binary,
            socket = state.alias,
            name = copied.name,
            config = copied.config,
            no_start = true,
        }
        state.evidence, err = read_evidence(state, operation)
        if not state.evidence then
            return nil, err
        end
        valid, err = verify(state)
        if not valid then
            return nil, err
        end
        state.generation, err = identity.generation(state.evidence)
        if not state.generation then
            return nil, err
        end
        state.methods = Bound
        local bound = setmetatable({}, {
            __metatable = "libtmux.Endpoint",
            __index = function(_, key)
                return state.methods[key]
            end,
        })
        bindings[bound], state.bound = state, true
        return bound
    end, { operation = operation_name, effect = "not_sent" })
    request:_on_retire(function()
        if state.lease and not state.bound then
            state.lease:close()
        end
    end)
    return request
end

return M
