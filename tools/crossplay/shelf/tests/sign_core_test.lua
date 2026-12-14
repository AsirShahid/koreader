-- Pure-logic tests for Sign: mirrors CrossPlay v1.16.3 host-tests/sign/test_sign.cpp.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/sign_core_test.lua
local Core = require("shelf/items/sign/core")
local T = require("testlib")

local function norm(s) return Core.normalise(s) end

-- Text --------------------------------------------------------------------------
T.eq(norm("busy"), "BUSY", "normalise upper-cases")
T.eq(norm("  in   a meeting  "), "IN A MEETING", "trimmed, runs collapsed")
T.eq(norm("caf\xC3\xA9 break"), "CAF BREAK", "non-ASCII bytes dropped, not mangled")
T.eq(norm("tab\there"), "TABHERE", "control characters dropped")
T.ok(norm("") == "" and norm("   ") == "", "empty and blank give empty")
T.eq(norm("back at 3:30 pm!"), "BACK AT 3:30 PM!", "punctuation and digits kept")
local cut = norm("aaaaaaaaaaaaaaaa bbbbbbbbbbbbbbbb cccc")
T.ok(#cut <= Core.MAX_TEXT and cut:sub(-1) ~= " ", "the cut never leaves a trailing space or exceeds the limit")
T.eq(norm("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa b"), string.rep("A", 31), "31 + space + b would be 33: the b is left off")
T.eq(#norm(string.rep("a", 32)), Core.MAX_TEXT, "exactly MAX_TEXT kept")
T.eq(#norm(string.rep("a", 40)), Core.MAX_TEXT, "longer is cut to MAX_TEXT")
T.eq(norm(nil), "", "nil is empty")
T.eq(norm("\xC3\xA9\xE2\x82\xAC"), "", "only non-ASCII gives empty")
T.eq(norm("a \xC3\xA9 b"), "A B", "dropped character between spaces collapses them")
T.ok(Core.presetIndex("BUSY") == 1 and Core.presetIndex("OPEN TO TALK") == 4 and Core.presetIndex("busy") == nil,
    "presetIndex finds exact preset text")
T.ok(Core.presetIndex("NOT A PRESET") == nil, "presetIndex of other text is nil")
local P = Core.PRESETS
T.ok(Core.PRESET_COUNT == 5 and P[1].text == "BUSY" and P[2].text == "MEETING" and P[3].text == "ON CALL"
    and P[4].text == "OPEN TO TALK" and P[5].text == "AWAY", "five presets in menu order")
T.ok(P[1].dark and P[2].dark and P[3].dark and not P[4].dark and not P[5].dark, "dark flags: BUSY, MEETING, ON CALL")
for _i, p in ipairs(P) do T.eq(norm(p.text), p.text, "preset " .. p.text .. " is already a normal sign text") end

-- Clock text --------------------------------------------------------------------
T.eq(Core.formatTime(9, 5, false), "09:05", "24 h zero padded")
T.eq(Core.formatTime(0, 0, true), "12:00 AM", "midnight in 12 h")
T.eq(Core.formatTime(12, 30, true), "12:30 PM", "12:30 PM")
T.eq(Core.formatTime(15, 30, true), "3:30 PM", "3:30 PM")
T.eq(Core.formatTime(15, 30, false), "15:30", "15:30")
T.eq(Core.formatStamp(9, 42, false), "SET 09:42", "stamp 24 h")
T.eq(Core.formatStamp(21, 7, true), "SET 9:07 PM", "stamp 12 h")
T.ok(not Core.clockTrusted(0) and not Core.clockTrusted(1700000000) and Core.clockTrusted(Core.CLOCK_FLOOR)
    and Core.clockTrusted(1797000000) and not Core.clockTrusted(nil), "clock floor")

-- BACK AT -----------------------------------------------------------------------
T.ok(Core.wrapMinutes(1500) == 60 and Core.wrapMinutes(-15) == 1425 and Core.wrapMinutes(0) == 0
    and Core.wrapMinutes(1440) == 0, "wrapMinutes")
T.eq(Core.defaultBackAt(true, 14, 0), 14 * 60 + 15, "14:00 starts at 14:15")
T.eq(Core.defaultBackAt(true, 14, 1), 14 * 60 + 30, "14:01 starts at 14:30")
T.eq(Core.defaultBackAt(true, 14, 15), 14 * 60 + 30, "14:15 starts at 14:30")
T.eq(Core.defaultBackAt(true, 23, 50), 15, "23:50 rolls over midnight to 00:15")
T.eq(Core.defaultBackAt(false, 14, 1), 12 * 60, "no trusted clock: noon")
T.eq(Core.backAtText(15 * 60 + 30, false), "BACK AT 15:30", "BACK AT 24 h")
T.eq(Core.backAtText(15 * 60 + 30, true), "BACK AT 3:30 PM", "BACK AT 12 h")
T.eq(Core.backAtText(-30, false), "BACK AT 23:30", "steps below midnight wrap")
T.ok(#Core.backAtText(12 * 60 + 59, true) <= Core.MAX_TEXT, "longest BACK AT fits MAX_TEXT")
do -- stepping with wrap (what the four buttons do)
    local m = 23 * 60 + 45
    m = Core.wrapMinutes(m + Core.BACK_AT_STEP_SMALL)
    T.eq(m, 0, "+15 from 23:45 wraps to 00:00")
    m = Core.wrapMinutes(m - Core.BACK_AT_STEP_SMALL)
    T.eq(m, 23 * 60 + 45, "-15 from 00:00 wraps to 23:45")
    m = Core.wrapMinutes(30 + Core.BACK_AT_STEP_LARGE * 24)
    T.eq(m, 30, "24 hours is a full turn")
    T.ok(Core.BACK_AT_STEP_SMALL == 15 and Core.BACK_AT_STEP_LARGE == 60, "step sizes")
    -- every BACK AT text normalises to itself (it can be shown and saved)
    for min = 0, 1439, 15 do
        local a, b = Core.backAtText(min, false), Core.backAtText(min, true)
        if norm(a) ~= a or norm(b) ~= b then T.ok(false, "BACK AT text survives normalise at " .. min) end
    end
    T.ok(true, "every quarter hour's BACK AT text survives normalise")
end

-- Recents -----------------------------------------------------------------------
do
    local s = Core.newState()
    Core.rememberCustom(s, "LUNCH")
    Core.rememberCustom(s, "FOCUS TIME")
    Core.rememberCustom(s, "ON HOLIDAY")
    T.ok(s.recent[1] == "ON HOLIDAY" and s.recent[2] == "FOCUS TIME" and s.recent[3] == "LUNCH", "newest first")
    Core.rememberCustom(s, "LUNCH") -- moves to the front, nothing duplicated
    T.ok(s.recent[1] == "LUNCH" and s.recent[2] == "ON HOLIDAY" and s.recent[3] == "FOCUS TIME", "repeat moves to front")
    Core.rememberCustom(s, "NEW ONE") -- the oldest drops off
    T.ok(s.recent[1] == "NEW ONE" and s.recent[3] == "ON HOLIDAY", "the oldest drops off")
    Core.rememberCustom(s, "BUSY") -- a preset has its own tile
    Core.rememberCustom(s, "")
    Core.rememberCustom(s, nil)
    T.eq(s.recent[1], "NEW ONE", "presets, empty and nil are ignored")
    local t = Core.newState()
    Core.rememberCustom(t, "A"); Core.rememberCustom(t, "B")
    T.ok(t.recent[1] == "B" and t.recent[2] == "A" and t.recent[3] == "", "fewer than three leaves empty slots")
    Core.rememberCustom(t, "A")
    T.ok(t.recent[1] == "A" and t.recent[2] == "B" and t.recent[3] == "", "moving up with an empty slot below")
end

-- Turns -------------------------------------------------------------------------
T.ok(Core.nextTurn(Core.TURN_PORTRAIT) == Core.TURN_LANDSCAPE and Core.nextTurn(Core.TURN_LANDSCAPE) == Core.TURN_PORTRAIT_FLIPPED,
    "turn steps: portrait, landscape, upside down")
T.ok(Core.nextTurn(Core.TURN_PORTRAIT_FLIPPED) == Core.TURN_LANDSCAPE_FLIPPED and Core.nextTurn(Core.TURN_LANDSCAPE_FLIPPED) == Core.TURN_PORTRAIT,
    "turn steps wrap")
T.ok(Core.turnLabel(Core.TURN_PORTRAIT) == "PORTRAIT" and Core.turnLabel(Core.TURN_LANDSCAPE) == "LANDSCAPE", "labels")
T.eq(Core.turnLabel(Core.TURN_PORTRAIT_FLIPPED), "UPSIDE DOWN", "label upside down")
T.eq(Core.turnLabel(Core.TURN_LANDSCAPE_FLIPPED), "LANDSCAPE 180", "label landscape 180")
T.ok(not Core.isLandscape(0) and Core.isLandscape(1) and not Core.isLandscape(2) and Core.isLandscape(3), "isLandscape")
T.ok(Core.stampOnLeft(1) and not Core.stampOnLeft(0) and not Core.stampOnLeft(2) and not Core.stampOnLeft(3),
    "only native landscape has the stamp on the left")
for t = 0, Core.TURN_COUNT - 1 do T.ok(#Core.turnLabel(t) <= 13, "turn label " .. t .. " fits the chip") end
T.ok(Core.turnDegrees(0) == 0 and Core.turnDegrees(1) == 90 and Core.turnDegrees(2) == 180 and Core.turnDegrees(3) == 270,
    "turnDegrees")

-- Save and load -----------------------------------------------------------------
do
    local s = Core.newState()
    s.turn = Core.TURN_LANDSCAPE
    s.current = { text = "ON CALL", dark = true, set_at = 1796205433 }
    Core.rememberCustom(s, "LUNCH")
    Core.rememberCustom(s, "BACK AT 3:30 PM")
    local saved = Core.toSaved(s)
    local back = Core.fromSaved(saved)
    T.ok(back ~= nil, "round trip loads")
    T.eq(back.turn, Core.TURN_LANDSCAPE, "round trip: turn")
    T.ok(back.current.dark and back.current.set_at == 1796205433 and back.current.text == "ON CALL", "round trip: current sign")
    T.ok(back.recent[1] == "BACK AT 3:30 PM" and back.recent[2] == "LUNCH" and back.recent[3] == "", "round trip: recents")
    T.ok(Core.fromSaved({ dark = true, set_at = 77, text = "BUSY", recent = { "LUNCH", "", "" } }).turn == Core.TURN_PORTRAIT,
        "a save with no turn loads upright (as a SIGN1 file)")

    -- Anything that is not a saved sign is refused.
    local function bad(t, name) T.ok(Core.fromSaved(t) == nil, "damaged save refused: " .. name) end
    bad(nil, "nil")
    bad("hello", "a string")
    bad({}, "empty table")
    bad({ turn = 4, dark = false, set_at = 0, text = "X" }, "turn 4")
    bad({ turn = 12, dark = false, set_at = 0, text = "X" }, "turn 12")
    bad({ turn = -1, dark = false, set_at = 0, text = "X" }, "turn -1")
    bad({ turn = 1.5, dark = false, set_at = 0, text = "X" }, "turn 1.5")
    bad({ turn = "0", dark = false, set_at = 0, text = "X" }, "turn as a string")
    bad({ turn = 0, dark = 2, set_at = 0, text = "X" }, "dark not a boolean")
    bad({ turn = 0, dark = false, set_at = "abc", text = "X" }, "set_at not a number")
    bad({ turn = 0, dark = false, set_at = -5, text = "X" }, "negative set_at")
    bad({ turn = 0, dark = false, set_at = 0 }, "no text")
    bad({ turn = 0, dark = false, set_at = 0, text = 5 }, "text not a string")

    -- A hand-edited save cannot put anything on the sign that the keyboard could not type.
    local e = Core.fromSaved({ turn = 2, dark = true, set_at = 5, text = "busy  now \xC3\xA9",
        recent = { "lunch \xE2\x82\xAC", 7, "x" } })
    T.ok(e and e.current.text == "BUSY NOW" and e.turn == Core.TURN_PORTRAIT_FLIPPED, "loaded text goes back through normalise")
    T.ok(e.recent[1] == "LUNCH" and e.recent[2] == "" and e.recent[3] == "X", "loaded recents normalised, junk emptied")
    local long = Core.fromSaved({ turn = 0, dark = false, set_at = 0, text = string.rep("a", 80) })
    T.eq(#long.current.text, Core.MAX_TEXT, "loaded text is cut to MAX_TEXT")
    -- The saved table is plain data (no functions, no cycles) that Store can write.
    local function plain(v, depth)
        if depth > 4 then return false end
        local ty = type(v)
        if ty == "table" then
            for k, x in pairs(v) do
                if not (type(k) == "string" or type(k) == "number") or not plain(x, depth + 1) then return false end
            end
            return true
        end
        return ty == "string" or ty == "number" or ty == "boolean"
    end
    T.ok(plain(saved, 0), "saved table is plain data")
end

-- Wrapping ----------------------------------------------------------------------
-- Ten pixels a character, so a width is a character count and the wrap can be checked by eye.
local function TEN(s) return #s * 10 end
local function joined(lines) return table.concat(lines, " ") end
do
    local t = "OPEN TO TALK"
    local l = Core.wrapWords(t, 200, 4, TEN)
    T.ok(#l == 1 and l[1] == "OPEN TO TALK", "one line when it fits")
    l = Core.wrapWords(t, 100, 4, TEN) -- greedy: "OPEN TO" then "TALK"
    T.ok(#l == 2 and l[1] == "OPEN TO" and l[2] == "TALK", "greedy wrap")
    l = Core.wrapBalanced(t, 100, 4, TEN) -- a tie (both splits are 7 wide): still two lines
    T.eq(#l, 2, "balanced wrap of a tie is two lines")
    local u = "A BBBB CC DDDD"
    l = Core.wrapWords(u, 100, 4, TEN) -- greedy: 9 wide, then 4
    T.ok(#l == 2 and l[1] == "A BBBB CC" and l[2] == "DDDD", "greedy: 9 and 4")
    l = Core.wrapBalanced(u, 100, 4, TEN) -- balanced: 6 and 7
    T.ok(#l == 2 and l[1] == "A BBBB" and l[2] == "CC DDDD", "balanced: 6 and 7")
    -- A word wider than a line cannot be placed, and is never broken.
    T.eq(#Core.wrapWords("SUPERCALIFRAGILISTIC", 100, 4, TEN), 0, "a word too wide: no wrap")
    T.eq(#Core.wrapWords("A SUPERCALIFRAGILISTIC", 100, 4, TEN), 0, "a too wide word after another")
    -- Too many lines for the room.
    T.eq(#Core.wrapWords("ONE TWO THREE FOUR", 40, 2, TEN), 0, "too many lines for the room")
    T.eq(#Core.wrapWords("ONE TWO THREE FOUR", 50, 4, TEN), 4, "four lines when four are allowed")
    T.eq(#Core.wrapWords("", 100, 4, TEN), 0, "empty text")
    T.eq(#Core.wrapWords("X", 100, 0, TEN), 0, "no lines allowed")
    T.eq(#Core.wrapBalanced("BUSY", 300, 4, TEN), 1, "one word is one line, however it is balanced")
    -- Every line of every wrap fits, and the lines rebuild the text.
    local long32 = "ON HOLIDAY UNTIL THE FIRST OF JU"
    T.eq(#long32, 32, "test text is 32 characters")
    local ok_fit, ok_same, ok_balance = true, true, true
    for w = 70, 330, 10 do
        local k = Core.wrapBalanced(long32, w, 8, TEN)
        if #k > 0 then
            for _i, line in ipairs(k) do if #line * 10 > w then ok_fit = false end end
            if joined(k) ~= long32 then ok_same = false end
        end
        -- Balancing never uses more lines than the greedy wrap.
        if #Core.wrapWords(long32, w, 8, TEN) ~= #k then ok_balance = false end
    end
    T.ok(ok_fit, "every balanced line fits its width")
    T.ok(ok_same, "the balanced lines rebuild the text")
    T.ok(ok_balance, "balancing never changes the line count")
end

-- Fitting: the largest size that fits ------------------------------------------
do
    local sizes = {}
    for s = 10, 200, 2 do sizes[#sizes + 1] = s end
    local function widthAt(size, str) return #str * size * 0.6 end -- 0.6 em a character
    local function inkAt(size) return math.floor(size * 0.7) end
    local W, H = 900, 900
    local size, lines, ink, pitch = Core.fit("BUSY", W, H, sizes, widthAt, inkAt)
    T.ok(size ~= nil and #lines == 1 and lines[1] == "BUSY", "BUSY is one line")
    T.ok(widthAt(size, "BUSY") <= W and inkAt(size) <= H, "BUSY fits")
    T.ok(size == 200 or widthAt(size + 2, "BUSY") > W or inkAt(size + 2) > H, "BUSY is the largest size that fits")
    T.eq(pitch, math.floor(ink * 1.25), "pitch is 1.25 cap heights")
    -- A longer text takes a smaller size and several lines; every line fits and the block fits the height.
    local text = "ON HOLIDAY UNTIL THE FIRST OF JU"
    size, lines, ink, pitch = Core.fit(text, W, H, sizes, widthAt, inkAt)
    T.ok(size ~= nil and #lines > 1, "a long text wraps")
    local widest = 0
    for _i, line in ipairs(lines) do widest = math.max(widest, widthAt(size, line)) end
    T.ok(widest <= W and ink + (#lines - 1) * pitch <= H, "wrapped lines fit the width and the block fits the height")
    -- One size larger would not fit (checked by brute force).
    local bigger = size + 2
    local fits_bigger
    if bigger <= 200 then
        local mx = math.min(8, math.floor((H - inkAt(bigger)) / math.floor(inkAt(bigger) * 1.25)) + 1)
        fits_bigger = #Core.wrapBalanced(text, W, mx, function(s) return widthAt(bigger, s) end) > 0
    end
    T.ok(not fits_bigger, "the next size up does not fit")
    -- Brute force over every size agrees with the binary search for these texts.
    for _i, txt in ipairs({ "BUSY", "MEETING", "ON CALL", "OPEN TO TALK", "AWAY", "BACK AT 12:59 PM", text, "A B C D E F G H I J K L M N O P" }) do
        local got = Core.fit(txt, W, H, sizes, widthAt, inkAt)
        local want
        for _j = #sizes, 1, -1 do
            local sz = sizes[_j]
            local ik = inkAt(sz)
            local mx = math.min(8, math.floor((H - ik) / math.floor(ik * 1.25)) + 1)
            if mx > 0 and #Core.wrapBalanced(txt, W, mx, function(s) return widthAt(sz, s) end) > 0 then want = sz break end
        end
        T.eq(got, want, "fit agrees with brute force for " .. txt)
    end
    -- A shorter room never gives a larger size.
    local a = Core.fit(text, W, 900, sizes, widthAt, inkAt)
    local b = Core.fit(text, W, 300, sizes, widthAt, inkAt)
    T.ok(b == nil or a >= b, "less height never gives a bigger size")
    -- Nothing fits: nil, not a crash.
    T.ok(Core.fit("SUPERCALIFRAGILISTIC", 20, 20, sizes, widthAt, inkAt) == nil, "nothing fits: nil")
end

-- Typed text: cut after the last whole word, not in the middle of one (KOReader shows no character counter).
do
    local t, cut = Core.fitText("on holiday until the first of june")
    T.eq(t, "ON HOLIDAY UNTIL THE FIRST OF", "fitText: cut after the last whole word")
    T.ok(cut == true, "fitText: says it cut")
    t, cut = Core.fitText("busy")
    T.ok(t == "BUSY" and cut == false, "fitText: a short text is left alone")
    t, cut = Core.fitText(string.rep("A", 40))
    T.ok(#t == Core.MAX_TEXT and cut == true, "fitText: one word longer than a sign is cut at MAX_TEXT")
    t = Core.fitText("on holiday until the first of ju")
    T.eq(t, "ON HOLIDAY UNTIL THE FIRST OF JU", "fitText: exactly 32 is kept whole")
    T.ok(Core.MAX_TEXT == 32, "fitText leaves MAX_TEXT as it was")
end

T.done()
