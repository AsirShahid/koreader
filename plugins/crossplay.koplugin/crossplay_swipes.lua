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

A tap never turns the page back when the finger went left (Asir, Dec 26: "very often (especially on portrait) I try
to swipe to move the page forward in my verta but instead I go backwards"). KOReader places a tap where the finger
lifted, and a stroke to the left lifts on the left of where it began, which is where the tap that turns back is:
the left quarter of the page. That quarter is 23 mm of the 91 mm a page is wide in portrait, and a stroke from
the middle is in it after 23 mm; in landscape it needs 31 mm. And the Verta's panel reports a quick stroke as
little as two points: its log has "tap that went -20 x 0 px in 0 ms" and "tap that went -57 x -17 px in 0 ms"
24 s apart in a minute of swiping in portrait (Dec 23 15:21). The second is a flick by the rule above; the first
was a tap, and turned back if it lifted in that quarter. So a tap that is about to turn the page back, whose
finger went 6 dp (1 mm) or more to the left and at least as far sideways as up or down, turns it forward instead.
It is decided by what the tap does, not by where it is: the page turn itself is watched while the tap is handed to
the book, so a tap on a link, on the reading menu's part of the page or on a corner is as it was, and so is every
tap that turns forward. A tap that slid to the right is left alone whatever it does: most taps turn forward, and
a rule that sent some of them back would be this complaint again. Not in a book read right to left.

Which strokes turn his pages back was not in the log: it has a line for a stroke that came close to a swipe, none
for a level swipe, none for where a stroke was and none for what it did. Every page turned back by a touch now
has one, with the stroke and where it was, so the next log says what they are:

    CrossPlay SWIPES: tap that went -17 x 0 px in 28 ms: about to turn the page back (lifted 13% across); the finger went left, so it turns forward
    CrossPlay SWIPES: tap that went 2 x 1 px in 80 ms: the page went back (lifted 9% across, 61% down)
    CrossPlay SWIPES: swipe east that went 212 x 9 px in 140 ms: the page went back (began 31% across, 55% down)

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
    AGAINST_DP = 6, -- a tap about to turn back turns forward when its finger went this far to the left (1 mm)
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

--- Whether the finger of a tap went left: env.against px or more, at least as far sideways as up or down, with a
-- touch that is the tap's own. Such a tap does not turn the page back (see the top of this file).
function Swipes.wentLeft(dx, dy, ms, env)
    if type(dx) ~= "number" or type(dy) ~= "number" or type(env) ~= "table" or type(env.against) ~= "number" then return false end
    if type(ms) ~= "number" or ms < 0 or ms > Swipes.TAP_MS then return false end
    return dx <= -env.against and -dx >= math.abs(dy)
end

--- Left is forward in this book: not one read right to left, where a swipe to the left turns back.
local function leftIsForward(ui)
    if type(ui.view) == "table" and ui.view.inverse_reading_order then return false end
    local ok, BD = pcall(require, "ui/bidi")
    if ok and type(BD) == "table" and type(BD.mirroredUILayout) == "function" and BD.mirroredUILayout() then return false end
    return true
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
        against = Screen:scaleByDPI(Swipes.AGAINST_DP),
        pan = detector and detector.PAN_THRESHOLD or Screen:scaleByDPI(35),
        pages = (ui.rolling and ui.view and ui.view.view_mode ~= "scroll") and true or false,
        w = type(Screen.getWidth) == "function" and Screen:getWidth() or 0,
        h = type(Screen.getHeight) == "function" and Screen:getHeight() or 0,
    }
end

local function percent(v, of)
    if type(v) ~= "number" or type(of) ~= "number" or of <= 0 then return 0 end
    return math.floor(100 * v / of + 0.5)
end

--- Looks at a gesture on its way to the open book `ui` and, when it is a stroke across the page that KOReader read
-- as something else, turns it into the swipe it was (in place). Returns why ("flick", "slant", "slow") or nil.
-- A finished stroke is kept in `stroke` for the moment the book deals with it (the page turn and Swipes.settle).
function Swipes.adjust(ui, ges)
    if type(ges) ~= "table" or type(ges.ges) ~= "string" then return nil end
    local st = ui._crossplay_swipes
    if not st then return nil end
    st.stroke = nil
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
    local swiped = kind == "swipe" or kind == "multiswipe"
    local named = kind .. (swiped and (" " .. tostring(ges.multiswipe_directions or ges.direction)) or "")
    -- (a swipe is where it began, a tap and a pan where they lifted)
    local stroke = { what = named, verb = swiped and "began" or "lifted", across = percent(ges.pos and ges.pos.x, e.w),
        down = percent(ges.pos and ges.pos.y, e.h), second = (open and open.multi) and true or false }
    st.stroke = stroke
    local sx, sy, ex, ey, ms
    if swiped then
        if not (ges.pos and ges.end_pos) then return nil end
        sx, sy, ex, ey = ges.pos.x, ges.pos.y, ges.end_pos.x, ges.end_pos.y
        if open and open.multi then return nil end
    else
        if not (open and ges.pos) or open.multi or open.held then return nil end
        sx, sy, ex, ey = open.x, open.y, ges.pos.x, ges.pos.y
    end
    if open and ges.time and open.time then ms = time.to_ms(ges.time - open.time) end
    local dx, dy = ex - sx, ey - sy
    local what = string.format("%s that went %d x %d px in %s ms", named, dx, dy, ms and string.format("%d", ms) or "?")
    stroke.what = what
    local way, why = Swipes.classify(kind, dx, dy, ms, e, ges.direction)
    if not way then
        if kind == "tap" and Swipes.wentLeft(dx, dy, ms, e) and leftIsForward(ui) then
            -- Its finger went left: it will not turn the page back. Its line comes when the book has dealt with it.
            stroke.left = true
            return nil
        end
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

--- A page turn the book makes while a stroke is handed to it. `diff` is what KOReader asked for (pages or
-- screens, below zero for back). Returns what to turn by: the other way for a tap whose finger went left.
function Swipes.turning(ui, diff)
    local st = ui._crossplay_swipes
    local g = st and st.dispatch
    if not g or type(diff) ~= "number" then return diff end
    if diff < 0 and g.left then
        g.flipped = true
        diff = -diff
    end
    g.turn = (g.turn or 0) + diff
    return diff
end

--- The book has dealt with a stroke: the line for a tap that was kept from turning back, and for any stroke that
-- turned the page back.
function Swipes.settle(ui, g)
    if type(g) ~= "table" then return end
    if g.flipped then
        local st = ui._crossplay_swipes
        if st and st.count then st.count.left = (st.count.left or 0) + 1 end
        note("CrossPlay SWIPES: %s: about to turn the page back (lifted %d%% across); the finger went left, so it turns forward",
            g.what, g.across)
    elseif g.turn and g.turn < 0 then
        note("CrossPlay SWIPES: %s: the page went back (%s %d%% across, %d%% down%s)", g.what, g.verb, g.across, g.down,
            g.second and ", a second finger was down" or "")
    elseif g.left then
        note("CrossPlay SWIPES: %s: left as it was", g.what)
    end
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
    local st = ui._crossplay_swipes
    -- The book's own gesture entry: the stroke is looked at, then goes where it always went. The entry it goes to
    -- is looked up each time, because KOReader swaps that one when touch input is switched off.
    ui.onGesture = function(self, ges)
        local ok, err = pcall(Swipes.adjust, self, ges)
        if not ok then
            st.stroke = nil
            if not Swipes.failed then
                Swipes.failed = true
                logger.warn("CrossPlay SWIPES: a stroke could not be looked at, it goes on as KOReader read it:", err)
            end
        end
        local class = getmetatable(self)
        class = class and class.__index
        if type(class) ~= "table" or type(class.onGesture) ~= "function" then
            class = require("ui/widget/container/inputcontainer")
        end
        local stroke = st.stroke
        st.stroke = nil
        if not stroke then return class.onGesture(self, ges) end
        -- While the book deals with a finished stroke, the page turn it makes can see which stroke it was. That ends
        -- with the call, also when the call fails (the failure goes on up, as it would have).
        st.dispatch = stroke
        local done, res = xpcall(class.onGesture, debug.traceback, self, ges)
        st.dispatch = nil
        if not done then error(res, 0) end
        pcall(Swipes.settle, self, stroke)
        return res
    end
    -- The page turn itself, only while a stroke is being dealt with: a tap whose finger went left does not turn
    -- back, and a page a touch turned back gets its line. The buttons and everything else never come by here.
    local watched = false
    for _i, name in ipairs({ "rolling", "paging" }) do
        local mod = ui[name]
        if type(mod) == "table" and type(mod.onGotoViewRel) == "function" then
            local own = mod.onGotoViewRel
            mod.onGotoViewRel = function(self, diff, ...)
                if st.dispatch then
                    local okt, turn = pcall(Swipes.turning, ui, diff)
                    if okt and type(turn) == "number" then diff = turn end
                end
                return own(self, diff, ...)
            end
            watched = true
        end
    end
    if not watched then
        logger.warn("CrossPlay SWIPES: the book has no page turn to watch here; a tap whose finger went left is as KOReader reads it")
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
        help_text = _("In a book, a quick short flick across the page counts as a swipe (KOReader takes it for a tap, which opens the reading menu or turns the page by where it landed), and so do a swipe that slants and one made slowly. A tap that would turn the page back turns it forward when the finger slid to the left. A swipe to the right that goes back to an earlier place says which page it went to. Off: every stroke as KOReader reads it."),
        sorting_hint = "taps_and_gestures",
        checked_func = Swipes.enabled,
        callback = function()
            G_reader_settings:saveSetting(Swipes.SETTING, not Swipes.enabled())
        end,
    }
end

return Swipes
