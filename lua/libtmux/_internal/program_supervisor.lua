-- This file runs in a dedicated tmux pane or as its pipe-pane reader.
local host = rawget(_G, "vim")
local cpath_env = "LIBTMUX_LUA_PROGRAM_CPATH"
local cpath = os.getenv(cpath_env)
if cpath and not host then
    package.cpath = cpath .. ";" .. package.cpath
end
---@type any
---@diagnostic disable-next-line: different-requires
local uv = host and (host.uv or host.loop) or require("luv")
if cpath then
    assert(uv.os_unsetenv(cpath_env))
end
local identity_env = "LIBTMUX_LUA_PROGRAM_TOKEN"
local tmux_env = "LIBTMUX_LUA_PROGRAM_TMUX"
local grant_header_bytes = 8
local max_environment_bytes = 1024 * 1024
local start_budget = 2000
local grace = 100
local reap_budget = 750
local receipt_budget = 2000

local function close(handle)
    if handle and not handle:is_closing() then
        handle:close()
    end
end

local function token(value)
    return type(value) == "string" and #value == 32 and value:match("^[0-9a-f]+$")
end

-- A program can signal its own process group, which holds this process too.
-- The library stops a program through the socket, so no signal but a hangup
-- means anything here. libuv resets them all in the spawned program. Signals
-- that report a fault of this process are missing. Not every host has each.
local group_signals = {}
local ignored = "INT QUIT TERM USR1 USR2 ALRM ABRT VTALRM PROF XCPU XFSZ SYS TRAP IO PWR STKFLT"
for name in ignored:gmatch("%S+") do
    group_signals[#group_signals + 1] = uv.constants["SIG" .. name]
end

-- Neovim quits by itself on some of them, also beside another handler. This
-- is a dedicated process, so it ignores them, and the wait loop sees a hangup.
local function ignore_signals()
    local ok, ffi = pcall(require, "ffi")
    if ok then
        ffi.cdef([[
            typedef void (*libtmux_signal_handler)(int);
            libtmux_signal_handler signal(int, libtmux_signal_handler);
        ]])
        for _, signal in ipairs({ uv.constants.SIGHUP, unpack(group_signals) }) do
            local previous = ffi.C.signal(signal, ffi.cast("libtmux_signal_handler", 1))
            assert(ffi.cast("intptr_t", previous) ~= -1)
        end
    end
end

local function now()
    return tonumber(uv.hrtime()) / 1e6
end

local function read_proc(path)
    local fd = uv.fs_open(path, "r", 0)
    if not fd then
        return nil
    end
    local data = uv.fs_read(fd, 8192, 0)
    uv.fs_close(fd)
    return data
end

local function child_identity(pid)
    local stat = read_proc(("/proc/%d/stat"):format(pid))
    local tail = stat and stat:match("^%d+ .+%) (.+)$")
    if tail then
        local fields = {}
        for field in tail:gmatch("%S+") do
            fields[#fields + 1] = field
        end
        -- The tail starts with the state in field 3 of /proc/<pid>/stat.
        return tonumber(fields[2]), fields[20]
    end
end

-- Linux can give this dedicated process its orphaned descendants. A pidfd
-- holds the identity across the ownership recheck and subsequent signal.
local function linux_tree(pid)
    local lua_jit = rawget(_G, "jit")
    local arch = lua_jit and lua_jit.arch
    if not (arch == "x64" or arch == "arm64") or uv.os_uname().sysname ~= "Linux" then
        return nil
    end
    local ok, ffi = pcall(require, "ffi")
    if not ok then
        return nil
    end
    ffi.cdef([[
        long syscall(long number, ...);
        int prctl(int option, ...);
        int getpgrp(void);
        int getsid(int pid);
        int waitpid(int pid, int *status, int options);
        int close(int fd);
    ]])
    local libc, long = ffi.C, ffi.typeof("long")
    -- Linux UAPI: asm-generic/unistd.h (__NR_pidfd_*), linux/prctl.h
    -- (PR_SET_CHILD_SUBREAPER), linux/wait.h (WNOHANG), asm-generic/errno-base.h (ECHILD).
    local pidfd_open, pidfd_send_signal = 434, 424
    local set_child_subreaper, nohang, no_children = 36, 1, 10
    local children = ("/proc/self/task/%d/children"):format(pid)
    if libc.getpgrp() ~= pid or libc.getsid(0) ~= pid or read_proc(children) == nil then
        return nil
    end
    local function open_pidfd(id)
        return libc.syscall(pidfd_open, long(id), long(0))
    end
    local probe = open_pidfd(pid)
    if probe < 0 then
        return nil
    end
    libc.close(probe)
    if libc.prctl(set_child_subreaper, long(1), long(0), long(0), long(0)) ~= 0 then
        return nil
    end
    local function signal_children(signal)
        for text in (read_proc(children) or ""):gmatch("%d+") do
            local id = assert(tonumber(text))
            local owner, birth = child_identity(id)
            if owner == pid and birth then
                local fd = open_pidfd(id)
                if fd >= 0 then
                    local current_owner, current_birth = child_identity(id)
                    if current_owner == pid and current_birth == birth then
                        libc.syscall(pidfd_send_signal, long(fd), long(signal), long(0), long(0))
                    end
                    libc.close(fd)
                end
            end
        end
    end
    return function(signal)
        local result = 0
        for _ = 1, 64 do
            result = libc.waitpid(-1, nil, nohang)
            if result <= 0 then
                break
            end
        end
        if result == -1 and ffi.errno() == no_children then
            return true
        end
        if signal and result >= 0 then
            signal_children(signal)
        end
        return false
    end
end

local function relay(socket, output_token, finish)
    local input, peer = assert(uv.new_pipe(false)), assert(uv.new_pipe(false))
    local function done()
        close(input)
        close(peer)
        finish()
    end
    local function read()
        if
            not input:read_start(function(err, bytes)
                input:read_stop()
                if err or not bytes then
                    done()
                    return
                end
                -- Stop reading while one chunk is outstanding.
                if
                    not peer:write(bytes, function(write_error)
                        if write_error then
                            done()
                        elseif not input:is_closing() then
                            read()
                        end
                    end)
                then
                    done()
                end
            end)
        then
            done()
        end
    end
    assert(input:open(0))
    assert(peer:connect(socket, function(err)
        if err or not peer:read_start(done) then
            done()
        elseif
            not peer:write("output " .. output_token .. "\n", function(write_error)
                if write_error then
                    done()
                elseif not input:is_closing() then
                    read()
                end
            end)
        then
            done()
        end
    end))
end

local function spawn_environment(payload)
    if payload == "" then
        return true
    end
    local overlay = uv.os_environ()
    local cursor, count = 1, 0
    while cursor <= #payload do
        local separator = payload:find("\000", cursor, true)
        if not separator then
            return false
        end
        local entry = payload:sub(cursor, separator - 1)
        local name, value = entry:match("^([A-Za-z_][A-Za-z0-9_]*)=(.*)$")
        count = count + 1
        if not name or #name > 256 or count > 128 then
            return false
        elseif name == identity_env or name == cpath_env or name == tmux_env then
            return false
        end
        overlay[name] = value
        cursor = separator + 1
    end
    local environment = {}
    for name, value in pairs(overlay) do
        environment[#environment + 1] = name .. "=" .. value
    end
    return true, environment
end

-- The authenticated grant carries a fixed-size length and NUL-delimited entries.
local function grant_parser(on_payload)
    local header, remaining, pieces = "", nil, {}
    return function(bytes)
        if not remaining then
            local needed = grant_header_bytes - #header
            header = header .. bytes:sub(1, needed)
            if header:sub(1, 1) ~= "S" then
                return nil
            end
            if #header < grant_header_bytes then
                return ""
            end
            remaining = tonumber(header:match("^S(%d+)$"))
            if not remaining or remaining > max_environment_bytes then
                return nil
            end
            bytes = bytes:sub(needed + 1)
        end
        local size = math.min(#bytes, remaining)
        if size > 0 then
            pieces[#pieces + 1] = bytes:sub(1, size)
            remaining = remaining - size
        end
        if remaining > 0 then
            return ""
        end
        local payload = table.concat(pieces)
        pieces = nil
        if not on_payload(payload) then
            return nil
        end
        return bytes:sub(size + 1)
    end
end

local function supervise(socket, fence, executable, args, finish)
    local identity = os.getenv(identity_env)
    if not token(identity) then
        finish()
        return
    end
    assert(uv.os_unsetenv(identity_env))
    local length, paths = (os.getenv(tmux_env) or "0:"):match("^(%d+):(.*)$")
    local tmux, server = paths:sub(1, tonumber(length)), paths:sub(tonumber(length) + 1)
    if server == "" then
        server = (os.getenv("TMUX") or ""):match("^(.+),%d+,%d+$")
    end
    uv.os_unsetenv(tmux_env)
    local pid = uv.os_getpid()
    local reap = linux_tree(pid)
    local peer = assert(uv.new_pipe(false))
    local clock = assert(uv.new_timer())
    local signals = {}
    local child, terminal, remover
    local phase, lost, stopping = "permission", false, false

    local function done()
        phase = "closed"
        close(peer)
        close(clock)
        close(terminal)
        close(remover)
        for _, signal in ipairs(signals) do
            close(signal)
        end
        finish()
    end

    -- The program never started, and the library may not know this pane. tmux
    -- removes it only while it still runs this process. Nothing stops the client,
    -- because tmux 3.5 to 3.7 crash when a hook prints for a stopped client.
    local function abandon()
        phase = "abandoned"
        local pane = os.getenv("TMUX_PANE")
        remover = pane
            and server
            and uv.spawn(tmux, {
                args = {
                    "-S",
                    server,
                    "if-shell",
                    "-F",
                    "-t",
                    pane,
                    ("#{&&:#{!=:#{remain-on-exit},off},#{==:#{pane_pid},%d}}"):format(pid),
                    "kill-pane -t " .. pane,
                },
                detached = true,
            }, done)
        if remover then
            clock:start(reap_budget, 0, done)
        else
            done()
        end
    end

    local function stop()
        if phase == "permission" then
            abandon()
        elseif phase == "receipt" then
            done()
        elseif child and not stopping then
            stopping = true
            child:kill("sigterm")
            clock:start(grace, 0, function()
                if child then
                    child:kill("sigkill")
                end
            end)
        end
    end

    -- tmux took the terminal away. It still is one if the program sent SIGHUP.
    local function hangup()
        if uv.guess_handle(1) == "tty" then
            return
        elseif phase == "permission" or phase == "abandoned" then
            done()
        else
            stop()
        end
    end

    local function disconnected()
        lost = true
        close(peer)
        stop()
    end

    local function send(frame, after)
        if
            not peer:write(frame, function(err)
                if err then
                    disconnected()
                elseif after and phase ~= "closed" then
                    after()
                end
            end)
        then
            disconnected()
        end
    end

    local function report(status, clean)
        if lost then
            done()
            return
        end
        phase = "receipt"
        clock:start(receipt_budget, 0, done)
        if not clean then
            send("cleanup_failed ETIMEDOUT\n" .. status, done)
            return
        end
        send(status, function()
            terminal = uv.new_tty(1, false)
            if not terminal then
                done()
                return
            end
            -- Private OSC 697 framing marker matching program_channel.lua.
            local marker = "\027]697;libtmux-program=" .. fence .. "\007"
            if
                not terminal:write(marker, function(err)
                    if err then
                        done()
                    end
                end)
            then
                done()
            end
        end)
    end

    local function exited(code, signal)
        close(child)
        child = nil
        clock:stop()
        phase = "reaping"
        local status = signal == 0 and ("exit %d\n"):format(code) or ("signal %d\n"):format(signal)
        if not reap or reap(15) then
            report(status, true)
            return
        end
        local started = now()
        clock:start(10, 10, function()
            local elapsed = now() - started
            if reap(elapsed >= grace and 9 or nil) then
                report(status, true)
            elseif elapsed >= reap_budget then
                report(status, false)
            end
        end)
    end

    local function start(payload)
        local valid, environment = spawn_environment(payload)
        if not valid then
            return false
        end
        phase = "running"
        clock:stop()
        local _, cause
        child, _, cause = uv.spawn(executable, {
            args = args,
            env = environment,
            stdio = { 0, 1, 2 },
        }, exited)
        if child then
            send("started\n")
        else
            local name = type(cause) == "string" and cause:match("^[A-Z0-9_]+$") or "UNKNOWN"
            phase = "receipt"
            send("spawn_failed " .. name .. "\n", done)
        end
        return true
    end

    local seen_grant = false
    local grant = grant_parser(start)

    local function command(err, bytes)
        if err or not bytes then
            disconnected()
            return
        end
        if phase == "permission" then
            if not seen_grant and bytes == "X" then
                stop()
                return
            end
            if bytes ~= "" then
                seen_grant = true
            end
            bytes = grant(bytes)
        end
        if not bytes or #bytes > 8 then
            disconnected()
            return
        end
        for byte in bytes:gmatch(".") do
            if byte == "X" then
                stop()
            elseif byte == "A" and phase == "receipt" then
                done()
            else
                disconnected()
            end
            if phase == "closed" or lost then
                return
            end
        end
    end

    local function watch(name, callback)
        local signal = assert(uv.new_signal())
        signals[#signals + 1] = signal
        assert(signal:start(name, callback))
    end
    watch("sigpipe", function() end)
    if host then
        ignore_signals()
    else
        watch("sighup", hangup)
        for _, signal in ipairs(group_signals) do
            watch(signal, function() end)
        end
    end
    clock:start(start_budget, 0, abandon)
    assert(peer:connect(socket, function(err)
        if err or not peer:read_start(command) then
            disconnected()
        else
            -- The library closes the connection when the launch has no time left.
            clock:stop()
            send(("hello %s %d %s\n"):format(identity, pid, reap and "tree" or "direct"))
        end
    end))
    return hangup
end

if select("#", ...) == 1 and ... == "libtmux._internal.program_supervisor" then
    return {
        _grant_parser = grant_parser,
    }
end

local mode, socket, id = arg[1], arg[2], arg[3]
assert(socket and token(id), "invalid program supervisor endpoint")
local finished, hangup = false, nil
local function finish()
    finished = true
end
if mode == "output" then
    relay(socket, id, finish)
else
    assert(mode == "status" and arg[4], "invalid program supervisor command")
    local args = {}
    for index = 5, #arg do
        args[#args + 1] = arg[index]
    end
    hangup = supervise(socket, id, arg[4], args, finish)
end
if host then
    while not finished do
        host.wait(1000, function()
            if hangup then
                hangup()
            end
            return finished
        end, 10, true)
    end
else
    uv.run("default")
end
