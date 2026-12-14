--[[--
Sign logic, pure Lua (no KOReader requires). Port of CrossPlay's SignCore.h (v1.16.3).

A sign is one short text shown full-screen. Nothing here ticks, redraws or wakes anything: the e-ink panel
holds the picture while the reader sleeps.

Text: printable ASCII only, upper-cased, spaces collapsed, trimmed, cut to MAX_TEXT.
State: { turn = 0..3, current = { text, dark, set_at }, recent = { "", "", "" } } (recents newest first,
custom texts only). set_at is epoch seconds, 0 when the clock was not trusted.
]]

local Core = {}

Core.MAX_TEXT = 32
Core.RECENTS = 3

-- The tiles on the menu, in order. BACK AT and CUSTOM are tiles of their own (they build their text).
Core.PRESETS = {
    { text = "BUSY", dark = true },
    { text = "MEETING", dark = true },
    { text = "ON CALL", dark = true },
    { text = "OPEN TO TALK", dark = false },
    { text = "AWAY", dark = false },
}
Core.PRESET_COUNT = #Core.PRESETS

-- Text -------------------------------------------------------------------------

function Core.allowedByte(b) return b >= 0x20 and b <= 0x7E end

--- `input` as a sign's text: printable ASCII only (anything else, UTF-8 included, is dropped), upper-cased,
-- runs of spaces collapsed, trimmed, cut to MAX_TEXT without a trailing space.
function Core.normalise(input)
    if type(input) ~= "string" then return "" end
    local out, n = {}, 0
    local pending_space = false
    for i = 1, #input do
        if n >= Core.MAX_TEXT then break end
        local b = input:byte(i)
        if Core.allowedByte(b) then
            if b == 0x20 then
                pending_space = n > 0 -- never a leading space
            else
                if pending_space then
                    if n + 1 >= Core.MAX_TEXT then break end -- no room for the space and a letter after it
                    n = n + 1
                    out[n] = " "
                    pending_space = false
                end
                n = n + 1
                out[n] = string.char(b >= 0x61 and b <= 0x7A and b - 32 or b)
            end
        end
    end
    return table.concat(out)
end

--- Index (1-based) of the preset whose text is `text`, or nil.
function Core.presetIndex(text)
    for i, p in ipairs(Core.PRESETS) do
        if p.text == text then return i end
    end
    return nil
end

-- Clock text -------------------------------------------------------------------

--- "15:30", or "3:30 PM" in 12-hour form. Hour 0..23, minute 0..59.
function Core.formatTime(hour, minute, twelve_hour)
    if not twelve_hour then return string.format("%02d:%02d", hour, minute) end
    local h12 = hour % 12 == 0 and 12 or hour % 12
    return string.format("%d:%02d %s", h12, minute, hour < 12 and "AM" or "PM")
end

--- The stamp in the sign's corner: when it was put up.
function Core.formatStamp(hour, minute, twelve_hour)
    return "SET " .. Core.formatTime(hour, minute, twelve_hour)
end

-- The earliest instant that can be now (UTC midnight, 9 Dec 2026: the day before CrossPlay 1.16.3 was built).
-- A device clock that was never set reads earlier than this; nothing is stamped then and BACK AT starts at noon.
Core.CLOCK_FLOOR = 1796774400

function Core.clockTrusted(epoch)
    return type(epoch) == "number" and epoch >= Core.CLOCK_FLOOR
end

-- Turning the sign -------------------------------------------------------------

-- How the sign page is turned. The menu always stays upright; only the sign follows this.
Core.TURN_COUNT = 4
Core.TURN_PORTRAIT = 0
Core.TURN_LANDSCAPE = 1 -- the sign's top towards the device's right edge (device turned to the left to read it)
Core.TURN_PORTRAIT_FLIPPED = 2
Core.TURN_LANDSCAPE_FLIPPED = 3

function Core.nextTurn(turn) return (turn + 1) % Core.TURN_COUNT end

function Core.turnLabel(turn)
    if turn == Core.TURN_LANDSCAPE then return "LANDSCAPE" end
    if turn == Core.TURN_PORTRAIT_FLIPPED then return "UPSIDE DOWN" end
    if turn == Core.TURN_LANDSCAPE_FLIPPED then return "LANDSCAPE 180" end
    return "PORTRAIT"
end

function Core.isLandscape(turn)
    return turn == Core.TURN_LANDSCAPE or turn == Core.TURN_LANDSCAPE_FLIPPED
end

--- Degrees clockwise that the upright sign picture is rotated by to give the screen picture.
function Core.turnDegrees(turn)
    if turn == Core.TURN_LANDSCAPE then return 90 end
    if turn == Core.TURN_PORTRAIT_FLIPPED then return 180 end
    if turn == Core.TURN_LANDSCAPE_FLIPPED then return 270 end
    return 0
end

--- CrossPlay's Quick Resume sleep screen draws a small moon at the device's bottom-left corner as held in
-- portrait. In native landscape that corner is the bottom-right of the sign, so the stamp moves to the
-- bottom-left there; in the other three turns it is somewhere the stamp is not.
function Core.stampOnLeft(turn) return turn == Core.TURN_LANDSCAPE end

-- BACK AT ----------------------------------------------------------------------

Core.MINUTES_PER_DAY = 24 * 60
Core.BACK_AT_STEP_SMALL = 15
Core.BACK_AT_STEP_LARGE = 60

--- Minutes since midnight, wrapped into one day (negative steps wrap too).
function Core.wrapMinutes(minutes)
    return ((minutes % Core.MINUTES_PER_DAY) + Core.MINUTES_PER_DAY) % Core.MINUTES_PER_DAY
end

--- Where the stepper starts: the next quarter hour at least a quarter hour away, so it is never in the past
-- or "now". With no trusted clock it starts at noon.
function Core.defaultBackAt(clock_known, hour, minute)
    if not clock_known then return 12 * 60 end
    local step = Core.BACK_AT_STEP_SMALL
    local ahead = hour * 60 + minute + step
    return Core.wrapMinutes(math.floor((ahead + step - 1) / step) * step)
end

--- "BACK AT 15:30". May run to 16 characters, well inside MAX_TEXT.
function Core.backAtText(minutes, twelve_hour)
    local m = Core.wrapMinutes(minutes)
    return "BACK AT " .. Core.formatTime(math.floor(m / 60), m % 60, twelve_hour)
end

-- What is saved ----------------------------------------------------------------

function Core.newState()
    return {
        turn = Core.TURN_PORTRAIT,
        current = { text = "", dark = false, set_at = 0 },
        recent = { "", "", "" },
    }
end

--- Puts `text` first in the recents: a custom text only (a preset has its own tile), no duplicates, the
-- oldest drops off. Empty text is ignored.
function Core.rememberCustom(state, text)
    if type(text) ~= "string" or text == "" or Core.presetIndex(text) then return end
    local at = Core.RECENTS -- where it is now, or the slot to drop
    for i = 1, Core.RECENTS do
        if state.recent[i] == text then at = i break end
    end
    for i = at, 2, -1 do state.recent[i] = state.recent[i - 1] end
    state.recent[1] = text
end

--- The state as a plain table for shelf/lib/store.lua.
function Core.toSaved(state)
    return {
        turn = state.turn,
        dark = state.current.dark and true or false,
        set_at = state.current.set_at or 0,
        text = state.current.text,
        recent = { state.recent[1], state.recent[2], state.recent[3] },
    }
end

--- A state from what was saved, or nil for anything that is not a saved sign (a damaged file). Texts go back
-- through normalise(), so a hand-edited file cannot put anything on the sign that the keyboard could not type.
function Core.fromSaved(t)
    if type(t) ~= "table" then return nil end
    local turn = t.turn
    if turn == nil then turn = Core.TURN_PORTRAIT end
    if type(turn) ~= "number" or turn % 1 ~= 0 or turn < 0 or turn >= Core.TURN_COUNT then return nil end
    if type(t.dark) ~= "boolean" then return nil end
    local set_at = t.set_at
    if type(set_at) ~= "number" or set_at < 0 then return nil end
    if type(t.text) ~= "string" then return nil end
    local recent = type(t.recent) == "table" and t.recent or {}
    local state = Core.newState()
    state.turn = turn
    state.current.dark = t.dark
    state.current.set_at = math.floor(set_at)
    state.current.text = Core.normalise(t.text)
    for i = 1, Core.RECENTS do
        state.recent[i] = type(recent[i]) == "string" and Core.normalise(recent[i]) or ""
    end
    return state
end

-- Fitting text to the sign -----------------------------------------------------

--- Typed text for a sign (KOReader's keyboard shows no 32-character counter, unlike CrossPlay's): normalised as
-- normalise() does, but a text too long is cut after the last whole word that fits, not in the middle of one
-- ("...FIRST OF JULY" became "...FIRST OF JU"). A single word longer than a sign is cut at MAX_TEXT.
-- Returns the text and whether anything was left out.
function Core.fitText(input)
    local limit = Core.MAX_TEXT
    Core.MAX_TEXT = 4096
    local ok, full = pcall(Core.normalise, input)
    Core.MAX_TEXT = limit
    if not ok then error(full, 0) end
    if #full <= limit then return full, false end
    local cut = full:sub(1, limit + 1):match("^(.*) ")
    if not cut or cut == "" then cut = full:sub(1, limit) end
    return cut, true
end

--- Greedy word wrap of `text` (single-spaced, as normalise() leaves it) into lines no wider than `max_width`
-- as `width(str)` measures them. Returns the lines (strings), or an empty table when a single word is wider
-- than a line or more than `max_lines` would be needed. Never breaks a word.
function Core.wrapWords(text, max_width, max_lines, width)
    local lines = {}
    if text == nil or text == "" or max_lines <= 0 then return lines end
    local cur
    for word in text:gmatch("[^ ]+") do
        if not cur then
            if width(word) > max_width then return {} end
            cur = word
        elseif width(cur .. " " .. word) <= max_width then
            cur = cur .. " " .. word
        else
            if #lines >= max_lines then return {} end
            lines[#lines + 1] = cur
            if width(word) > max_width then return {} end
            cur = word
        end
    end
    if cur then
        if #lines >= max_lines then return {} end
        lines[#lines + 1] = cur
    end
    return lines
end

--- wrapWords() at the narrowest width that still gives the same number of lines, so the lines come out
-- balanced ("OPEN / TO TALK" rather than "OPEN TO / TALK") instead of one long and one short.
function Core.wrapBalanced(text, max_width, max_lines, width)
    local lines = Core.wrapWords(text, max_width, max_lines, width)
    local count = #lines
    if count <= 1 then return lines end
    local lo, hi = 1, max_width -- hi always wraps to `count` or fewer; lo may not
    while lo < hi do
        local mid = lo + math.floor((hi - lo) / 2)
        local probe = Core.wrapWords(text, mid, count, width)
        if #probe ~= 0 and #probe <= count then hi = mid else lo = mid + 1 end
    end
    return Core.wrapWords(text, hi, count, width)
end

Core.MAX_LINES = 8
Core.LINE_PITCH = 1.25 -- distance between baselines, in cap heights

--- The largest of `sizes` (ascending) at which `text` wraps into lines that fit `width` x `height`.
--  widthAt(size, str) -> pixel width; inkAt(size) -> cap height in pixels. A line's pitch is 1.25 cap heights.
--  Returns size, lines, ink, pitch, or nil when not even the smallest size fits. Fit only gets harder as the
-- size grows, so this binary-searches (a measurement is a font render, and the Verta is slow).
function Core.fit(text, width, height, sizes, widthAt, inkAt)
    local function try(size)
        local ink = inkAt(size)
        local pitch = math.floor(ink * Core.LINE_PITCH)
        local max_lines = math.floor((height - ink) / pitch) + 1
        if max_lines <= 0 then return nil end
        if max_lines > Core.MAX_LINES then max_lines = Core.MAX_LINES end
        local lines = Core.wrapBalanced(text, width, max_lines, function(s) return widthAt(size, s) end)
        if #lines == 0 then return nil end
        return lines, ink, pitch
    end
    local lo, hi, best = 1, #sizes, nil
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local lines, ink, pitch = try(sizes[mid])
        if lines then
            best = { sizes[mid], lines, ink, pitch }
            lo = mid + 1
        else
            hi = mid - 1
        end
    end
    if not best then return nil end
    return best[1], best[2], best[3], best[4]
end

return Core
