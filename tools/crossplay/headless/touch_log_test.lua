-- The CrossPlay TOUCH line in a running KOReader (crossplay_touchlog.lua wired in main.lua): raw touch events go
-- in where the driver puts them (Input:handleTouchEv), so the frame counter on the gesture detector, the gestures
-- KOReader makes of them and CrossPlay's input router are the real ones; the line is written at a Suspend.
--   tools/crossplay/headless/run.sh tools/crossplay/headless/touch_log_test.lua SHOTS 90
local UI = require("ui/uimanager")
local Device = require("device")
local Event = require("ui/event")
local Key = require("device/key")
local ffi = require("ffi")
local C = ffi.C
require("ffi/linux_input_h")
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-88s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local logs = {}
local logger = require("logger")
local orig_info = logger.info
logger.info = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    logs[#logs + 1] = table.concat(parts, " ")
    return orig_info(...)
end
local function touchLines(from)
    local out = {}
    for i = (from or 1), #logs do
        if logs[i]:find("CrossPlay TOUCH ", 1, true) then out[#out + 1] = logs[i] end
    end
    return out
end
local function field(line, name) return line and tonumber(line:match(" " .. name .. "=([%d%.]+)")) end

UI:scheduleIn(2, function()
    local ok, err = pcall(function()
        local TouchLog = require("crossplay_touchlog")
        local Router = require("crossplay_input")
        local cp = require("apps/filemanager/filemanager").instance.crossplay
        local input = Device.input
        local W, H = Device.screen:getWidth(), Device.screen:getHeight()

        check("the log is sent, as shipped", cp.settings.send_log == true)
        check("counting began with the start", TouchLog.state ~= nil and TouchLog.installed == true and TouchLog.state.kind == "start")
        check("the start itself wrote no TOUCH line", #touchLines() == 0)

        -- What the widgets would do with a tap is not this test's business: the events go through the router's
        -- stages and observers, and stop where UIManager's own sendEvent would take over.
        local delivered = {}
        local orig = Router.orig
        Router.orig = function(_, event) delivered[#delivered + 1] = event end

        local clock = 1000
        local function raw(t, code, value)
            return input:handleTouchEv({ type = t, code = code, value = value, time = { sec = clock, usec = 0 } })
        end
        local function report()
            local events = raw(C.EV_SYN, C.SYN_REPORT, 0) or {}
            for _, ev in ipairs(events) do UI:sendEvent(ev) end
            return events
        end
        local function fingerDown(slot, id, x, y)
            raw(C.EV_ABS, C.ABS_MT_SLOT, slot)
            raw(C.EV_ABS, C.ABS_MT_TRACKING_ID, id)
            raw(C.EV_ABS, C.ABS_MT_POSITION_X, x)
            raw(C.EV_ABS, C.ABS_MT_POSITION_Y, y)
        end
        local function fingerUp(slot)
            raw(C.EV_ABS, C.ABS_MT_SLOT, slot)
            raw(C.EV_ABS, C.ABS_MT_TRACKING_ID, -1)
        end

        -- 1. One tap in the middle of the screen, the way the driver delivers it.
        local st = TouchLog.state
        st.t0 = cp.touchClock() - 40 -- the stretch began 40 s ago
        fingerDown(0, 1, math.floor(W / 2), math.floor(H / 2))
        report()
        clock = clock + 1
        fingerUp(0)
        local evs = report()
        local names = {}
        for _, ev in ipairs(evs) do names[#names + 1] = tostring(ev.args and ev.args[1] and ev.args[1].ges) end
        check("the gesture detector still makes the tap (its own function runs after the counter)",
            table.concat(names, ","):find("tap", 1, true) ~= nil, table.concat(names, ","))
        check("the frames were counted: one finger down and up, two frames, one second touching",
            st.contacts == 1 and st.frames == 2 and st.most == 1 and st.ndown == 0 and st.touching == 1e6,
            string.format("contacts %d frames %d most %d down %d touching %s", st.contacts, st.frames, st.most, st.ndown, tostring(st.touching)))
        check("the tap came through the router and was counted, in the middle of the grid",
            st.tap == 1 and table.concat(st.grid, ",") == "0,0,0,0,1,0,0,0,0", "tap " .. st.tap .. " grid " .. table.concat(st.grid, ","))

        -- 2. Two fingers at once.
        clock = clock + 5
        fingerDown(0, 2, 300, 700)
        fingerDown(1, 3, 640, 900)
        report()
        clock = clock + 1
        fingerUp(0)
        fingerUp(1)
        report()
        check("two fingers at once: one frame with two down, the most at once is two", st.contacts == 3 and st.two == 1 and st.most == 2 and st.ndown == 0,
            string.format("contacts %d two %d most %d", st.contacts, st.two, st.most))

        -- 3. A page button and another key.
        UI:sendEvent(Event:new("KeyPress", Key:new("RPgFwd", {})))
        UI:sendEvent(Event:new("KeyRelease", Key:new("RPgFwd", {})))
        UI:sendEvent(Event:new("KeyPress", Key:new("Home", {})))
        UI:sendEvent(Event:new("KeyRelease", Key:new("Home", {})))
        check("button presses are counted (a press, not its release)", st.pagekeys == 1 and st.otherkeys == 1,
            "page " .. st.pagekeys .. " other " .. st.otherkeys)
        cp:onPageUpdate()
        check("a page update is counted", st.pages == 1)

        -- 4. A touch the touch stage drops (touch turned off with the buttons) is still counted.
        local Core = cp.ui.buttonshortcuts and cp.ui.buttonshortcuts.Core
        check("Button shortcuts is there", Core ~= nil)
        if Core then
            local n = #delivered
            Core.touch_user_off = true
            UI:sendEvent(Event:new("Gesture", { ges = "tap", pos = { x = 10, y = 10 }, time = 0 }))
            Core.touch_user_off = false
            check("a tap the touch stage drops reaches nothing, and is counted all the same",
                #delivered == n and st.tap >= 2 and st.grid[1] == 1, "delivered " .. (#delivered - n) .. " tap " .. st.tap)
            for i = #UI._window_stack, 1, -1 do
                local w = UI._window_stack[i].widget
                if w and w.toast then UI:close(w) end
            end
        end

        -- 5. The sleep writes the line; the other view's Suspend adds nothing.
        local from = #logs + 1
        cp:onSuspend()
        cp:onSuspend()
        local lines = touchLines(from)
        local line = lines[1]
        check("a Suspend writes one TOUCH line", #lines == 1, tostring(#lines))
        check("... ended by the sleep, with what was counted",
            line ~= nil and line:find(" end=sleep ", 1, true) ~= nil and field(line, "contacts") == 3 and field(line, "two") == 1
            and field(line, "most") == 2 and field(line, "pagekeys") == 1 and field(line, "otherkeys") == 1 and field(line, "pages") == 1
            and field(line, "tap") == st.tap, line)
        check("... and how long the reader was awake", (field(line, "awake") or 0) >= 40 and (field(line, "awake") or 0) <= 60, line)
        check("... in one short line", line ~= nil and #line < 360 and not line:find("\n", 1, true), line and tostring(#line))
        check("... that says it began with the start, as an app, in the library", line ~= nil and line:match(" kind=start app library$") ~= nil, line)
        check("... when the first input came, and that no finger came without an id or was forgotten",
            (field(line, "first") or -1) >= 40 and field(line, "noid") == 0 and field(line, "resets") == 0 and field(line, "cut") == 0, line)
        check("... with the highest minute of fingers and of two at once",
            field(line, "rush") == 3 and field(line, "crowd") == 1 and (field(line, "minutes") or 0) >= 1, line)
        check("counting stops at the sleep", TouchLog.state == nil)
        fingerDown(0, 4, 100, 100)
        report()
        fingerUp(0)
        report()
        check("... frames while asleep are not counted and raise nothing", TouchLog.state == nil)

        -- 6. The wake starts a new stretch.
        cp:onResume()
        st = TouchLog.state
        check("a Resume starts a new stretch at zero", st ~= nil and st.contacts == 0 and st.tap == 0 and st.pagekeys == 0 and st.kind == "wake")
        UI:sendEvent(Event:new("Gesture", { ges = "tap", pos = { x = 5, y = 5 }, time = 0 }))
        cp:onResume()
        check("the other view's Resume of the same wake goes on with the same stretch (the tap between them is kept)",
            TouchLog.state == st and st.tap == 1)
        cp:onSuspend()
        cp:onResume()
        st = TouchLog.state
        from = #logs + 1
        cp:onSuspend()
        check("a stretch without any input writes no line", #touchLines(from) == 0)

        -- 7. A stretch that goes on writes its line every ten minutes, with the input that makes it due.
        cp:onResume()
        st = TouchLog.state
        UI:sendEvent(Event:new("Gesture", { ges = "tap", pos = { x = W - 5, y = H - 5 }, time = 0 }))
        from = #logs + 1
        st.t0, st.last_line = cp.touchClock() - 601, cp.touchClock() - 601
        UI:sendEvent(Event:new("Gesture", { ges = "swipe", pos = { x = W - 5, y = H - 5 }, time = 0 }))
        lines = touchLines(from)
        check("ten minutes into a stretch, the next input writes the line so far", #lines == 1 and lines[1]:find(" end=awake ", 1, true) ~= nil
            and field(lines[1], "tap") == 1 and field(lines[1], "swipe") == 1, lines[1])
        UI:sendEvent(Event:new("Gesture", { ges = "tap", pos = { x = 5, y = 5 }, time = 0 }))
        check("... and the input after it does not write another", #touchLines(from) == 1)

        -- 8. A lift that Input never feeds (input inhibited, as while a book opens): the finger is forgotten at
        -- the reset, not carried into the next touch as two fingers or as two minutes of touching.
        cp:onSuspend()
        cp:onResume()
        st = TouchLog.state
        clock = clock + 10
        fingerDown(0, 21, 200, 300)
        report()
        Device.input:inhibitInput(true)
        clock = clock + 1
        fingerUp(0)
        report()
        Device.input:inhibitInput(false)
        clock = clock + 120
        fingerDown(0, 22, 220, 320)
        report()
        clock = clock + 1
        fingerUp(0)
        report()
        check("a lift lost while input was inhibited: the finger is forgotten at the reset, the next one is a new contact",
            st.resets == 1 and st.contacts == 2 and st.ndown == 0 and st.two == 0 and st.most == 1,
            string.format("resets %d contacts %d down %d two %d most %d", st.resets, st.contacts, st.ndown, st.two, st.most))
        check("... and the two minutes between are not counted as touching", st.touching == 1e6 and st.cut == 0,
            string.format("touching %s cut %d", tostring(st.touching), st.cut))
        check("... and the finger that came down after the first two minutes is not in them", st.early == "1,0,0,0", tostring(st.early))

        -- 9. The firmware's Wi-Fi menu closing is not a wake.
        local NW = require("crossplay_nativewifi")
        local active = NW.active
        NW.active = function() return true end
        cp:onResume()
        check("the firmware's Wi-Fi menu closing does not start a new stretch", TouchLog.state == st)
        NW.active = active

        -- 10. The switch in the menu, as it is tapped: off stops the counting at once, on starts it from there.
        local function find(items, text, depth)
            for _, item in ipairs(items or {}) do
                if item.text == text then return item end
                local sub = item.sub_item_table
                if not sub and item.sub_item_table_func and (depth or 0) < 4 then
                    local oks, made = pcall(item.sub_item_table_func)
                    sub = oks and made or nil
                end
                local hit = sub and find(sub, text, (depth or 0) + 1)
                if hit then return hit end
            end
        end
        local menu = {}
        cp:addToMainMenu(menu)
        local row = find({ menu.crossplay }, "Send device log to server")
        check("the menu has the switch", row ~= nil and row.checked_func() == true and row.help_text:find("how the screen was touched", 1, true) ~= nil)
        if row then
            from = #logs + 1
            row.callback()
            check("switched off in the menu: counting stops at once, without a line", cp.settings.send_log == false and TouchLog.state == nil
                and #touchLines(from) == 0)
            UI:sendEvent(Event:new("Gesture", { ges = "tap", pos = { x = 5, y = 5 }, time = 0 }))
            cp:onSuspend()
            cp:onResume()
            check("... and nothing is counted or written while it is off, also after a sleep and a wake", TouchLog.state == nil and #touchLines(from) == 0)
            row.callback()
            check("switched on again: counting starts from there", cp.settings.send_log == true and TouchLog.state ~= nil
                and TouchLog.state.kind == "on" and TouchLog.state.tap == 0)
        end
        Router.orig = orig
    end)
    if not ok then check("the test ran without error", false, tostring(err)) end
    logger.info = orig_info
    io.stderr:write(string.format("TOUCH LOG %s: %d checks, %d failed\n", failed == 0 and "PASS" or "FAIL", checks, failed))
    UI:quit()
end)
