-- Touch waits for a page button after a wake (buttonshortcuts, setting wake_touch_hold), headless, with a book
-- open and the Verta's capabilities on. Keys and gestures go through UIManager:sendEvent, CrossPlay's input
-- router and the button shortcuts as on the reader; the lock is the direct-boot one with a fake touch switch.
--   A  off (as shipped): a wake changes nothing.
--   B  the menu row, on the Verta only.
--   C  on: a wake makes touch wait; what is dropped, what is said, what ends the wait and what does not.
--   C1 a finger already on the screen when the page button is pressed: the rest of its touch is dropped.
--   D  touches that are dropped are not activity: the idle lock is not reset by them (also with touch turned off
--      by the user). D2: where there is no idle lock of our own the wait asks for the lock itself (the real lock,
--      and as an app the firmware, which may not answer), and opens nothing until the sleep has come.
--   E  what is not a wake: the firmware's Wi-Fi menu closing, a reader without the capability, the switch off.
-- Run: tools/crossplay/wakeguard/run_e2e.sh SHOTS   (builds the book, then runs the mutants)
local UI = require("ui/uimanager")
local Device = require("device")
local Event = require("ui/event")
local Key = require("device/key")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local Geom = require("ui/geometry")
local time = require("ui/time")
local Screen = Device.screen
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-92s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local logs = {}
local logger = require("logger")
local orig_info, orig_warn = logger.info, logger.warn
local function capture(orig)
    return function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        logs[#logs + 1] = table.concat(parts, " ")
        return orig(...)
    end
end
logger.info, logger.warn = capture(orig_info), capture(orig_warn)
local function logged(pattern, from)
    for i = #logs, (from or 1), -1 do
        if logs[i]:find(pattern, 1, true) then return logs[i] end
    end
end
local function countLogged(pattern, from)
    local n = 0
    for i = (from or 1), #logs do
        if logs[i]:find(pattern, 1, true) then n = n + 1 end
    end
    return n
end

local plugin = FM.instance.buttonshortcuts
local Core = plugin.Core
local Lock = require("verta_lock")

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        logger.info, logger.warn = orig_info, orig_warn
        io.stderr:write(string.format("WAKE GUARD %s: %d checks, %d failed\n", failed == 0 and "PASS" or "FAIL", checks, failed))
        UI:quit()
        return
    end
    UI:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run(i + 1)
    end)
end

local function send(kind, name) UI:sendEvent(Event:new(kind, Key:new(name, {}))) end
local function down(name) send("KeyPress", name) end
local function up(name) send("KeyRelease", name) end
local function clear()
    for i = #UI._window_stack, 1, -1 do
        local e = UI._window_stack[i]
        if e and (getmetatable(e.widget) == InfoMessage or e.widget.toast) then UI:close(e.widget) end
    end
end
local function page()
    local ui = ReaderUI.instance
    return ui and ui.document and ui.document:getCurrentPage()
end
local function conf() return Core.getConf() end

local notices = {}
local orig_show = UI.show
UI.show = function(self, w, ...)
    if w and w.toast and w.text then notices[#notices + 1] = { text = w.text, timeout = w.timeout, widget = w } end
    return orig_show(self, w, ...)
end
local function lastNotice() return notices[#notices] end

local touch_on = true
Lock.touch_api = {
    set = function(on) touch_on = on; return 0 end,
    get = function() return touch_on end,
}
local light = 26
local fake_power = { frontlightIntensity = function() return light end, setIntensityHW = function(_, v) light = v end }

local FWD, BACK = "RPgFwd", "LPgBack"
local ROW = "Touch waits for a page button after a wake"
local Corner = require("crossplay_corner")
local function gesture(name, fx, fy, extra)
    local ges = { ges = name, pos = Geom:new{ x = math.floor(Screen:getWidth() * fx), y = math.floor(Screen:getHeight() * fy), w = 0, h = 0 },
        time = time.realtime() }
    for k, v in pairs(extra or {}) do ges[k] = v end
    UI:sendEvent(Event:new("Gesture", ges))
end
-- A tap in the book's bottom-right corner: with touch on it reaches its target. The target is the test's own,
-- kept over the corner's (whose one tap waits for a second, items 160 and 162), so that the taps below turn no page.
local probe_hit = false
local function probe()
    local rui = require("apps/reader/readerui").instance
    if not rui or rui._test_probe then return end
    rui._test_probe = true
    local over = {}
    for _i, id in ipairs({ "crossplay_corner_actions", "crossplay_corner_footer", "readerfooter_tap", "tap_right_bottom_corner", "tap_forward", "tap_backward" }) do
        if rui._zones and rui._zones[id] then over[#over + 1] = id end
    end
    rui:registerTouchZones({ {
        id = "test_probe_tap", ges = "tap",
        screen_zone = { ratio_x = 0.84, ratio_y = 0.84, ratio_w = 0.16, ratio_h = 0.16 },
        overrides = over,
        handler = function() probe_hit = true return true end,
    } })
end
local function cornerTap() probe() gesture("tap", 0.92, 0.92) end
local function reached()
    local hit = probe_hit
    probe_hit = false
    Corner.cancel()
    return hit
end
local function menuRow()
    for _, item in ipairs(plugin:genMenu()) do
        if item.text == ROW then return item end
    end
end
local function wake() plugin:onResume() end
local function secondsAgo(s) return time.boottime_or_realtime() - time.s(s) end
-- A real finger: raw events where the driver puts them, so the gesture detector makes the gestures (and holds
-- the contact while the finger is down).
local ffi = require("ffi")
local C = ffi.C
require("ffi/linux_input_h")
local raw_clock, raw_id = 3000, 10
local function raw(t, code, value)
    return Device.input:handleTouchEv({ type = t, code = code, value = value, time = { sec = raw_clock, usec = 0 } })
end
-- The frame is decoded here (the gesture detector has seen it); its gestures are sent with dispatch().
local function decode()
    return raw(C.EV_SYN, C.SYN_REPORT, 0) or {}
end
local function dispatch(events)
    local names = {}
    for _, ev in ipairs(events) do
        names[#names + 1] = tostring(ev.args and ev.args[1] and ev.args[1].ges)
        UI:sendEvent(ev)
    end
    return table.concat(names, ",")
end
local function report() return dispatch(decode()) end
local function putDown(fx, fy, slot)
    raw_clock, raw_id = raw_clock + 5, raw_id + 1
    raw(C.EV_ABS, C.ABS_MT_SLOT, slot or 0)
    raw(C.EV_ABS, C.ABS_MT_TRACKING_ID, raw_id)
    raw(C.EV_ABS, C.ABS_MT_POSITION_X, math.floor(Screen:getWidth() * fx))
    raw(C.EV_ABS, C.ABS_MT_POSITION_Y, math.floor(Screen:getHeight() * fy))
end
local function putUp(slot)
    raw(C.EV_ABS, C.ABS_MT_SLOT, slot or 0)
    raw(C.EV_ABS, C.ABS_MT_TRACKING_ID, -1)
end
local function fingerDown(fx, fy, slot) putDown(fx, fy, slot); return report() end
local function fingerUp(slot) putUp(slot); return report() end
-- A fresh tap by a real finger in the book's bottom-right corner: "touch|tap".
local function fingerTap() probe() return fingerDown(0.92, 0.92) .. "|" .. fingerUp() end

-- 0. Open the book; the emulator is not a Verta ---------------------------------------------------------------
step(1.5, function()
    clear()
    local lfs = require("libs/libkoreader-lfs")
    local dir = os.getenv("KO_HOME") .. "/books/"
    local book
    for f in lfs.dir(dir) do if f:match("%.epub$") then book = dir .. f end end
    check("a fixture book is there", book ~= nil, dir)
    ReaderUI:showReader(book)
end)
step(4, function()
    clear()
    check("book open", ReaderUI.instance ~= nil and ReaderUI.instance.document ~= nil)
    plugin = ReaderUI.instance.buttonshortcuts
    Core = plugin.Core
    check("not a Verta: no menu row", menuRow() == nil)
    conf().wake_touch_hold = true
    wake()
    check("not a Verta: the setting does nothing, a wake leaves touch as it is", Core.wake_hold == nil)
    cornerTap()
    check("... and a tap reaches its target", reached())
    conf().wake_touch_hold = nil
end)

step(0.1, function()
    -- Become a Verta (the capability table matches on the model string), with the direct-boot lock.
    Device.model = "PB635"
    Device.getPowerDevice = function() return fake_power end
    Device.suspend = function() end
    Core.installTouchToggle(Device)
    local getenv = os.getenv
    os.getenv = function(k) if k == "CROSSPLAY_BOOT" then return "1" end; return getenv(k) end
    Core.installSleepAction(Device)
    os.getenv = getenv
    plugin.conf.power_sleeps = true
    G_reader_settings:saveSetting("screensaver_type", "disable")
    G_reader_settings:saveSetting("screensaver_show_message", false)
    check("the direct-boot lock is installed, with an idle time", Core.verta_lock ~= nil and (Core.verta_lock.idle_s or 0) > 0,
        tostring(Core.verta_lock and Core.verta_lock.idle_s))
end)

-- A. Off, as shipped -------------------------------------------------------------------------------------------
step(0.3, function()
    clear()
    check("as shipped the setting is off", conf().wake_touch_hold == nil)
    local from = #logs + 1
    wake()
    check("off: a wake leaves touch as it is", Core.wake_hold == nil and logged("TOUCH wake guard", from) == nil)
    cornerTap()
    check("off: a tap right after a wake reaches its target", reached())
    local p = page()
    down(FWD); up(FWD)
    check("off: a page button turns the page", page() == p + 1, tostring(p) .. " -> " .. tostring(page()))
    plugin:onSuspend()
    cornerTap()
    check("off: a sleep shuts nothing either", Core.wake_hold == nil and reached())
    plugin:onResume()
end)

-- B. The menu row ----------------------------------------------------------------------------------------------
step(0.3, function()
    local row = menuRow()
    check("Verta: Button shortcuts has the row", row ~= nil)
    if not row then return end
    check("... unchecked, and its help says what it costs and what it is for",
        row.checked_func() == false and row.help_text:find("pocket", 1, true) ~= nil and row.help_text:find("page button", 1, true) ~= nil
        and not row.help_text:find("\226\128\148", 1, true), row.help_text)
    local from = #logs + 1
    row.callback()
    check("a tap on the row switches it on", conf().wake_touch_hold == true and row.checked_func() == true and plugin.updated == true)
    check("... and the log says so", logged("ButtonShortcuts TOUCH wake guard: switched on", from) ~= nil)
    check("switching it on does not make touch wait at once (only a wake does)", Core.wake_hold == nil)
    cornerTap()
    check("... so the tap that follows still works", reached())
end)

-- C. On --------------------------------------------------------------------------------------------------------
local log_from, p0
step(0.3, function()
    clear()
    notices = {}
    log_from = #logs + 1
    Core.touch_remind_at = nil
    wake()
    check("on: a wake makes touch wait for a page button", Core.wake_hold ~= nil and Core.wake_hold.dropped == 0)
    check("... the log says so, once", countLogged("ButtonShortcuts TOUCH wake guard: touch waits for a page button", log_from) == 1)
    local hold = Core.wake_hold
    plugin:onResume()
    plugin:onResume()
    check("the other views' Resume of the same wake changes nothing and logs nothing more",
        Core.wake_hold == hold and countLogged("ButtonShortcuts TOUCH wake guard: touch waits", log_from) == 1)
    check("the firmware panel is not switched for it", touch_on == true)
    cornerTap()
    check("a tap is dropped: it reaches nothing", not reached())
    check("... counted", Core.wake_hold and Core.wake_hold.dropped == 1, tostring(Core.wake_hold and Core.wake_hold.dropped))
    local n = lastNotice()
    check("... and the reader is told what to press", #notices == 1 and n.text == "Press a page button to use the screen.", n and n.text)
    check("... by a toast that closes by itself", n and n.widget.toast == true and n.timeout == 2.5, n and tostring(n.timeout))
    cornerTap()
    check("a second tap at once says nothing again (8 s apart at least)", #notices == 1 and Core.wake_hold.dropped == 2)
    p0 = page()
    gesture("swipe", 0.5, 0.5, { direction = "west", distance = 400 })
    check("a swipe is dropped too: the page stays", page() == p0 and Core.wake_hold.dropped == 3, tostring(page()))
    gesture("touch", 0.5, 0.5)
    gesture("pan", 0.5, 0.5, { direction = "west", distance = 30, relative = { x = -30, y = 0 } })
    check("the contact-down and a drag in progress are dropped without being counted", Core.wake_hold.dropped == 3)
    check("a gesture the keys synthesise for focus navigation passes",
        Core.stageTouch(Event:new("Gesture", { ges = "tap", from_focus_navigation = true }), "onGesture") == false)
    check("keys pass the touch stage", Core.stageTouch(Event:new("KeyPress", Key:new(FWD, {})), "onKeyPress") == false)
    -- Reminders: at most three a wake, however long it is tapped.
    Core.touch_remind_at = nil
    cornerTap()
    Core.touch_remind_at = nil
    cornerTap()
    check("two more taps, 8 s apart: two more reminders", #notices == 3, tostring(#notices))
    Core.touch_remind_at = nil
    cornerTap()
    check("a fourth tap says nothing more (each reminder redraws the screen)", #notices == 3 and Core.wake_hold.reminders == 3, tostring(#notices))
    clear()
end)
step(0.3, function()
    -- The power button does not end the wait: in a pocket it is the button that woke the reader.
    Core.sleep_guard_until = 0
    Core.stageKeys(Event:new("KeyPress", Key:new("Menu", {})), "onKeyPress")
    check("the power button does not end the wait", Core.wake_hold ~= nil)
    Core.menu_down_at, Core.menu_guarded = nil, false
    local dropped = Core.wake_hold.dropped
    local from = #logs + 1
    p0 = page()
    down(FWD)
    check("a page button ends the wait, on the press", Core.wake_hold == nil)
    up(FWD)
    -- (With a hold action on the button, as shipped, a page turns on the release: section A.)
    check("... and that press turns the page as it always does", page() == p0 + 1, tostring(p0) .. " -> " .. tostring(page()))
    local line = logged("ButtonShortcuts TOUCH wake guard: " .. FWD .. " pressed", from)
    check("... the log says which button, how soon, and how many touches were dropped",
        line ~= nil and line:find("touch on (" .. dropped .. " touches dropped)", 1, true) ~= nil, line)
    local made = fingerTap()
    check("touch works again: the next finger's tap reaches its target", made == "touch|tap" and reached(), made)
    local n0 = #notices
    made = fingerTap()
    check("... with nothing said", reached() and #notices == n0, made)
    -- The other page button, and Home.
    wake()
    p0 = page()
    down(BACK); up(BACK)
    check("the other page button ends it too, and turns back", Core.wake_hold == nil and page() == p0 - 1, tostring(page()))
    wake()
    local nav = conf().nav_keys
    conf().nav_keys = false
    Core.stageKeys(Event:new("KeyPress", Key:new("Home", {})), "onKeyPress")
    check("Home ends it too", Core.wake_hold == nil)
    Core.stageKeys(Event:new("KeyRelease", Key:new("Home", {})), "onKeyRelease")
    conf().nav_keys = nav
    Core.reset()
end)

-- C1: a finger already on the screen when the page button is pressed (a thumb resting on it).
step(0.3, function()
    clear()
    wake()
    local made = fingerDown(0.92, 0.92)
    check("a finger comes down while touch waits: the gesture detector holds its contact, nothing reaches the page",
        made == "touch" and Device.input.gesture_detector.contact_count == 1 and not reached(), made)
    p0 = page()
    down(FWD); up(FWD)
    check("the page button ends the wait and turns one page", Core.wake_hold == nil and page() == p0 + 1, tostring(page()))
    made = fingerUp()
    check("a finger already on the screen at the press: its lift does nothing", made == "tap" and not reached() and page() == p0 + 1, made)
    made = fingerTap()
    check("the next finger that comes down is a fresh one: its tap reaches its target", made == "touch|tap" and reached() and Core.wake_tail == nil, made)

    -- The lift decoded in the same batch of input as the press: the detector has let go of the contact before
    -- the press is handled, and its tap is sent after the press.
    wake()
    fingerDown(0.92, 0.92)
    putUp()
    local queued = decode()
    check("(the lift is decoded: the detector holds no contact any more)", Device.input.gesture_detector.contact_count == 0 and #queued == 1)
    p0 = page()
    down(FWD)
    made = dispatch(queued)
    up(FWD)
    check("a lift decoded in the same batch as the press does nothing: one press, one page", made == "tap" and not reached() and page() == p0 + 1,
        made .. " page " .. tostring(page() - p0))
    made = fingerTap()
    check("... and the tap after it works", made == "touch|tap" and reached(), made)

    -- A second finger beside the one that was down before the press.
    wake()
    fingerDown(0.92, 0.92)
    down(FWD); up(FWD)
    made = fingerDown(0.5, 0.5, 1)
    check("a second finger beside the first does not end it", Core.wake_tail ~= nil and not reached(), made)
    made = fingerUp(0) .. "|" .. fingerUp(1)
    check("... what the two of them make reaches nothing", not reached(), made)
    made = fingerTap()
    check("... and a finger that then comes down alone works", made == "touch|tap" and reached() and Core.wake_tail == nil, made)

    -- Nothing can keep it on: it runs out by the clock.
    wake()
    down(FWD); up(FWD)
    cornerTap()
    check("a gesture that begins with no contact of its own is dropped while the tail is on", not reached() and Core.wake_tail ~= nil)
    Core.wake_tail = secondsAgo(Core.WAKE_TAIL_S + 1)
    cornerTap()
    check("... and passes once the tail has run out", reached() and Core.wake_tail == nil)
end)

-- C1b: a sleep ends the wait, touch stays shut through it, and the next wake starts its own.
step(0.3, function()
    clear()
    wake()
    cornerTap()
    local first = Core.wake_hold
    local from = #logs + 1
    local n0 = #notices
    plugin:onSuspend()
    check("a sleep ends the wait", Core.wake_hold ~= nil and Core.wake_hold ~= first and Core.wake_hold.asleep == true)
    check("... and the log says it slept again with no page button, and how many touches were dropped",
        logged("ButtonShortcuts TOUCH wake guard: asleep again", from) ~= nil
        and logged("no page button pressed (1 touches dropped)", from) ~= nil, logged("TOUCH wake guard", from))
    plugin:onSuspend()
    check("the other view's Suspend of the same sleep changes nothing", countLogged("TOUCH wake guard: asleep again", from) == 1)
    cornerTap()
    check("a touch decoded before the sleep and dispatched after it does nothing", not reached())
    check("... and nothing is said or counted for it", #notices == n0 and Core.wake_hold.dropped == 0 and Core.wake_hold.asks == nil)
    wake()
    check("the next wake starts its own wait, at zero", Core.wake_hold ~= nil and not Core.wake_hold.asleep and Core.wake_hold.dropped == 0)
    local NW = require("crossplay_nativewifi")
    local active = NW.active
    NW.active = function() return true end
    local hold = Core.wake_hold
    plugin:onSuspend()
    plugin:onResume()
    check("the firmware's Wi-Fi menu opening and closing is neither a sleep nor a wake: the same wait goes on", Core.wake_hold == hold)
    NW.active = active
    down(FWD); up(FWD)
    -- Reading (a page button was pressed since the wake), a finger comes down, then the sleep.
    local made = fingerDown(0.92, 0.92)
    check("(reading: a finger comes down and is accepted)", made == "touch" and Core.wake_hold == nil and Core.wake_tail == nil)
    plugin:onSuspend()
    made = fingerUp()
    check("reading, a finger down, then the sleep: its lift after the Suspend does nothing", made == "tap" and not reached()
        and Core.wake_hold ~= nil and Core.wake_hold.asleep == true, made)
    wake()
    down(FWD); up(FWD)
end)

-- C2: the real lock and wake, by the power button.
step(0.3, function()
    clear()
    Core.sleep_guard_until = 0
    local from = #logs + 1
    Core.touch_remind_at = math.huge -- a reminder was shown just before the lock
    down("Menu"); up("Menu")
    check("power locks the reader", Core.verta_lock.locked == true and touch_on == false)
    down("Menu"); up("Menu")
    check("power wakes it, the panel is on again", Core.verta_lock.locked == false and touch_on == true)
    check("... and touch waits for a page button", Core.wake_hold ~= nil and logged("TOUCH wake guard: touch waits", from) ~= nil)
    local n0 = #notices
    cornerTap()
    check("... so a tap after the wake reaches nothing", not reached())
    check("... and this wake's first tap is told what to press, whatever was said before the sleep",
        #notices == n0 + 1 and lastNotice().text == "Press a page button to use the screen.", tostring(#notices - n0))
    clear()
end)

-- D. Dropped touches are not activity ---------------------------------------------------------------------------
step(0.3, function()
    local lock = Core.verta_lock
    local old = secondsAgo(100)
    lock.last = old
    cornerTap()
    check("a dropped tap does not reset the idle lock", lock.last == old and not reached())
    gesture("swipe", 0.5, 0.5, { direction = "west", distance = 400 })
    check("... nor a dropped swipe", lock.last == old)
    lock.last = secondsAgo(lock.idle_s + 1)
    cornerTap()
    local left = lock:remaining()
    check("touched all along and no button: the idle lock is due", left ~= nil and left <= 0, tostring(left and time.to_s(left)))
    lock.last = time.boottime_or_realtime()
    Core.wake_hold.since = secondsAgo(Core.WAKE_HOLD_MAX_S + 5)
    cornerTap()
    check("with the lock's own idle time, the wait itself asks for no second lock",
        lock.locked == false and Core.wake_hold ~= nil and Core.wake_hold.asked == nil)
    -- A button is activity, and so is a touch once touch is on.
    lock.last = old
    down(FWD); up(FWD)
    check("a page button resets the idle lock", lock.last ~= old and Core.wake_hold == nil)
    lock.last = old
    local made = fingerTap()
    check("a touch that is accepted resets it as before", lock.last ~= old and reached(), made)
    -- Touch turned off by the user (both page buttons twice): the same rule.
    Core.touch_user_off = true
    lock.last = old
    Core.touch_remind_at = nil
    local n0 = #notices
    cornerTap()
    check("touch turned off by the user: a dropped tap does not reset the idle lock either", lock.last == old and not reached())
    check("... and its own reminder is the one shown, without a dash", #notices == n0 + 1
        and lastNotice().text == "Touch is off. Press both page buttons twice to turn it on.", lastNotice() and lastNotice().text)
    lock.last = time.boottime_or_realtime()
    wake()
    cornerTap()
    check("... and after a wake it is still that reminder (touch stays off after a page button)",
        lastNotice().text == "Touch is off. Press both page buttons twice to turn it on.", lastNotice().text)
    Core.touch_remind_at = nil
    cornerTap()
    Core.touch_remind_at = nil
    cornerTap()
    n0 = #notices
    Core.touch_remind_at = nil
    cornerTap()
    check("... at most three times a wake, like the other one", #notices == n0, tostring(#notices - n0))
    local from = #logs + 1
    down(FWD); up(FWD)
    check("a page button ends the wait, not the user's choice", Core.wake_hold == nil and Core.touch_user_off == true)
    check("... and the log says touch stays off", logged("touch stays off (turned off with the buttons)", from) ~= nil, logged("TOUCH wake guard", from))
    Core.touch_user_off = false
    clear()
end)

-- D2. No idle lock of our own: the wait asks for the lock itself, and opens nothing until the sleep has come.
local suspends, d2_from, d2_idle = 0, 1, nil
step(0.3, function()
    -- The direct-boot lock with its idle time set to never: the real lock comes.
    local lock = Core.verta_lock
    d2_idle = lock.idle_s
    lock.idle_s = 0
    wake()
    Core.wake_hold.since = secondsAgo(Core.WAKE_HOLD_MAX_S - 5)
    cornerTap()
    check("without an idle lock of our own: nothing before the longest wait", lock.locked == false and Core.wake_hold.asked == nil)
    Core.wake_hold.since = secondsAgo(Core.WAKE_HOLD_MAX_S + 5)
    d2_from = #logs + 1
    cornerTap()
    check("a touch after the longest wait asks for the lock, after the rest of this batch of input",
        Core.wake_hold.asks == 1 and lock.locked == false and logged("ButtonShortcuts TOUCH wake guard: no page button in", d2_from) ~= nil)
end)
step(0.3, function()
    local lock = Core.verta_lock
    check("without an idle lock of our own: a touch after the longest wait locks again", lock.locked == true and touch_on == false,
        logged("TOUCH wake guard", d2_from))
    check("... the log says why, the wait is over and touch stays shut through the sleep",
        logged("ButtonShortcuts LOCAL LOCK: no page button after a wake", d2_from) ~= nil
        and logged("ButtonShortcuts TOUCH wake guard: asleep again", d2_from) ~= nil
        and Core.wake_hold ~= nil and Core.wake_hold.asleep == true, logged("LOCAL LOCK", d2_from))
    Core.sleep_guard_until = 0
    down("Menu"); up("Menu")
    check("power wakes it again, and touch waits again", lock.locked == false and touch_on == true
        and Core.wake_hold ~= nil and not Core.wake_hold.asleep)
    -- An overdue touch and a page button in the same batch of input: the person is there.
    Core.wake_hold.since = secondsAgo(Core.WAKE_HOLD_MAX_S + 5)
    cornerTap()
    check("(overdue again: the lock is asked for)", Core.wake_hold.asks == 1)
    down(FWD); up(FWD)
end)
step(0.3, function()
    local lock = Core.verta_lock
    check("an overdue touch and a page button in the same batch of input: the page button wins, nothing is locked",
        lock.locked == false and Core.wake_hold == nil and touch_on == true)
    lock.idle_s = d2_idle
    -- As an app on PocketBook's desktop there is no lock of ours: the firmware is asked, and may not answer.
    Core.verta_lock = nil
    Device.suspend = function() suspends = suspends + 1 end
    wake()
    Core.wake_hold.since = secondsAgo(Core.WAKE_HOLD_MAX_S + 5)
    cornerTap()
    check("as an app: a touch after the longest wait asks the firmware for the lock", Core.wake_hold ~= nil and Core.wake_hold.asks == 1)
    check("... and touch goes on waiting until the sleep has come", Core.wake_hold ~= nil and not reached())
    cornerTap()
    cornerTap()
    check("... more touches in the same moment ask for nothing more and reach nothing", Core.wake_hold.asks == 1 and not reached())
end)
step(0.4, function()
    check("the firmware was asked once", suspends == 1, tostring(suspends))
    cornerTap()
    check("a lock that does not come opens nothing: touch still waits", Core.wake_hold ~= nil and not reached() and Core.wake_hold.asks == 1)
    Core.wake_hold.asked = secondsAgo(Core.WAKE_HOLD_RETRY_S + 1)
    cornerTap()
    check("... and it is asked again a minute later, not with every touch", Core.wake_hold.asks == 2 and not reached())
end)
step(0.4, function()
    check("the firmware was asked a second time", suspends == 2, tostring(suspends))
    -- Touch turned off with the buttons as well: the wait still runs out.
    Core.touch_user_off = true
    Core.wake_hold.asked = secondsAgo(Core.WAKE_HOLD_RETRY_S + 1)
    cornerTap()
    check("with touch turned off by the user too, the overdue wait still asks for the lock", Core.wake_hold.asks == 3)
    Core.touch_user_off = false
end)
step(0.4, function()
    check("the firmware was asked three times in all", suspends == 3, tostring(suspends))
    local from = #logs + 1
    plugin:onSuspend()
    check("when the sleep comes, the wait is over", Core.wake_hold ~= nil and Core.wake_hold.asleep == true
        and logged("ButtonShortcuts TOUCH wake guard: asleep again", from) ~= nil)
    wake()
    check("... and the wake after it starts a new one", Core.wake_hold ~= nil and not Core.wake_hold.asleep and Core.wake_hold.asks == nil)
    down(FWD); up(FWD)
    Core.sleep_guard_until = 0
    Core.trace = nil
    clear()
end)

-- E. What is not a wake ------------------------------------------------------------------------------------------
step(0.3, function()
    local NW = require("crossplay_nativewifi")
    local active = NW.active
    NW.active = function() return true end
    wake()
    check("the firmware's Wi-Fi menu closing is not a wake: touch does not wait", Core.wake_hold == nil)
    NW.active = active
    wake()
    check("(a wake after it does)", Core.wake_hold ~= nil)
    local row = menuRow()
    local from = #logs + 1
    row.callback()
    check("switching the row off ends a wait in progress", conf().wake_touch_hold == false and Core.wake_hold == nil
        and logged("ButtonShortcuts TOUCH wake guard: switched off", from) ~= nil)
    cornerTap()
    check("... and touch works", reached())
    wake()
    check("off again: a wake leaves touch as it is", Core.wake_hold == nil)
    Screen:shot(os.getenv("KO_SHOTS") .. "/wake-guard-end.png")
end)

run(1)
