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
local menu_items = {}
cp:addToMainMenu(menu_items)
local function help(items)
    for _, entry in ipairs(items or {}) do
        if entry.text == "Send device log to server" then return entry.help_text end
        local nested = type(entry.sub_item_table) == "table" and help(entry.sub_item_table)
        if nested then return nested end
    end
end
local desc = help(menu_items.crossplay.sub_item_table)
check("help explains passive logging even in a book", desc and desc:find("book open", 1, true)
    and not desc:find("never with", 1, true) and desc:find("do not wake", 1, true))
local Battery = require("crossplay_battery")
local saved, samples = 0, 0
local save = cp.save
cp.save = function(...) saved = saved + 1; return save(...) end
local checkpoint = Battery.checkpoint
if checkpoint then
    Battery.checkpoint = function(trace, page)
        samples = samples + 1
        -- Simulate three minutes passing without a timer or a slow test.
        if samples == 1 then
            trace.start.last = trace.start.last - 180
            trace.start.t = trace.start.t - 180
        end
        checkpoint(trace, page)
    end
end
cp:handleEvent(Event:new("PageUpdate", 12))
cp:handleEvent(Event:new("PageUpdate", 13))
cp:handleEvent(Event:new("FrontlightStateChanged"))
cp:handleEvent(Event:new("NetworkDisconnected"))
check("page/light/disconnect events: no save or log", samples == 4 and saved == 0 and #logged == 2)
if checkpoint then Battery.checkpoint = checkpoint end
cp.settings.send_log = true
cp.getCredentials = function() return nil, "no login in the test" end
cp:uploadLogWrapped(false)
check("log line before an upload", logged[3] and logged[3]:find("(log", 1, true) ~= nil, logged[3])
check("same upload line includes page count and gauge checkpoint", logged[3] and logged[3]:match("pages=2 .+samples=%d+:%d+:") ~= nil, logged[3])
cp.settings.send_log = false
cp:uploadLogWrapped(false)
check("no line when log sending is off", #logged == 3, #logged)
Battery.checkpoint = function() samples = samples + 1 end
local before = samples
cp:handleEvent(Event:new("PageUpdate", 14))
check("logging switch disables event sampling", samples == before)
Battery.checkpoint = checkpoint
io.stderr:write(failed == 0 and "BATTERY PASS\n" or ("BATTERY FAIL " .. failed .. "\n"))
UIManager:quit()
