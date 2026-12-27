-- A stroke across the page turns the page (crossplay_swipes.lua), headless at the Verta's size and dpi with the pinned
-- Kinda and Bookshelf loaded as on the Verta. Driven by tools/crossplay/swipes/run_e2e.sh.
-- Every stroke is fed the way the PocketBook driver feeds KOReader: InkView's pointer down / move / up as evdev
-- frames (the lift carries no position), through KOReader's own gesture detector and input path. Nothing here
-- sends a ready-made gesture.
--   * the control, with the switch off: a short flick is a tap to KOReader (the reading menu in the middle, a page
--     turn by where it landed elsewhere, the wrong way for a flick to the right), a slanted swipe and a slow one
--     do nothing
--   * on: swipes KOReader reads as swipes are as they were; a flick of 3 mm or more turns the page the way it
--     went, anywhere on the page; taps stay taps (the middle, the sides, the bottom, a tap that slid 2 mm, a short
--     stroke up or down); a swipe up to 40 degrees off level and a slow one turn the page; 45 degrees, a stroke
--     slower than 2.5 s, a hold that is dragged, two fingers and a stroke that doubles back are left alone
--   * never over a window: with Kinda's reading menu up, a flick is not touched
--   * a swipe to the right that goes back to an earlier place says where it went; so does a flick
--   * a tap that would turn the page back, made by a finger that went a millimetre or more to the left, turns it
--     forward (strokes as the Verta's log has them: 1.2 to 3 mm, level and slanting, on the left of the page, in
--     the bottom strip, across the quarter line); a tap that did not move, one that slid less, down, or to the
--     right turns back as before; in the middle it is still the reading menu
--   * the row in Settings > Taps and gestures, landscape (a flick turns the way a long swipe does), a PDF
--   * the log: a line for a stroke taken as a swipe, for one that came close, for a tap kept from turning back and
--     for every page a touch turned back
-- SWIPES_MUTANT=off (the switch off from the start), noflick, noslant, noslow, silent (going back says nothing),
-- noleft (a tap whose finger went left turns back as before): each must fail. Prints CHECK lines and
-- "SWIPES PASS" / "SWIPES FAIL n of m".
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local ffi = require("ffi")
local util = require("ffi/util")
local logger = require("logger")
require("ffi/linux_input_h")
local C = ffi.C
local Screen = Device.screen
local Input = Device.input
local shots = os.getenv("KO_SHOTS")
local book = os.getenv("SWIPES_BOOK")
local pdf = os.getenv("SWIPES_PDF")
local MUTANT = os.getenv("SWIPES_MUTANT") or ""

local failed, total = 0, 0
local function check(name, ok, extra)
    total = total + 1
    io.stderr:write(string.format("CHECK %-98s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "SWIPES PASS\n" or string.format("SWIPES FAIL %d of %d\n", failed, total))
    UIManager:quit()
end
local function shot(name)
    if not shots then return end
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    Screen:shot(shots .. "/" .. name .. ".png")
end

-- The log lines of this module, as they are written.
local lines = {}
do
    local real = logger.info
    logger.info = function(...)
        local first = ...
        if type(first) == "string" and first:find("^CrossPlay SWIPES") then lines[#lines + 1] = first end
        return real(...)
    end
end

-- Feeding the panel ------------------------------------------------------------------------------------------------
local seen = {} -- what KOReader's detector made of the last contact (before this module looked at it)
local function feed(evs)
    for _i, ev in ipairs(evs) do
        local ges_evs = Input:handleTouchEv(ev)
        if ges_evs then
            for _j, e in ipairs(ges_evs) do
                local g = e.args[1]
                if g.ges ~= "touch" and g.ges ~= "pan" then seen[#seen + 1] = g.ges .. (g.direction and (" " .. g.direction) or "") end
                UIManager:handleInputEvent(e)
            end
        end
    end
end
local function frames(dt)
    local sec, usec = util.gettime()
    local t = sec * 1000000 + usec
    local evs = {}
    local function add(k, type_, code, value)
        local us = t + k * (dt or 10) * 1000
        evs[#evs + 1] = { type = type_, code = code, value = value, time = { sec = math.floor(us / 1000000), usec = us % 1000000 } }
    end
    return evs, add
end
-- One finger: down at points[1], a frame for each further point; `lift` false leaves it down.
local function down(points, dt, slot)
    local evs, add = frames(dt)
    slot = slot or 0
    for k, p in ipairs(points) do
        add(k, C.EV_ABS, C.ABS_MT_SLOT, slot)
        if k == 1 then add(k, C.EV_ABS, C.ABS_MT_TRACKING_ID, slot) end
        add(k, C.EV_ABS, C.ABS_MT_POSITION_X, math.floor(p[1]))
        add(k, C.EV_ABS, C.ABS_MT_POSITION_Y, math.floor(p[2]))
        add(k, C.EV_SYN, C.SYN_REPORT, 0)
    end
    feed(evs)
end
local function lift(points, dt, slot)
    local evs, add = frames(dt)
    slot = slot or 0
    for k, p in ipairs(points or {}) do
        add(k, C.EV_ABS, C.ABS_MT_SLOT, slot)
        add(k, C.EV_ABS, C.ABS_MT_POSITION_X, math.floor(p[1]))
        add(k, C.EV_ABS, C.ABS_MT_POSITION_Y, math.floor(p[2]))
        add(k, C.EV_SYN, C.SYN_REPORT, 0)
    end
    local k = #(points or {}) + 1
    add(k, C.EV_ABS, C.ABS_MT_SLOT, slot)
    add(k, C.EV_ABS, C.ABS_MT_TRACKING_ID, -1)
    add(k, C.EV_SYN, C.SYN_REPORT, 0)
    feed(evs)
end
-- A whole contact: down, the moves, the lift (which carries no position), `dt` ms between frames.
local function contact(points, dt)
    local evs, add = frames(dt)
    for k, p in ipairs(points) do
        add(k, C.EV_ABS, C.ABS_MT_SLOT, 0)
        if k == 1 then add(k, C.EV_ABS, C.ABS_MT_TRACKING_ID, 0) end
        add(k, C.EV_ABS, C.ABS_MT_POSITION_X, math.floor(p[1]))
        add(k, C.EV_ABS, C.ABS_MT_POSITION_Y, math.floor(p[2]))
        add(k, C.EV_SYN, C.SYN_REPORT, 0)
    end
    local k = #points + 1
    add(k, C.EV_ABS, C.ABS_MT_SLOT, 0)
    add(k, C.EV_ABS, C.ABS_MT_TRACKING_ID, -1)
    add(k, C.EV_SYN, C.SYN_REPORT, 0)
    seen = {}
    feed(evs)
end
-- Two fingers down together, both moving by (dx, dy), both lifted.
local function twoFingers(a, b, dx, dy)
    local evs, add = frames(10)
    for k = 1, 3 do
        local f = (k - 1) / 2
        for slot, p in ipairs({ a, b }) do
            add(k, C.EV_ABS, C.ABS_MT_SLOT, slot - 1)
            if k == 1 then add(k, C.EV_ABS, C.ABS_MT_TRACKING_ID, slot - 1) end
            add(k, C.EV_ABS, C.ABS_MT_POSITION_X, math.floor(p[1] + dx * f))
            add(k, C.EV_ABS, C.ABS_MT_POSITION_Y, math.floor(p[2] + dy * f))
        end
        add(k, C.EV_SYN, C.SYN_REPORT, 0)
    end
    for slot = 0, 1 do
        add(4, C.EV_ABS, C.ABS_MT_SLOT, slot)
        add(4, C.EV_ABS, C.ABS_MT_TRACKING_ID, -1)
    end
    add(4, C.EV_SYN, C.SYN_REPORT, 0)
    seen = {}
    feed(evs)
end
local function stroke(x, y, dx, dy, n)
    local pts = { { x, y } }
    for i = 1, n do pts[#pts + 1] = { x + dx * i / n, y + dy * i / n } end
    return pts
end

-- The book ---------------------------------------------------------------------------------------------------------
local rui, S, P0
local W, H
local function page() return rui:getCurrentPage() end
local function top()
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if not w.toast and getmetatable(w) ~= InfoMessage then return w end
    end
end
local function topName()
    local w = top()
    if not w then return "none" end
    if w == rui then return "book" end
    return tostring(w.name or w.title or "?")
end
local function toast()
    for _i, entry in ipairs(UIManager._window_stack) do
        if entry.widget.toast then return tostring(entry.widget.text) end
    end
end
local function settle()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if w ~= rui then UIManager:close(w) end
    end
end
local function counts()
    local c = rui._crossplay_swipes and rui._crossplay_swipes.count or {}
    return (c.flick or 0) + (c.slant or 0) + (c.slow or 0)
end
-- Taps kept from turning back because the finger went left.
local function lefts()
    local c = rui._crossplay_swipes and rui._crossplay_swipes.count or {}
    return c.left or 0
end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run()
    local s = table.remove(steps, 1)
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        pcall(function() UIManager.event_hook:execute("InputEvent") end) -- (the reader is in use: no idle lock)
        local ok, err = pcall(s[2])
        if not ok then check("a step ran to its end", false, tostring(err)) end
        run()
    end)
end
-- One stroke on the page and what it must do. want: "next", "previous", "same" (no page turned), or a function.
-- opts: dt, keep (the page and the location history stay as they are), also (a further check, given the outcome).
-- A function is given: the outcome, what is on top, strokes taken as swipes, pages turned, taps kept from turning back.
local function stroke_must(name, want, make, opts)
    opts = opts or {}
    local before, n0, l0
    step(0.7, function()
        settle()
        if not opts.keep then
            rui:handleEvent(Event:new("GotoPage", P0))
            rui.link:onClearLocationStack()
            rui.link.swipe_back_resist = false
        end
    end)
    step(0.5, function()
        before, n0, l0 = page(), counts(), lefts()
        contact(make(), opts.dt)
    end)
    step(0.8, function()
        local d = page() - before
        local got = d == 0 and "same" or (d == 1 and "next" or (d == -1 and "previous" or string.format("%+d pages", d)))
        local on = topName()
        local detail = string.format("KOReader read: %s; page %s; on top: %s; taken as swipes: %d; kept from turning back: %d",
            #seen > 0 and table.concat(seen, ", ") or "nothing", got, on, counts() - n0, lefts() - l0)
        local ok
        if type(want) == "function" then
            ok = want(got, on, counts() - n0, d, lefts() - l0)
        else
            ok = got == want and on == "book"
        end
        if ok and opts.also then ok = opts.also(got, on, counts() - n0, d, lefts() - l0) end
        check(name, ok, detail)
        if opts.shot then shot(opts.shot) end
    end)
end

UIManager:scheduleIn(2, function()
    ReaderUI:showReader(book)
    local t0 = os.time()
    local function ready()
        local r = ReaderUI.instance
        return (r and r.document and r.link and r.crossplay and r._crossplay_swipes) or os.time() - t0 > 40
    end
    local function waitReady(fn)
        local function poll()
            if ready() then return UIManager:scheduleIn(1.5, fn) end
            UIManager:scheduleIn(0.2, poll)
        end
        poll()
    end
    waitReady(function()
        rui = ReaderUI.instance
        S = require("crossplay_swipes")
        W, H = Screen:getWidth(), Screen:getHeight()
        local mid = H * 0.5
        check("the book opened with this on it", rui ~= nil and rui._crossplay_swipes ~= nil)
        check("Kinda is loaded, as on the Verta", package.loaded["kinda/reader"] ~= nil or (rui and rui.kinda ~= nil))
        if not (rui and rui._crossplay_swipes) then return finish() end
        settle()
        local pages = rui.document:getPageCount()
        P0 = math.floor(pages / 2)
        -- (how far the jumps below go: well inside the book, with room to read on)
        local J1 = math.min(40, math.floor((pages - P0) / 2))
        local J2 = math.max(3, J1 - 4)
        check("the book has pages either side, and room for a jump", pages >= 40 and J1 >= 8, pages .. " pages, jumps of " .. J1 .. " and " .. J2)
        local det = Input.gesture_detector
        check("the Verta's size and dpi: KOReader's own swipe length is 66 px (5.6 mm), this one's 36 px (3 mm)", W == 1072 and H == 1448
            and Screen:getDPI() == 300 and det.PAN_THRESHOLD == 66 and Screen:scaleByDPI(S.FLICK_DP) == 36,
            W .. "x" .. H .. " " .. Screen:getDPI() .. " dpi, " .. tostring(det.PAN_THRESHOLD) .. "/" .. Screen:scaleByDPI(S.FLICK_DP))
        check("\"Swipe to go back\" is on, as CrossPlay's reading defaults have it on the Verta", G_reader_settings:isTrue("swipe_to_go_back"))

        -- The control: the switch off, KOReader's own reading of the same strokes --------------------------------------
        step(0.3, function() G_reader_settings:saveSetting(S.SETTING, false) end)
        stroke_must("[control] off: a 4 mm flick to the right in the middle is a tap to KOReader: the reading menu, no page turned",
            function(got, on, n) return got == "same" and on == "kinda_toolbar" and n == 0 and seen[1] == "tap" end,
            function() return { { W * 0.5, mid }, { W * 0.5 + 48, mid + 4 } } end, { shot = "control-1-a-flick-opens-the-menu" })
        stroke_must("[control] off: a 5 mm flick to the right on the right side turns to the NEXT page",
            function(got, on, n) return got == "next" and on == "book" and n == 0 end,
            function() return stroke(W * 0.80, mid, 60, 0, 2) end)
        stroke_must("[control] off: a 3 mm flick to the left on the left side turns to the PREVIOUS page",
            function(got, on, n) return got == "previous" and on == "book" and n == 0 end,
            function() return { { W * 0.2, mid }, { W * 0.2 - 36, mid + 9 } } end)
        stroke_must("[control] off: a finger that goes 1.4 mm to the left on the left side (-17 x 0, as the Verta's log has it) turns to the PREVIOUS page",
            function(got, on, n, _d, l) return got == "previous" and on == "book" and n == 0 and l == 0 and seen[1] == "tap" end,
            function() return { { W * 0.2, mid }, { W * 0.2 - 17, mid } } end, { shot = "control-2-a-short-stroke-left-turns-back" })
        stroke_must("[control] off: a swipe slanting 35 degrees turns no page", function(got, _on, n) return got == "same" and n == 0 end,
            function() return stroke(W * 0.7, mid, -205, -143, 10) end)
        stroke_must("[control] off: a swipe that takes 1.3 s turns no page", function(got, _on, n) return got == "same" and n == 0 and seen[1] == "pan_release" end,
            function() return stroke(W * 0.7, mid, -300, 0, 12) end, { dt = 100 })
        step(0.3, function()
            G_reader_settings:delSetting(S.SETTING)
            if MUTANT == "off" then
                G_reader_settings:saveSetting(S.SETTING, false)
            elseif MUTANT == "noflick" then
                S.FLICK_DP = 35
            elseif MUTANT == "noslant" then
                S.LEVEL = 0.577
            elseif MUTANT == "noslow" then
                S.SLOW_MS = 900
            elseif MUTANT == "silent" then
                rui.link.onSwipe = nil -- (the link module's own swipe again)
            elseif MUTANT == "noleft" then
                S.AGAINST_DP = 100000
            end
            lines = {}
        end)

        -- Swipes KOReader reads as swipes: as they were ---------------------------------------------------------------
        stroke_must("[swipe] a 25 mm swipe to the left: the next page, and this had nothing to do", "next",
            function() return stroke(W * 0.7, mid, -300, 0, 12) end, { also = function(_g, _o, n) return n == 0 and seen[1] == "swipe west" end })
        stroke_must("[swipe] a 25 mm swipe to the right: the previous page", "previous",
            function() return stroke(W * 0.3, mid, 300, 0, 12) end, { also = function(_g, _o, n) return n == 0 end })
        stroke_must("[swipe] a 7 mm swipe to the left: the next page", "next", function() return stroke(W * 0.6, mid, -80, 0, 4) end,
            { also = function(_g, _o, n) return n == 0 end })
        stroke_must("[swipe] in the bottom fifth, to the right: the previous page", "previous", function() return stroke(W * 0.3, H * 0.9, 300, 0, 12) end)
        stroke_must("[swipe] in the top fifth, to the left: the next page", "next", function() return stroke(W * 0.7, H * 0.1, -300, 0, 12) end)

        -- A short flick is a swipe -----------------------------------------------------------------------------------------
        local function flicked(_g, _o, n) return n == 1 and seen[1] == "tap" end
        stroke_must("[flick] 4 mm to the right in the middle: the previous page, and no reading menu", "previous",
            function() return { { W * 0.5, mid }, { W * 0.5 + 48, mid + 4 } } end, { also = flicked, shot = "now-1-a-flick-turns-the-page" })
        stroke_must("[flick] 5 mm to the left in the middle: the next page", "next", function() return stroke(W * 0.55, mid, -60, 0, 2) end, { also = flicked })
        stroke_must("[flick] 5 mm to the right on the right side: the previous page", "previous", function() return stroke(W * 0.80, mid, 60, 0, 2) end,
            { also = flicked })
        stroke_must("[flick] 3 mm to the left on the left side: the next page", "next", function() return { { W * 0.2, mid }, { W * 0.2 - 36, mid + 9 } } end,
            { also = flicked })
        stroke_must("[flick] to the right low on the page: the previous page", "previous", function() return stroke(W * 0.5, H * 0.9, 60, 0, 2) end,
            { also = flicked })
        stroke_must("[flick] to the left at the top of the page: the next page, and no reading menu", "next", function() return stroke(W * 0.5, H * 0.06, -60, 0, 2) end,
            { also = flicked })
        stroke_must("[flick] 4 mm over 0.4 s (24 small steps, as a PocketBook reported one): the next page", "next",
            function() return stroke(W * 0.6, mid, -45, 17, 24) end, { dt = 16, also = flicked })

        -- Taps stay taps ----------------------------------------------------------------------------------------------------
        local function untouched(_g, _o, n) return n == 0 and seen[1] == "tap" end
        stroke_must("[tap] in the middle: Kinda's reading menu", function(got, on, n) return got == "same" and on == "kinda_toolbar" and n == 0 end,
            function() return { { W * 0.5, mid } } end)
        stroke_must("[tap] on the right side: the next page", "next", function() return { { W * 0.85, mid } } end, { also = untouched })
        stroke_must("[tap] on the left side: the previous page", "previous", function() return { { W * 0.1, mid } } end, { also = untouched })
        stroke_must("[tap] low on the page, right of the left quarter: the next page", "next", function() return { { W * 0.6, H * 0.9 } } end, { also = untouched })
        stroke_must("[tap] on the right side, the finger sliding 2 mm to the left: still a tap, the next page", "next",
            function() return { { W * 0.85, mid }, { W * 0.85 - 20, mid + 6 } } end, { also = untouched })
        stroke_must("[tap] on the right side, sliding 5 mm down: still a tap, the next page", "next",
            function() return stroke(W * 0.85, mid, -13, 60, 2) end, { also = untouched })
        stroke_must("[tap] on the left side, sliding 4 mm across and 3 mm down: still a tap, the previous page", "previous",
            function() return stroke(W * 0.15, mid, 45, 30, 3) end, { also = untouched })

        -- A tap whose finger went left does not turn the page back -----------------------------------------------------------
        local function kept(_g, _o, n, _d, l) return n == 0 and l == 1 and seen[1] == "tap" end
        local function as_it_was(_g, _o, n, _d, l) return n == 0 and l == 0 and seen[1] == "tap" end
        stroke_must("[left] on the left side, a finger that goes 1.4 mm to the left (-17 x 0, as the Verta's log has it): the NEXT page", "next",
            function() return { { W * 0.2, mid }, { W * 0.2 - 17, mid } } end, { also = kept, shot = "now-3-a-short-stroke-left-turns-forward" })
        stroke_must("[left] sliding just under 3 mm to the left: the next page", "next",
            function() return { { W * 0.15, mid }, { W * 0.15 - 35, mid } } end, { also = kept })
        stroke_must("[left] 2.5 mm to the left and 1.7 mm down, from right of the quarter line to left of it: the next page", "next",
            function() return { { W * 0.25 + 22, mid }, { W * 0.25 - 8, mid + 20 } } end, { also = kept })
        stroke_must("[left] 1.7 mm to the left and 1.3 mm up: the next page", "next",
            function() return { { W * 0.2, mid }, { W * 0.2 - 20, mid - 15 } } end, { also = kept })
        stroke_must("[left] in the bottom strip, where Kinda turns the page: the next page", "next",
            function() return { { W * 0.2, H * 0.9 }, { W * 0.2 - 20, H * 0.9 } } end, { also = kept })
        stroke_must("[left] on the left side, sliding 0.7 mm to the left: the previous page, as it was", "previous",
            function() return { { W * 0.1, mid }, { W * 0.1 - 8, mid } } end, { also = as_it_was })
        stroke_must("[left] sliding 1.3 mm to the left and 3 mm down: the previous page", "previous",
            function() return { { W * 0.15, mid }, { W * 0.15 - 15, mid + 36 } } end, { also = as_it_was })
        -- (right of the bottom left corner, which has a tap of its own)
        stroke_must("[left] in the bottom strip, the finger not moving: the previous page", "previous",
            function() return { { W * 0.18, H * 0.9 } } end, { also = as_it_was })
        stroke_must("[left] in that corner, a finger that goes 1.4 mm to the left: the corner's own tap, no page turned",
            function(got, _on, n, _d, l) return got == "same" and n == 0 and l == 0 and seen[1] == "tap" end,
            function() return { { W * 0.1, H * 0.94 }, { W * 0.1 - 17, H * 0.94 } } end)
        stroke_must("[left] in the middle, a finger that goes 1.4 mm to the left: Kinda's reading menu, as it was",
            function(got, on, n, _d, l) return got == "same" and on == "kinda_toolbar" and n == 0 and l == 0 end,
            function() return { { W * 0.5, mid }, { W * 0.5 - 17, mid } } end)
        do
            local before_key, l_key, lines_key
            step(0.7, function() settle() rui:handleEvent(Event:new("GotoPage", P0)) end)
            step(0.5, function()
                before_key, l_key, lines_key = page(), lefts(), #lines
                rui:handleEvent(Event:new("GotoViewRel", -1)) -- (what a page button sends)
            end)
            step(0.8, function()
                check("[left] a page turned back by a button is turned back: nothing looked at, no line", page() == before_key - 1 and lefts() == l_key
                    and #lines == lines_key, "page " .. (page() - before_key) .. "; kept from turning back: " .. (lefts() - l_key) .. "; lines: " .. (#lines - lines_key))
            end)
        end

        -- The bottom right corner, with Kinda as on the Verta: no page turn and no rotation menu (items 160 and 162) -------
        local function still(got, on) return got == "same" and on == "book" end
        stroke_must("[corner] a tap in the bottom right corner: no page turned, nothing over the book", still,
            function() return { { W * 0.95, H * 0.95 } } end, { shot = "now-4-the-bottom-right-corner-turns-no-page" })
        stroke_must("[corner] a tap on the right part of the status bar: no page turned", still,
            function() return { { W * 0.75, H - 40 } } end)
        stroke_must("[corner] a tap in the corner above the bar, where Kinda's strip turns pages: no page turned", still,
            function() return { { W * 0.95, H * 0.87 } } end)
        stroke_must("[corner] a tap there whose finger slid 1.4 mm to the left: no page turned", still,
            function() return { { W * 0.95, H * 0.95 }, { W * 0.95 - 17, H * 0.95 } } end)
        do
            local before_two
            step(0.7, function() settle() rui:handleEvent(Event:new("GotoPage", P0)) end)
            step(0.6, function()
                before_two = page()
                contact({ { W * 0.95, H * 0.95 } })
            end)
            step(0.15, function() contact({ { W * 0.95, H * 0.95 } }) end)
            step(0.8, function()
                check("[corner] two taps there: night mode on, the page where it was, nothing over the book",
                    G_reader_settings:isTrue("night_mode") and page() == before_two and topName() == "book",
                    "night " .. tostring(G_reader_settings:isTrue("night_mode")) .. "; page " .. (page() - before_two) .. "; on top: " .. topName())
                contact({ { W * 0.95, H * 0.95 } })
            end)
            step(0.15, function() contact({ { W * 0.95, H * 0.95 } }) end)
            step(0.8, function()
                check("[corner] ... and off again", not G_reader_settings:isTrue("night_mode") and page() == before_two,
                    "night " .. tostring(G_reader_settings:isTrue("night_mode")) .. "; page " .. (page() - before_two))
            end)
        end

        -- Slanted and slow --------------------------------------------------------------------------------------------------
        stroke_must("[slant] a 21 mm swipe to the left, 35 degrees off level: the next page", "next",
            function() return stroke(W * 0.7, mid, -205, -143, 10) end, { also = function(_g, _o, n) return n == 1 and seen[1] == "swipe northwest" end })
        stroke_must("[slant] a 9 mm one to the right, 35 degrees down: the previous page (KOReader has a screen refresh on it)", "previous",
            function() return stroke(W * 0.3, mid, 90, 63, 5) end, { also = function(_g, _o, n) return n == 1 and seen[1] == "swipe southeast" end })
        stroke_must("[slant] 45 degrees off level stays a diagonal: no page turned", "same",
            function() return stroke(W * 0.7, mid, -180, -180, 10) end, { also = function(_g, _o, n) return n == 0 and seen[1] == "swipe northwest" end })
        stroke_must("[slant] a swipe up the page stays what it is: no page turned by this",
            function(got, _on, n) return got == "same" and n == 0 and seen[1] == "swipe north" end,
            function() return stroke(W * 0.5, mid, 10, -300, 10) end)
        stroke_must("[slow] a 25 mm stroke to the left that takes 1.3 s: the next page", "next",
            function() return stroke(W * 0.7, mid, -300, 0, 12) end, { dt = 100, also = function(_g, _o, n) return n == 1 and seen[1] == "pan_release" end })
        stroke_must("[slow] to the right, 2 s: the previous page", "previous",
            function() return stroke(W * 0.3, mid, 300, 0, 12) end, { dt = 160, also = function(_g, _o, n) return n == 1 end })
        stroke_must("[slow] one that takes 3 s stays a pan: no page turned", "same",
            function() return stroke(W * 0.7, mid, -300, 0, 12) end, { dt = 240, also = function(_g, _o, n) return n == 0 end })

        -- Left alone: a stroke that doubles back, two fingers, a hold that is dragged -------------------------------------
        stroke_must("[alone] 12 mm to the right and then 25 mm to the left in one stroke is KOReader's two-direction gesture: not a swipe of this",
            function(_got, _on, n) return n == 0 and seen[1] == "multiswipe west" end,
            function()
                local pts = stroke(W * 0.5, mid, 140, 0, 6)
                for i, p in ipairs(stroke(W * 0.5 + 140, mid, -300, 0, 12)) do if i > 1 then pts[#pts + 1] = p end end
                return pts
            end)
        local before, n0
        step(0.7, function() settle() rui:handleEvent(Event:new("GotoPage", P0)) end)
        step(0.5, function()
            before, n0 = page(), counts()
            twoFingers({ W * 0.3, mid }, { W * 0.7, mid }, 48, 0)
        end)
        step(0.9, function()
            check("[alone] two fingers down together, each sliding 4 mm: nothing is taken as a swipe", counts() == n0,
                "KOReader read: " .. (#seen > 0 and table.concat(seen, ", ") or "nothing") .. "; taken as swipes: " .. (counts() - n0))
            settle()
            rui:handleEvent(Event:new("GotoPage", P0))
        end)
        step(0.6, function()
            before, n0 = page(), counts()
            seen = {}
            down({ { W * 0.5, H * 0.35 } })
        end)
        -- (the finger rests: KOReader's hold comes by its own timer, 0.5 s here, 0.9 s on the Verta)
        step(1.4, function() lift(stroke(W * 0.5, H * 0.35, 80, 0, 4)) end)
        step(1.0, function()
            local held = false
            for _i, g in ipairs(seen) do if g:find("^hold") then held = true end end
            check("[alone] a finger that rests, is dragged 7 mm and lifts is a hold: no page turned, nothing taken as a swipe",
                held and page() == before and counts() == n0, "KOReader read: " .. table.concat(seen, ", ") .. "; page " .. (page() - before))
            settle()
            pcall(function() rui.highlight:clear() end) -- (the words the hold selected)
        end)

        -- Never over a window ---------------------------------------------------------------------------------------------------
        step(0.7, function() settle() rui:handleEvent(Event:new("GotoPage", P0)) end)
        step(0.5, function() contact({ { W * 0.5, mid } }) end)
        step(1.0, function()
            before, n0 = page(), counts()
            local up = topName()
            contact({ { W * 0.5, H * 0.3 }, { W * 0.5 + 48, H * 0.3 + 4 } })
            check("[window] with Kinda's reading menu up, a flick is not looked at", up == "kinda_toolbar" and counts() == n0 and page() == before,
                "on top before: " .. up .. ", after: " .. topName() .. "; page " .. (page() - before) .. "; taken as swipes: " .. (counts() - n0))
        end)

        -- A swipe that goes back says where it went -------------------------------------------------------------------------------
        local function jump(pages_on)
            step(0.7, function()
                settle()
                rui:handleEvent(Event:new("GotoPage", P0))
                rui.link:onClearLocationStack()
                rui.link.swipe_back_resist = false
                rui.link:addCurrentLocationToStack() -- (as the contents, a link, a bookmark and a search do before they go)
                rui:handleEvent(Event:new("GotoPage", P0 + pages_on))
            end)
        end
        jump(J1)
        for i = 1, 3 do
            stroke_must("[back] after a jump " .. J1 .. " pages on: swipe left " .. i .. " reads on", "next", function() return stroke(W * 0.7, mid, -300, 0, 12) end,
                { keep = true })
        end
        stroke_must("[back] then a swipe to the right goes back to the place the jump was made from, " .. (J1 + 3) .. " pages, and says so",
            function(_got, on, _n, d) return d == -(J1 + 3) and on == "book" and toast() == "Back to page " .. P0 .. " from page " .. (P0 + J1 + 3) .. "." end,
            function() return stroke(W * 0.3, mid, 300, 0, 12) end, { keep = true, shot = "now-2-going-back-says-where" })
        stroke_must("[back] the next swipe to the right is KOReader's: no page turned, \"Location history is empty.\"",
            function(got) return got == "same" and toast() == "Location history is empty." end,
            function() return stroke(W * 0.3, mid, 300, 0, 12) end, { keep = true })
        stroke_must("[back] and the one after is a page turn again, with nothing said", function(got) return got == "previous" and toast() == nil end,
            function() return stroke(W * 0.3, mid, 300, 0, 12) end, { keep = true })
        jump(J2)
        stroke_must("[back] a flick to the right goes back too, and says so",
            function(_got, _on, n, d) return d == -J2 and n == 1 and toast() == "Back to page " .. P0 .. " from page " .. (P0 + J2) .. "." end,
            function() return { { W * 0.5, mid }, { W * 0.5 + 48, mid + 4 } } end, { keep = true })
        jump(J2)
        stroke_must("[back] a swipe to the left after a jump says nothing", function(got) return got == "next" and toast() == nil end,
            function() return stroke(W * 0.7, mid, -300, 0, 12) end, { keep = true })

        -- The switch ------------------------------------------------------------------------------------------------------------------
        step(0.7, function()
            settle()
            local items = {}
            rui.crossplay:addToMainMenu(items)
            local row = items.crossplay_swipes
            check("[switch] a row for Settings > Taps and gestures, on", row ~= nil and row.sorting_hint == "taps_and_gestures"
                and row.checked_func() == true and tostring(row.text):find("swipes", 1, true) ~= nil, row and tostring(row.text))
            if row then row.callback() end
            check("[switch] a tap on it: off", row ~= nil and row.checked_func() == false and not S.enabled())
        end)
        stroke_must("[switch] off: a flick to the right in the middle is KOReader's tap again", function(got, on, n) return got == "same" and on == "kinda_toolbar" and n == 0 end,
            function() return { { W * 0.5, mid }, { W * 0.5 + 48, mid + 4 } } end)
        step(0.5, function() G_reader_settings:delSetting(S.SETTING) if MUTANT == "off" then G_reader_settings:saveSetting(S.SETTING, false) end end)
        stroke_must("[switch] on again: the previous page", "previous", function() return { { W * 0.5, mid }, { W * 0.5 + 48, mid + 4 } } end)

        -- The log ---------------------------------------------------------------------------------------------------------------------
        step(0.5, function()
            local took, left, back = 0, 0, 0
            for _i, line in ipairs(lines) do
                if line:find("taken as a swipe", 1, true) then took = took + 1 end
                if line:find("left as it was", 1, true) then left = left + 1 end
                if line:find("went back in the location history", 1, true) then back = back + 1 end
            end
            local flick_line = false
            for _i, line in ipairs(lines) do
                if line == "CrossPlay SWIPES: tap that went 48 x 4 px in 20 ms: taken as a swipe east (flick)" then flick_line = true end
            end
            check("[log] a line for each stroke taken as a swipe, with how far it went and how long it took", took >= 12 and flick_line, tostring(took))
            check("[log] a line for a stroke that came close and was left alone (a tap that slid, a diagonal, a stroke that doubled back)", left >= 5, tostring(left))
            check("[log] a line when a swipe went back", back >= 2, tostring(back))
            local kept_line, tap_back, swipe_back, turned_back = false, false, false, 0
            for _i, line in ipairs(lines) do
                if line == "CrossPlay SWIPES: tap that went -17 x 0 px in 20 ms: about to turn the page back (lifted 18% across); the finger went left, so it turns forward" then
                    kept_line = true
                end
                if line:find("the page went back (", 1, true) then turned_back = turned_back + 1 end
                if line:find("^CrossPlay SWIPES: tap that went 0 x 0 px in %d+ ms: the page went back %(lifted 10%% across, 50%% down%)$") then tap_back = true end
                if line:find("^CrossPlay SWIPES: swipe east that went 300 x 0 px in %d+ ms: the page went back %(began 30%% across, 50%% down%)$") then swipe_back = true end
            end
            check("[log] a line for a tap kept from turning back: how far the finger went, and where it lifted", kept_line)
            check("[log] a line for every page a touch turned back, a tap's with where it lifted, a swipe's with where it began",
                turned_back >= 8 and tap_back and swipe_back, turned_back .. " lines; a tap's: " .. tostring(tap_back) .. "; a swipe's: " .. tostring(swipe_back))
        end)

        -- Landscape: a flick turns the way a long swipe does ---------------------------------------------------------------------------
        local turned_by = {}
        step(0.7, function() settle() rui:handleEvent(Event:new("SetRotationMode", 1)) end)
        step(2.5, function()
            settle()
            P0 = math.floor(rui.document:getPageCount() / 2)
            check("[landscape] the book is turned", Screen:getWidth() > Screen:getHeight(), Screen:getWidth() .. "x" .. Screen:getHeight())
        end)
        -- (the panel's own axes: along its long side, both ways; which way is \"next\" is KOReader's to say)
        for _i, dir in ipairs({ 1, -1 }) do
            stroke_must("[landscape] a 25 mm swipe along the panel's long side (" .. (dir > 0 and "one way" or "the other") .. ") turns a page",
                function(got) turned_by[dir] = got return got == "next" or got == "previous" end,
                function() return stroke(1072 * 0.5, 1448 * 0.5 - dir * 150, 0, dir * 300, 12) end)
            stroke_must("[landscape] a 4 mm flick the same way turns the same page",
                function(got, on, n) return got == turned_by[dir] and on == "book" and n == 1 end,
                function() return { { 1072 * 0.5, 1448 * 0.5 }, { 1072 * 0.5 + 4, 1448 * 0.5 + dir * 48 } } end)
        end
        step(0.5, function()
            check("[landscape] the two ways turn opposite pages", turned_by[1] ~= nil and turned_by[-1] ~= nil and turned_by[1] ~= turned_by[-1],
                tostring(turned_by[1]) .. "/" .. tostring(turned_by[-1]))
        end)
        -- (which end of the panel's long side is the page's left is KOReader's to say: the end where a tap turns back)
        local left_end
        for _i, at in ipairs({ 0.08, 0.92 }) do
            stroke_must("[landscape] a tap near " .. (at < 0.5 and "one" or "the other") .. " end of the panel's long side turns a page",
                function(got)
                    if got == "previous" then left_end = at end
                    return got == "next" or got == "previous"
                end,
                function() return { { 1072 * 0.5, 1448 * at } } end)
        end
        stroke_must("[landscape] at the end where a tap turns back, a finger that goes 1.4 mm the way a swipe turns forward: the next page",
            function(got, on, n, _d, l) return left_end ~= nil and got == "next" and on == "book" and n == 0 and l == 1 end,
            function()
                local fwd = turned_by[1] == "next" and 1 or -1
                local y = 1448 * (left_end or 0.08)
                return { { 1072 * 0.5, y }, { 1072 * 0.5, y + fwd * 17 } }
            end)
        step(0.5, function()
            settle()
            rui:handleEvent(Event:new("SetRotationMode", 0))
        end)

        -- A PDF ---------------------------------------------------------------------------------------------------------------------------
        local first_book
        step(2.5, function()
            settle()
            first_book = rui
            if not pdf then return check("[pdf] a PDF to open", false) end
            ReaderUI:showReader(pdf)
        end)
        local pdf_up = false
        step(7, function()
            rui = ReaderUI.instance
            pdf_up = rui ~= nil and rui ~= first_book and rui.paging ~= nil and rui._crossplay_swipes ~= nil
            check("[pdf] a PDF opens with this on it", pdf_up)
            if not pdf_up then steps = {} return end
            settle()
            P0 = math.floor(rui.document:getPageCount() / 2)
        end)
        stroke_must("[pdf] a 4 mm flick to the left: the next page", "next", function() return { { W * 0.5, mid }, { W * 0.5 - 48, mid + 4 } } end,
            { also = function(_g, _o, n) return n == 1 end })
        -- (from the page that flick went to: right after a "go to page" a PDF's first turn back is KOReader's own business)
        stroke_must("[pdf] then a 4 mm flick to the right on the right side: the previous page", "previous", function() return stroke(W * 0.8, mid, 48, 0, 2) end,
            { keep = true, also = function(_g, _o, n) return n == 1 end })
        stroke_must("[pdf] on the left side, a finger that goes 1.4 mm to the left: the next page", "next",
            function() return { { W * 0.2, mid }, { W * 0.2 - 17, mid } } end, { keep = true, also = function(_g, _o, n, _d, l) return n == 0 and l == 1 end })
        stroke_must("[pdf] a slow stroke stays a pan (a pan moves a PDF's page): nothing taken as a swipe", function(_got, _on, n) return n == 0 end,
            function() return stroke(W * 0.7, mid, -300, 0, 12) end, { dt = 100 })
        run()
    end)
end)
