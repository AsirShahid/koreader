-- Battery lines in the real KOReader: start, Suspend, Resume and before a log upload, headless.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/battery_test.lua SHOTS
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local FM = require("apps/filemanager/filemanager")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-52s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local logged = {}
local logger = require("logger")
local orig_info = logger.info
logger.info = function(...)
    local s = table.concat((function(...) local t = {} for i = 1, select("#", ...) do t[i] = tostring(select(i, ...)) end return t end)(...), " ")
    if s:find("CrossPlay BATTERY", 1, true) then logged[#logged + 1] = s end
    return orig_info(...)
end
local cp = FM.instance.crossplay
check("start reading kept in settings", type(cp.settings.battery_last) == "table" and cp.settings.battery_last.pct ~= nil,
    cp.settings.battery_last and tostring(cp.settings.battery_last.pct))
UIManager:broadcastEvent(Event:new("Suspend"))
UIManager:broadcastEvent(Event:new("Resume"))
check("sleep line", logged[1] and logged[1]:find("(sleep", 1, true) ~= nil, logged[1])
check("wake line with the change", logged[2] and logged[2]:find("(wake; was ", 1, true) ~= nil, logged[2])
cp.settings.send_log = true
cp.getCredentials = function() return nil, "no login in the test" end
cp:uploadLogWrapped(false)
check("log line before an upload", logged[3] and logged[3]:find("(log", 1, true) ~= nil, logged[3])
cp.settings.send_log = false
cp:uploadLogWrapped(false)
check("no line when log sending is off", #logged == 3, #logged)
io.stderr:write(failed == 0 and "BATTERY PASS\n" or ("BATTERY FAIL " .. failed .. "\n"))
UIManager:quit()
