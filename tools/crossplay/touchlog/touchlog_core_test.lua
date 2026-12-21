-- The CrossPlay TOUCH log line (crossplay_touchlog.lua). Run: tools/crossplay/touchlog/run_test.sh
local TouchLog = require("crossplay_touchlog")
local failed, total = 0, 0
local function eq(a, b, name)
    total = total + 1
    if a ~= b then
        failed = failed + 1
        print("FAIL " .. name .. "\n  got  " .. tostring(a) .. "\n  want " .. tostring(b))
    end
end

local T0 = 1797800040 -- a whole minute of the clock the caller counts by
local MS = 1000       -- frame times below are in milliseconds; timev is in microseconds
-- The slot tables Input keeps: the same table for a slot in every frame.
local s0, s1, s2 = { slot = 0 }, { slot = 1 }, { slot = 2 }
local function set(slot, fields, ms)
    for k, v in pairs(fields) do slot[k] = v end
    slot.timev = ms * MS
    return slot
end
local W, H = 1072, 1448
local function size() return W, H end

-- Nothing is counted before a stretch begins.
TouchLog.frame({ set(s0, { id = 0, x = 10, y = 10 }, 0) })
TouchLog.gesture({ ges = "tap", pos = { x = 1, y = 1 } }, T0, W, H)
TouchLog.key("LPgFwd", T0)
TouchLog.page()
eq(TouchLog.state, nil, "before begin: no state")
eq(TouchLog.finish(T0 + 5), nil, "before begin: no line")
eq(TouchLog.due(T0 + 5000), nil, "before begin: nothing due")

-- A stretch with no input writes nothing.
TouchLog.begin(T0)
TouchLog.page()
eq(TouchLog.finish(T0 + 300), nil, "finish: a stretch with no input writes nothing")
eq(TouchLog.state, nil, "finish: counting stops")

-- Frames: one finger down, moving, up.
local st = TouchLog.begin(T0)
eq(st.kind, "wake", "begin: a stretch is a wake unless told otherwise")
TouchLog.frame({ set(s0, { id = 0, x = 100, y = 700 }, 1000) })
eq(st.contacts, 1, "frames: a finger down is a contact")
TouchLog.frame({ set(s0, { x = 110, y = 702 }, 1020) })
TouchLog.frame({ set(s0, { x = 130, y = 705 }, 1040) })
eq(st.contacts, 1, "frames: a finger that moves is one contact")
eq(st.most, 1, "frames: one at once")
eq(st.touching, 40 * MS, "frames: touching time runs while the finger is down, frame by frame")
TouchLog.frame({ set(s0, { id = -1 }, 1500) })
eq(st.ndown, 0, "frames: lifted")
eq(st.touching, 500 * MS, "frames: touching time is from the down to the lift (microseconds)")
TouchLog.frame({ set(s0, { id = 0, x = 300, y = 300 }, 3000) })
eq(st.touching, 500 * MS, "frames: the time between two fingers is not touching time")
TouchLog.frame({ set(s0, { id = -1 }, 3100) })
eq(st.contacts, 2, "frames: one finger, then the next")
eq(st.two, 0, "frames: never two at once so far")
eq(st.frames, 6, "frames: every frame counted")
eq(st.noid, 0, "frames: both came with a tracking id")

-- Two fingers, the second slot without a tracking id (PocketBook after input was reset), then a third.
TouchLog.frame({ set(s0, { id = 0, x = 300, y = 700 }, 5000) })
s1.id = nil
TouchLog.frame({ set(s1, { x = 640, y = 900 }, 5020) })
eq(st.contacts, 4, "frames: a slot with a position and no id is a contact")
eq(st.noid, 1, "frames: ... and is counted as one that came without an id")
eq(st.two, 1, "frames: one frame with two down")
TouchLog.frame({ set(s0, { x = 301, y = 701 }, 5040), set(s1, { x = 641, y = 901 }, 5040) })
eq(st.two, 2, "frames: two slots in one frame, still two down")
TouchLog.frame({ set(s2, { id = 2, x = 500, y = 500 }, 5060) })
eq(st.three, 1, "frames: three at once")
eq(st.two, 2, "frames: a frame with three is not also a frame with two")
eq(st.most, 3, "frames: the most at once")
TouchLog.frame({ set(s0, { id = -1 }, 5100), set(s1, { id = -1 }, 5100), set(s2, { id = -1 }, 5100) })
eq(st.ndown, 0, "frames: all lifted in one frame")
eq(st.touching, (500 + 100 + 100) * MS, "frames: touching time adds up")
TouchLog.frame({ set(s0, { id = -1 }, 5200) })
eq(st.ndown, 0, "frames: a second lift of the same slot does not go below zero")
eq(st.rush, 5, "rush: all five fingers so far came down in the same minute of the frames' own time")
eq(st.crowd, 3, "crowd: three frames with two or more down in that minute")
-- The next minute of the frames' time: counted afresh, the highest minute is kept.
TouchLog.frame({ set(s0, { id = 0, x = 300, y = 700 }, 61000), set(s1, { id = 1, x = 640, y = 900 }, 61000) })
TouchLog.frame({ set(s0, { id = -1 }, 61100), set(s1, { id = -1 }, 61100) })
eq(st.contacts, 7, "frames: two more fingers a minute later")
eq(st.noid, 1, "frames: with ids this time")
eq(st.rush, 5, "rush: the busier minute is kept")
eq(st.crowd, 3, "crowd: the busier minute is kept")
eq(st.two, 3, "frames: one more frame with two down")
-- A broken frame cannot raise.
TouchLog.frame(nil)
TouchLog.frame({ {} })
eq(st.frames, 15, "frames: a frame with a slot table without a slot is still a frame, a nil frame is not")
local quiet = TouchLog.begin(T0)
TouchLog.frame({ set(s0, { id = 0, x = 1, y = 1 }, 0), set(s1, { id = 1, x = 2, y = 2 }, 0) })
s0.timev, s1.timev = nil, nil
TouchLog.frame({ s0, s1 })
eq(quiet.rush == 2 and quiet.crowd == 1 and quiet.touching == 0, true, "frames without a time are counted, only not by the minute or the second")
TouchLog.state = st

-- Gestures.
TouchLog.gesture({ ges = "touch", pos = { x = 10, y = 10 } }, T0 + 1, W, H)
eq(st.tap, 0, "gestures: the contact-down touch is not counted")
eq(st.first, nil, "gestures: ... and is not the first input")
TouchLog.gesture({ ges = "tap", pos = { x = 10, y = 10 } }, T0 + 1, W, H)
eq(st.first, 1, "first: the first gesture, one second after the wake")
TouchLog.gesture({ ges = "tap", pos = { x = 1071, y = 1447 } }, T0 + 2, W, H)
TouchLog.gesture({ ges = "double_tap", pos = { x = 536, y = 724 } }, T0 + 3, W, H)
eq(st.tap, 3, "gestures: taps and double taps")
eq(table.concat(st.grid, ","), "1,0,0,0,1,0,0,0,1", "gestures: the grid, row by row")
TouchLog.gesture({ ges = "tap", pos = { x = 5000, y = -3 } }, T0 + 3, W, H)
eq(table.concat(st.grid, ","), "1,0,1,0,1,0,0,0,1", "gestures: a position off the screen is put on its edge")
TouchLog.gesture({ ges = "pan", pos = { x = 10, y = 10 } }, T0 + 4, W, H)
TouchLog.gesture({ ges = "pan", pos = { x = 20, y = 10 } }, T0 + 4, W, H)
TouchLog.gesture({ ges = "pan_release", pos = { x = 30, y = 10 } }, T0 + 4, W, H)
eq(st.pan, 1, "gestures: a drag is one pan")
TouchLog.gesture({ ges = "hold", pos = { x = 30, y = 10 } }, T0 + 5, W, H)
TouchLog.gesture({ ges = "hold_release", pos = { x = 30, y = 10 } }, T0 + 5, W, H)
eq(st.hold, 1, "gestures: a hold and its release are one hold")
TouchLog.gesture({ ges = "swipe", pos = { x = 30, y = 10 } }, T0 + 6, W, H)
TouchLog.gesture({ ges = "multiswipe", pos = { x = 30, y = 10 } }, T0 + 6, W, H)
eq(st.swipe, 2, "gestures: swipes")
for _, name in ipairs({ "two_finger_tap", "two_finger_swipe", "pinch", "spread", "rotate", "two_finger_hold", "two_finger_pan_release" }) do
    TouchLog.gesture({ ges = name, pos = { x = 30, y = 10 } }, T0 + 7, W, H)
end
eq(st.multi, 7, "gestures: every two-finger gesture is multi")
-- One pinch as the gesture detector sends it: an inward_pan with every move, then the pinch at the lift.
local before_pinch, grid_before = st.multi, st.grid[1]
for _ = 1, 5 do TouchLog.gesture({ ges = "inward_pan", pos = { x = 30, y = 10 } }, T0 + 7, W, H) end
TouchLog.gesture({ ges = "outward_pan", pos = { x = 30, y = 10 } }, T0 + 7, W, H)
TouchLog.gesture({ ges = "two_finger_pan", pos = { x = 30, y = 10 } }, T0 + 7, W, H)
eq(st.multi == before_pinch and st.grid[1] == grid_before, true, "gestures: a two-finger motion that goes on is not counted with every move")
TouchLog.gesture({ ges = "tap", from_focus_navigation = true, pos = { x = 1, y = 1 } }, T0 + 8, W, H)
eq(st.tap, 4, "gestures: a tap the keys synthesise is not a touch")
TouchLog.gesture({ ges = "tap" }, T0 + 8, W, H)
eq(st.tap, 5, "gestures: a tap without a position is counted, not placed")
TouchLog.gesture(nil, T0 + 8, W, H)
TouchLog.gesture({ ges = "something_new", pos = { x = 1, y = 1 } }, T0 + 8, W, H)
eq(st.tap + st.swipe + st.hold + st.pan + st.multi, 16, "gestures: an unknown gesture is ignored")

-- Keys, pages, the busiest minute, pauses.
TouchLog.key("Menu", T0 + 9)
eq(st.key, nil, "key: the power button is not the page button a wake waits for")
TouchLog.key("RPgFwd", T0 + 9)
eq(st.key == 9 and st.before == 7, true, "key: the first page button, 9 s after the wake, after 7 fingers")
TouchLog.key("LPgBack", T0 + 9)
TouchLog.key("Home", T0 + 9)
eq(st.key == 9 and st.before == 7, true, "key: only the first one is kept")
eq(st.pagekeys, 2, "keys: page buttons")
eq(st.otherkeys, 2, "keys: the others")
TouchLog.page(); TouchLog.page(); TouchLog.page()
eq(st.pages, 3, "pages")
eq(st.busiest, 20, "busiest: everything so far was in the first minute (16 gestures, 4 keys)")
eq(st.minutes, 1, "minutes: one minute with input so far")
eq(st.pauses, 0, "pauses: none yet, every input came within 10 s of the one before")
TouchLog.key("RPgFwd", T0 + 19)
eq(st.pauses, 1, "pauses: 10 s without input, then an input")
TouchLog.key("RPgFwd", T0 + 28)
eq(st.pauses, 1, "pauses: 9 s is not a pause")
TouchLog.key("RPgFwd", T0 + 61)
TouchLog.key("RPgFwd", T0 + 62)
eq(st.busiest, 22, "busiest: the first minute had two more (at 19 s and 28 s); the second has two")
eq(st.pauses, 2, "pauses: the gap over the minute boundary")
eq(st.minutes, 2, "minutes: two minutes with input")

-- The line.
eq(TouchLog.due(T0 + 599), nil, "due: nothing before EVERY_S")
local line = TouchLog.due(T0 + 600, "direct book")
eq(line, "CrossPlay TOUCH awake=600 end=awake contacts=7 noid=1 touching=0.8 cut=0 resets=0 two=3 three=1 most=3 frames=15 "
    .. "tap=5 swipe=2 hold=1 pan=1 multi=7 pagekeys=6 otherkeys=2 pages=3 busiest=22 rush=5 crowd=3 minutes=2 pauses=2 "
    .. "first=1 key=9 before=7 early=7,4,16,6 grid=12,0,1,0,1,0,0,0,1 kind=wake direct book", "due: the line of a stretch that goes on")
eq(#line < 360, true, "the line is short enough for the log (under 360 characters)")
eq(TouchLog.due(T0 + 601), nil, "due: once, then not again for EVERY_S")
eq(TouchLog.due(T0 + 1199), nil, "due: counted from the last line")
eq(TouchLog.due(T0 + 1200) ~= nil, true, "due: again after EVERY_S")
eq(st.lines, 2, "lines written so far")
local last = TouchLog.finish(T0 + 1250)
eq(last:match("^CrossPlay TOUCH awake=1250 end=sleep contacts=7 ") ~= nil and last:match(" kind=wake$") ~= nil, true,
    "finish: the whole stretch, ended by the sleep; no words added when the caller has none")
eq(TouchLog.state, nil, "finish: counting stops")
eq(TouchLog.finish(T0 + 1260), nil, "finish: the second view's Suspend adds nothing")

-- The first two minutes, and a stretch without a page button.
do
    local e = TouchLog.begin(T0, "start")
    TouchLog.frame({ set(s0, { id = 1, x = 1, y = 1 }, 1000) })
    TouchLog.frame({ set(s0, { id = -1 }, 1100) })
    TouchLog.gesture({ ges = "tap", pos = { x = 1, y = 1 } }, T0 + 30, W, H)
    TouchLog.key("RPgFwd", T0 + 119)
    eq(e.early, nil, "early: not kept before EARLY_S")
    TouchLog.frame({ set(s0, { id = 2, x = 1, y = 1 }, 130000) })
    TouchLog.frame({ set(s0, { id = -1 }, 130100) })
    TouchLog.gesture({ ges = "tap", pos = { x = 1, y = 1 } }, T0 + 130, W, H)
    eq(e.early, "2,0,1,1", "early: kept at the first input after EARLY_S, before that input is counted (its finger is already in)")
    for i = 1, 5 do TouchLog.gesture({ ges = "tap", pos = { x = 1, y = 1 } }, T0 + 131 + i, W, H) end
    local l = TouchLog.finish(T0 + 200, "sleep", "app library")
    eq(l:match(" tap=7 .* first=30 key=119 before=1 early=2,0,1,1 .* kind=start app library$") ~= nil, true, "early: the line keeps the first two minutes apart from the rest  [" .. l .. "]")
    e = TouchLog.begin(T0)
    TouchLog.frame({ set(s0, { id = 3, x = 1, y = 1 }, 1000) })
    TouchLog.frame({ set(s0, { id = -1 }, 1100) })
    l = TouchLog.finish(T0 + 20)
    eq(l:match(" first=%-1 key=%-1 before=1 early=1,0,0,0 ") ~= nil, true, "a stretch of frames only: no first input, no key, everything before it  [" .. l .. "]")
end

-- The first two minutes by the frames' own clock: the caller's clock is asked once, at the stretch's first frame.
do
    local e = TouchLog.begin(T0)
    local now, asked = T0 + 300, 0
    local function clock() asked = asked + 1; return now end
    TouchLog.frame({ set(s0, { id = 1, x = 1, y = 1 }, 900000) }, nil, clock)
    eq(e.early, "0,0,0,0", "early: a finger that first comes down after EARLY_S is not in it")
    TouchLog.frame({ set(s0, { id = -1 }, 900100) }, nil, clock)
    TouchLog.gesture({ ges = "tap", pos = { x = 1, y = 1 } }, T0 + 300, W, H)
    local l = TouchLog.finish(T0 + 310)
    eq(l:match(" contacts=1 .* tap=1 .* first=300 key=%-1 before=1 early=0,0,0,0 ") ~= nil, true, "early: ... nor is its tap  [" .. l .. "]")
    e = TouchLog.begin(T0)
    now = T0 + 100
    TouchLog.frame({ set(s0, { id = 1, x = 1, y = 1 }, 500000) }, nil, clock)
    TouchLog.frame({ set(s0, { id = -1 }, 500100) }, nil, clock)
    now = T0 + 999 -- not asked again: the frames' own times say how far in they are
    TouchLog.frame({ set(s0, { id = 2, x = 1, y = 1 }, 519000) }, nil, clock)
    eq(e.early, nil, "early: 119 s in, still open")
    TouchLog.frame({ set(s0, { x = 2, y = 2 }, 521000), set(s1, { id = 3, x = 9, y = 9 }, 521000) }, nil, clock)
    eq(e.early, "2,0,0,0", "early: kept before the first frame after EARLY_S is counted")
    eq(e.contacts == 3 and e.two == 1, true, "early: ... which is counted in the totals")
    eq(asked, 2, "early: the caller's clock was asked once in each stretch")
    TouchLog.stop()
end

-- Input resets its slots (KOReader inhibits input while a book opens, at a lock and a wake): a lift in between is
-- never fed. What was down is forgotten, not carried into the next touch.
do
    local g1, g2 = {}, {}
    local r = TouchLog.begin(T0)
    local a = { slot = 0 }
    TouchLog.frame({ set(a, { id = 5, x = 10, y = 10 }, 1000) }, g1)
    eq(r.ndown, 1, "reset: a finger is down")
    local b = { slot = 0 } -- Input's new table for the slot
    TouchLog.frame({ set(b, { id = 6, x = 20, y = 20 }, 121000) }, g2)
    eq(r.resets, 1, "reset: fingers that were down when Input reset are counted as forgotten")
    eq(r.contacts, 2, "reset: a finger after a reset is a new contact, not a move of the one whose lift was never seen")
    eq(r.ndown, 1, "reset: one finger down, not two")
    eq(r.two, 0, "reset: no frame with two down was made of it")
    eq(r.touching, 0, "reset: the two minutes between are not time with a finger down")
    TouchLog.frame({ set(b, { id = -1 }, 121100) }, g2)
    eq(r.touching, 100 * MS, "reset: the second touch is timed as it was")
    TouchLog.frame({ set(b, { id = 7, x = 20, y = 20 }, 122000) }, {})
    eq(r.resets, 1, "reset: a reset with nothing down is not counted")
    -- No reset, and a long silence with a finger down: the gap is not added (a lift may have been missed).
    TouchLog.frame({ set(b, { x = 21, y = 21 }, 137000) }, r.gen)
    eq(r.cut == 1 and r.touching == 100 * MS, true, "gap: a gap of more than GAP_S with a finger down is not added, and is counted")
    TouchLog.frame({ set(b, { x = 22, y = 22 }, 138000) }, r.gen)
    eq(r.touching, 1100 * MS, "gap: the frames after it are timed again")
    -- A finger still down when the line is written: the time up to its last frame is in.
    local l = TouchLog.finish(T0 + 140)
    eq(l:match(" touching=1%.1 cut=1 resets=1 ") ~= nil, true, "a finger still down at the line: its time so far is in the line  [" .. l .. "]")
end

-- Through the router: events as UIManager sends them.
st = TouchLog.begin(T0)
local sized = 0
local function counted_size() sized = sized + 1; return W, H end
eq(TouchLog.event({ args = { { ges = "tap", pos = { x = 1, y = 1 } } } }, "onGesture", T0 + 1, counted_size), nil, "event: a tap, nothing due")
eq(TouchLog.event({ args = { { key = "LPgFwd" } } }, "onKeyPress", T0 + 2, counted_size), nil, "event: a key press")
TouchLog.event({ args = { { key = "LPgFwd" } } }, "onKeyRelease", T0 + 2, counted_size)
TouchLog.event({ args = { { key = "LPgFwd" } } }, "onKeyRepeat", T0 + 2, counted_size)
TouchLog.event({ args = {} }, "onPageUpdate", T0 + 2, counted_size)
TouchLog.event(nil, "onGesture", T0 + 2, counted_size)
TouchLog.event({ args = { "not a key table" } }, "onKeyPress", T0 + 2, counted_size)
TouchLog.event({ args = { { ges = "pan", pos = { x = 1, y = 1 } } } }, "onGesture", T0 + 2, counted_size)
eq(st.tap, 1, "event: one tap")
eq(st.grid[1], 1, "event: placed on the grid")
eq(st.pagekeys + st.otherkeys, 1, "event: a press is a press, its repeat and release are not")
TouchLog.event({ args = { { ges = "tap", from_focus_navigation = true, pos = { x = 1, y = 1 } } } }, "onGesture", T0 + 2, counted_size)
eq(sized, 1, "event: the screen is asked for its size for a gesture that is counted, not for keys, moves or taps the keys synthesise")
eq(TouchLog.event({ args = { {} } }, "onPageUpdate", T0 + 700, size), nil, "event: something that is not an input never writes a line")
local asked = 0
local due = TouchLog.event({ args = { { ges = "pan", pos = { x = 1, y = 1 } } } }, "onGesture", T0 + 700, size,
    function() asked = asked + 1; return "direct book" end)
eq(due ~= nil and due:match("awake=700 end=awake .* tap=1 .* kind=wake direct book$") ~= nil, true,
    "event: a motion that goes on is not counted, but a line comes due with it")
eq(asked, 1, "event: the words for the line are asked for when a line is written")
eq(TouchLog.event({ args = { { ges = "tap", pos = { x = 1, y = 1 } } } }, "onGesture", T0 + 701, size, function() asked = asked + 1 end), nil,
    "event: the input after the line does not write another")
eq(asked, 1, "event: ... and nothing is asked for it")
TouchLog.stop()
eq(TouchLog.state, nil, "stop: no state")
eq(TouchLog.event({ args = { { ges = "tap" } } }, "onGesture", T0 + 2000, size), nil, "event: nothing while stopped")

-- Installing on a gesture detector: ours counts, the detector's own function still runs and its result comes back.
local fed = {}
local gd = { feedEvent = function(self, tevs) fed[#fed + 1] = tevs; return { "gestures" } end }
local slots = {}
local input = { gesture_detector = gd, ev_slots = slots }
local Device = { input = input }
eq(TouchLog.install({}), false, "install: no gesture detector, nothing installed")
eq(TouchLog.install(Device), true, "install: on the detector")
eq(TouchLog.install(Device), false, "install: once")
local frame = { set(s0, { id = 0, x = 1, y = 1 }, 9000) }
local res = gd:feedEvent(frame)
eq(#fed == 1 and fed[1] == frame and res[1] == "gestures", true, "install: the detector gets the frame and its answer comes back")
eq(TouchLog.state, nil, "install: not counting while there is no stretch")
st = TouchLog.begin(T0)
gd:feedEvent(frame)
eq(st.contacts, 1, "install: counting once a stretch has begun")
eq(st.gen, slots, "install: Input's table of slots is what tells a reset")
input.ev_slots = {} -- Input:resetState
gd:feedEvent({ set({ slot = 0 }, { id = 1, x = 1, y = 1 }, 9050) })
eq(st.resets == 1 and st.contacts == 2 and st.ndown == 1, true, "install: after Input reset its slots, the finger that was down is forgotten")
local raising = { feedEvent = function() error("detector blew up") end }
TouchLog.installed = false
TouchLog.install({ input = { gesture_detector = raising, ev_slots = input.ev_slots } })
local ok, err = pcall(raising.feedEvent, raising, { set(s0, { id = -1 }, 9100) })
eq(ok == false and tostring(err):find("detector blew up", 1, true) ~= nil, true, "install: the detector's own error is still its own")
eq(st.ndown, 0, "install: and the frame was counted before it")
local broken = TouchLog.frame
TouchLog.frame = function() error("counter blew up") end
local fine = { feedEvent = function() return "fine" end }
TouchLog.installed = false
TouchLog.install({ input = { gesture_detector = fine } })
eq(fine:feedEvent({}), "fine", "install: an error in the counter never reaches the detector")
TouchLog.frame = broken

print(string.format("TOUCHLOG CORE %s: %d checks, %d failed", failed == 0 and "PASS" or "FAIL", total, failed))
os.exit(failed == 0 and 0 or 1)
