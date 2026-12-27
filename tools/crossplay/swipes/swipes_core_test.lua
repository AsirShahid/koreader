-- Pure-logic tests for crossplay_swipes (a stroke across the page turns the page), with stand-ins for KOReader's
-- modules: what a finished stroke is, the bookkeeping from touch to lift, the entry on the open book, the notice
-- when a swipe goes back. Run:
--   tools/crossplay/swipes/run_test.sh
-- SWIPES_MUTANT=noflick (a short stroke stays a tap), noslant (a slanted swipe stays diagonal), noslow (a slow
-- stroke stays a pan), anyfinger (a second finger is not told apart), silent (going back says nothing), noleft (a
-- tap whose finger went left turns back as before): the same checks on the code with that part taken out; each
-- must fail.
local MUTANT = os.getenv("SWIPES_MUTANT") or ""
local logs, shown, settings = {}, {}, {}
package.loaded["logger"] = {
    info = function(...) local t = {} for i = 1, select("#", ...) do t[i] = tostring((select(i, ...))) end logs[#logs + 1] = table.concat(t, " ") end,
    warn = function(...) local t = {} for i = 1, select("#", ...) do t[i] = tostring((select(i, ...))) end logs[#logs + 1] = "WARN " .. table.concat(t, " ") end,
}
package.loaded["ui/geometry"] = { new = function(_self, o) o.is_geom = true return o end }
package.loaded["ui/widget/notification"] = { new = function(_self, o) return o end }
package.loaded["ui/uimanager"] = { show = function(_self, w) shown[#shown + 1] = w.text end }
package.loaded["ui/time"] = { to_ms = function(t) return t end } -- (times here are plain milliseconds)
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = { template = function(s, ...)
    local args = { ... }
    return (s:gsub("%%(%d)", function(n) return tostring(args[tonumber(n)]) end))
end }
-- The Verta: 300 dpi, 1072 x 1448, KOReader's own swipe length 35 dp = 66 px.
package.loaded["device"] = {
    screen = { scaleByDPI = function(_self, dp) return math.ceil(dp * 300 / 160) end,
        getWidth = function() return 1072 end, getHeight = function() return 1448 end },
    input = { gesture_detector = { PAN_THRESHOLD = 66 } },
}
package.loaded["crossplay_place"] = { here = function(ui) return { label = ui.page_label, page = ui.page } end }
local InputContainer = { onGesture = function() return "inputcontainer" end }
package.loaded["ui/widget/container/inputcontainer"] = InputContainer
G_reader_settings = {
    nilOrTrue = function(_self, key) return settings[key] == nil or settings[key] == true end,
    nilOrFalse = function(_self, key) return settings[key] == nil or settings[key] == false end,
    saveSetting = function(_self, key, value) settings[key] = value end,
}
local S = require("crossplay_swipes")
if MUTANT == "noflick" then
    S.FLICK_DP = 35
elseif MUTANT == "noslant" then
    S.LEVEL = 0.577
elseif MUTANT == "noslow" then
    S.SLOW_MS = 900
elseif MUTANT == "silent" then
    package.loaded["ui/uimanager"].show = function() end
elseif MUTANT == "noleft" then
    S.AGAINST_DP = 100000
elseif MUTANT == "anyfinger" then
    local real = S.adjust
    S.adjust = function(ui, ges)
        local st = type(ui) == "table" and ui._crossplay_swipes
        if st and st.open and type(ges) == "table" and ges.ges ~= "touch" then st.open.multi = nil end
        return real(ui, ges)
    end
end

local checks, failed = 0, 0
local function check(cond, what, got)
    checks = checks + 1
    if not cond then failed = failed + 1; print("FAIL " .. what .. (got ~= nil and ("   got: [" .. tostring(got) .. "]") or "")) end
end
local function pos(x, y) return { x = x, y = y, w = 0, h = 0 } end
local FLICK = 36 -- 19 dp at 300 dpi: 3 mm
local ENV = { flick = FLICK, pan = 66, pages = true }

-- What a finished stroke is --------------------------------------------------------------------------------------
do
    local function is(kind, dx, dy, ms, env, direction) return table.concat({ S.classify(kind, dx, dy, ms, env or ENV, direction) }, " ") end
    -- (three strokes a PocketBook reported and KOReader took for taps: 48 x 4 in one frame, -36 x 9, -45 x 17)
    check(is("tap", 48, 4, 30) == "east flick", "a tap that went 4 mm to the right is a swipe east", is("tap", 48, 4, 30))
    check(is("tap", -36, 9, 20) == "west flick", "... 3 mm to the left: a swipe west", is("tap", -36, 9, 20))
    check(is("tap", -45, 17, 300) == "west flick", "... slowly, and a little down: still a swipe west", is("tap", -45, 17, 300))
    check(is("tap", FLICK - 1, 0, 30) == "", "a tap that slid just under 3 mm stays a tap", is("tap", FLICK - 1, 0, 30))
    check(is("tap", 20, 6, 20) == "" and is("tap", 0, 0, 80) == "" and is("tap", 11, -3, 60) == "", "a tap that slid a millimetre or two stays a tap")
    check(is("tap", 40, 25, 30) == "", "a short stroke more than half as far down as across stays a tap", is("tap", 40, 25, 30))
    check(is("tap", 4, 60, 40) == "" and is("tap", -13, -60, 40) == "", "a short stroke up or down stays a tap")
    check(is("tap", 100, 5, S.TAP_MS + 1) == "" and is("tap", 100, 5, -5) == "" and is("tap", 100, 5, nil) == "",
        "a tap whose touch is not known, or is too old to be its own, stays a tap")
    check(is("swipe", -205, -143, 110, nil, "northwest") == "west slant", "a swipe slanting 35 degrees is a swipe west", is("swipe", -205, -143, 110, nil, "northwest"))
    check(is("swipe", 200, 160, 110, nil, "southeast") == "east slant", "... 39 degrees, the other way: east", is("swipe", 200, 160, 110, nil, "southeast"))
    check(is("swipe", -100, -90, 110, nil, "northwest") == "", "a swipe slanting 42 degrees stays diagonal", is("swipe", -100, -90, 110, nil, "northwest"))
    check(is("swipe", -100, -150, 110, nil, "northwest") == "", "... and one steeper than that")
    check(is("swipe", -300, -20, 110, nil, "west") == "" and is("swipe", 5, -300, 110, nil, "north") == "", "a swipe KOReader read as level or upright is left alone")
    check(is("pan_release", -300, 0, 1300) == "west slow", "a stroke across the page that took 1.3 s is a swipe west", is("pan_release", -300, 0, 1300))
    check(is("pan_release", 300, 200, 2000) == "east slow", "... slanting, the other way: east", is("pan_release", 300, 200, 2000))
    check(is("pan_release", -300, 0, S.SLOW_MS + 1) == "", "one that took longer than the limit stays a pan")
    check(is("pan_release", -60, 0, 1300) == "", "one that ended less than KOReader's swipe length from its start stays a pan")
    check(is("pan_release", -300, -280, 1300) == "" and is("pan_release", 10, 400, 1300) == "", "a slow stroke up, down or at 45 degrees stays a pan")
    check(is("pan_release", -300, 0, 1300, { flick = FLICK, pan = 66, pages = false }) == "", "in a scrolled book or a PDF a pan is a pan")
    check(is("hold_release", 300, 0, 100) == "" and is("multiswipe", 300, 0, 100, nil, "east") == "" and is("double_tap", 300, 0, 100) == "",
        "other gestures are never a swipe")
    check(is("tap", "x", 0, 10) == "" and S.classify("tap", 50, 0, 10, nil) == nil, "nothing to go by: left alone")
end

-- From touch to lift ---------------------------------------------------------------------------------------------
local function book(over)
    local ui = { _crossplay_swipes = { count = {} }, rolling = {}, view = { view_mode = "page" } }
    for k, v in pairs(over or {}) do ui[k] = v end
    return ui
end
local function fresh() logs, shown, settings = {}, {}, {} S.logged = 0 end
do
    fresh()
    local ui = book()
    S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 1000 })
    local tap = { ges = "tap", pos = pos(548, 704), time = 1030 }
    local why = S.adjust(ui, tap)
    check(why == "flick" and tap.ges == "swipe" and tap.direction == "east", "touch, then a tap 48 px to the right: it goes on as a swipe east", tap.ges)
    check(tap.pos.x == 500 and tap.pos.y == 700 and tap.end_pos ~= nil and tap.end_pos.x == 548 and tap.end_pos.y == 704 and tap.pos.is_geom,
        "... placed where the finger touched, with where it lifted, as KOReader's own swipes are")
    check(tap.distance ~= nil and math.abs(tap.distance - math.sqrt(48 * 48 + 4 * 4)) < 0.01 and tap.time == 1030, "... with its length and its time")
    check(#logs == 1 and logs[1] == "CrossPlay SWIPES: tap that went 48 x 4 px in 30 ms: taken as a swipe east (flick)", "... and a line in the log", logs[1])
    check(ui._crossplay_swipes.count.flick == 1 and ui._crossplay_swipes.open == nil, "... counted, and the stroke is over")

    fresh()
    S.adjust(ui, { ges = "touch", pos = pos(900, 700), time = 2000 })
    tap = { ges = "tap", pos = pos(900, 700), time = 2080 }
    check(S.adjust(ui, tap) == nil and tap.ges == "tap" and tap.pos.x == 900 and tap.end_pos == nil and #logs == 0, "a tap that did not move is a tap, and no line")
    S.adjust(ui, { ges = "touch", pos = pos(900, 700), time = 3000 })
    tap = { ges = "tap", pos = pos(920, 706), time = 3020 }
    check(S.adjust(ui, tap) == nil and tap.ges == "tap" and logs[1] == "CrossPlay SWIPES: tap that went 20 x 6 px in 20 ms: left as it was",
        "a tap that slid 2 mm is a tap, with a line that says how far it went", logs[1])
    S.adjust(ui, { ges = "touch", pos = pos(900, 700), time = 3500 })
    tap = { ges = "tap", pos = pos(903, 701), time = 3520 }
    check(S.adjust(ui, tap) == nil and #logs == 1, "a tap that slid a few pixels gets no line")

    fresh()
    tap = { ges = "tap", pos = pos(548, 704), time = 4000 }
    check(S.adjust(ui, tap) == nil and tap.ges == "tap", "a tap whose touch was never seen here (it went to a window above) is a tap")

    -- Two fingers.
    fresh()
    S.adjust(ui, { ges = "touch", pos = pos(300, 700), time = 5000 })
    S.adjust(ui, { ges = "touch", pos = pos(700, 700), time = 5010 })
    tap = { ges = "tap", pos = pos(760, 700), time = 5060 }
    check(S.adjust(ui, tap) == nil and tap.ges == "tap", "a second finger came down: the tap that follows is left alone", tap.ges)
    S.adjust(ui, { ges = "touch", pos = pos(300, 700), time = 6000 })
    local two = { ges = "two_finger_tap", pos = pos(400, 700), time = 6050 }
    check(S.adjust(ui, two) == nil and two.ges == "two_finger_tap" and ui._crossplay_swipes.open == nil, "a two-finger tap is left alone and ends the stroke")
    S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 7000 })
    tap = { ges = "tap", pos = pos(440, 700), time = 7030 }
    check(S.adjust(ui, tap) == "flick" and tap.direction == "west", "... and the next one-finger flick is a swipe again", tap.ges)

    -- A hold.
    fresh()
    S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 8000 })
    S.adjust(ui, { ges = "hold", pos = pos(500, 700), time = 8900 })
    local rel = { ges = "hold_release", pos = pos(580, 700), time = 9400 }
    check(S.adjust(ui, rel) == nil and rel.ges == "hold_release", "a hold that is dragged and let go is a hold")
    S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 10000 })
    S.adjust(ui, { ges = "hold", pos = pos(500, 700), time = 10900 })
    -- (the hold opened a window, which got the lift; the next touch is a new stroke at once)
    S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 11500 })
    tap = { ges = "tap", pos = pos(560, 700), time = 11530 }
    check(S.adjust(ui, tap) == "flick", "a hold whose lift went to a window it opened does not count as a finger still down")

    -- A stroke whose end never came here.
    fresh()
    S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 20000 })
    S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 22000 })
    tap = { ges = "tap", pos = pos(560, 700), time = 22030 }
    check(S.adjust(ui, tap) == nil, "a touch two seconds after one that never ended is taken for a second finger: left alone")
    S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 30000 })
    S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 36000 })
    tap = { ges = "tap", pos = pos(560, 700), time = 36030 }
    check(S.adjust(ui, tap) == "flick", "... six seconds after: the old one is forgotten")

    -- A slanted swipe, a level one, a stroke that doubles back.
    fresh()
    S.adjust(ui, { ges = "touch", pos = pos(750, 700), time = 40000 })
    S.adjust(ui, { ges = "pan", pos = pos(650, 630), time = 40050 })
    local sw = { ges = "swipe", direction = "northwest", pos = pos(750, 700), end_pos = pos(545, 557), distance = 250, time = 40110 }
    check(S.adjust(ui, sw) == "slant" and sw.ges == "swipe" and sw.direction == "west" and sw.pos.x == 750 and sw.end_pos.x == 545,
        "a swipe KOReader read as northwest, 35 degrees off level, goes on as a swipe west", sw.direction)
    check(logs[1] == "CrossPlay SWIPES: swipe northwest that went -205 x -143 px in 110 ms: taken as a swipe west (slant)", "... with its line", logs[1])
    fresh()
    sw = { ges = "swipe", direction = "northwest", pos = pos(750, 700), end_pos = pos(650, 610), distance = 135, time = 41000 }
    check(S.adjust(ui, sw) == nil and sw.direction == "northwest" and logs[1] ~= nil and logs[1]:find("left as it was", 1, true) ~= nil,
        "a swipe 42 degrees off level stays diagonal, with a line", logs[1])
    fresh()
    sw = { ges = "swipe", direction = "west", pos = pos(750, 700), end_pos = pos(450, 690), distance = 300, time = 42000 }
    check(S.adjust(ui, sw) == nil and sw.direction == "west" and #logs == 0, "a level swipe is left alone, and no line")
    local ms = { ges = "multiswipe", direction = "west", multiswipe_directions = "east west", pos = pos(500, 700), end_pos = pos(340, 700), distance = 160, time = 43000 }
    check(S.adjust(ui, ms) == nil and ms.ges == "multiswipe" and logs[1] == "CrossPlay SWIPES: multiswipe east west that went -160 x 0 px in ? ms: left as it was",
        "a stroke that doubles back stays KOReader's two-direction gesture, with a line", logs[1])

    -- A slow stroke.
    fresh()
    S.adjust(ui, { ges = "touch", pos = pos(750, 700), time = 50000 })
    S.adjust(ui, { ges = "pan", pos = pos(650, 700), time = 50500 })
    local pr = { ges = "pan_release", pos = pos(450, 700), time = 51300 }
    check(S.adjust(ui, pr) == "slow" and pr.ges == "swipe" and pr.direction == "west" and pr.pos.x == 750 and pr.end_pos.x == 450,
        "a stroke across the page that took 1.3 s goes on as a swipe west", pr.ges)
    for _i, other in ipairs({ { "a scrolled book", book({ view = { view_mode = "scroll" } }) }, { "a PDF", book({ rolling = false, paging = {} }) } }) do
        S.adjust(other[2], { ges = "touch", pos = pos(750, 700), time = 60000 })
        pr = { ges = "pan_release", pos = pos(450, 700), time = 61300 }
        check(S.adjust(other[2], pr) == nil and pr.ges == "pan_release", "in " .. other[1] .. " it stays a pan", pr.ges)
        S.adjust(other[2], { ges = "touch", pos = pos(500, 700), time = 62000 })
        tap = { ges = "tap", pos = pos(548, 704), time = 62030 }
        check(S.adjust(other[2], tap) == "flick", "... and a flick is a swipe there too")
    end

    -- The switches.
    fresh()
    settings[S.SETTING] = false
    S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 70000 })
    tap = { ges = "tap", pos = pos(548, 704), time = 70030 }
    check(S.adjust(ui, tap) == nil and tap.ges == "tap" and #logs == 0 and not S.enabled(), "switched off: a flick is a tap again, and nothing is logged")
    settings[S.SETTING] = nil
    settings.page_turns_disable_swipe = true
    S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 71000 })
    tap = { ges = "tap", pos = pos(548, 704), time = 71030 }
    check(S.adjust(ui, tap) == nil and tap.ges == "tap", "KOReader's page turns \"With swipes\" off: a flick is a tap")
    settings.page_turns_disable_swipe = nil
    local row = S.menuRow()
    check(row.sorting_hint == "taps_and_gestures" and row.checked_func() == true, "the row goes to Taps and gestures, and is on")
    row.callback()
    check(settings[S.SETTING] == false and row.checked_func() == false, "... a tap on it switches it off")
    row.callback()
    check(row.checked_func() == true, "... and on again")

    -- Not a gesture, not a book with this on it.
    check(S.adjust(ui, nil) == nil and S.adjust(ui, {}) == nil and S.adjust({}, { ges = "tap" }) == nil, "nothing to look at: nothing done")

    -- The log has an end.
    fresh()
    for i = 1, S.LOG_LINES + 20 do
        S.adjust(ui, { ges = "touch", pos = pos(500, 700), time = 80000 + i * 100 })
        S.adjust(ui, { ges = "tap", pos = pos(548, 704), time = 80000 + i * 100 + 30 })
    end
    check(#logs == S.LOG_LINES + 1 and logs[#logs] == "CrossPlay SWIPES: no more of these lines until KOReader starts again",
        "after " .. S.LOG_LINES .. " lines the log says it stops, and stops", #logs)
    check((ui._crossplay_swipes.count.flick or 0) >= S.LOG_LINES + 20, "... while the strokes are still taken as swipes")
end

-- On the open book -------------------------------------------------------------------------------------------------
do
    fresh()
    local got = {}
    local Class = { onGesture = function(_self, ges) got[#got + 1] = "book:" .. ges.ges .. (ges.direction and (" " .. ges.direction) or "") return true end }
    Class.__index = Class
    local stack = { "a place" }
    local link = { location_stack = stack, onSwipe = function(self, _arg, ges)
        if ges.direction == "east" and #self.location_stack > 0 then table.remove(self.location_stack) self.ui_ref.page_label = "212" return true end
        return false
    end }
    local ui = setmetatable({ document = {}, rolling = { onGotoViewRel = function() return true end }, view = { view_mode = "page" }, link = link, page_label = "255", page = 255 }, Class)
    link.ui_ref = ui
    check(S.install(ui) == true and ui._crossplay_swipes ~= nil and rawget(ui, "onGesture") ~= nil, "it goes on an open book")
    check(S.install(ui) == false, "... once")
    ui:onGesture({ ges = "touch", pos = pos(500, 700), time = 1000 })
    local res = ui:onGesture({ ges = "tap", pos = pos(440, 700), time = 1030 })
    check(res == true and got[1] == "book:touch" and got[2] == "book:swipe west", "a flick reaches the book's own gesture entry as a swipe", table.concat(got, ", "))
    -- KOReader swaps the entry when touch input is switched off: the one in place at the time is used.
    Class.onGesture = function() got[#got + 1] = "filtered" return false end
    res = ui:onGesture({ ges = "tap", pos = pos(440, 700), time = 2000 })
    check(res == false and got[#got] == "filtered", "the entry it hands on to is looked up each time", got[#got])
    -- A failure inside never keeps a gesture from the book.
    Class.onGesture = function(_self, ges) got[#got + 1] = "book:" .. ges.ges return true end
    ui._crossplay_swipes.count = nil
    ui:onGesture({ ges = "touch", pos = pos(500, 700), time = 3000 })
    local tap = { ges = "tap", pos = pos(560, 700), time = 3030 }
    res = ui:onGesture(tap)
    check(res == true and got[#got]:find("^book:") ~= nil, "when looking at a stroke fails, the stroke still reaches the book", got[#got])
    local warned = 0
    for _i, line in ipairs(logs) do if line:find("^WARN CrossPlay SWIPES") then warned = warned + 1 end end
    ui:onGesture({ ges = "touch", pos = pos(500, 700), time = 4000 })
    ui:onGesture({ ges = "tap", pos = pos(560, 700), time = 4030 })
    local warned2 = 0
    for _i, line in ipairs(logs) do if line:find("^WARN CrossPlay SWIPES") then warned2 = warned2 + 1 end end
    check(warned == 1 and warned2 == 1, "... and the log says so once", warned .. "/" .. warned2)
    ui._crossplay_swipes.count = {}
    S.failed = nil

    -- A swipe to the right that goes back says where it went.
    shown = {}
    res = link:onSwipe(nil, { ges = "swipe", direction = "east" })
    check(res == true and #stack == 0 and shown[1] == "Back to page 212 from page 255.", "a swipe that goes back says where it went, and from where", shown[1])
    shown = {}
    res = link:onSwipe(nil, { ges = "swipe", direction = "east" })
    check(res == false and #shown == 0, "with nothing to go back to it is a page turn as before, and says nothing")
    stack[1] = "a place"
    res = link:onSwipe(nil, { ges = "swipe", direction = "west" })
    check(res == false and #shown == 0 and #stack == 1, "a swipe to the left says nothing")
    -- (the place it goes back to is on the page the reader is on: nothing to say)
    local Link2 = { location_stack = { "a place" }, onSwipe = function(self) table.remove(self.location_stack) return true end }
    local ui2 = setmetatable({ document = {}, link = Link2, page_label = "40", page = 40 }, Class)
    S.install(ui2)
    shown = {}
    Link2:onSwipe(nil, { ges = "swipe", direction = "east" })
    check(#shown == 0 and #Link2.location_stack == 0, "going back to a place on the page the reader is on says nothing")
    -- Switched off: KOReader's silent going back.
    settings[S.SETTING] = false
    stack[1] = "a place"
    ui.page_label = "255"
    shown = {}
    res = link:onSwipe(nil, { ges = "swipe", direction = "east" })
    check(res == true and #shown == 0, "switched off: going back is silent, as KOReader has it")
    settings[S.SETTING] = nil

    -- Something that is not an open book.
    check(S.install(nil) == false and S.install({ onGesture = function() end }) == false, "nothing to put it on: left alone")
    local bare = setmetatable({ document = {} }, Class)
    logs = {}
    check(S.install(bare) == true, "a book without a link module still gets the strokes")
    local said = false
    for _i, line in ipairs(logs) do if line:find("^WARN CrossPlay SWIPES: the book has no page turn to watch here") then said = true end end
    check(said, "... and when it has no page turn to watch either, the log says so")
end

-- A tap whose finger went left does not turn the page back ------------------------------------------------------------
do
    local E = { against = 12 } -- (6 dp at 300 dpi)
    -- (taps the Verta's log has: -17 x 0 in 28 ms, -20 x 0 in 0 ms, -14 x 6 in 53 ms, -25 x -16 in 79 ms, -20 x -15 in 611 ms)
    check(S.wentLeft(-17, 0, 28, E) and S.wentLeft(-20, 0, 0, E) and S.wentLeft(-14, 6, 53, E) and S.wentLeft(-25, -16, 79, E)
        and S.wentLeft(-20, -15, 611, E), "a finger that went a millimetre or more to the left, and no further up or down, went left")
    check(S.wentLeft(-12, 12, 30, E) and not S.wentLeft(-11, 0, 30, E) and not S.wentLeft(-12, 13, 30, E), "... from 6 dp, and as far sideways as up or down")
    check(not S.wentLeft(0, 0, 80, E) and not S.wentLeft(-3, 1, 80, E), "a finger that did not move did not")
    check(not S.wentLeft(-17, 33, 22, E) and not S.wentLeft(-14, -44, 536, E) and not S.wentLeft(-9, 55, 207, E), "one that went further up or down than left did not")
    check(not S.wentLeft(17, 0, 28, E) and not S.wentLeft(34, 17, 28, E) and not S.wentLeft(20, 2, 0, E), "one that went right did not")
    check(not S.wentLeft(-17, 0, nil, E) and not S.wentLeft(-17, 0, S.TAP_MS + 1, E) and not S.wentLeft(-17, 0, -1, E),
        "a tap whose touch is not known, or is too old to be its own, is not looked at")
    check(not S.wentLeft("x", 0, 10, E) and not S.wentLeft(-17, nil, 10, E) and not S.wentLeft(-17, 0, 10, nil) and not S.wentLeft(-17, 0, 10, {}),
        "nothing to go by: not")

    -- A book that reads a stroke the way the Verta's does: a tap turns back in the left quarter and forward right of
    -- it, opens a menu in the middle band; a swipe west turns forward, east back.
    fresh()
    local turns, menus = {}, 0
    local Class = {}
    Class.__index = Class
    Class.onGesture = function(self, ges)
        if ges.ges == "tap" then
            if ges.pos.y < 300 then menus = menus + 1 return true end
            if ges.pos.y > 1300 then return self:handleEvent("GotoViewRel", ges.pos.x < 268 and -1 or 1) end -- (as Kinda's bottom strip does)
            return self.rolling:onGotoViewRel(ges.pos.x < 268 and -1 or 1)
        elseif ges.ges == "swipe" then
            return self.rolling:onGotoViewRel(ges.direction == "west" and 1 or -1)
        end
        return false
    end
    Class.handleEvent = function(self, name, arg) return self.rolling["on" .. name](self.rolling, arg) end
    local function newBook(over)
        local rolling = { onGotoViewRel = function(_self, diff, extra) turns[#turns + 1] = diff .. (extra and (" " .. extra) or "") return true end }
        local ui = setmetatable({ document = {}, rolling = rolling, view = { view_mode = "page" } }, Class)
        for k, v in pairs(over or {}) do ui[k] = v end
        S.install(ui)
        return ui
    end
    local ui = newBook()
    local clock = 100000
    local function tapped(on, x0, y0, x1, y1, ms)
        turns, logs = {}, {}
        clock = clock + 10000
        on:onGesture({ ges = "touch", pos = pos(x0, y0), time = clock })
        on:onGesture({ ges = "tap", pos = pos(x1, y1), time = clock + ms })
        return table.concat(turns, ",")
    end
    local got = tapped(ui, 214, 700, 197, 700, 28)
    check(got == "1", "a tap in the left quarter whose finger went 17 px to the left turns the page FORWARD", got)
    check(#logs == 1 and logs[1] == "CrossPlay SWIPES: tap that went -17 x 0 px in 28 ms: about to turn the page back (lifted 18% across); the finger went left, so it turns forward",
        "... with a line that says what it was about to do, and where", logs[1])
    check(ui._crossplay_swipes.count.left == 1 and ui._crossplay_swipes.dispatch == nil and ui._crossplay_swipes.stroke == nil, "... counted, and nothing kept of the stroke")
    got = tapped(ui, 290, 700, 260, 720, 60)
    check(got == "1" and ui._crossplay_swipes.count.left == 2, "one that began right of the quarter line and lifted left of it, slanting: forward", got)
    got = tapped(ui, 150, 1400, 130, 1400, 0)
    check(got == "1" and ui._crossplay_swipes.count.left == 3, "in the bottom strip, where the turn is sent as an event: forward", got)
    got = tapped(ui, 100, 700, 100, 700, 80)
    check(got == "-1" and logs[1] == "CrossPlay SWIPES: tap that went 0 x 0 px in 80 ms: the page went back (lifted 9% across, 48% down)",
        "a tap in the left quarter that did not move turns back, as it did, with a line", got .. " / " .. tostring(logs[1]))
    got = tapped(ui, 100, 700, 92, 700, 80)
    check(got == "-1", "one that slid less than a millimetre to the left turns back", got)
    got = tapped(ui, 100, 700, 85, 740, 80)
    check(got == "-1", "one that slid further down than left turns back", got)
    got = tapped(ui, 100, 700, 120, 700, 80)
    check(got == "-1" and logs[1] == "CrossPlay SWIPES: tap that went 20 x 0 px in 80 ms: left as it was"
        and logs[2] == "CrossPlay SWIPES: tap that went 20 x 0 px in 80 ms: the page went back (lifted 11% across, 48% down)",
        "one that slid to the right turns back", got .. " / " .. tostring(logs[2]))
    check(ui._crossplay_swipes.count.left == 3, "... and none of those was counted")
    got = tapped(ui, 900, 700, 880, 706, 40)
    check(got == "1" and ui._crossplay_swipes.count.left == 3 and #logs == 1 and logs[1] == "CrossPlay SWIPES: tap that went -20 x 6 px in 40 ms: left as it was",
        "a tap that turns forward anyway is left as it was, the finger going left or not", got .. " / " .. tostring(logs[1]))
    got = tapped(ui, 600, 200, 580, 200, 40)
    check(got == "" and menus == 1 and ui._crossplay_swipes.count.left == 3, "a tap that turns no page (the menu's part of the page) is what it was", got)

    -- Swipes, the buttons, a second finger.
    turns, logs = {}, {}
    ui:onGesture({ ges = "touch", pos = pos(330, 700), time = 300000 })
    ui:onGesture({ ges = "swipe", direction = "east", pos = pos(330, 700), end_pos = pos(542, 709), distance = 212, time = 300140 })
    check(turns[1] == "-1" and #logs == 1 and logs[1] == "CrossPlay SWIPES: swipe east that went 212 x 9 px in 140 ms: the page went back (began 31% across, 48% down)",
        "a swipe to the right turns back, as it did, with a line", tostring(turns[1]) .. " / " .. tostring(logs[1]))
    turns, logs = {}, {}
    ui:onGesture({ ges = "touch", pos = pos(700, 700), time = 310000 })
    ui:onGesture({ ges = "swipe", direction = "west", pos = pos(700, 700), end_pos = pos(400, 700), distance = 300, time = 310140 })
    check(turns[1] == "1" and #logs == 0, "a swipe to the left turns forward, and no line")
    turns, logs = {}, {}
    ui.rolling:onGotoViewRel(-1, "far")
    ui:handleEvent("GotoViewRel", -1)
    check(turns[1] == "-1 far" and turns[2] == "-1" and #logs == 0, "a page turned back by anything but a stroke (the buttons) is not looked at, and gets no line", table.concat(turns, ","))
    turns, logs = {}, {}
    ui:onGesture({ ges = "touch", pos = pos(214, 700), time = 320000 })
    ui:onGesture({ ges = "touch", pos = pos(800, 700), time = 320010 })
    ui:onGesture({ ges = "tap", pos = pos(197, 700), time = 320040 })
    check(turns[1] == "-1" and logs[1] == "CrossPlay SWIPES: tap: the page went back (lifted 18% across, 48% down, a second finger was down)",
        "with a second finger down a tap is left alone, and the line says so", tostring(turns[1]) .. " / " .. tostring(logs[1]))

    -- The book fails while it deals with a stroke: the failure goes on up, and nothing of the stroke is kept.
    local own = Class.onGesture
    Class.onGesture = function(_self, ges) if ges.ges == "tap" then error("the book broke") end return false end
    ui:onGesture({ ges = "touch", pos = pos(214, 700), time = 330000 })
    local okc, errc = pcall(ui.onGesture, ui, { ges = "tap", pos = pos(197, 700), time = 330028 })
    Class.onGesture = own
    turns = {}
    ui.rolling:onGotoViewRel(-1)
    check(okc == false and tostring(errc):find("the book broke", 1, true) ~= nil and ui._crossplay_swipes.dispatch == nil and turns[1] == "-1",
        "when the book fails on a stroke the failure goes on up, and the next button press turns back as it should", tostring(errc):sub(1, 60))

    -- Switched off, KOReader's swipes off, a book read right to left, a PDF.
    settings[S.SETTING] = false
    got = tapped(ui, 214, 700, 197, 700, 28)
    check(got == "-1" and #logs == 0, "switched off: the tap turns back, and no line", got)
    settings[S.SETTING] = nil
    settings.page_turns_disable_swipe = true
    got = tapped(ui, 214, 700, 197, 700, 28)
    check(got == "-1" and #logs == 0, "KOReader's page turns \"With swipes\" off: the tap turns back", got)
    settings.page_turns_disable_swipe = nil
    local rtl = newBook({ view = { view_mode = "page", inverse_reading_order = true } })
    got = tapped(rtl, 214, 700, 197, 700, 28)
    check(got == "-1" and (rtl._crossplay_swipes.count.left or 0) == 0, "in a book read right to left, where left is back, the tap is left alone", got)
    turns = {}
    local paged = { onGotoViewRel = function(_self, diff) turns[#turns + 1] = "pdf " .. diff return true end }
    local PdfClass = { onGesture = function(self, ges) if ges.ges == "tap" then return self.paging:onGotoViewRel(ges.pos.x < 268 and -1 or 1) end return false end }
    PdfClass.__index = PdfClass
    local pdf = setmetatable({ document = {}, paging = paged, view = {} }, PdfClass)
    S.install(pdf)
    got = tapped(pdf, 214, 700, 197, 700, 28)
    check(got == "pdf 1" and pdf._crossplay_swipes.count.left == 1, "in a PDF the same tap turns forward", got)
end

print(string.format("%d checks, %d failed", checks, failed))
os.exit(failed == 0 and 0 or 1)
