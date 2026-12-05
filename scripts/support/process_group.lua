-- Hold the kernel identity of a detached child’s group through process exit and pipe drain.
local uv = require("support.uv")
local M = {}

local linux = uv.os_uname().sysname == "Linux"
local ffi, pidfd_open, pidfd_send_signal
if linux then
    local loaded, module = pcall(require, "ffi")
    if loaded then
        ffi = module
    end
end
if ffi then
    ffi.cdef([[
        int pidfd_open(int pid, unsigned int flags);
        int pidfd_send_signal(int fd, int sig, void *info, unsigned int flags);
        int close(int fd);
        char *strerror(int errnum);
    ]])
    local found, open, send = pcall(function()
        return ffi.C.pidfd_open, ffi.C.pidfd_send_signal
    end)
    if found then
        pidfd_open, pidfd_send_signal = open, send
    end
end

-- Linux UAPI values for group-directed pidfd signals and a missing process.
local PIDFD_SIGNAL_PROCESS_GROUP, ESRCH = 4, 3

---@class support.ProcessGroup
---@field pid integer
---@field fd? integer
---@field signalled? boolean
local Group = {}
Group.__index = Group

local function send(fd, signal)
    if pidfd_send_signal(fd, signal, nil, PIDFD_SIGNAL_PROCESS_GROUP) == 0 then
        return true
    end
    local code = ffi.errno()
    if code == ESRCH then
        return false
    end
    return nil, ffi.string(ffi.C.strerror(code))
end

--- Linux process state and group recorded in procfs.
---@param pid integer
---@return string? state
---@return integer? group
function M.status(pid)
    local file = io.open(("/proc/%d/stat"):format(pid), "rb")
    if not file then
        return
    end
    local text = file:read("*a")
    file:close()
    if not text then
        return
    end
    local state, group = text:match("^%d+ %(.*%) (%S) %d+ (%d+)")
    return state, tonumber(group)
end

---@param state string
---@return boolean
function M.exited(state)
    return state == "Z" or state == "X" or state == "x"
end

-- The kernel can still address a group containing only unreaped processes.
local function has_live_member(pgid)
    local scan = uv.fs_scandir("/proc")
    if not scan then
        return true
    end
    for name in
        function()
            return uv.fs_scandir_next(scan)
        end
    do
        local pid = tonumber(name)
        if pid then
            local state, group = M.status(pid)
            if group == pgid and state and not M.exited(state) then
                return true
            end
        end
    end
    return false
end

--- Record the group before the event loop can reap its leader.
---@param pid integer
---@return support.ProcessGroup
function M.open(pid)
    local group = setmetatable({ pid = pid }, Group)
    if pidfd_open then
        local fd = pidfd_open(pid, 0)
        if fd >= 0 then
            if send(fd, 0) then
                group.fd = fd
            else
                ffi.C.close(fd)
            end
        end
    end
    return group
end

--- Signal the anchored group or a group whose leader the caller still owns.
---@param leader_running boolean
---@return boolean stopped
---@return string? failure
function Group:kill(leader_running)
    if self.fd then
        local signalled, failure = send(self.fd, uv.constants.SIGKILL)
        self.signalled = signalled ~= nil
        return self.signalled, failure
    end
    if self.signalled then
        return true
    end
    if not leader_running then
        if self:gone() then
            return true
        end
        local operation = ("cleanup of process group %d after leader exit"):format(self.pid)
        return false, operation .. " requires process-group pidfd signals"
    end
    local signalled, failure, name = uv.kill(-self.pid, "sigkill")
    self.signalled = signalled or name == "ESRCH"
    if self.signalled then
        return true
    end
    return false, failure
end

--- Whether the group is confirmed gone.
---@return boolean
function Group:gone()
    if self.fd then
        local present = send(self.fd, 0)
        return present == false or (self.signalled == true and not has_live_member(self.pid))
    end
    if self.signalled and linux then
        return not has_live_member(self.pid)
    end
    -- Absence is conclusive even when the number is no longer anchored.
    local _, _, name = uv.kill(-self.pid, 0)
    return name == "ESRCH"
end

function Group:close()
    if self.fd then
        ffi.C.close(self.fd)
        self.fd = nil
    end
end

return M
