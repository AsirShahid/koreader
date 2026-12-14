--[[--
Fixes and shortcuts for Kinda: the control centre (below) and CrossPlay as the first row of its Settings list
(addSettingsRow, at the end of this file).

Fix 1: Kinda's control centre (the panel a swipe down from the top opens, with Wi-Fi, dark mode, rotate and a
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
local Caps = require("crossplay_device")
local Hooks = require("crossplay_hooks")
local has_gettext, gettext = pcall(require, "gettext")
local _ = has_gettext and gettext or function(text) return text end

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
-- browser) or has changed beyond this hook (crossplay_hooks.lua says which: kinda.control_centre).
function Kinda.installControlCentre()
    local CC = Hooks.target("kinda.control_centre")
    if not CC then return false end
    if CC.crossplay_wrapped then Hooks.confirm("kinda.control_centre") return true end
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
    Hooks.confirm("kinda.control_centre")
    return true
end

--- CrossPlay as the first row of Kinda's Settings list (Settings > CrossPlay), so Send log, Sync books and Check for
--- updates are two taps from the toolbar's ⋮ instead of Settings > Tools > (page 2) > CrossPlay > (page 2) > Send log
--- (Asir, Dec 12). Kinda builds that list from a fixed table of rows with a `refs` lookup in KOReader's menu
--- ("crossplay/*" = the entries of CrossPlay's own menu), so a row of the same shape opens CrossPlay's menu as a
--- Kinda list, with its checkmarks, submenus and callbacks working as they do elsewhere in Settings.
Kinda.SETTINGS_ROW = { title = "CrossPlay", icon = "appbar.tools", summary = "Send log, sync books, updates",
    refs = { "crossplay/*" } }

function Kinda.addSettingsRow(page)
    if type(page) ~= "table" or type(page.rows) ~= "table" then return false end
    for _i, r in ipairs(page.rows) do if r.crossplay_row then return false end end
    local row = {}
    for k, v in pairs(Kinda.SETTINGS_ROW) do row[k] = v end
    row.crossplay_row = true
    row.title = _(row.title)
    row.summary = _(row.summary)
    table.insert(page.rows, 1, row)
    -- Kinda shrinks the rows just enough to keep every one on screen (kinda/settings_page.lua Page:init).
    local okU, UI = pcall(require, "kinda/ui")
    local pad = okU and UI and UI.S and UI.S(8) or 8
    local fit = math.floor((require("device").screen:getHeight() - page.header_h - pad) / math.max(1, #page.rows))
    page.row_h = math.min(page.row_h, fit)
    return true
end

--- Wraps Kinda's Settings page `show` once. False when Kinda is not loaded or has changed beyond this hook
-- (crossplay_hooks.lua: kinda.settings_row).
function Kinda.installSettingsRow()
    local SP = Hooks.target("kinda.settings_row")
    if not SP then return false end
    if SP.crossplay_wrapped then Hooks.confirm("kinda.settings_row") return true end
    SP.crossplay_wrapped = true
    local show = SP.show
    SP.crossplay_orig_show = show -- the tests' way back to Kinda's own, for a run without this hook
    SP.show = function(...)
        local was_shown = SP.is_shown()
        local shown = show(...)
        if shown and not was_shown then
            local okp, err = pcall(function()
                local stack = UIManager._window_stack
                local top = stack and stack[#stack] and stack[#stack].widget
                if top and top.name == "kinda_settings" then Kinda.addSettingsRow(top) end
            end)
            if not okp then logger.warn("CrossPlay KINDA settings row failed:", err) end
        end
        return shown
    end
    Hooks.confirm("kinda.settings_row")
    return true
end

--- Kinda's lock screen (time, date and a quote drawn over KOReader's sleep screen) is on by default. It never
-- showed on the Verta while PocketBook's firmware drew the lock; once the direct-boot lock drew KOReader's sleep
-- screen (0.3.26), it covered the Wallpapers picture (Asir, Dec 14: "I don't like the time/date/quote over the
-- wallpaper"). Off on the PB635 while never set; Tools > Kinda > "Lock screen: time, date and quote" turns it
-- back on, and that choice is kept. Returns true when it wrote the setting.
function Kinda.installLockScreenDefault(Device)
    if not (Device and Caps.has("kinda_lock_overlay_off", Device)) then return false end
    local t = G_reader_settings:readSetting("kinda")
    if type(t) ~= "table" then t = {} end
    if t.lock_screen ~= nil then return false end
    t.lock_screen = false
    G_reader_settings:saveSetting("kinda", t)
    logger.info("CrossPlay KINDA lock screen overlay (time, date, quote) off: the Verta's sleep screen shows the picture alone")
    return true
end

--- The Kinda settings CrossPlay writes (the lock screen overlay above, the Home choices in crossplay_home.lua) must
-- still be settings Kinda has. Reports kinda.lock_screen and kinda.settings_keys; a rename upstream would
-- otherwise leave the values we write unread.
function Kinda.probeSettings()
    Hooks.probe("kinda.lock_screen")
    Hooks.probe("kinda.settings_keys")
end

return Kinda
