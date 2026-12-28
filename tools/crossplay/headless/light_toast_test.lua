-- Front-light, warmth and brightness toasts on a PocketBook (headless): why they stayed until the next touch,
-- and that they now clear by themselves.
--
-- The cause (crossplay_light.lua, "Toasts that stayed"): a toast closes from a UIManager timer 2 s after it is
-- shown; on a PocketBook InkView's auto-standby suspends the CPU after about 2 s without a touch (UIManager's
-- clock does not tick while suspended), and KOReader's own auto-standby plugin only holds that back for 1 s after
-- an input, so the timer never ran until the next touch. This test:
--   A. reads the PocketBook framebuffer driver (InkView stubbed): "flashui" is the same PartialUpdate as "ui";
--   B. runs the REAL autostandby plugin and the real Dispatcher/DeviceListener over a model of InkView's idle
--      suspend (Device:setAutoStandby(true) and nothing in the UI loop for the toast's 2 s: the CPU sleeps until
--      a touch, no timer runs). Without the guard the toast is still on the page at the suspend; with it the toast
--      closes on schedule with no input event, its strip is refreshed in the flashing mode at that moment, and
--      standby is released after it, for the light toggle, warmth, brightness and a plain toast, in the library
--      and in a book.
-- The model is the one assumption that no desktop test can check: that InkView suspends a quiet reader whose
-- sleep mode is on (see the cause above). Everything else is KOReader's own code.
-- Run: LIGHT_BOOK=<epub> tools/crossplay/headless/run.sh tools/crossplay/headless/light_toast_test.lua SHOTS 150
--   (tools/crossplay/light/run_toast_e2e.sh makes the book and picks the display)
local UIManager = require("ui/uimanager")
local Device = require("device")
local Notification = require("ui/widget/notification")
local Blitbuffer = require("ffi/blitbuffer")
local ffi = require("ffi")
local util = require("ffi/util")
local Light = require("crossplay_light")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function now_s() local s, u = util.gettime(); return s + u / 1000000 end

-- ---------------------------------------------------------------------------------------------------------
-- A. What the PocketBook driver does with each refresh mode (InkView itself stubbed, its calls recorded).
-- ---------------------------------------------------------------------------------------------------------
do
    local calls = {}
    local real_load = ffi.load
    ffi.load = function(name, ...)
        if name == "inkview" then
            return setmetatable({}, { __index = function(_, fn)
                return function(...) calls[#calls + 1] = fn .. "(" .. table.concat({ ... }, ",") .. ")" end
            end })
        end
        return real_load(name, ...)
    end
    package.loaded["ffi/framebuffer_pocketbook"] = nil
    local ok, PBFB = pcall(require, "ffi/framebuffer_pocketbook")
    ffi.load = real_load
    package.loaded["ffi/framebuffer_pocketbook"] = nil -- leave no stub-backed driver behind
    check("PocketBook driver loads over a stubbed InkView", ok and type(PBFB) == "table", tostring(PBFB):sub(1, 80))
    if ok then
        local fb = { bb = Blitbuffer.new(1072, 1448), debug = function() end,
            device = { hasColorScreen = function() return false end } }
        local function run(method)
            calls = {}
            PBFB[method](fb, 100, 50, 300, 60, false)
            return table.concat(calls, " ")
        end
        local ui, flashui = run("refreshUIImp"), run("refreshFlashUIImp")
        local partial, flashpartial = run("refreshPartialImp"), run("refreshFlashPartialImp")
        local full = run("refreshFullImp")
        check("driver: \"ui\" is InkView PartialUpdate", ui:find("PartialUpdate%(") ~= nil, ui)
        check("driver: \"flashui\" is the same call as \"ui\" (it does not flash by itself)", flashui == ui, flashui)
        check("driver: \"flashpartial\" is the same call as \"partial\"", flashpartial == partial, flashpartial)
        check("driver: only \"full\" is FullUpdate (the whole screen)", full:find("FullUpdate%(") ~= nil
            and not flashui:find("FullUpdate"), full)
    end
end

-- ---------------------------------------------------------------------------------------------------------
-- B. The Verta's idle suspend over KOReader's own standby handling.
-- ---------------------------------------------------------------------------------------------------------
-- Not a PocketBook (this emulator, a Kobo, a Kindle): the guard does nothing and leaves toasts as KOReader has them.
check("the guard does nothing off a PocketBook", Light.installToasts(Device) == false
    and Notification._crossplay_toasts == nil)
Device.isPocketBook = function() return true end
local powerd = Device:getPowerDevice()
local PB = { allowed = true, hist = {}, suspends = 0 }
-- What UIManager tells InkView (sleep mode). A PocketBook starts with it on (device.lua: self:setAutoStandby(true)).
Device.setAutoStandby = function(_, a) PB.allowed = a; PB.hist[#PB.hist + 1] = a end
local battery = 90
powerd.getCapacityHW = function() return battery end
local AutoStandby = dofile("plugins/autostandby.koplugin/main.lua")
check("the real autostandby plugin loads", type(AutoStandby) == "table" and AutoStandby.onInputEvent ~= nil)
local standby = AutoStandby:new{ ui = { menu = { registerToMainMenu = function() end } } }
local function touch()
    -- A touch after a pause (not the widening delay of a busy session), as UIManager hands it to the plugin.
    AutoStandby.lastInput = os.time() - 100
    AutoStandby.delay = 1
    UIManager.event_hook:execute("InputEvent")
end

-- Spies on the panel API (the framebuffer methods UIManager calls) and on what UIManager is asked to refresh.
local Screen = Device.screen
local panel, t_panel0 = {}, 0
for _, name in ipairs({ "refreshFlashUIImp", "refreshUIImp", "refreshPartialImp", "refreshFullImp", "refreshFlashPartialImp" }) do
    local orig = Screen[name]
    Screen[name] = function(self, x, y, w, h, ...)
        panel[#panel + 1] = { mode = name:gsub("^refresh", ""):gsub("Imp$", ""):lower(), x = x, y = y, w = w, h = h, at = now_s() - t_panel0 }
        return orig(self, x, y, w, h, ...)
    end
end

-- InkView's idle suspend, modelled. Sleep mode off (PB.allowed false): the loop waits for its deadline, awake.
-- Sleep mode on while the scenario is armed: the CPU suspends, nothing in KOReader runs and its clock does not
-- move (the model returns at once, no time passes for UIManager), until the next touch: on_suspend.
local armed, on_suspend = false, nil
Device.input.waitEvent = function(self, now, deadline)
    if armed and PB.allowed then
        PB.suspends = PB.suspends + 1
        armed = false
        local f = on_suspend
        on_suspend = nil
        if f then f() end
        return nil
    end
    local us = 500000
    if deadline and now then us = math.max(0, math.min(2000000, math.floor(require("ui/time").to_us(deadline - now)))) end
    util.usleep(us)
    return nil
end

local function toasts()
    local out = {}
    for _, w in ipairs(UIManager._window_stack) do
        if getmetatable(w.widget) == Notification then out[#out + 1] = w.widget end
    end
    return out
end
local function closeAll()
    for _, t in ipairs(toasts()) do UIManager:close(t) end
end

local function host() -- the UI the gesture goes to: the book once it is open, the library before
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance or require("apps/filemanager/filemanager").instance
end

local scenarios, results = {}, {}
local Dispatcher = require("dispatcher")
local function dispatch(settings) Dispatcher:execute(settings) end
local function sc(name, def) def.name = name; scenarios[#scenarios + 1] = def end

local function runNext()
    local s = table.remove(scenarios, 1)
    if not s then
        io.stderr:write(failed == 0 and "LIGHT TOAST PASS\n" or ("LIGHT TOAST FAIL " .. failed .. "\n"))
        UIManager:quit()
        return
    end
    local function go()
        closeAll()
        if s.setup then s.setup() end
        battery = s.battery or 90
        panel = {}
        local pre = #PB.hist
        local base_count = UIManager._prevent_standby_count
        touch()
        t_panel0 = now_s()
        local t0 = t_panel0
        local ok, err = pcall(s.act)
        if not ok then check(s.name .. ": the action ran", false, tostring(err)) end
        armed = true
        on_suspend = function()
            local obs = {
                awake = now_s() - t0, shown = #toasts(), pending = false,
                hist = { table.unpack(PB.hist, pre + 1) }, panel = panel,
                held = UIManager._prevent_standby_count - (standby.preventing and 1 or 0),
            }
            for _, t in ipairs(toasts()) do if t._timeout_func ~= nil then obs.pending = true end end
            obs.texts = {}
            for _, m in ipairs(Notification._past_messages) do obs.texts[#obs.texts + 1] = m end
            io.stderr:write(string.format("INFO %s: awake %.2f shown %d pending %s hist [%s] count %d (prev %d) allowed %s preventing %s\n", s.name, obs.awake, obs.shown,
                tostring(obs.pending), table.concat((function() local t = {} for i, v in ipairs(obs.hist) do t[i] = tostring(v) end return t end)(), ","),
                UIManager._prevent_standby_count, UIManager._prev_prevent_standby_count, tostring(PB.allowed), tostring(standby.preventing)))
            local ok2, err2 = pcall(s.observe, obs)
            if not ok2 then check(s.name .. ": observed", false, tostring(err2)) end
            -- The next touch: whatever is still up goes.
            closeAll()
            UIManager:scheduleIn(0.3, runNext)
        end
    end
    go()
end

local function flashes(obs) local n = {} for _, p in ipairs(obs.panel) do if p.mode == "flashui" then n[#n + 1] = p end end return n end
local function histstr(h) local t = {} for i, v in ipairs(h) do t[i] = tostring(v) end return table.concat(t, ",") end
local function lastText(obs) local m = obs.texts[1] or "" return (m:gsub("^%d+:%d+:%d+[^:]*: ", "")) end

-- 1. Before the guard: the reader sleeps with the toast on the page (the report).
local function stuck(label, act, battery_pct)
    sc("before the guard, " .. label, { battery = battery_pct, act = act, observe = function(o)
        check(label .. " (before): the toast is still up when the reader sleeps", o.shown == 1, "toasts " .. o.shown)
        check(label .. " (before): its close timer has not run (the clock stands still asleep)", o.pending)
        check(label .. " (before): the reader slept " .. string.format("%.1f", o.awake) .. " s after the touch, less than the toast's 2 s",
            o.awake < 1.9, string.format("%.2f", o.awake))
        check(label .. " (before): nothing was refreshed at a close", #flashes(o) == 0)
    end })
end
stuck("front light toggle", function() dispatch({ toggle_frontlight = true }) end)
stuck("warmth up", function() dispatch({ increase_frontlight_warmth = 5 }) end)
stuck("brightness up", function() dispatch({ increase_frontlight = 5 }) end)
stuck("front light toggle, battery 40%", function() dispatch({ toggle_frontlight = true }) end, 40)

-- 2. The guard installed (as CrossPlay does at start on a PocketBook, and for a book's toggle at ReaderReady).
local reader_scenarios -- defined below, queued after the library's
local function clears(label, act, opts)
    opts = opts or {}
    sc("after the guard, " .. label, { battery = opts.battery, setup = opts.setup, act = act, observe = function(o)
        check(label .. ": the toast cleared by itself, no input", o.shown == 0 and not o.pending, "toasts " .. o.shown)
        check(label .. ": ... on its 2 s schedule", o.awake >= 1.9 and o.awake < 3.5, string.format("%.2f s", o.awake))
        local f = flashes(o)
        check(label .. ": the strip was refreshed in the flashing mode at the close", #f >= 1 and f[1].at >= 1.9 and f[1].w > 100
            and f[1].y < 400, #f >= 1 and string.format("flashui %dx%d at y=%d, %.2f s", f[1].w, f[1].h, f[1].y, f[1].at) or "none")
        check(label .. ": standby held while the toast was up, released after it", histstr(o.hist) == "false,true", histstr(o.hist))
        check(label .. ": no hold is left over", o.held == 0, tostring(o.held))
        if opts.text then check(label .. ": the toast said " .. tostring(opts.text), lastText(o):find(opts.text) ~= nil, lastText(o)) end
    end })
end

sc("install the guard", { act = function()
    local fm = require("apps/filemanager/filemanager").instance
    check("the guard installs on a PocketBook with a front light", Light.installNotices(fm) == true)
    check("... once (the class is marked, a second call does nothing)", Light.installToasts(Device) == false)
    local before = UIManager._prevent_standby_count
    local quiet = Notification:new{ text = "no timeout", timeout = false }
    UIManager:show(quiet)
    check("a toast without a timeout does not hold standby", UIManager._prevent_standby_count == before)
    UIManager:close(quiet)
    UIManager:close(quiet)
    check("... and closing it (twice) leaves the count alone", UIManager._prevent_standby_count == before)
    local timed = Notification:new{ text = "timed", timeout = 2 }
    UIManager:show(timed)
    check("a toast with a timeout holds standby once", UIManager._prevent_standby_count == before + 1)
    UIManager:close(timed)
    UIManager:close(timed)
    check("... and its close (twice) gives it back once", UIManager._prevent_standby_count == before)
    local src = io.open(os.getenv("CROSSPLAY_ROOT") .. "/plugins/crossplay.koplugin/main.lua"):read("*a")
    check("main.lua installs the guard at start", src:find("pcall(Light.installToasts", 1, true) ~= nil)
end, observe = function() end })

clears("front light toggle (library)", function() dispatch({ toggle_frontlight = true }) end, { text = "^Frontlight" })
clears("warmth up (library)", function() dispatch({ increase_frontlight_warmth = 5 }) end, { text = "^Warmth set to" })
clears("brightness up (library)", function() dispatch({ increase_frontlight = 5 }) end, { text = "^Frontlight intensity set to" })
clears("front light toggle, battery 40% (library)", function() dispatch({ toggle_frontlight = true }) end, { battery = 40 })
clears("another toast (CrossPlay's own or any plugin's)", function()
    Notification:notify("Sync finished", Notification.SOURCE_ALWAYS_SHOW)
end, { text = "Sync finished" })
clears("two toasts at once (stacked)", function()
    dispatch({ toggle_frontlight = true })
    dispatch({ increase_frontlight_warmth = 5 })
end)

-- Timed InfoMessage also holds standby, clears on schedule, and flashes its box.
sc("timed InfoMessage holds standby and clears", { act = function()
    local InfoMessage = require("ui/widget/infomessage")
    local im = InfoMessage:new{ text = "Saved bookmark", timeout = 1.5 }
    UIManager:show(im)
end, observe = function(o)
    check("timed InfoMessage: held standby during show", o.held == 0 and o.hist[#o.hist] == true, histstr(o.hist))
    local InfoMessage = require("ui/widget/infomessage")
    local open_im = false
    for _, e in ipairs(UIManager._window_stack) do
        if getmetatable(e.widget) == InfoMessage then open_im = true end
    end
    check("timed InfoMessage: closed on schedule", not open_im)
end })

-- Light.installRegionalFlash routes monochrome flashui through inkview.PartialUpdateHQ.
sc("regional flash routes flashui to PartialUpdateHQ", { act = function()
    local Screen = Device.screen
    local hq_calls = {}
    local orig_load = ffi.load
    local stub_iv = setmetatable({}, {
        __index = function(_, k)
            if k == "PartialUpdateHQ" then
                return function(x, y, w, h) hq_calls[#hq_calls + 1] = { x, y, w, h } end
            end
            return function() end
        end
    })
    ffi.load = function(name, ...)
        if name == "inkview" then return stub_iv end
        return orig_load(name, ...)
    end
    package.loaded["ffi/inkview"] = stub_iv
    local orig_color = Device.hasColorScreen
    local orig_rfui = Screen.refreshFlashUIImp
    local orig_flag = Screen._crossplay_regional_flash
    Device.hasColorScreen = function() return false end
    Screen._crossplay_regional_flash = nil
    Screen.refreshFlashUIImp = Screen.refreshFlashUIImp or function() end
    local ok = Light.installRegionalFlash(Device)
    check("Light.installRegionalFlash installs on monochrome PocketBook", ok == true)
    local fb = { bb = Blitbuffer.new(1072, 1448) }
    local ok_call, err_call = pcall(Screen.refreshFlashUIImp, fb, 10, 20, 200, 80, false)
    check("regional flash called PartialUpdateHQ with rect", ok_call and #hq_calls == 1 and hq_calls[1][3] == 200 and hq_calls[1][4] == 80,
        ok_call and (#hq_calls > 0 and table.concat(hq_calls[1], ",") or "0 calls") or tostring(err_call))
    Screen.refreshFlashUIImp = orig_rfui
    Screen._crossplay_regional_flash = orig_flag
    Device.hasColorScreen = orig_color
    ffi.load = orig_load
    package.loaded["ffi/inkview"] = nil
end, observe = function() end })

-- Light.installShelfRefresh: Bookshelf's "ui" refreshes go out as "flashui" (PartialUpdateHQ) on a monochrome
-- PocketBook with the regional flash, so a list row repainted in place leaves no old text on the panel.
sc("the shelf's quiet refreshes use the regional flash", { act = function()
    local Screen = Device.screen
    local Geom = require("ui/geometry")
    local orig_color, orig_flag = Device.hasColorScreen, Screen._crossplay_regional_flash
    local orig_set, orig_mark = UIManager.setDirty, UIManager._crossplay_shelf_refresh
    local seen = {}
    Device.hasColorScreen = function() return false end
    UIManager._crossplay_shelf_refresh = nil
    UIManager.setDirty = function(_self, w, mode, region) seen[#seen + 1] = { w = w, mode = mode, region = region } end
    Screen._crossplay_regional_flash = nil
    check("shelf refresh: not without the regional flash", Light.installShelfRefresh(Device, UIManager) == false)
    Screen._crossplay_regional_flash = true
    check("shelf refresh: installs on a monochrome PocketBook with the regional flash", Light.installShelfRefresh(Device, UIManager) == true)
    check("shelf refresh: ... once", Light.installShelfRefresh(Device, UIManager) == false)
    local shelf, other = { name = "bookshelf" }, { name = "filemanager" }
    local r = Geom:new{ x = 0, y = 400, w = 1072, h = 300 }
    UIManager:setDirty(shelf, "ui")
    UIManager:setDirty(shelf, function() return "ui", r, false end)
    UIManager:setDirty(shelf, "full")
    UIManager:setDirty(shelf, "fast")
    UIManager:setDirty(other, "ui")
    UIManager:setDirty(nil, "ui", r)
    UIManager:setDirty(shelf)
    local fmode, fregion = nil, nil
    if seen[2] and type(seen[2].mode) == "function" then fmode, fregion = seen[2].mode() end
    check("shelf refresh: the shelf's ui goes out as flashui", seen[1] and seen[1].mode == "flashui", tostring(seen[1] and seen[1].mode))
    check("shelf refresh: ... also when the shelf names it from a function, with its region", fmode == "flashui" and fregion == r, tostring(fmode))
    check("shelf refresh: the shelf's full and fast are unchanged", seen[3] and seen[3].mode == "full" and seen[4] and seen[4].mode == "fast")
    check("shelf refresh: other windows keep ui", seen[5] and seen[5].mode == "ui" and seen[6] and seen[6].mode == "ui")
    check("shelf refresh: a repaint with no refresh stays without one", seen[7] and seen[7].mode == nil)
    UIManager.setDirty, UIManager._crossplay_shelf_refresh = orig_set, orig_mark
    Screen._crossplay_regional_flash, Device.hasColorScreen = orig_flag, orig_color
    local SRC = io.open(os.getenv("CROSSPLAY_ROOT") .. "/plugins/crossplay.koplugin/main.lua"):read("*a")
    local a = SRC:find("pcall(Light.installRegionalFlash", 1, true)
    local z = SRC:find("pcall(Light.installShelfRefresh", 1, true)
    check("shelf refresh: main.lua installs it after the regional flash", a ~= nil and z ~= nil and z > a)
end, observe = function() end })

-- A tap while the toast is up closes it at once (KOReader's own toast rule) and gives the hold back once.
sc("a touch closes the toast early", { act = function()
    dispatch({ toggle_frontlight = true })
    local t = toasts()[1]
    local Event = require("ui/event")
    local Geom = require("ui/geometry")
    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", pos = Geom:new{ x = 500, y = 700, w = 0, h = 0 } }))
    check("a tap closed the toast", t ~= nil and not UIManager:isWidgetShown(t))
    UIManager:close(t) -- as a second close (the timer, or a second tap) would
end, observe = function(o)
    check("early close: held count is back to zero, never below", o.held == 0, tostring(o.held))
    check("early close: standby released once", histstr(o.hist) == "false,true", histstr(o.hist))
end })

-- In a book: the user's bottom-left tap is a Dispatcher action sent to the book, which has the CrossPlay toggle.
local book = os.getenv("LIGHT_BOOK")
if book then
    sc("open the book", { act = function()
        require("apps/reader/readerui"):showReader(book)
    end, observe = function() end, wait_reader = true })
    for _, kind in ipairs({ "toggle", "warmth", "brightness" }) do
        local act = kind == "toggle" and function() dispatch({ toggle_frontlight = true }) end
            or kind == "warmth" and function() dispatch({ increase_frontlight_warmth = 5 }) end
            or function() dispatch({ increase_frontlight = 5 }) end
        clears(kind .. " (in a book)", act, { text = kind == "toggle" and "^Frontlight %d+$" or nil,
            setup = function()
                local ReaderUI = require("apps/reader/readerui")
                check(kind .. " (in a book): the book is on top", ReaderUI.instance ~= nil and host() == ReaderUI.instance)
            end })
    end
end

-- The "open the book" step needs the reader to finish loading before the next scenario: poll for it.
local run_next = runNext
runNext = function()
    local s = scenarios[1]
    if s and s.wait_reader then
        local ReaderUI = require("apps/reader/readerui")
        -- Run its action once, then wait for the book and for CrossPlay's reader hooks.
        if not s.opened then
            s.opened = true
            s.act()
            armed = false
        end
        local ui = ReaderUI.instance
        if ui and ui._crossplay_light_notices and ui.document and UIManager._window_stack[#UIManager._window_stack].widget == ui then
            table.remove(scenarios, 1)
            check("in a book: CrossPlay's toggle notice is installed on the book", ui._crossplay_light_notices == true)
            return UIManager:scheduleIn(0.5, run_next)
        end
        s.tries = (s.tries or 0) + 1
        if s.tries > 100 then
            check("in a book: the book opened and CrossPlay hooked it", false, "ui " .. tostring(ui))
            scenarios = {}
            return UIManager:scheduleIn(0.1, run_next)
        end
        return UIManager:scheduleIn(0.2, runNext)
    end
    return run_next()
end

-- The start: the notice about colour on the Verta-sized emulator would take the gestures, so it goes; the library's
-- background cover work (it holds standby while it runs) must be over; then the first suspend of the idle reader
-- starts the script, once the autostandby plugin's own 1 s hold has run out.
do
    local InfoMessage = require("ui/widget/infomessage")
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
    local tries = 0
    local function begin()
        local base = UIManager._prevent_standby_count - (standby.preventing and 1 or 0)
        tries = tries + 1
        if base > 0 and tries < 60 then return UIManager:scheduleIn(0.5, begin) end
        check("nothing else holds standby when the script starts", base == 0, "holds " .. base)
        armed = true
        on_suspend = function()
            check("at the start the reader sleeps once autostandby's 1 s hold ends", PB.allowed == true)
            UIManager:scheduleIn(0.1, runNext)
        end
    end
    begin()
end
