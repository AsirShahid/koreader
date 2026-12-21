--[[--
A tap next to a second contact that never came down (core fix, tier 3): frontend/device/gesturedetector.lua.

The Verta, Dec 21 2026, awake in a pocket: KOReader crashed three times in four minutes with

    frontend/device/gesturedetector.lua:295: attempt to index field 'initial_tev' (a nil value)
        in function 'isTwoFingerTap' < 'state' (tapState) < 'feedEvent' < Input:handleTouchEv

How a contact gets there without an initial_tev (read from the files, played here with the tables Input feeds):

  * On PocketBook the second contact's slot only gets a tracking id when ffi/input_pocketbook.lua's own table says
    the slot was up, and that table only learns of a lift when every contact has lifted.
  * A resume (and anything else that calls Input:resetState) drops KOReader's contacts and slot data, not that table.
  * So the next frame with two contacts brings slot 1 with a position and no id. GestureDetector makes a Contact
    for it, pairs it with slot 0 as its buddy, and Contact:initialState leaves it as it is: no id, so no contact
    down and no initial_tev.
  * The finger in slot 0 lifts. Contact:tapState asks isTwoFingerTap about the buddy, which reads its initial_tev.

The crashes of Dec 21 each followed "Restoring user input handling" (Input:inhibitInput, which also calls
resetState: a book opening inhibits input), so the desync is not only a matter of sleep.

The pan paths record an initial_tev for the buddy before they read it (setState's safety net). That safety net,
and newContact's for a buddy that arrived first ("recorded an initial_tev out of order for buddy slot", 7 times in
3 minutes of his own use on Dec 12), give such a buddy a start it never had: copied from a later frame, so it
looks like a quick, immobile contact, and every quick tap beside it was a two-finger tap. The fix therefore asks
for the tracking id of a real contact down, not only for an initial_tev.

    GESTURES=/abs/gesturedetector.lua EXPECT=fixed|stock luajit gesture_buddy_test.lua

EXPECT=stock states what upstream's file does (the crash, with the device log's own words); EXPECT=fixed what the
fork's file must do. run_test.sh runs both, the fixed expectations against upstream's file, and against two
variants: one that records an initial_tev for the buddy instead of saying no, and one that only says no while the
initial_tev is missing (both: a two-finger tap nobody made); those must fail.
]]

require("setupkoenv")

local GESTURES = assert(os.getenv("GESTURES"), "GESTURES=/abs/path/to/gesturedetector.lua")
local EXPECT = os.getenv("EXPECT") or "fixed"
local FIXED = EXPECT == "fixed"

_G.G_reader_settings = setmetatable({}, { __index = function() return function() return nil end end })

local time = require("ui/time")
local GestureDetector = assert(loadfile(GESTURES))()

local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    if not ok then failed = failed + 1 end
    print(string.format("CHECK %s %s%s", ok and "ok  " or "FAIL", name, extra and ("  [" .. tostring(extra) .. "]") or ""))
end

--- A detector as Input makes it, and Input's side of the slots: one table per slot, the same table in every
-- frame (Contact.current_tev points at it), only the changed fields written, timev set on every slot of a frame.
local function rig()
    local input = {
        main_finger_slot = 0,
        disable_double_tap = true, -- a tap is sent at the lift, not after the double-tap timer
        timers = {},
    }
    function input:setTimeout(slot, ges, cb) self.timers[slot .. ":" .. ges] = cb end
    function input:clearTimeout(slot, ges) self.timers[slot .. ":" .. ges] = nil end
    local screen = {
        DEVICE_ROTATED_UPRIGHT = 0, DEVICE_ROTATED_CLOCKWISE = 1, DEVICE_ROTATED_UPSIDE_DOWN = 2, DEVICE_ROTATED_COUNTER_CLOCKWISE = 3,
        scaleByDPI = function(_, v) return v end,
        getTouchRotation = function() return 0 end,
        getWidth = function() return 1072 end, getHeight = function() return 1448 end,
    }
    local gd = GestureDetector:new{ screen = screen, input = input, active_contacts = {}, contact_count = 0, previous_tap = {} }
    local r = { gd = gd, input = input, slots = {}, now_ms = 5000 }
    --- One input frame: { [slot] = { id = , x = , y = } }, in slot order; ms later than the frame before.
    function r:frame(ms, changes)
        self.now_ms = self.now_ms + ms
        local frame = {}
        for _, slot in ipairs({ 0, 1 }) do
            local c = changes[slot]
            if c then
                self.slots[slot] = self.slots[slot] or { slot = slot }
                for k, v in pairs(c) do self.slots[slot][k] = v end
                self.slots[slot].timev = time.ms(self.now_ms)
                frame[#frame + 1] = self.slots[slot]
            end
        end
        local ok, ges = pcall(gd.feedEvent, gd, frame)
        return ok, ges
    end
    --- What Input:resetState does on a resume: the contacts and the slot data go, slot 0's table is made anew.
    function r:resetState()
        gd:dropContacts()
        self.slots = { [0] = { slot = 0 } }
    end
    function r:count()
        local n = 0
        for _ in pairs(gd.active_contacts) do n = n + 1 end
        return n
    end
    return r
end

local function names(ges)
    local out = {}
    for _, g in ipairs(type(ges) == "table" and ges or {}) do out[#out + 1] = g.ges end
    return table.concat(out, ",")
end

-- 1. The Verta's case. A resume; the finger comes down in slot 0 (InkView: pointer down, with an id); the frame
-- with two contacts brings slot 1 with a position and no id; the finger lifts.
local r = rig()
r:resetState()
local ok1, g1 = r:frame(0, { [0] = { id = 0, x = 300, y = 700 } })
local ok2, g2 = r:frame(20, { [1] = { x = 640, y = 900 } })
local buddy = r.gd:getContact(1)
check("setup: slot 0 is down, and slot 1 is its buddy with no id and no initial_tev (as after a resume on PocketBook)",
    ok1 and ok2 and names(g1) == "touch" and buddy ~= nil and buddy.initial_tev == nil
        and r.gd:getContact(0) ~= nil and r.gd:getContact(0).buddy_contact == buddy,
    ok1 and ok2 and names(g1) or tostring(ok1 and g2 or g1))
local ok3, g3 = r:frame(60, { [0] = { id = -1 } })
if FIXED then
    check("A the finger lifts next to that contact: no error", ok3, not ok3 and tostring(g3) or nil)
    check("B and it is the tap it was, where the finger was (not a two-finger tap)",
        ok3 and names(g3) == "tap" and g3[1].pos.x == 300 and g3[1].pos.y == 700, ok3 and names(g3) or nil)
    check("C the second contact is ignored from then on: void, not part of any gesture, slot 0 gone",
        ok3 and r.gd:getContact(0) == nil and r.gd:getContact(1) == buddy and buddy.mt_gesture == nil and buddy.initial_tev ~= nil)
    local ok4, g4 = r:frame(15, { [1] = { x = 660, y = 930 } })
    check("D it moves: nothing sent, no error", ok4 and names(g4) == "", ok4 and names(g4) or tostring(g4))
    local ok5, g5 = r:frame(15, { [0] = { id = 0, x = 310, y = 705 } })
    local ok6, g6 = r:frame(500, { [0] = { id = -1 } })
    check("E the next tap beside it (slower than a two-finger tap may be) is a tap again",
        ok5 and ok6 and names(g5) == "touch" and names(g6) == "tap" and g6[1].pos.x == 310, ok6 and names(g6) or tostring(g6))
    -- InkView reports the lift of every contact it still holds once all are up: slot 1 with id -1.
    local ok7, g7 = r:frame(40, { [1] = { id = -1 } })
    check("F its lift, when InkView sends it, clears the last contact", ok7 and names(g7) == "" and r:count() == 0,
        ok7 and (names(g7) .. " left=" .. r:count()) or tostring(g7))
else
    check("upstream: the finger's lift is the crash in the Verta's log (isTwoFingerTap, a nil initial_tev)",
        not ok3 and tostring(g3):find("attempt to index field 'initial_tev' (a nil value)", 1, true) ~= nil, tostring(g3))
end

-- 2. A real two-finger tap is still one (both contacts came down with an id, and lift within the tap time).
do
    local t = rig()
    local a, _ga = t:frame(0, { [0] = { id = 0, x = 300, y = 700 } })
    local b, _gb = t:frame(10, { [1] = { id = 1, x = 640, y = 900 } })
    local c, gc = t:frame(80, { [0] = { id = -1 } })
    local d, gd = t:frame(10, { [1] = { id = -1 } })
    check("G two fingers down and up together: a two-finger tap between them, then nothing left over",
        a and b and c and d and names(gc) == "two_finger_tap" and gc[1].pos.x == 470 and gc[1].pos.y == 800
            and names(gd) == "" and t:count() == 0,
        c and d and (names(gc) .. " | " .. names(gd) .. " left=" .. t:count()) or tostring(c and gd or gc))
end

-- 3. The same id-less buddy, with the finger held too long for a tap pair: a tap all the same, in both files.
do
    local t = rig()
    t:resetState()
    local a = t:frame(0, { [0] = { id = 0, x = 300, y = 700 } })
    local b = t:frame(20, { [1] = { x = 640, y = 900 } })
    local c, gc = t:frame(400, { [0] = { id = -1 } })
    if FIXED then
        check("H held longer than a two-finger tap beside the id-less contact: still a tap, no error",
            a and b and c and names(gc) == "tap", c and names(gc) or tostring(gc))
    else
        check("upstream: the same crash however long the finger was down", a and b and not c
            and tostring(gc):find("attempt to index field 'initial_tev' (a nil value)", 1, true) ~= nil, tostring(gc))
    end
end

-- 3b. The id-less contact stays where it is (no frame of its own after the first tap): the first tap's fallback
-- recorded a start for it (setState's safety net), the same instant as its last frame, so it looks like a quick,
-- immobile second finger to the next quick tap.
if FIXED then
    local t = rig()
    t:resetState()
    local a = t:frame(0, { [0] = { id = 0, x = 300, y = 700 } })
    local b = t:frame(20, { [1] = { x = 640, y = 900 } })
    local c, gc = t:frame(60, { [0] = { id = -1 } })
    local d, gd = t:frame(200, { [0] = { id = 0, x = 320, y = 710 } })
    local e, ge = t:frame(60, { [0] = { id = -1 } })
    check("I a second quick tap beside it, while it has not moved, is a tap too (it never came down: no two-finger tap)",
        a and b and c and d and e and names(gc) == "tap" and names(gd) == "touch" and names(ge) == "tap" and ge[1].pos.x == 320,
        e and (names(gc) .. " | " .. names(gd) .. " | " .. names(ge)) or tostring(ge))
end

-- 4. The other order, the one behind "recorded an initial_tev out of order for buddy slot" in his own use: the
-- id-less contact is there first, then a finger taps. Upstream makes a two-finger tap of it; no crash either way.
do
    local t = rig()
    t:resetState()
    local a, ga = t:frame(0, { [1] = { x = 640, y = 900 } })
    local b, gb = t:frame(20, { [0] = { id = 0, x = 300, y = 700 } })
    local stray = t.gd:getContact(1)
    check("setup: the id-less contact came first, the finger second; newContact recorded a start for the first out of order",
        a and b and names(ga) == "" and names(gb) == "touch" and stray ~= nil and stray.id == -1 and stray.initial_tev ~= nil,
        a and b and (names(ga) .. " | " .. names(gb)) or tostring(a and gb or ga))
    local c, gc = t:frame(60, { [0] = { id = -1 } })
    if FIXED then
        check("J the finger's quick tap beside it is a tap where the finger was", c and names(gc) == "tap" and gc[1].pos.x == 300,
            c and names(gc) or tostring(gc))
    else
        check("upstream: that tap is sent as a two-finger tap nobody made", c and names(gc) == "two_finger_tap", c and names(gc) or tostring(gc))
    end
end

-- 5. Two real fingers, the second down first: still a two-finger tap (the id is what tells them apart).
do
    local t = rig()
    local a = t:frame(0, { [1] = { id = 1, x = 640, y = 900 } })
    local b = t:frame(10, { [0] = { id = 0, x = 300, y = 700 } })
    local c, gc = t:frame(80, { [0] = { id = -1 } })
    local d, gd = t:frame(10, { [1] = { id = -1 } })
    check("K two real fingers, the second slot down first: a two-finger tap", a and b and c and d and names(gc) == "two_finger_tap"
        and t:count() == 0, c and d and (names(gc) .. " | " .. names(gd) .. " left=" .. t:count()) or tostring(c and gd or gc))
end

print(string.format("GESTURE BUDDY %s: %d checks, %d failed (%s expectations)", failed == 0 and "PASS" or "FAIL", checks, failed, EXPECT))
os.exit(failed == 0 and 0 or 1)
