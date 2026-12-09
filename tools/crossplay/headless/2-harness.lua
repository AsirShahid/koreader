-- Harness patch: runs the Lua file named by $KO_HARNESS once the UI is up (headless tests only).
local script = os.getenv("KO_HARNESS")
if script and script ~= "" then
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(1.5, function()
        local ok, err = pcall(dofile, script)
        if not ok then
            io.stderr:write("HARNESS ERROR " .. tostring(err) .. "\n")
            UIManager:quit()
        end
    end)
end
