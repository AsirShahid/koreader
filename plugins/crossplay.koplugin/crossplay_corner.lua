--[[--
Bottom-right corner shortcuts in a book (crossplay_corner.lua).

The status bar's own tap, which cycles its content, covers the whole width, and
the stock gesture corner is only an eighth of the screen, so aiming at "the
bottom right" often lands on the bar and cycles it instead (Asir, Dec 13: "bottom
right just leads to going through the bottom bar, like cycling"). This feature
owns two targets instead:

  * the bottom-right corner, a little larger than stock, and
  * the right third of the status bar.

One tap opens the rotation menu at the touch point: 90 degrees
counter-clockwise, Invert rotation (180 degrees) and 90 degrees clockwise. Two
taps within 0.4 s turn night mode on or off.

The first tap waits 0.4 s for a second one, so the menu appears after that. Only
this corner waits: KOReader's own double tap, which delays every tap and needs
it enabled globally, is left off, and the rest of the status bar still cycles.

Switch: Tools > CrossPlay > Corner shortcuts in a book.
]]

local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")

local Corner = {}

Corner.DOUBLE_TAP_MS = 400

-- The three rotation actions, in the order the menu shows them (the same
-- table the Gestures plugin saves for a three-action QuickMenu).
local ROTATION = {
    iterate_rotation_ccw = true,
    invert_rotation = true,
    iterate_rotation = true,
    settings = {
        anchor_quickmenu = true,
        show_as_quickmenu = true,
        order = { "iterate_rotation_ccw", "invert_rotation", "iterate_rotation" },
    },
}

-- Ratios of the upright screen, so they follow a rotation (KOReader recomputes
-- registered zones on resize and translates touches back to upright).
local FOOTER_ZONE = {
    id = "crossplay_corner_footer",
    ratio_x = 0.68, ratio_y = 0.90, ratio_w = 0.32, ratio_h = 0.10,
}
local CORNER_ZONE = {
    id = "crossplay_corner_actions",
    ratio_x = 0.84, ratio_y = 0.84, ratio_w = 0.16, ratio_h = 0.16,
}

--- One tap: show the rotation menu where the finger is.
local function showRotation(ges)
    -- Dispatcher is normally initialised by the Gestures plugin; be safe if it
    -- is disabled.
    Dispatcher:init()
    Dispatcher:execute(ROTATION, { gesture = ges, qm_anchor = ges.end_pos or ges.pos })
end

--- Drop a pending first tap (book closed, reader slept, feature turned off).
function Corner.cancel()
    if Corner.pending then
        UIManager:unschedule(Corner.pending.fire)
        Corner.pending = nil
    end
end

--- A tap in either target. The first waits DOUBLE_TAP_MS for a second one; a
--- second within that time is night mode, and the first tap's menu never opens.
function Corner.onTap(ges)
    local now = time.now()
    local pending = Corner.pending
    if pending then
        if time.to_ms(now - pending.at) <= Corner.DOUBLE_TAP_MS then
            Corner.cancel()
            local on = not G_reader_settings:isTrue("night_mode")
            UIManager:sendEvent(Event:new("ToggleNightMode"))
            logger.info("CrossPlay CORNER two taps: night mode " .. (on and "on" or "off"))
            return true
        end
        -- Too late to be a double tap (the menu normally covers the corner by
        -- now): let the first tap through, then treat this one as a new first.
        Corner.cancel()
        pending.fire()
    end
    local fire = function()
        Corner.pending = nil
        showRotation(ges)
    end
    Corner.pending = { at = now, fire = fire }
    UIManager:scheduleIn(Corner.DOUBLE_TAP_MS / 1000, fire)
    return true
end

--- Register both targets on a reader UI (once; re-opening a book makes a new UI).
function Corner.install(ui)
    if not ui or ui._crossplay_corner_installed then return end
    ui._crossplay_corner_installed = true
    local zones = ui._zones or {}
    local footer_overrides = {}
    if zones.readerfooter_tap then footer_overrides[1] = "readerfooter_tap" end
    -- The corner wins where the two targets overlap, and over the stock corner
    -- and the page-turn zones it now covers.
    local corner_overrides = { FOOTER_ZONE.id }
    for _, id in ipairs({ "readerfooter_tap", "tap_right_bottom_corner", "tap_forward", "tap_backward" }) do
        if zones[id] then corner_overrides[#corner_overrides + 1] = id end
    end
    ui:registerTouchZones({
        {
            id = FOOTER_ZONE.id,
            ges = "tap",
            screen_zone = {
                ratio_x = FOOTER_ZONE.ratio_x, ratio_y = FOOTER_ZONE.ratio_y,
                ratio_w = FOOTER_ZONE.ratio_w, ratio_h = FOOTER_ZONE.ratio_h,
            },
            overrides = footer_overrides,
            handler = Corner.onTap,
        },
        {
            id = CORNER_ZONE.id,
            ges = "tap",
            screen_zone = {
                ratio_x = CORNER_ZONE.ratio_x, ratio_y = CORNER_ZONE.ratio_y,
                ratio_w = CORNER_ZONE.ratio_w, ratio_h = CORNER_ZONE.ratio_h,
            },
            overrides = corner_overrides,
            handler = Corner.onTap,
        },
    })
    logger.info("CrossPlay CORNER bottom right: one tap rotation menu, two taps night mode (over the status bar)")
end

--- Remove the targets (the switch was turned off).
function Corner.remove(ui)
    if not ui or not ui._crossplay_corner_installed then return end
    Corner.cancel()
    ui._crossplay_corner_installed = nil
    ui:unRegisterTouchZones({ { id = CORNER_ZONE.id }, { id = FOOTER_ZONE.id } })
    logger.info("CrossPlay CORNER off")
end

return Corner
