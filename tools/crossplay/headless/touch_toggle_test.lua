-- Toggle touch screen (buttonshortcuts), headless, with a book open and the Verta's capabilities on.
-- Touch off is a gesture filter now (Core.stageTouch, the router's "touch" stage): the firmware touch panel is
-- never switched by the buttons, only the lock at
-- sleep still uses it, through a fake InkView switch (Lock.touch_api). Keys go through UIManager:sendEvent, the
-- router and the button shortcuts as on the reader. Sections:
--   A  single page presses: no waiting, no timer, no combo code. The page changes on the same dispatch as before the
--      change (checks marked [same as before] pass on the base commit too: run this file against it to compare).
--   B  both buttons: the quick press still refreshes, two quick pairs toggle touch, one button still jumps chapter.
--   C  the user's choice survives lock and wake, a wake by the firmware, the background, exit; start-up recovery.
--   D  notices, log lines, no switch, refusal to strand, the action offered in menus and run by Dispatcher.
-- Run: tools/crossplay/touchtoggle/run_e2e.sh SHOTS   (builds the book; or KO_TEST_BOOK=<epub with a TOC> run.sh ...)
local UI = require("ui/uimanager")
local Device = require("device")
local Event = require("ui/event")
local Key = require("device/key")
local InfoMessage = require("ui/widget/infomessage")
local Dispatcher = require("dispatcher")
local ReaderUI = require("apps/reader/readerui")
local FM = require("apps/filemanager/filemanager")
local Geom = require("ui/geometry")
local Screen = Device.screen
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-86s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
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

local plugin = FM.instance.buttonshortcuts
local Core = plugin.Core
local Lock = require("verta_lock")

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        logger.info, logger.warn = orig_info, orig_warn
        io.stderr:write(string.format("TOUCH TOGGLE %s: %d checks, %d failed\n", failed == 0 and "PASS" or "FAIL", checks, failed))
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
        if e and getmetatable(e.widget) == InfoMessage then UI:close(e.widget) end
    end
end
local function page()
    local ui = ReaderUI.instance
    return ui and ui.document and ui.document:getCurrentPage()
end
local function conf() return Core.getConf() end

-- What the reader sees: every full refresh, every scheduleIn, every notice.
local fulls, scheds, notices = 0, 0, {}
local orig_setDirty, orig_scheduleIn, orig_show = UI.setDirty, UI.scheduleIn, UI.show
UI.setDirty = function(self, w, refreshtype, ...)
    if refreshtype == "full" then fulls = fulls + 1 end
    return orig_setDirty(self, w, refreshtype, ...)
end
UI.scheduleIn = function(self, ...) scheds = scheds + 1; return orig_scheduleIn(self, ...) end
UI.show = function(self, w, ...)
    if w and w.toast and w.text then notices[#notices + 1] = { text = w.text, timeout = w.timeout, widget = w } end
    return orig_show(self, w, ...)
end
local function lastNotice() return notices[#notices] end

-- The fake touch switch.
local touch_on, touch_calls = true, {}
Lock.touch_api = {
    set = function(on) touch_calls[#touch_calls + 1] = on; touch_on = on; return 0 end,
    get = function() return touch_on end,
}

local light = 26
local fake_power = { frontlightIntensity = function() return light end, setIntensityHW = function(_, v) light = v end }

local FWD, BACK = "RPgFwd", "LPgBack"
local p0, p1, chapter_page
local function setHolds(on)
    conf().actions.hold_page_fwd = on and { next_chapter = true } or nil
    conf().actions.hold_page_back = on and { prev_chapter = true } or nil
end

-- 0. Open the book, then start as the emulator, which is not a Verta --------------------------------------------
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
    check("the reader has its own Button shortcuts instance on the same Core", plugin ~= nil and plugin.Core == Core)
    check("the emulator is not a Verta: hold both page buttons has no default",
        conf().actions.hold_combo == nil and conf().touch_toggle_rev == 1, tostring(conf().actions.hold_combo))
    check("the other defaults stay: both buttons refresh, holds turn the screen",
        conf().actions.combo and conf().actions.combo.full_refresh == true
        and conf().actions.hold_page_fwd and conf().actions.hold_page_fwd.crossplay_rotate_right == true)
    check("Toggle touch screen is registered with the dispatcher", Dispatcher:menuTextFunc({ crossplay_toggle_touch = true }):find("Toggle touch screen", 1, true) ~= nil,
        Dispatcher:menuTextFunc({ crossplay_toggle_touch = true }))
    local labels = {}
    for _, item in ipairs(plugin:genMenu()) do labels[#labels + 1] = item.text_func and item.text_func() or item.text or "" end
    local found
    for _, l in ipairs(labels) do if l:find("Hold both page buttons", 1, true) then found = l end end
    check("Button shortcuts menu has a Hold both page buttons entry", found ~= nil, table.concat(labels, " | "))
    -- Not a Verta: the action says so and does nothing.
    local n0, c0 = #notices, #touch_calls
    local ok = Core.toggleTouch()
    check("not a Verta: the action does nothing and says so", ok == false and #touch_calls == c0 and #notices == n0 + 1
        and lastNotice().text:find("not available", 1, true) ~= nil, lastNotice() and lastNotice().text)
    check("... and the log says so", logged("ButtonShortcuts TOUCH toggle: this reader has no touch toggle") ~= nil)
    check("not a Verta: the plugin touched no panel and installed nothing", Core.touch_installed == nil)
end)

step(0.1, function()
    -- Become a Verta (the capability table matches on the model string).
    Device.model = "PB635"
    Device.getPowerDevice = function() return fake_power end
    Device.suspend = function() end
    local labels = {}
    for _, item in ipairs(plugin:genMenu()) do labels[#labels + 1] = item.text_func and item.text_func() or item.text or "" end
    local menu = table.concat(labels, " | ")
    check("Verta menu advertises two quick presses, not a force-close hold", menu:find("Press both page buttons twice", 1, true) and not menu:find("Hold both page buttons", 1, true), menu)
    conf().touch_toggle_rev = nil -- a settings file from before this release
    check("a Verta settings file from before: the default is given once", Core.applyTouchDefault(Device) == true
        and conf().actions.hold_combo and conf().actions.hold_combo.crossplay_toggle_touch == true and conf().touch_toggle_rev == 1)
    conf().actions.hold_combo = nil
    check("... and not again once cleared", Core.applyTouchDefault(Device) == false and conf().actions.hold_combo == nil)
    conf().actions.hold_combo = { crossplay_toggle_touch = true }

    -- Start-up: a panel left off is turned on.
    touch_on, touch_calls = false, {}
    check("start: installs where the reader has the switch", Core.installTouchToggle(Device) == true)
    check("start: a panel left off is turned on", touch_on == true and touch_calls[1] == true)
    check("start: the log says so", logged("ButtonShortcuts TOUCH panel was off at start; turned on") ~= nil)
    check("start: installs once", Core.installTouchToggle(Device) == false)
    local getenv = os.getenv
    os.getenv = function(k) if k == "CROSSPLAY_BOOT" then return "1" end; return getenv(k) end
    Core.installSleepAction(Device)
    os.getenv = getenv
    touch_calls = {}
    p0 = page()
end)

-- A. Single presses ------------------------------------------------------------------------------------------
-- A1: no hold action on the page buttons (what a Library page turn looks like): the press turns the page on its own dispatch.
step(0.3, function()
    setHolds(false)
    clear()
    local s0 = scheds
    p0 = page()
    down(FWD)
    check("[same as before] no hold action: the page turns on the press dispatch itself", page() == p0 + 1, p0 .. " -> " .. tostring(page()))
    check("[same as before] ... with no scheduleIn at all", scheds == s0, "scheduleIn calls: " .. (scheds - s0))
    local st = Core.down[FWD]
    check("[same as before] ... the key is not swallowed and holds no timer", st and not st.swallowed and not st.timer and not st.hold)
    check("single press: no combo state at all", st and st.cs == nil and st.combo == nil)
    local f0 = fulls
    up(FWD)
    check("[same as before] ... the release adds nothing", page() == p0 + 1 and scheds == s0 and fulls == f0)
    check("[same as before] key state is gone after the release", Core.down[FWD] == nil)
    -- and again, the way a reader pages: five turns, each on its own press
    local ok = true
    for i = 1, 5 do
        local before = page()
        down(FWD)
        if page() ~= before + 1 then ok = false end
        up(FWD)
    end
    check("[same as before] five quick presses: five pages, each on its own press", ok and page() == p0 + 6, tostring(page()))
    check("[same as before] ... and still no scheduleIn", scheds == s0, "scheduleIn calls: " .. (scheds - s0))
    -- the other button, back
    local b0 = page()
    down(BACK)
    check("[same as before] back: the page turns on the press dispatch", page() == b0 - 1, b0 .. " -> " .. tostring(page()))
    up(BACK)
end)

-- A2: the default holds (chapter jumps): the press waits for the release exactly as it did, and adds nothing.
step(0.3, function()
    setHolds(true)
    clear()
    local s0 = scheds
    p0 = page()
    down(FWD)
    check("[same as before] with the chapter hold: the press is held back (page unchanged)", page() == p0, tostring(page()))
    check("[same as before] ... one timer is scheduled, the hold timer, and nothing else", scheds == s0 + 1, "scheduleIn calls: " .. (scheds - s0))
    local st = Core.down[FWD]
    check("single press: still no combo state", st and st.cs == nil and st.combo == nil and st.hold == true)
    up(FWD)
    check("[same as before] the release turns the page on its own dispatch", page() == p0 + 1, p0 .. " -> " .. tostring(page()))
    check("[same as before] ... and schedules nothing", scheds == s0 + 1)
    -- The cost of the key handler itself on a single press: informational, not asserted.
    local orig = Core.orig_sendEvent
    Core.orig_sendEvent = function() end
    local ev_down, ev_up = Event:new("KeyPress", Key:new(FWD, {})), Event:new("KeyRelease", Key:new(FWD, {}))
    local n = 3000
    local t0 = os.clock()
    for _ = 1, n do Core.stageKeys(ev_down, "onKeyPress"); Core.stageKeys(ev_up, "onKeyRelease") end
    local us = (os.clock() - t0) / n * 1e6
    Core.orig_sendEvent = orig
    io.stderr:write(string.format("BENCH single page press, key handler press+release: %.1f us per press\n", us))
    check("a press+release costs the key handler under 200 us here", us < 200, string.format("%.1f us", us))
end)

-- B. Both buttons ---------------------------------------------------------------------------------------------
-- The Verta reserves a long simultaneous press for forced exit. Never hold, and act without a timer.
local function pair(a,b)
    down(a); down(b); up(a); up(b)
end
step(0.6, function()
    clear()
    Core.pair_last_ms = nil
    p0, fulls, touch_calls = page(), 0, {}
    pair(FWD, BACK)
    check("one pair refreshes at once, no page turn, no toggle",
        fulls > 0 and page() == p0 and not Core.touch_user_off, "fulls " .. fulls)
end)
step(1.1, function()
    fulls = 0
    pair(BACK, FWD)
    check("reverse order refreshes at once too, not a toggle",
        fulls > 0 and page() == p0 and not Core.touch_user_off and Core.pair_last_ms ~= nil, "fulls " .. fulls)
end)

-- B2: no hold_combo action: the refresh runs as it always did, the moment the second button comes down.
step(0.6, function()
    clear()
    local saved = conf().actions.hold_combo
    conf().actions.hold_combo = nil
    fulls, scheds = 0, 0
    down(FWD)
    down(BACK)
    check("[same as before] no hold_combo action: refresh on the second press", fulls > 0, "fulls " .. fulls)
    check("[same as before] ... and no timer for the pair", Core.down[BACK].cs == nil)
    up(BACK)
    up(FWD)
    conf().actions.hold_combo = saved
end)

-- Simulate the old force-quit gesture. No action may use this hold on PB635.
step(1.1, function()
    clear()
    Core.pair_last_ms = nil
    p0, fulls, touch_calls = page(), 0, {}
    down(FWD); down(BACK)
    send("KeyRepeat", FWD); send("KeyRepeat", BACK)
end)
step(1.35, function()
    check("PB635: the firmware hold never runs the stored action", not Core.touch_user_off and fulls == 0)
    up(BACK)
    check("release after a long hold runs the refresh, not a silent nothing",
        fulls > 0 and not Core.touch_user_off and page() == p0, "fulls " .. fulls)
    up(FWD)
    Core.reset()
    Core.touch_user_off = false
    fulls = 0
    conf().actions.combo = nil
    pair(BACK, FWD); pair(FWD, BACK)
    check("no single action: two taps of the pair still toggle",
        Core.touch_user_off and fulls == 0 and page() == p0 and touch_on == true)
    if Core.touch_user_off then Core.toggleTouch() end
    conf().actions.combo = { full_refresh = true }
    clear()
    Core.pair_last_ms = nil
end)

-- B2c: with touch on, a tap in the book's bottom-right corner reaches the reader; the same tap is the control for
-- the dropped gesture below. The test keeps a target of its own there, over the corner's (whose one tap turns the
-- page since item 160), so the taps here turn none.
local Corner = require("crossplay_corner")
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
local function cornerTap()
    probe()
    local x = math.floor(tonumber(Screen:getWidth()) * 0.92)
    local y = math.floor(tonumber(Screen:getHeight()) * 0.92)
    UI:sendEvent(Event:new("Gesture", { ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").realtime() }))
end
step(0.3, function()
    clear()
    Corner.cancel()
    probe_hit = false
    local before = page()
    cornerTap()
    check("touch on: a tap in the bottom-right corner reaches its target", probe_hit == true and page() == before)
    probe_hit = false
    Corner.cancel()
end)

-- B3: two pairs toggle touch off. The second pair starts 0.6 s after the first, which the old 0.45 s window missed.
local log_from, fulls_first
step(0.6, function()
    clear()
    p0 = page()
    fulls, touch_calls, log_from = 0, {}, #logs + 1
    pair(FWD, BACK)
    fulls_first = fulls
    check("first of the two pairs refreshes at once", fulls > 0 and not Core.touch_user_off, "fulls " .. fulls)
end)
step(0.6, function()
    down(BACK); down(FWD); up(FWD); up(BACK)
    check("two quick pairs 0.6 s apart: touch goes off", Core.touch_user_off == true, tostring(Core.touch_user_off))
    check("... the firmware panel is not touched", #touch_calls == 0 and touch_on == true,
        table.concat(touch_calls, ","))
    check("... the second pair toggles without a second refresh or a page turn",
        fulls == fulls_first and page() == p0 and Core.touch_user_off, "fulls " .. fulls .. " vs " .. fulls_first)
    local n = lastNotice()
    check("notice: Touch screen off. Press both buttons twice to turn it on.", n and n.text == "Touch screen off. Press both buttons twice to turn it on.", n and n.text)
    check("... a toast, so it closes by itself (4 s)", n and n.widget.toast == true and n.timeout == 4, n and tostring(n.timeout))
    check("log line: ButtonShortcuts TOUCH off", logged("ButtonShortcuts TOUCH off: touch gestures dropped", log_from) ~= nil)
    check("after double press: no further refresh, no page turn, touch stays off", fulls == fulls_first and page() == p0 and Core.touch_user_off == true and #touch_calls == 0)
    check("the buttons still turn pages with touch off", (function()
        local b = page()
        down(FWD); up(FWD)
        return page() == b + 1
    end)())
    -- The gesture is dropped by the router's touch stage: a tap in the bottom-right corner opens nothing.
    check("touch off: the touch stage drops a tap gesture", Core.stageTouch(Event:new("Gesture", { ges = "tap" }), "onGesture") == true)
    check("... a key is not dropped", Core.stageTouch(Event:new("KeyPress", Key:new(FWD, {})), "onKeyPress") == false)
    check("... nor a gesture the keys synthesise for focus navigation",
        Core.stageTouch(Event:new("Gesture", { ges = "tap", from_focus_navigation = true }), "onGesture") == false)
    Corner.cancel()
    probe_hit = false
    cornerTap()
    check("touch off: a tap in the bottom-right corner reaches nothing", probe_hit == false and Corner.first == nil and Corner.pending == nil)
end)
step(4.6, function()
    local n = lastNotice()
    local shown = false
    for _, e in ipairs(UI._window_stack) do if e.widget == n.widget then shown = true end end
    check("the notice has gone by itself", not shown)
end)

-- B4: lock and wake keep it off (direct boot lock).
step(0.3, function()
    clear()
    plugin.conf.power_sleeps = true
    G_reader_settings:saveSetting("screensaver_type", "disable")
    G_reader_settings:saveSetting("screensaver_show_message", false)
    check("the lock is installed", Core.verta_lock ~= nil)
    check("touch is off by the user (the gesture filter)", Core.touch_user_off == true and touch_on == true)
    Core.sleep_guard_until = 0
    touch_calls, log_from = {}, #logs + 1
    down("Menu"); up("Menu")
    check("power locks the reader: the lock turns the panel off as always", Core.verta_lock.locked == true and touch_on == false)
    down("Menu"); up("Menu")
    check("power wakes it", Core.verta_lock.locked == false)
    check("wake turns the panel back on, though the user turned touch off", touch_on == true and touch_calls[#touch_calls] == true,
        table.concat((function() local t = {} for i, c in ipairs(touch_calls) do t[i] = tostring(c) end return t end)(), ","))
    check("... the wake log says so", logged("touch panel on", log_from) ~= nil, logged("LOCAL WAKE", log_from))
    check("... and the user's choice is still remembered", Core.touch_user_off == true)
    check("... so gestures are still dropped after the wake", Core.stageTouch(Event:new("Gesture", { ges = "tap" }), "onGesture") == true)
    -- Going to the background: the firmware's own screens need the panel; it is on already and nothing changes.
    touch_calls = {}
    plugin:onSuspend()
    check("KOReader to the background: the panel stays on and is not switched", touch_on == true and #touch_calls == 0,
        table.concat(touch_calls, ","))
    plugin:onResume()
    check("... back in the foreground: the choice is kept", Core.touch_user_off == true and touch_on == true and #touch_calls == 0)
end)

-- B5: a lock while touch was NOT turned off by the user behaves as before: off while locked, on after.
step(0.3, function()
    Core.touch_user_off = false
    touch_on = true
    touch_calls = {}
    Core.sleep_guard_until = 0
    down("Menu"); up("Menu")
    check("[same as before] lock without a user choice: the panel goes off", Core.verta_lock.locked and touch_on == false)
    down("Menu"); up("Menu")
    check("[same as before] ... and the wake turns it on", not Core.verta_lock.locked and touch_on == true)
    Core.touch_user_off, touch_on = true, true
end)

-- B6: toggling back on.
step(0.3, function()
    clear()
    touch_calls, log_from = {}, #logs + 1
    pair(BACK, FWD); pair(FWD, BACK)
    check("two more quick pairs: touch comes back on", Core.touch_user_off == false and touch_on == true, tostring(Core.touch_user_off))
    check("... with no firmware call at all", #touch_calls == 0, table.concat(touch_calls, ","))
    check("... and a tap is accepted again", Core.stageTouch(Event:new("Gesture", { ges = "tap" }), "onGesture") == false)
    check("notice: Touch screen on.", lastNotice() and lastNotice().text == "Touch screen on.", lastNotice() and lastNotice().text)
    check("log line: ButtonShortcuts TOUCH on", logged("ButtonShortcuts TOUCH on: touch gestures accepted again", log_from) ~= nil)
    clear()
end)

-- B7: holding ONE button keeps its chapter action, and does not touch the panel.
step(0.5, function()
    clear()
    touch_calls = {}
    p1 = page()
    chapter_page = ReaderUI.instance.toc:getNextChapter(p1)
    down(FWD)
end)
step(1.3, function()
    up(FWD)
    check("holding forward alone: next chapter", chapter_page ~= nil and page() == chapter_page, tostring(p1) .. " -> " .. tostring(page()) .. " (want " .. tostring(chapter_page) .. ")")
    check("... touch untouched", #touch_calls == 0 and touch_on == true)
    check("... and no combo state was created", Core.down[FWD] == nil)
end)
step(0.5, function()
    -- A different way around: hold the second button down late (after the first button's own hold fired).
    touch_calls = {}
end)

-- C. Safety -------------------------------------------------------------------------------------------------
step(0.3, function()
    clear()
    -- Never stranded: touch is not turned off when no button could turn it back on.
    local saved = {}
    for _, trig in ipairs({ "hold_combo", "hold_home", "hold_menu", "hold_page_back", "hold_page_fwd", "combo" }) do
        saved[trig] = conf().actions[trig]
        if type(saved[trig]) == "table" then
            local c = {}
            for k, v in pairs(saved[trig]) do c[k] = v end
            c.crossplay_toggle_touch = nil
            conf().actions[trig] = c
        end
    end
    touch_calls = {}
    local n0 = #notices
    local ok = Core.toggleTouch()
    check("no button holds the action: touch is not turned off", ok == false and Core.touch_user_off == false
        and touch_on == true and #touch_calls == 0)
    check("... and the notice says to assign it first", #notices == n0 + 1 and lastNotice().text:find("Assign Toggle touch screen to a button first", 1, true) ~= nil, lastNotice() and lastNotice().text)
    -- but turning it ON is always allowed
    Core.touch_user_off = true
    ok = Core.toggleTouch()
    check("... turning touch on is always allowed", ok == true and Core.touch_user_off == false)
    for trig, v in pairs(saved) do conf().actions[trig] = v end
    clear()

    -- The firmware switch is never called by the toggle, and the toggle does not need it: a Verta whose
    -- firmware lacks the touch symbols (Lock.touch_api false) still toggles.
    local good = Lock.touch_api
    Lock.touch_api = false
    touch_calls = {}
    ok = Core.toggleTouch()
    check("the Verta without the firmware touch symbol: the toggle still turns touch off", ok == true and Core.touch_user_off == true)
    ok = Core.toggleTouch()
    check("... and back on", ok == true and Core.touch_user_off == false and #touch_calls == 0)
    Lock.touch_api = good
    clear()

    -- The action through Dispatcher (a gesture or profile), with a window on top.
    local msg = InfoMessage:new{ text = "A window on top" }
    UI:show(msg)
    touch_calls, touch_on = {}, true
    Dispatcher:execute({ crossplay_toggle_touch = true })
    check("Dispatcher runs the action with a window on top", Core.touch_user_off == true and #touch_calls == 0 and touch_on == true)
    Dispatcher:execute({ crossplay_toggle_touch = true })
    check("... and again turns it on", Core.touch_user_off == false and touch_on == true and #touch_calls == 0)
    UI:close(msg)
    clear()

    -- Exit: a panel left off (the lock at sleep, a crash) is turned on again before KOReader goes.
    local exited_with
    Core.touch_installed = nil
    local real_exit = Device.exit
    Device.exit = function() exited_with = touch_on end
    Core.installTouchToggle(Device)
    Core.touch_user_off, touch_on = true, false
    Device:exit()
    check("exit: an off panel is turned on before KOReader leaves", exited_with == true, tostring(exited_with))
    Device.exit = real_exit
    Core.touch_user_off, touch_on = false, true

    -- Core.reset (the key tester, a Home navigation setting) clears the arming for a second pair.
    fulls, touch_calls = 0, {}
    Core.pair_last_ms = nil
    pair(FWD, BACK)
    local f_after_pair = fulls
    Core.reset()
    pair(FWD, BACK)
    check("reset clears the double-pair arming: the next pair refreshes, not toggles",
        f_after_pair > 0 and fulls > f_after_pair and not Core.touch_user_off and #touch_calls == 0,
        f_after_pair .. " -> " .. fulls)
end)
step(1.5, function()
    check("... and the touch state is unchanged", not Core.touch_user_off and #touch_calls == 0 and touch_on == true)
    clear()
end)
run(1)
