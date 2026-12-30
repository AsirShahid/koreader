--[[--
The front light over a full-screen page: Reading Stats, any other shelf app, a contents list (item 194).

KOReader gives a gesture to the top window only (UIManager:sendEvent), and its slides for the light, up and down the
left edge for brightness and the right edge for warmth, are touch zones of the reader and of the file browser. With
a page over them the slides did nothing, or turned that page (Asir, Dec 29: "I can't use my screen controls like for
backlight, warmth while stats page or anything like that is open").

This is the "light" stage of CrossPlay's input router (crossplay_input.lua). While such a page is on top:

  * a slide on the left or right edge, and a two-finger slide, does what KOReader's Gestures settings give it in the
    book or the library underneath, when that is only a light action. Another action, or none, leaves the slide to
    the page. The strips are the Gestures plugin's own (an eighth of the width, DSWIPE_ZONE_LEFT_EDGE / _RIGHT_EDGE).
  * a swipe down from the top of a shelf app opens Kinda's control centre, as it does in a book.

And every shelf app's menu has a row that switches the light (ScreenLight.menuItem). The bottom-left corner, which
does it in a book, is not taken: the apps have rows and buttons of their own there.

Left alone: the book, the library and Bookshelf (theirs work already), windows that do not cover the screen, text
input, and the pages whose edges mean something else (a picture's zoom, the book map, the page browser).
]]

local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")

local ScreenLight = { installed = false }

-- KOReader's names for the light actions (dispatcher.lua).
local LIGHT = {
    increase_frontlight = true, decrease_frontlight = true, set_frontlight = true, toggle_frontlight = true,
    show_frontlight_dialog = true, increase_frontlight_warmth = true, decrease_frontlight_warmth = true,
    set_frontlight_warmth = true,
}
-- Pages with a use of their own for a slide along the edge.
local OWN_EDGES = { "ui/widget/imageviewer", "ui/widget/bookmapwidget", "ui/widget/pagebrowserwidget" }

local function screen() return require("device").screen end

--- The book or the library under everything: whose Gestures settings count, and who changes the light.
function ScreenLight.host()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    return (ReaderUI and ReaderUI.instance) or (FileManager and FileManager.instance) or nil
end

--- The page on top this stage works for, and the book or library under it; nil when there is none.
function ScreenLight.page()
    local stack = UIManager._window_stack
    local w
    for i = #stack, 1, -1 do
        if not stack[i].widget.toast then w = stack[i].widget break end
    end
    local host = ScreenLight.host()
    if not (w and host) or w == host or not w.covers_fullscreen then return nil end
    -- Bookshelf's home and its own pages pass these gestures on themselves.
    if type(w.name) == "string" and w.name:find("^bookshelf") then return nil end
    if w._input_widget then return nil end -- a full-screen text input
    local class = getmetatable(w)
    for _i, path in ipairs(OWN_EDGES) do
        if package.loaded[path] and class == package.loaded[path] then return nil end
    end
    return w, host
end

--- The Gestures plugin's name for a slide that can be the light's, or nil.
function ScreenLight.gestureName(ges)
    local dir = ges.direction
    if dir ~= "north" and dir ~= "south" then return nil end
    if ges.ges == "two_finger_swipe" then return "two_finger_swipe_" .. dir end
    if ges.ges ~= "swipe" or not (ges.pos and ges.pos.x) then return nil end
    local x = ges.pos.x / screen():getWidth()
    local left = G_defaults:readSetting("DSWIPE_ZONE_LEFT_EDGE")
    local right = G_defaults:readSetting("DSWIPE_ZONE_RIGHT_EDGE")
    local side = (x < left.x + left.w and "left") or (x >= right.x and "right") or nil
    return side and ("one_finger_swipe_" .. side .. "_edge_" .. (dir == "north" and "up" or "down")) or nil
end

--- Does the host give this gesture a light action, and nothing else?
local function isLight(host, name)
    local list = host.gestures and host.gestures.gestures and host.gestures.gestures[name]
    if type(list) ~= "table" then return false end
    local any = false
    for action in pairs(list) do
        if LIGHT[action] then any = true elseif action ~= "settings" then return false end
    end
    return any
end

--- Runs the gesture as the Gestures plugin would. Its action goes to the top window like any event, and the page
-- knows nothing of the light, so for that moment the host is one of the page's active widgets, which KOReader asks
-- next (UIManager:sendEvent).
function ScreenLight.run(page, host, name, ges)
    if not isLight(host, name) then return false end
    local saved = rawget(page, "active_widgets")
    page.active_widgets = { host }
    local ok, err = pcall(host.gestures.gestureAction, host.gestures, name, ges)
    page.active_widgets = saved
    if not ok then
        logger.warn("CrossPlay LIGHT " .. name .. " over " .. tostring(page.item_id or page.name) .. " failed:", err)
        return false
    end
    logger.info("CrossPlay LIGHT " .. name .. " over " .. tostring(page.item_id or page.name or page.title or "a page"))
    return true
end

--- A swipe down from the top eighth of a shelf app: Kinda's control centre (its brightness slider, Wi-Fi, dark mode).
local function controlCentre(page, host, ges)
    if page.name ~= "shelf_screen" or ges.ges ~= "swipe" or ges.direction ~= "south" then return false end
    if not (ges.pos and ges.pos.y < screen():getHeight() / 8) or not package.loaded["kinda/settings"] then return false end
    local ok, CC = pcall(require, "kinda/control_centre")
    if not ok or type(CC) ~= "table" or not CC.enabled() or not CC.show() then return false end
    -- Its Rotate button turns the book or the library only, and the app over it kept the old layout. A held page
    -- button's turn lays out both (buttonshortcuts Core.rotate); the panel is closed by the time a button runs.
    local stack = UIManager._window_stack
    local panel = stack[#stack].widget
    local keys = host.buttonshortcuts and host.buttonshortcuts.Core
    if keys and type(keys.rotate) == "function" and type(panel.buttons) == "table" then
        for _i, button in ipairs(panel.buttons) do
            if button.icon == "appbar.rotation" then button.run = function() keys.rotate(1) end end
        end
    end
    return true
end

--- The row of a shelf app's menu that switches the light, or nil without a front light.
function ScreenLight.menuItem()
    local Device = require("device")
    local host = ScreenLight.host()
    if not host or not Device:hasFrontlight() then return nil end
    return {
        text = Device:getPowerDevice():isFrontlightOn() and _("Turn the light off") or _("Turn the light on"),
        callback = function() host:handleEvent(Event:new("ToggleFrontlight")) end,
    }
end

--- The router's "light" stage. Returns true when the gesture was the light's (or opened the control centre).
function ScreenLight.stage(event, handler)
    if handler ~= "onGesture" then return false end
    local ges = event.args and event.args[1]
    if type(ges) ~= "table" or (ges.ges ~= "swipe" and ges.ges ~= "two_finger_swipe") then return false end
    if ges.direction ~= "north" and ges.direction ~= "south" then return false end
    local page, host = ScreenLight.page()
    if not page then return false end
    local name = ScreenLight.gestureName(ges)
    if name and ScreenLight.run(page, host, name, ges) then return true end
    return controlCentre(page, host, ges)
end

--- Once per start, on a reader with a front light.
function ScreenLight.install(Device)
    if ScreenLight.installed then return true end
    if not Device:hasFrontlight() then return false end
    require("crossplay_input").register("light", ScreenLight.stage)
    ScreenLight.installed = true
    return true
end

return ScreenLight
