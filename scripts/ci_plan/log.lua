local proc = require("support.proc")
local M = {}

function M.run(path, argv, out, err)
    local file, open_error = io.open(path, "wb")
    if not file then
        err:write("log: ", tostring(open_error), "\n")
        return 1
    end
    local failure
    local function write(chunk)
        local _, file_error = file:write(chunk)
        local _, flush_file_error = file:flush()
        local _, output_error = out:write(chunk)
        local _, flush_output_error = out:flush()
        failure = failure or file_error or flush_file_error or output_error or flush_output_error
    end
    local ok, result = pcall(proc.run, argv, { output = write })
    if not ok then
        write("log: " .. tostring(result) .. "\n")
    end
    local _, close_error = file:close()
    if failure or close_error then
        err:write("log: ", tostring(failure or close_error), "\n")
        return 1
    end
    if not ok then
        return 1
    end
    return result.signal == 0 and result.code or 128 + result.signal
end

return M
