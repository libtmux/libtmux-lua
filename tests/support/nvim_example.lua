-- luacheck: globals vim
-- Run the example and leave after its runtime has finished cleanup.
local message = "Neovim example did not report"
local runtime
local reported, expired = false, false
local watchdog = (vim.uv or vim.loop).new_timer()
watchdog:start(700, 0, function()
    vim.schedule(function()
        if not reported then
            expired = true
            io.stderr:write(message, "\n")
            runtime:close(message)
        end
    end)
end)
vim.notify = function(text, level)
    reported = true
    watchdog:close()
    if not expired then
        io.stdout:write(text, "\n")
    end
    vim.schedule(function()
        vim.cmd((expired or level == vim.log.levels.ERROR) and "cquit 1" or "qall!")
    end)
end
runtime = assert(dofile("examples/nvim_snapshot.lua"))
