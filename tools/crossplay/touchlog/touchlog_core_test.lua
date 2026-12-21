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

local T0 = 1797800000 -- a whole clock minute
local US = 1e6
-- The slot tables Input keeps: the same table for a slot in every frame.
local s0, s1, s2 = { slot = 0 }, { slot = 1 }, { slot = 2 }
local function set(slot, fields, ms)
    for k, v in pairs(fields) do slot[k] = v end
    slot.timev = ms * 1000
    return slot
end

-- Nothing is counted before a stretch begins.
TouchLog.frame({ set(s0, { id = 0, x = 10, y = 10 }, 0) })
TouchLog.gesture({ ges = "tap", pos = { x = 1, y = 1 } }, T0, 1072, 1448)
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
TouchLog.frame({ set(s0, { id = 0, x = 100, y = 700 }, 1000) })
eq(st.contacts, 1, "frames: a finger down is a contact")
TouchLog.frame({ set(s0, { x = 110, y = 702 }, 1020) })
TouchLog.frame({ set(s0, { x = 130, y = 705 }, 1040) })
eq(st.contacts, 1, "frames: a finger that moves is one contact")
eq(st.most, 1, "frames: one at once")
TouchLog.frame({ set(s0, { id = -1 }, 1500) })
eq(st.ndown, 0, "frames: lifted")
eq(st.touching, 500 * 1000, "frames: touching time is from the down to the lift (microseconds)")
TouchLog.frame({ set(s0, { id = 0, x = 300, y = 300 }, 3000) })
TouchLog.frame({ set(s0, { id = -1 }, 3100) })
eq(st.contacts, 2, "frames: one finger, then the next")
eq(st.two, 0, "frames: never two at once so far")
eq(st.frames, 6, "frames: every frame counted")

-- Two fingers, the second slot without a tracking id (PocketBook after a resume), then a third.
TouchLog.frame({ set(s0, { id = 0, x = 300, y = 700 }, 5000) })
s1.id = nil
TouchLog.frame({ set(s1, { x = 640, y = 900 }, 5020) })
eq(st.contacts, 4, "frames: a slot with a position and no id is a contact")
eq(st.two, 1, "frames: one frame with two down")
TouchLog.frame({ set(s0, { x = 301, y = 701 }, 5040), set(s1, { x = 641, y = 901 }, 5040) })
eq(st.two, 2, "frames: two slots in one frame, still two down")
TouchLog.frame({ set(s2, { id = 2, x = 500, y = 500 }, 5060) })
eq(st.three, 1, "frames: three at once")
eq(st.two, 2, "frames: a frame with three is not also a frame with two")
eq(st.most, 3, "frames: the most at once")
TouchLog.frame({ set(s0, { id = -1 }, 5100), set(s1, { id = -1 }, 5100), set(s2, { id = -1 }, 5100) })
eq(st.ndown, 0, "frames: all lifted in one frame")
eq(st.touching, (500 + 100 + 100) * 1000, "frames: touching time adds up")
TouchLog.frame({ set(s0, { id = -1 }, 5200) })
eq(st.ndown, 0, "frames: a second lift of the same slot does not go below zero")
eq(st.rush, 5, "rush: all five fingers so far came down in the same clock minute of the frames' own time")
eq(st.crowd, 3, "crowd: three frames with two or more down in that minute")
-- The next clock minute of the frames' time: counted afresh, the highest minute is kept.
TouchLog.frame({ set(s0, { id = 0, x = 300, y = 700 }, 61000), set(s1, { id = 1, x = 640, y = 900 }, 61000) })
TouchLog.frame({ set(s0, { id = -1 }, 61100), set(s1, { id = -1 }, 61100) })
eq(st.contacts, 7, "frames: two more fingers a minute later")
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
eq(quiet.rush == 2 and quiet.crowd == 1, true, "frames without a time are counted, only not by the minute")
TouchLog.state = st

-- Gestures.
local W, H = 1072, 1448
TouchLog.gesture({ ges = "touch", pos = { x = 10, y = 10 } }, T0 + 1, W, H)
eq(st.tap, 0, "gestures: the contact-down touch is not counted")
TouchLog.gesture({ ges = "tap", pos = { x = 10, y = 10 } }, T0 + 1, W, H)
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
for _, name in ipairs({ "two_finger_tap", "two_finger_swipe", "pinch", "spread", "rotate", "two_finger_hold", "two_finger_pan_release", "inward_pan", "outward_pan" }) do
    TouchLog.gesture({ ges = name, pos = { x = 30, y = 10 } }, T0 + 7, W, H)
end
TouchLog.gesture({ ges = "two_finger_pan", pos = { x = 30, y = 10 } }, T0 + 7, W, H)
eq(st.multi, 9, "gestures: every two-finger gesture is multi, the continuous one is not counted")
TouchLog.gesture({ ges = "tap", from_focus_navigation = true, pos = { x = 1, y = 1 } }, T0 + 8, W, H)
eq(st.tap, 4, "gestures: a tap the keys synthesise is not a touch")
TouchLog.gesture({ ges = "tap" }, T0 + 8, W, H)
eq(st.tap, 5, "gestures: a tap without a position is counted, not placed")
TouchLog.gesture(nil, T0 + 8, W, H)
TouchLog.gesture({ ges = "something_new", pos = { x = 1, y = 1 } }, T0 + 8, W, H)
eq(st.tap + st.swipe + st.hold + st.pan + st.multi, 18, "gestures: an unknown gesture is ignored")

-- Keys, pages, the busiest minute, pauses.
TouchLog.key("RPgFwd", T0 + 9)
TouchLog.key("LPgBack", T0 + 9)
TouchLog.key("Menu", T0 + 9)
TouchLog.key("Home", T0 + 9)
eq(st.pagekeys, 2, "keys: page buttons")
eq(st.otherkeys, 2, "keys: the others")
TouchLog.page(); TouchLog.page(); TouchLog.page()
eq(st.pages, 3, "pages")
eq(st.busiest, 22, "busiest: everything so far was in the first clock minute (18 gestures, 4 keys)")
eq(st.minutes, 1, "minutes: one clock minute with input so far")
eq(st.pauses, 0, "pauses: none yet, every input came within 10 s of the one before")
TouchLog.key("RPgFwd", T0 + 19)
eq(st.pauses, 1, "pauses: 10 s without input, then an input")
TouchLog.key("RPgFwd", T0 + 28)
eq(st.pauses, 1, "pauses: 9 s is not a pause")
TouchLog.key("RPgFwd", T0 + 61)
TouchLog.key("RPgFwd", T0 + 62)
eq(st.busiest, 24, "busiest: the first minute had two more (at 19 s and 28 s); the second has two")
eq(st.pauses, 2, "pauses: the gap over the minute boundary")
eq(st.minutes, 2, "minutes: two clock minutes with input")

-- The line.
eq(TouchLog.due(T0 + 599), nil, "due: nothing before EVERY_S")
local line = TouchLog.due(T0 + 600)
eq(line, "CrossPlay TOUCH awake=600 end=awake contacts=7 touching=0.8 two=3 three=1 most=3 frames=15 tap=5 swipe=2 hold=1 pan=1 multi=9 "
    .. "pagekeys=6 otherkeys=2 pages=3 busiest=24 rush=5 crowd=3 minutes=2 pauses=2 grid=14,0,1,0,1,0,0,0,1", "due: the line of a stretch that goes on")
eq(#line < 280, true, "the line is short enough for the log (under 280 characters)")
eq(TouchLog.due(T0 + 601), nil, "due: once, then not again for EVERY_S")
eq(TouchLog.due(T0 + 1199), nil, "due: counted from the last line")
eq(TouchLog.due(T0 + 1200) ~= nil, true, "due: again after EVERY_S")
eq(st.lines, 2, "lines written so far")
local last = TouchLog.finish(T0 + 1250)
eq(last:match("^CrossPlay TOUCH awake=1250 end=sleep contacts=7 ") ~= nil, true, "finish: the whole stretch, ended by the sleep")
eq(TouchLog.state, nil, "finish: counting stops")
eq(TouchLog.finish(T0 + 1260), nil, "finish: the second view's Suspend adds nothing")

-- Through the router: events as UIManager sends them.
st = TouchLog.begin(T0)
eq(TouchLog.event({ args = { { ges = "tap", pos = { x = 1, y = 1 } } } }, "onGesture", T0 + 1, W, H), nil, "event: a tap, nothing due")
eq(TouchLog.event({ args = { { key = "LPgFwd" } } }, "onKeyPress", T0 + 2, W, H), nil, "event: a key press")
TouchLog.event({ args = { { key = "LPgFwd" } } }, "onKeyRelease", T0 + 2, W, H)
TouchLog.event({ args = { { key = "LPgFwd" } } }, "onKeyRepeat", T0 + 2, W, H)
TouchLog.event({ args = {} }, "onPageUpdate", T0 + 2, W, H)
TouchLog.event(nil, "onGesture", T0 + 2, W, H)
TouchLog.event({ args = { "not a key table" } }, "onKeyPress", T0 + 2, W, H)
eq(st.tap, 1, "event: one tap")
eq(st.pagekeys + st.otherkeys, 1, "event: a press is a press, its repeat and release are not")
eq(TouchLog.event({ args = { {} } }, "onPageUpdate", T0 + 700, W, H), nil, "event: something that is not an input never writes a line")
local due = TouchLog.event({ args = { { ges = "tap", pos = { x = 1, y = 1 } } } }, "onGesture", T0 + 700, W, H)
eq(due ~= nil and due:match("awake=700 end=awake .* tap=2 ") ~= nil, true, "event: the line comes with the input that makes it due")
TouchLog.stop()
eq(TouchLog.state, nil, "stop: no state")
eq(TouchLog.event({ args = { { ges = "tap" } } }, "onGesture", T0 + 2000, W, H), nil, "event: nothing while stopped")

-- Installing on a gesture detector: ours counts, the detector's own function still runs and its result comes back.
local fed = {}
local gd = { feedEvent = function(self, tevs) fed[#fed + 1] = tevs; return { "gestures" } end }
local Device = { input = { gesture_detector = gd } }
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
gd.feedEvent = nil -- back to a detector whose own function raises
local raising = { feedEvent = function() error("detector blew up") end }
TouchLog.installed = false
TouchLog.install({ input = { gesture_detector = raising } })
local ok, err = pcall(raising.feedEvent, raising, { set(s0, { id = -1 }, 9100) })
eq(ok == false and tostring(err):find("detector blew up", 1, true) ~= nil, true, "install: the detector's own error is still its own")
eq(st.ndown, 0, "install: and the frame was counted before it")
local broken = TouchLog.frame
TouchLog.frame = function() error("counter blew up") end
local quiet = { feedEvent = function() return "fine" end }
TouchLog.installed = false
TouchLog.install({ input = { gesture_detector = quiet } })
eq(quiet:feedEvent({}), "fine", "install: an error in the counter never reaches the detector")
TouchLog.frame = broken

print(string.format("TOUCHLOG CORE %s: %d checks, %d failed", failed == 0 and "PASS" or "FAIL", total, failed))
os.exit(failed == 0 and 0 or 1)
