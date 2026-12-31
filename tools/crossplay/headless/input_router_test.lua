-- The input router (crossplay_input.lua) in the real KOReader with both plugins, and the load-order bug it fixes:
-- a tap in the library's top left corner on the LOCKED screen toggled the front light (the corner wrapper was the
-- outer one, so it saw the tap before the lock) and never reached the lock. The lock's sleep screen is drawn with no
-- widget in the window stack, so the library still counts as on top while locked.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/input_router_test.lua SHOTS 90
local Device = require("device")
local UI = require("ui/uimanager")
local time = require("ui/time")
local Key = require("device/key")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-78s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local logs = {}
local logger = require("logger")
local orig_info, orig_err = logger.info, logger.err
local function capture(orig)
    return function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        logs[#logs + 1] = table.concat(parts, " ")
        return orig(...)
    end
end
logger.info, logger.err = capture(orig_info), capture(orig_err)
local function logged(pattern, from)
    for i = #logs, (from or 1), -1 do
        if logs[i]:find(pattern, 1, true) then return logs[i] end
    end
end

local FM = require("apps/filemanager/filemanager").instance
local plugin = FM.buttonshortcuts
local Core = plugin.Core
local Input = require("crossplay_input")
local Corner = require("crossplay_corner")
local NativeApp = require("crossplay_nativeapp")
local NW = require("crossplay_nativewifi")

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        logger.info, logger.err = orig_info, orig_err
        io.stderr:write(string.format("INPUT ROUTER %s: %d checks, %d failed\n", failed == 0 and "PASS" or "FAIL", checks, failed))
        UI:quit()
        return
    end
    UI:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run(i + 1)
    end)
end

local function clear()
    for i = #UI._window_stack, 1, -1 do
        local e = UI._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UI:close(e.widget) end
    end
end
local function key(k, what) return Event:new(what, Key:new(k, {})) end
local function tap(k)
    UI:handleInputEvent(key(k, "KeyPress"))
    UI:handleInputEvent(key(k, "KeyRelease"))
end
local function tapAt(x, y)
    UI:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = time.realtime(),
    }))
end

local boot = time.s(100)
local light, starts, ends = 26, 0, 0
local toggles, rotates = 0, 0
local lock

-- 1. The chain as the two plugins left it at start.
step(0.8, function()
    clear()
    check("one wrapper on UIManager.sendEvent: the router's", Input.installed and UI.sendEvent == Input.wrapper)
    local src = Input.orig and debug.getinfo(Input.orig, "S").short_src or ""
    check("... above KOReader's own sendEvent, with no wrapper between", src:find("uimanager.lua", 1, true) ~= nil, src)
    check("the order is fixed: lock, power, window, touch, corners, home, light, keys",
        table.concat(Input.ORDER, " > ") == "lock > power > window > touch > corners > home > light > keys")
    check("both plugins registered their stages (window only on the Verta)",
        Input.describe() == "lock > power > window > touch > corners > home > light > keys (registered: lock, power, touch, corners, home, light, keys)", Input.describe())
    -- Observers see every event after the lock stage and never consume: the sleep trace (buttonshortcuts) and the
    -- touch counts (crossplay_touchlog.lua, 0.5.10).
    local names = {}
    for _i, o in ipairs(Input.observers) do names[#names + 1] = o.name end
    table.sort(names)
    check("the trace and the touch counts are observers, not stages", table.concat(names, ",") == "touchlog,trace", table.concat(names, ","))
    check("buttonshortcuts has no wrapper of its own any more", type(Core.orig_sendEvent) == "function" and Core.stageKeys ~= nil)
    Input.chain_pending = true
    local from = #logs + 1
    UI:sendEvent(Event:new("Dummy"))
    check("the chain is logged once, at the first event",
        logged("CrossPlay INPUT chain: lock > power > window > touch > corners > home > light > keys (registered: lock, power, touch, corners, home, light, keys)", from) ~= nil)
    local n = #logs
    UI:sendEvent(Event:new("Dummy"))
    check("... and not again", not logged("CrossPlay INPUT chain", n + 1))
    check("the library corners are installed", FM._crossplay_lib_installed == true and Corner.lib_zones ~= nil)
    check("the library is on top", Corner.libraryOnTop() ~= nil)
    -- Count what the corner taps do.
    local light_tap, rotate_tap = Corner.onLightTap, Corner.onLibraryTap
    Corner.onLightTap = function(...) toggles = toggles + 1; return light_tap(...) end
    Corner.onLibraryTap = function(...) rotates = rotates + 1; return rotate_tap(...) end
end)

-- 2. The same Verta setup as verta_lock_test: direct boot, a simulated clock and light, no screen saver picture.
step(0.3, function()
    time.boottime_or_realtime = function() return boot end
    local fake = { frontlightIntensity = function() return light end, setIntensityHW = function(_, v) light = v end }
    Device.model = "PB635"
    Device.getPowerDevice = function() return fake end
    Device.suspend = function() end
    local broadcast = UI.broadcastEvent
    UI.broadcastEvent = function(self, ev)
        if ev.handler == "onSuspend" then starts = starts + 1 end
        if ev.handler == "onResume" then ends = ends + 1 end
        return broadcast(self, ev)
    end
    -- "Off" sleep screen with no message: nothing is pushed over the library while locked.
    G_reader_settings:saveSetting("screensaver_type", "disable")
    G_reader_settings:saveSetting("screensaver_show_message", false)
    plugin.conf.power_sleeps = true
    local getenv = os.getenv
    os.getenv = function(k) if k == "CROSSPLAY_BOOT" then return "1" end; return getenv(k) end
    Core.installSleepAction(Device)
    os.getenv = getenv
    lock = Core.verta_lock
    check("the in-KOReader lock is installed", lock ~= nil)
    clear()
    Core.sleep_guard_until = 0
    tap("Menu")
end)

step(0.4, function()
    check("a short Menu press locked the screen", lock and lock.locked == true and starts == 1)
    check("the lock pushed no widget: the library still counts as on top", Corner.libraryOnTop() ~= nil)
    UI:forceRePaint(); Device.screen:shot(os.getenv("KO_SHOTS") .. "/locked.png")
    local last = lock.last
    local from = #logs + 1
    -- THE REPRO: a tap in the top left light zone while locked.
    tapAt(40, 30)
    check("REPRO: a tap in the top left corner on the locked screen does not toggle the front light", toggles == 0, "toggles=" .. toggles)
    check("... and no toggle is logged", not logged("CORNER library top left", from))
    check("... and the lock stays engaged", lock.locked == true)
    tapAt(Device.screen:getWidth() - 40, 30)
    check("REPRO: a tap in the top right corner while locked does not open the rotation menu", rotates == 0, "rotates=" .. rotates)
    check("... the lock stays engaged", lock.locked == true and light == 0)
    check("a locked tap does not reset the idle clock (it is not activity)", lock.last == last)
    -- Fail closed: the lock's own code raising while locked still eats the event.
    local reached = 0
    local orig = Input.orig
    Input.orig = function(...) reached = reached + 1; return orig(...) end
    local consume = lock.consume
    lock.consume = function() error("boom") end
    UI:sendEvent(Event:new("Gesture", { ges = "tap", pos = Geom:new{ x = 500, y = 700, w = 0, h = 0 }, time = time.realtime() }))
    check("lock stage fails closed: an error while locked still consumes the event", reached == 0 and lock.locked)
    check("... and the error is logged", logged("buttonshortcuts: lock error (event eaten)") ~= nil)
    lock.consume = consume
    -- Another stage failing while locked never matters: the lock comes first.
    Input.orig = orig
    -- A wake: Menu short press.
    boot = boot + time.s(5)
    tap("Menu")
    check("a Menu short press while locked still wakes", lock.locked == false and ends == 1 and light == 26)
end)

-- 3. Unlocked: the corner works, and now also resets the idle timer.
step(0.4, function()
    clear()
    check("after the wake the library is on top again", Corner.libraryOnTop() ~= nil)
    lock.idle_s = 600
    lock.last = boot - time.s(300)
    toggles = 0
    local from = #logs + 1
    tapAt(40, 30)
    check("unlocked: a tap in the top left corner toggles the front light", toggles == 1 and
        logged("CrossPlay CORNER library top left: front light toggled", from) ~= nil, "toggles=" .. toggles)
    check("unlocked: a corner tap resets the lock's idle timer", lock.last == boot, tostring(lock.last) .. " vs " .. tostring(boot))
    -- The lock stage failing while NOT locked must not eat the event.
    local consume = lock.consume
    lock.consume = function() error("boom") end
    local reached = 0
    local orig = Input.orig
    Input.orig = function(...) reached = reached + 1; return orig(...) end
    UI:sendEvent(Event:new("Gesture", { ges = "tap", pos = Geom:new{ x = 500, y = 700, w = 0, h = 0 }, time = time.realtime() }))
    check("an erroring lock stage while unlocked is skipped, the event goes on", reached == 1)
    local errs = 0
    for _i, l in ipairs(logs) do if l:find("buttonshortcuts: lock error", 1, true) then errs = errs + 1 end end
    check("the lock stage error is logged once per start, not per event", errs == 1, "logged " .. errs)
    Input.orig = orig
    lock.consume = consume
    -- A tap outside the corner still falls through to KOReader (the original sendEvent runs).
    reached = 0
    Input.orig = function(...) reached = reached + 1; return orig(...) end
    toggles = 0
    tapAt(500, 700)
    check("a tap outside the corners goes on to KOReader", reached == 1 and toggles == 0)
    Input.orig = orig
    -- Keys still get their stages: a key press reaches button shortcuts (and the lock's idle timer).
    lock.last = boot - time.s(200)
    UI:sendEvent(key("LPgFwd", "KeyPress"))
    UI:sendEvent(key("LPgFwd", "KeyRelease"))
    check("a key press resets the idle timer too", lock.last == boot)
end)

-- 4. The window stage: while the firmware's window covers KOReader (hide seen, show not yet), input is dropped.
step(0.3, function()
    local E = NativeApp.EVT
    NativeApp.NOTHING_S, NativeApp.CAP_S, NativeApp.DRAIN_S, NativeApp.BLOCK_S = 5, 20, 2, 5
    NW.sync = function() end
    NativeApp.iv = { OpenControlPanel = function() end }
    NativeApp.forget()
    local dev = { model = "PB635", input = { handleMiscEv = function() end } }
    NativeApp.installed, NativeApp.inventory_logged = false, false
    check("the NativeApp install registers the window stage",
        NativeApp.install(dev) == true and Input.stages.window ~= nil and
        Input.describe() == "lock > power > window > touch > corners > home > light > keys (registered: lock, power, window, touch, corners, home, light, keys)", Input.describe())
    local reached = 0
    local orig = Input.orig
    Input.orig = function(...) reached = reached + 1; return orig(...) end
    check("a window of ours is open", NativeApp.open("panel", "control panel") == true and NativeApp.state() ~= nil)
    tapAt(500, 700)
    check("window open but no hide seen yet: input still goes through", reached == 1)
    local from = #logs + 1
    dev.input:handleMiscEv({ code = E.HIDE })
    check("the hide was seen", NativeApp.state() and NativeApp.state().hidden ~= nil)
    reached = 0
    tapAt(500, 700)
    UI:sendEvent(key("LPgFwd", "KeyPress"))
    UI:sendEvent(Event:new("GenericInput", {}))
    check("covered by the firmware's window: gestures and keys are dropped", reached == 0, "reached=" .. reached)
    local n = 0
    for i = from, #logs do if logs[i]:find("CrossPlay NATIVE input while covered by the firmware's window: dropped", 1, true) then n = n + 1 end end
    check("... one log line per window, naming the first handler", n == 1 and logged("dropped onGesture", from) ~= nil, "n=" .. n)
    UI:sendEvent(Event:new("Dummy"))
    check("other events (not input) are not dropped", reached == 1)
    dev.input:handleMiscEv({ code = E.SHOW })
    check("the show closes the window", NativeApp.state() == nil)
    reached = 0
    tapAt(500, 700)
    check("after the show input goes through again", reached == 1)
    Input.orig = orig
end)

-- 5. Input.current: the event being dealt with, for code that asks what set it off (crossplay_books.lua: was the
-- page turned past the end of the book by a page button?).
step(0.3, function()
    local orig = Input.orig
    check("between events nothing is current", Input.current == nil)
    local ev = Event:new("Dummy")
    local seen, inner_seen, after_inner
    Input.orig = function(self, event)
        if event == ev then
            seen = Input.current
            UI:sendEvent(Event:new("Inner"))
            after_inner = Input.current
        else
            inner_seen = Input.current
        end
        return orig(self, event)
    end
    UI:sendEvent(ev)
    Input.orig = orig
    check("while KOReader deals with an event, it is the current one", seen == ev)
    check("an event sent from inside another has its own turn", inner_seen ~= nil and inner_seen ~= ev and inner_seen.handler == "onInner",
        tostring(inner_seen and inner_seen.handler))
    check("... and gives the outer one back", after_inner == ev)
    check("after the event nothing is current", Input.current == nil)
    local keys = Input.stages.keys
    local in_stage = {}
    Input.stages.keys = function(event, handler)
        in_stage[#in_stage + 1] = (Input.current == event) and handler or "not current"
        return keys(event, handler)
    end
    UI:sendEvent(key("LPgFwd", "KeyPress"))
    UI:sendEvent(key("LPgFwd", "KeyRelease"))
    Input.stages.keys = keys
    check("a stage sees its event as the current one", table.concat(in_stage, ",") == "onKeyPress,onKeyRelease", table.concat(in_stage, ","))
    -- A failure in KOReader's own handling goes on up as it did; the event does not stay current.
    local errs = {}
    local logger = require("logger")
    local real_err = logger.err
    logger.err = function(...) errs[#errs + 1] = tostring((...)); return real_err(...) end
    local boom = { "boom" }
    Input.orig = function() error(boom) end
    local ok, err = pcall(UI.sendEvent, UI, Event:new("Dummy"))
    logger.err = real_err
    Input.orig = orig
    check("a failure in KOReader's handling goes on up, with the same error value", ok == false and err == boom, tostring(err))
    check("... nothing stays current after it", Input.current == nil)
    check("... and where it failed is logged", #errs == 1 and errs[1]:find("failed in KOReader's handling", 1, true) ~= nil
        and errs[1]:find("stack traceback", 1, true) ~= nil, tostring(errs[1]))
    seen = nil
    Input.orig = function(self, event) seen = Input.current; return orig(self, event) end
    UI:sendEvent(ev)
    Input.orig = orig
    check("the event after a failure is dealt with as usual", seen == ev and Input.current == nil)
end)

run(1)
