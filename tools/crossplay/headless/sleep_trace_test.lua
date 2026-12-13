-- The sleep trace: one log line per sleep request saying whether it locked, bounced or slept, headless.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/sleep_trace_test.lua SHOTS
local UIManager = require("ui/uimanager")
local Device = require("device")
local Event = require("ui/event")
local FM = require("apps/filemanager/filemanager")
local logger = require("logger")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local Core = FM.instance.buttonshortcuts.Core
local sleeps = 0
Device.suspend = function() sleeps = sleeps + 1 end

local lines = {}
local orig_info = logger.info
logger.info = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    lines[#lines + 1] = table.concat(parts, " ")
    return orig_info(...)
end
local function traces()
    local out = {}
    for _, l in ipairs(lines) do if l:find("SLEEP trace:", 1, true) then out[#out + 1] = l end end
    return out
end

local real_time = os.time
local offset = 0
os.time = function(...) if select("#", ...) > 0 then return real_time(...) end return real_time() + offset end

local function finish()
    os.time = real_time
    logger.info = orig_info
    io.stderr:write(failed == 0 and "SLEEP TRACE PASS\n" or ("SLEEP TRACE FAIL " .. failed .. "\n"))
    UIManager:quit()
end

-- 1. A bounce: locked, something arrives, resumed 0.3 s later with the wall clock not ahead of the monotonic one.
Core.sleepNow("TEST press 1")
UIManager:scheduleIn(0.1, function()
    UIManager:sendEvent(Event:new("TraceProbe"))
    UIManager:broadcastEvent(Event:new("Suspend"))
    UIManager:scheduleIn(0.3, function()
        UIManager:broadcastEvent(Event:new("Resume"))
        UIManager:scheduleIn(0.2, function()
            local t = traces()
            check("one trace line for the bounce", #t == 1, "lines=" .. #t)
            local l = t[1] or ""
            check("it says BOUNCED", l:find("BOUNCED", 1, true) ~= nil)
            check("it says locked after a time", l:find("locked after %d") ~= nil)
            check("it lists the event that arrived", l:find("TraceProbe @", 1, true) ~= nil, l:sub(1, 160))
            check("the real sleep was asked for once", sleeps == 1, "sleeps=" .. sleeps)
            check("a second Resume adds no second line", (function()
                UIManager:broadcastEvent(Event:new("Resume"))
                return #traces() == 1
            end)())

            -- 2. A real sleep: the wall clock jumps 120 s while the monotonic one does not.
            Core.sleep_guard_until = 0
            Core.sleepNow("TEST press 2")
            UIManager:scheduleIn(0.1, function()
                UIManager:broadcastEvent(Event:new("Suspend"))
                offset = 120
                UIManager:broadcastEvent(Event:new("Resume"))
                UIManager:scheduleIn(0.2, function()
                    local t2 = traces()
                    check("a second trace line for the real sleep", #t2 == 2, "lines=" .. #t2)
                    local l2 = t2[2] or ""
                    check("it says slept", l2:find(": slept", 1, true) ~= nil and not l2:find("BOUNCED", 1, true), l2:sub(1, 170))
                    local asleep = tonumber(l2:match("CPU asleep about (%d+) s"))
                    check("it reports about 120 s of CPU sleep (the wall clock ticks in whole seconds)", asleep ~= nil and asleep >= 118 and asleep <= 122, "asleep=" .. tostring(asleep))

                    -- 3. The firmware never locks.
                    Core.TRACE_LOCK_WAIT_S = 0.3
                    Core.sleep_guard_until = 0
                    Core.sleepNow("TEST press 3")
                    UIManager:scheduleIn(0.7, function()
                        local t3 = traces()
                        check("a third trace line when the lock never comes", #t3 == 3, "lines=" .. #t3)
                        check("it says the firmware did not lock", (t3[3] or ""):find("did not lock", 1, true) ~= nil)
                        -- a later Resume must not turn that into a second line
                        UIManager:broadcastEvent(Event:new("Resume"))
                        check("and a later Resume adds nothing", #traces() == 3)
                        finish()
                    end)
                end)
            end)
        end)
    end)
end)
