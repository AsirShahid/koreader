--[[--
A stroke across the page turns the page (Asir, Dec 19: "I feel like swiping back and forth to switch pages doesn't
actually work the way it should. Am I seeing things? ... I think sometimes swipes register at taps by mistake").

He was not seeing things. To KOReader a finger that travels less than 35 dp (66 px, 5.6 mm on the Verta) before it
lifts has tapped, wherever it went. A quick short flick is such a tap, and a tap does what its place on the page
says, not what the finger did: in the middle of the page and along its top it opens Kinda's reading menu, on the
left quarter it turns back, on the rest it turns forward. So a short flick to the right, meant as "previous
page", turned to the next page from most of the screen, and a short flick to the left on the left quarter
turned back. Two more strokes that are plainly a swipe to the reader did
nothing at all: one slanting 30 degrees or more off level (KOReader calls it diagonal, and the book has nothing on
a diagonal but a screen refresh for a short one), and one that takes longer than 0.9 s from touch to lift (a pan,
which a book in pages ignores).

Here, on the open book and only while the page itself is on top (never over a menu, a list, a dialog or the
keyboard), a one-finger stroke that ends as one of those three is passed on as the swipe it was:

  flick   a tap whose finger went 19 dp (3 mm) or more sideways, at least twice as far sideways as up or down
  slant   a swipe KOReader read as diagonal that is no more than 40 degrees off level
  slow    a pan released within 2.5 s that went KOReader's own swipe length sideways, no more than 40 degrees off
          level (a book shown in pages only: in a scrolled book and in a PDF a pan moves the page)

Everything else is left as KOReader read it: a tap that slid less, an up or down stroke, a diagonal near 45
degrees, a hold, anything with two fingers, a stroke that doubles back (KOReader's two-direction gestures).
Nothing changes for swipes KOReader already reads as swipes, and KOReader's "With swipes" switch for page turns
is respected.

The other thing a swipe to the right does is go back: with "Swipe to go back" on (a CrossPlay reading default
since Dec 17, at his request) it returns to the place a link, the contents, a bookmark or a search was opened
from, however many pages were read since. KOReader does that without a word, so a swipe meant as "previous page"
that lands forty pages away looks broken. It now says where it went: "Back to page N from page M."

The reader has no record of a finger's path, only its gestures: where it touched (KOReader's "touch") and where
and as what it ended. That is all this uses. What it did goes to the log, a line a stroke, and so does a stroke
that came close and was left alone, so the lengths above can be set by what the Verta's panel really reports:

    CrossPlay SWIPES: tap that went 48 x 4 px in 30 ms: taken as a swipe east (flick)
    CrossPlay SWIPES: tap that went 22 x 5 px in 40 ms: left as it was

Switch: Settings > Taps and gestures > "Short, slanted and slow swipes turn the page" (on). KOReader's files are
untouched: this sits on the open book's own gesture entry and on its link module's swipe.
]]
local Geom = require("ui/geometry")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")
local T = require("ffi/util").template

local Swipes = {
    SETTING = "crossplay_swipes", -- nil or true: on; false: every stroke as KOReader reads it
    FLICK_DP = 19, -- a tap that went this far sideways is a swipe (KOReader's own length is 35)
    FLICK_RATIO = 2, -- ... when that is at least this many times what it went up or down
    LEVEL = 0.84, -- tan(40 degrees): how far off level a slanted or slow stroke may be
    TAP_MS = 1500, -- a touch older than this does not belong to the tap that follows it
    SLOW_MS = 2500, -- a pan released later than this is not a swipe
    NEAR_DP = 6, -- a stroke left alone is logged when it went at least this far
    LOG_LINES = 300, -- lines a start of KOReader
    logged = 0,
}

function Swipes.enabled()
    return G_reader_settings:nilOrTrue(Swipes.SETTING)
end

local function diagonal(direction)
    if type(direction) ~= "string" then return false end
    return (direction:find("north", 1, true) or direction:find("south", 1, true)) ~= nil
        and (direction:find("east", 1, true) or direction:find("west", 1, true)) ~= nil
end

--- What a finished one-finger stroke on the page was.
-- kind: "tap", "swipe" or "pan_release", as KOReader read it; dx, dy: where it lifted minus where it touched, px;
-- ms: from touch to lift; env: { flick = px, pan = px, pages = true when a pan does nothing in this book };
-- direction: KOReader's, for a swipe.
-- Returns the way it went ("west" or "east") and why ("flick", "slant", "slow"), or nil: leave it as it is.
function Swipes.classify(kind, dx, dy, ms, env, direction)
    if type(dx) ~= "number" or type(dy) ~= "number" or type(env) ~= "table" then return nil end
    local ax, ay = math.abs(dx), math.abs(dy)
    if ax == 0 then return nil end
    local way = dx < 0 and "west" or "east"
    if kind == "tap" then
        if type(ms) == "number" and ms >= 0 and ms <= Swipes.TAP_MS and ax >= env.flick and ax >= Swipes.FLICK_RATIO * ay then
            return way, "flick"
        end
    elseif kind == "swipe" then
        if diagonal(direction) and ay <= Swipes.LEVEL * ax then return way, "slant" end
    elseif kind == "pan_release" then
        if env.pages and type(ms) == "number" and ms >= 0 and ms <= Swipes.SLOW_MS and ax >= env.pan
            and ay <= Swipes.LEVEL * ax then
            return way, "slow"
        end
    end
    return nil
end

-- Gestures that go on (the finger is still down); every other one ends its stroke.
local GOES_ON = { touch = true, pan = true, hold = true, hold_pan = true, two_finger_pan = true,
    two_finger_hold_pan = true, inward_pan = true, outward_pan = true }
local function twoFingers(kind)
    return kind:find("^two_finger") ~= nil or kind == "pinch" or kind == "spread" or kind == "rotate"
        or kind == "inward_pan" or kind == "outward_pan"
end

local function note(...)
    if Swipes.logged > Swipes.LOG_LINES then return end
    Swipes.logged = Swipes.logged + 1
    if Swipes.logged > Swipes.LOG_LINES then
        logger.info("CrossPlay SWIPES: no more of these lines until KOReader starts again")
        return
    end
    logger.info(string.format(...))
end

local function env(ui)
    local Device = require("device")
    local Screen = Device.screen
    local detector = Device.input and Device.input.gesture_detector
    return {
        flick = Screen:scaleByDPI(Swipes.FLICK_DP),
        near = Screen:scaleByDPI(Swipes.NEAR_DP),
        pan = detector and detector.PAN_THRESHOLD or Screen:scaleByDPI(35),
        pages = (ui.rolling and ui.view and ui.view.view_mode ~= "scroll") and true or false,
    }
end

--- Looks at a gesture on its way to the open book `ui` and, when it is a stroke across the page that KOReader read
-- as something else, turns it into the swipe it was (in place). Returns why ("flick", "slant", "slow") or nil.
function Swipes.adjust(ui, ges)
    if type(ges) ~= "table" or type(ges.ges) ~= "string" then return nil end
    local st = ui._crossplay_swipes
    if not st then return nil end
    local kind = ges.ges
    local open = st.open
    if kind == "touch" then
        -- A second finger while the first is down. A stroke whose end never came here (a hold that opened a
        -- window, which then got the lift) is forgotten: at once when it was a hold, else after a while.
        if open and not open.held and ges.time and open.time and time.to_ms(ges.time - open.time) < 5000 then
            open.multi = true
        elseif ges.pos then
            st.open = { x = ges.pos.x, y = ges.pos.y, time = ges.time }
        end
        return nil
    end
    if open and twoFingers(kind) then open.multi = true end
    if GOES_ON[kind] then
        if open and kind == "hold" then open.held = true end
        return nil
    end
    st.open = nil -- (the stroke is over, whatever it was)
    if not Swipes.enabled() then return nil end
    if not G_reader_settings:nilOrFalse("page_turns_disable_swipe") then return nil end
    if kind ~= "tap" and kind ~= "swipe" and kind ~= "pan_release" and kind ~= "multiswipe" then return nil end
    local e = env(ui)
    local sx, sy, ex, ey, ms
    if kind == "swipe" or kind == "multiswipe" then
        if not (ges.pos and ges.end_pos) then return nil end
        sx, sy, ex, ey = ges.pos.x, ges.pos.y, ges.end_pos.x, ges.end_pos.y
        if open and open.multi then return nil end
    else
        if not (open and ges.pos) or open.multi or open.held then return nil end
        sx, sy, ex, ey = open.x, open.y, ges.pos.x, ges.pos.y
    end
    if open and ges.time and open.time then ms = time.to_ms(ges.time - open.time) end
    local dx, dy = ex - sx, ey - sy
    local what = string.format("%s%s that went %d x %d px in %s ms", kind,
        (kind == "swipe" or kind == "multiswipe") and (" " .. tostring(ges.multiswipe_directions or ges.direction)) or "",
        dx, dy, ms and string.format("%d", ms) or "?")
    local way, why = Swipes.classify(kind, dx, dy, ms, e, ges.direction)
    if not way then
        -- A plain swipe east or west is not worth a line; a stroke that came close to one is.
        local level = kind == "swipe" and not diagonal(ges.direction)
        if not level and math.max(math.abs(dx), math.abs(dy)) >= e.near then
            note("CrossPlay SWIPES: %s: left as it was", what)
        end
        return nil
    end
    ges.ges = "swipe"
    ges.direction = way
    ges.distance = math.sqrt(dx * dx + dy * dy)
    -- (as KOReader's own swipes: the place it began is its position, the place it lifted comes with it)
    ges.pos = Geom:new{ x = sx, y = sy, w = 0, h = 0 }
    ges.end_pos = Geom:new{ x = ex, y = ey, w = 0, h = 0 }
    ges.multiswipe_directions = nil
    ges.crossplay_swipe = why
    st.count[why] = (st.count[why] or 0) + 1
    note("CrossPlay SWIPES: %s: taken as a swipe %s (%s)", what, way, why)
    return why
end

local function pageLabel(ui)
    local ok, here = pcall(function() return require("crossplay_place").here(ui) end)
    if ok and type(here) == "table" then return here.label, here.page end
    local page = ui:getCurrentPage()
    return page, page
end

--- Puts this on the open book. Returns true when it did.
function Swipes.install(ui)
    if not ui or ui._crossplay_swipes then return false end
    if type(ui.onGesture) ~= "function" or not ui.document then
        logger.warn("CrossPlay SWIPES: the open book takes no gestures here; left as it is")
        return false
    end
    ui._crossplay_swipes = { count = {} }
    -- The book's own gesture entry: the stroke is looked at, then goes where it always went. The entry it goes to
    -- is looked up each time, because KOReader swaps that one when touch input is switched off.
    ui.onGesture = function(self, ges)
        local ok, err = pcall(Swipes.adjust, self, ges)
        if not ok and not Swipes.failed then
            Swipes.failed = true
            logger.warn("CrossPlay SWIPES: a stroke could not be looked at, it goes on as KOReader read it:", err)
        end
        local class = getmetatable(self)
        class = class and class.__index
        if type(class) ~= "table" or type(class.onGesture) ~= "function" then
            class = require("ui/widget/container/inputcontainer")
        end
        return class.onGesture(self, ges)
    end
    -- A swipe to the right that goes back says where it went.
    local link = ui.link
    if link and type(link.onSwipe) == "function" and link.location_stack then
        local own = link.onSwipe
        link.onSwipe = function(self, arg, ges)
            local had = self.location_stack and #self.location_stack or 0
            local from = had > 0 and Swipes.enabled() and pageLabel(ui) or nil
            local res = own(self, arg, ges)
            if from ~= nil and res and self.location_stack and #self.location_stack < had then
                local okl, to = pcall(pageLabel, ui)
                if okl and to ~= nil and tostring(to) ~= tostring(from) then
                    UIManager:show(Notification:new{ text = T(_("Back to page %1 from page %2."), to, from), timeout = 4 })
                    note("CrossPlay SWIPES: a swipe went back in the location history, and said so")
                end
            end
            return res
        end
    else
        logger.warn("CrossPlay SWIPES: the book's link module has no swipe here; going back stays silent")
    end
    return true
end

--- The row for Settings > Taps and gestures.
function Swipes.menuRow()
    return {
        text = _("Short, slanted and slow swipes turn the page"),
        help_text = _("In a book, a quick short flick across the page counts as a swipe (KOReader takes it for a tap, which opens the reading menu or turns the page by where it landed), and so do a swipe that slants and one made slowly. A swipe to the right that goes back to an earlier place says which page it went to. Off: every stroke as KOReader reads it."),
        sorting_hint = "taps_and_gestures",
        checked_func = Swipes.enabled,
        callback = function()
            G_reader_settings:saveSetting(Swipes.SETTING, not Swipes.enabled())
        end,
    }
end

return Swipes
