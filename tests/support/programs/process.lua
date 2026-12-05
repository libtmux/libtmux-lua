-- The child programs that tests/integration/process.lua runs through the library, each a byte-exact
-- stand-in for a command.
--   process.lua arguments ARGUMENT...  writes the arguments joined by "|"
--   process.lua echo                   copies standard input to standard output, writes "err\0\255"
--                                      to standard error
--   process.lua partial                writes "partial" and exits with status 17
--   process.lua drain                  exits at once and leaves a descendant that holds standard
--                                      output until its owner closes LIBTMUX_RELEASE_FIFO
-- The launcher reports the descendant's pid before it exits, both in LIBTMUX_DESCENDANT_PID and
-- on standard output.
-- Neovim starts its children without LUA_CPATH, so the tests pass it on under another name.
local cpath = os.getenv("LIBTMUX_TEST_LUA_CPATH")
if cpath then
    package.cpath = cpath .. ";" .. package.cpath
end
---@type any
---@diagnostic disable-next-line: different-requires
local uv = require("luv")
local mode = ...

if mode == "arguments" then
    io.stdout:write(table.concat(arg, "|", 2))
    io.stdout:flush()
elseif mode == "echo" then
    local data = uv.fs_read(0, 100, -1) or ""
    io.stdout:write(data)
    io.stdout:flush()
    io.stderr:write("err\0\255")
    io.stderr:flush()
elseif mode == "partial" then
    io.stdout:write("partial")
    io.stdout:flush()
    os.exit(17)
elseif mode == "drain" then
    -- Pass an open reader so the owner can release it before cat is scheduled.
    local record = assert(io.open(assert(os.getenv("LIBTMUX_DESCENDANT_PID")), "w"))
    local release = assert(uv.fs_open(assert(os.getenv("LIBTMUX_RELEASE_FIFO")), "r", 0))
    local handle, pid = uv.spawn("/bin/cat", {
        stdio = { release, 1, 2 },
        detached = true,
    }, function() end)
    assert(uv.fs_close(release))
    assert(handle, pid)
    handle:unref()
    -- luv returns the pid as a float, which Lua 5.4 and later print with a trailing ".0".
    local text = ("%d"):format(pid)
    assert(record:write(text))
    assert(record:close())
    io.stdout:write(text, "\n")
    io.stdout:flush()
    os.exit(0)
else
    error("unknown program " .. tostring(mode))
end
