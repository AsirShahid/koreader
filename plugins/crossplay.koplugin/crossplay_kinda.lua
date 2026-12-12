--[[--
Fixes for Kinda's control centre (the panel a swipe down from the top opens, with Wi-Fi, dark mode, rotate and a
brightness slider).

The front light came on by itself whenever the panel was opened by swiping down in a book, even with the light off
(Asir, Dec 12: "if I'm reading and I open the kinda top menu, the light automatically turns on even if it was
off"). Kinda opens the panel on the first downward pan of the swipe (kinda/reader.lua, kinda_top_pan), while the
finger is still moving. The rest of that swipe's pan events then reach the panel, and when the finger passes the
brightness row the slider reads them as a drag: kinda/control_centre.lua Panel:onPan -> apply_slider_x ->
set_brightness -> setIntensity. On PocketBook any level above 0 also switches the light on, so the swipe set a
level from the finger's x position and lit the light.

A new panel now ignores pans until the swipe that opened it has ended (its swipe, pan release or a tap arrives),
with a 3 s limit in case the end of that swipe never reaches the panel. A tap or drag started afterwards works as
before. Library swipes, which open the panel after the swipe has ended, are not affected.
]]

local UIManager = require("ui/uimanager")
local logger = require("logger")

local Kinda = {
    HOLD_LIMIT_S = 3,
}

--- Make `panel` (a Kinda control-centre widget) ignore pans until its opening gesture is over.
function Kinda.guardPanel(panel)
    if type(panel) ~= "table" or panel.crossplay_guarded then return false end
    panel.crossplay_guarded = true
    panel.crossplay_hold = true
    for _i, name in ipairs({ "onPanRelease", "onSwipe", "onTap" }) do
        local orig = panel[name]
        if type(orig) == "function" then
            panel[name] = function(self, ...)
                self.crossplay_hold = nil
                return orig(self, ...)
            end
        end
    end
    local pan = panel.onPan
    if type(pan) == "function" then
        panel.onPan = function(self, ...)
            if self.crossplay_hold then return true end
            return pan(self, ...)
        end
    end
    UIManager:scheduleIn(Kinda.HOLD_LIMIT_S, function() panel.crossplay_hold = nil end)
    return true
end

--- Wraps Kinda's control-centre `show` once. False when Kinda is not loaded (Bookshelf alone, or the file
-- browser) or has changed beyond this hook.
function Kinda.installControlCentre()
    local ok, CC = pcall(require, "kinda/control_centre")
    if not ok or type(CC) ~= "table" or type(CC.show) ~= "function" or type(CC.is_shown) ~= "function" then return false end
    if CC.crossplay_wrapped then return true end
    CC.crossplay_wrapped = true
    local show = CC.show
    CC.crossplay_orig_show = show -- the tests' way back to Kinda's own, for a run without this hook
    CC.show = function(...)
        local was_shown = CC.is_shown()
        local shown = show(...)
        if shown and not was_shown then
            local okp, err = pcall(function()
                local stack = UIManager._window_stack
                local top = stack and stack[#stack] and stack[#stack].widget
                if top and top.name == "kinda_control_centre" then Kinda.guardPanel(top) end
            end)
            if not okp then logger.warn("CrossPlay KINDA control centre guard failed:", err) end
        end
        return shown
    end
    return true
end

return Kinda
