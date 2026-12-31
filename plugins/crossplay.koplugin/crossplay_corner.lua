--[[--
The bottom-right corner in a book, and the library's top corners (crossplay_corner.lua).

The status bar's own tap, which cycles its content, covers the whole width, and
the stock gesture corner is only an eighth of the screen, so aiming at "the
bottom right" often lands on the bar and cycles it instead (Asir, Dec 13: "bottom
right just leads to going through the bottom bar, like cycling"). This feature
owns two targets instead:

  * the bottom-right corner, a little larger than stock, and
  * the right third of the status bar.

One tap is the status bar's own tap, as on the rest of the bar: it goes to its next
content. Two taps within 0.4 s turn night mode on or off. The first tap waits 0.4 s
for a second one, so two taps leave the bar as it was. Nothing here turns a page.

What one tap did before:
  * until 0.5.12 it opened a rotation menu (Asir, Dec 26: "The thing with bottom right
    tap being used for rotating the screen? Let's get rid of that"). Since Dec 16, when
    a held page button began to turn the screen, the Verta's log has that menu opened 22
    times, in a book or in the library, and a turn picked from it once; 21 times it was
    closed again, and the held buttons turned the screen 109 times. The menu itself stays
    for the library's top-right corner (below).
  * in 0.5.13 it turned the page forward, and the second of two taps put the page back.
    That was wrong (Asir, Dec 26, an hour after it went out: "I do want night mode toggle
    on bottom right double tap but I don't id to skip pages. I think bottom right used to
    go through the bottom bar before. Not next page."). He was right about before: without
    this feature a tap on the bar there goes through the bar's contents.

Switch: Tools > CrossPlay > Corner shortcuts in a book.
]]

local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")

local Corner = {}

--- This plugin's folder (icons/ lives beside this file).
function Corner.iconDir()
    local src = debug.getinfo(1, "S").source
    local dir = src:match("^@(.*)/[^/]*$")
    return (dir or ".") .. "/icons"
end

Corner.DOUBLE_TAP_MS = 400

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

--- The three turns, -1 quarter, a half, +1 quarter.
local TURNS = {
    { icon = "rotate-left", label = _("Rotate left"), step = -1 },
    { icon = "rotate-invert", label = _("Upside down"), step = 2 },
    { icon = "rotate-right", label = _("Rotate right"), step = 1 },
}

--- Auto-rotate is the accelerometer where there is one. The row used to flip only KOReader's lock_rotation, which keeps
-- the rotation from one view to the next and leaves the accelerometer turning the screen (Asir's Kobo, Dec 30).
-- Without an accelerometer lock_rotation is all there is.
local function gsensorDevice()
    local Device = require("device")
    return type(Device.hasGSensor) == "function" and Device:hasGSensor() and Device or nil
end

function Corner.autoRotateOff()
    return G_reader_settings:isTrue(gsensorDevice() and "input_ignore_gsensor" or "lock_rotation")
end

--- Flips it; returns true when auto-rotate is now off.
function Corner.toggleAutoRotate()
    local Device = gsensorDevice()
    if not Device then return G_reader_settings:flipNilOrFalse("lock_rotation") and G_reader_settings:isTrue("lock_rotation") end
    G_reader_settings:flipNilOrFalse("input_ignore_gsensor")
    local off = G_reader_settings:isTrue("input_ignore_gsensor")
    Device:toggleGSensor(not off)
    return off
end

--- The menu itself: a 54 px icon and a label per row, its own rows rather than a ButtonDialog,
-- because a Button draws either its text or its icon and never both, and the icon is what tells the
-- three turns apart at a glance. Icons are generic turn arrows, not a page preview: a page shrunk to a
-- row cannot be read, and which page it is does not matter (Asir, Dec 13). `apply(step)` does the turn.
-- It is the library's (its top-right corner, below); a book has none since item 160.
local function rotationMenu(apply)
    local Screen = require("device").screen
    local FrameContainer = require("ui/widget/container/framecontainer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local IconWidget = require("ui/widget/iconwidget")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local TextWidget = require("ui/widget/textwidget")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local GestureRange = require("ui/gesturerange")
    local Font = require("ui/font")
    local Size = require("ui/size")

    local icon_size = Screen:scaleBySize(30) -- ~10 mm at 300 dpi, drawn from a 96 px master
    local label_face = Font:getFace("smallinfofont", 24)
    local row_h = icon_size + Screen:scaleBySize(14)
    local pad = Size.padding.large
    local dialog_w = math.min(Screen:scaleBySize(300), Screen:getWidth() - 2 * pad)
    local text_w = dialog_w - icon_size - pad * 3

    local rows = VerticalGroup:new{}
    local holder
    for _i, e in ipairs(TURNS) do
        local row = HorizontalGroup:new{
            align = "center",
            -- IconWidget's `icon` is a NAME looked up in KOReader's own folders; a file of our own
            -- goes in `file` (it would otherwise show the not-found placeholder).
            IconWidget:new{
                file = Corner.iconDir() .. "/" .. e.icon .. ".png",
                width = icon_size, height = icon_size,
            },
            HorizontalSpan:new{ width = pad },
            TextWidget:new{ text = e.label, face = label_face, max_width = text_w },
        }
        local item
        item = InputContainer:new{
            dimen = Geom:new{ w = dialog_w - 2 * pad, h = row_h },
            [1] = row,
        }
        item.ges_events = {
            TapRow = { GestureRange:new{ ges = "tap", range = function() return item.dimen end } },
        }
        function item:onTapRow()
            UIManager:close(holder)
            apply(e.step)
            return true
        end
        rows[#rows + 1] = item
    end
    do
        local locked = Corner.autoRotateOff()
        local auto_lbl = locked and _("Auto-rotate: Off") or _("Auto-rotate: On")
        local auto_w = TextWidget:new{ face = label_face, text = auto_lbl, max_width = text_w }
        local auto_item
        auto_item = FrameContainer:new{
            padding = Size.padding.default,
            bordersize = 0,
            CenterContainer:new{
                dimen = Geom:new{ w = dialog_w - pad * 2, h = row_h },
                auto_w,
            },
        }
        auto_item = InputContainer:new{ auto_item }
        auto_item.ges_events = {
            TapRow = { GestureRange:new{ ges = "tap", range = function() return auto_item.dimen end } },
        }
        function auto_item:onTapRow()
            local now_locked = Corner.toggleAutoRotate()
            UIManager:close(holder)
            logger.info("CrossPlay CORNER: auto-rotate " .. (now_locked and "off" or "on"))
            return true
        end
        rows[#rows + 1] = auto_item
    end
    local dialog = FrameContainer:new{
        background = require("ffi/blitbuffer").COLOR_WHITE,
        padding = pad,
        margin = 0,
        bordersize = Size.border.window,
        radius = Size.radius.window,
        width = dialog_w,
        rows,
    }
    -- The full-screen layer that centres the box is the window, so it must also be the way out: a tap
    -- outside the box, Back, or Home (ButtonShortcuts turns Home into this Close on the Verta, which has
    -- no Back key) closes it without turning anything, and so does a turn from elsewhere (the
    -- accelerometer). In 0.3.22 nothing closed it: it took every tap and key over the book and was drawn
    -- again after each turn (Asir, Dec 13: "trapping me on the book ... moved around after I rotated").
    holder = InputContainer:new{
        dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() },
        CenterContainer:new{
            dimen = Geom:new{ w = Screen:getWidth(), h = Screen:getHeight() },
            dialog,
        },
    }
    local function close()
        UIManager:close(holder, "ui", dialog.dimen)
    end
    holder.ges_events = {
        TapClose = { GestureRange:new{ ges = "tap", range = function() return holder.dimen end } },
        -- A press held past KOReader's hold interval is a hold, not a tap, so it never reached
        -- TapClose: on the Verta, where a deliberate press is slow, the first press outside did
        -- nothing and the second (quicker) one closed the menu (Asir, Dec 14: "I need to press
        -- away from it twice to remove it"). Any press outside closes it; a press on the box
        -- itself still does nothing.
        HoldClose = { GestureRange:new{ ges = "hold", range = function() return holder.dimen end } },
    }
    local Device = require("device")
    if Device.input and Device.input.group and Device.input.group.Back then
        holder.key_events = { Close = { { Device.input.group.Back } } }
    end
    local function pressOutside(what, ges)
        if ges and ges.pos and dialog.dimen and ges.pos:intersectWith(dialog.dimen) then return true end
        close()
        logger.info("CrossPlay CORNER: rotation menu closed (" .. what .. " outside)")
        return true
    end
    function holder:onTapClose(_arg, ges) return pressOutside("tap", ges) end
    function holder:onHoldClose(_arg, ges) return pressOutside("hold", ges) end
    function holder:onClose()
        close()
        logger.info("CrossPlay CORNER: rotation menu closed (key)")
        return true
    end
    function holder:onSetRotationMode(mode)
        close()
        UIManager:nextTick(function() UIManager:sendEvent(Event:new("SetRotationMode", mode)) end)
        return true
    end
    UIManager:show(holder)
    -- For tests and callers: the box and its rows, wherever the layout nests them.
    holder.box, holder.rows = dialog, rows
    logger.info(string.format("CrossPlay CORNER: rotation menu (%d rows, %d px icons)", #TURNS, icon_size))
    return holder
end
Corner.rotationMenu = rotationMenu

--- The rotation menu outside a book. The Dispatcher's rotation actions only reach
-- DeviceListener, which forwards SetRotationMode to the reader; on the library screen nothing turns
-- ("The rotating from the top menu is still useless", Asir, Dec 13). The FileManager does own
-- SetRotationMode, so this menu calls it directly, and keeps the library's own rotation the way
-- FileManager:setRotationMode reads it back (fm_rotation_mode), unless the rotation is locked.
-- rotateLibrary turns the visible library surface (the file browser, or Bookshelf over it) by step: -1 left,
-- 1 right, 2 upside down. Button shortcuts' Rotate left / Rotate right (held page buttons) use it too.
-- Returns the new mode.
function Corner.rotateLibrary(visible, step)
    local Screen = require("device").screen
    local fm = require("apps/filemanager/filemanager").instance
    local mode = bit.band(Screen:getRotationMode() + step, 3)
    -- Bookshelf rebuilds its own layout. Keep the browser and its touch zones
    -- underneath it sized correctly as well, including the next corner tap.
    visible:onSetRotationMode(mode)
    if fm and visible ~= fm then fm:rotate() end
    if not G_reader_settings:isTrue("lock_rotation") then
        G_reader_settings:saveSetting("fm_rotation_mode", mode)
    end
    return mode
end

local function showLibraryRotation(ges)
    return rotationMenu(function(step)
        local visible = Corner.libraryOnTop()
        if not visible then return end
        local mode = Corner.rotateLibrary(visible, step)
        logger.info("CrossPlay CORNER library: rotation " .. mode)
    end)
end
Corner.showLibraryRotation = showLibraryRotation

--- Drop a pending first tap (book closed, reader slept, feature turned off).
function Corner.cancel()
    if Corner.pending then
        UIManager:unschedule(Corner.pending.fire)
        Corner.pending = nil
    end
end

--- A tap in a corner that has two meanings. The first waits DOUBLE_TAP_MS for a second one; a second within
--- that time is night mode, and what the first tap alone does (`show`) never happens.
local function tapWith(ges, show, everywhere)
    local now = time.now()
    local pending = Corner.pending
    if pending then
        if time.to_ms(now - pending.at) <= Corner.DOUBLE_TAP_MS then
            Corner.cancel()
            local on = not G_reader_settings:isTrue("night_mode")
            -- Bookshelf observes the change but the device listener lives in
            -- FileManager underneath it. sendEvent alone stops at the shelf.
            if everywhere then
                UIManager:broadcastEvent(Event:new("ToggleNightMode"))
            else
                UIManager:sendEvent(Event:new("ToggleNightMode"))
            end
            logger.info("CrossPlay CORNER two taps: night mode " .. (on and "on" or "off"))
            return true
        end
        -- Too late to be a double tap: let the first tap through, then treat this one as a new first.
        Corner.cancel()
        pending.fire()
    end
    local fire = function()
        Corner.pending = nil
        show(ges)
    end
    Corner.pending = { at = now, fire = fire }
    UIManager:scheduleIn(Corner.DOUBLE_TAP_MS / 1000, fire)
    return true
end

--- One tap in a book's bottom-right, once no second tap came: the status bar's own tap, as on the rest of the
-- bar (KOReader's ReaderFooter:TapFooter: its next content, or nothing when the bar is locked). Never a page turn.
-- The bar gets the tap's place only when the tap was on the bar: with KOReader's page-flipping mode on, a tap on
-- the bar goes to that share of the book, and a tap in the corner above the bar must not.
local function statusBarTap(ui, ges)
    if not ui or not ui.document then return false end -- the book closed while the tap waited
    local footer = ui.view and ui.view.footer
    if type(footer) ~= "table" or type(footer.TapFooter) ~= "function" then return false end
    local bar = ui._zones and ui._zones.readerfooter_tap
    local on_bar = false
    if bar and bar.gs_range and type(ges) == "table" then
        local okm, hit = pcall(bar.gs_range.match, bar.gs_range, ges)
        on_bar = okm and hit and true or false
    end
    local ok, err = pcall(footer.TapFooter, footer, on_bar and ges or nil)
    if not ok then logger.warn("CrossPlay CORNER: the status bar's own tap failed:", err) end
    logger.info("CrossPlay CORNER one tap: the status bar" .. (on_bar and "" or " (from the corner above it)"))
    return ok
end

--- A tap in a book's bottom-right: the status bar's own tap, two taps night mode. The first tap waits
-- DOUBLE_TAP_MS for a second, so two taps leave the bar as it was.
function Corner.onTap(ges, ui)
    ui = ui or require("apps/reader/readerui").instance
    if not ui then return false end
    return tapWith(ges, function(g) statusBarTap(ui, g) end, false)
end

--- A tap in the library's top-right: the rotation menu that turns this screen, two taps night mode.
function Corner.onLibraryTap(ges)
    return tapWith(ges, showLibraryRotation, true)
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
    local function onTap(ges) return Corner.onTap(ges, ui) end
    ui:registerTouchZones({
        {
            id = FOOTER_ZONE.id,
            ges = "tap",
            screen_zone = {
                ratio_x = FOOTER_ZONE.ratio_x, ratio_y = FOOTER_ZONE.ratio_y,
                ratio_w = FOOTER_ZONE.ratio_w, ratio_h = FOOTER_ZONE.ratio_h,
            },
            overrides = footer_overrides,
            handler = onTap,
        },
        {
            id = CORNER_ZONE.id,
            ges = "tap",
            screen_zone = {
                ratio_x = CORNER_ZONE.ratio_x, ratio_y = CORNER_ZONE.ratio_y,
                ratio_w = CORNER_ZONE.ratio_w, ratio_h = CORNER_ZONE.ratio_h,
            },
            overrides = corner_overrides,
            handler = onTap,
        },
    })
    logger.info("CrossPlay CORNER bottom right: one tap the status bar, two taps night mode (over the status bar)")
end

--- Remove the targets (the switch was turned off).
function Corner.remove(ui)
    if not ui or not ui._crossplay_corner_installed then return end
    Corner.cancel()
    ui._crossplay_corner_installed = nil
    ui:unRegisterTouchZones({ { id = CORNER_ZONE.id }, { id = FOOTER_ZONE.id } })
    logger.info("CrossPlay CORNER off")
end

----------------------------------------------------------------------------------------------------
-- The library (Bookshelf home) screen
----------------------------------------------------------------------------------------------------
-- Both bottom corners there belong to Bookshelf's own footer buttons (the start menu on the left, the
-- module grid on the right), and a tap in the corner lands on the button instead (Asir, Dec 13: "I still
-- can't use my bottom left/right shortcuts on the bookshelf home screen because of the 2 things I have
-- there. It thinks I'm trying to click them instead"). So the two shortcuts sit at the TOP corners there,
-- where nothing in the corner is a control: the front light top-left (what the bottom-left does in a
-- book) and the rotation menu top-right, two taps night mode (what the bottom-right did in a book until
-- item 160; there one tap is now the status bar's own).
local LIB_LIGHT = {
    id = "crossplay_lib_light",
    ratio_x = 0, ratio_y = 0, ratio_w = 0.16, ratio_h = 0.12,
}
local LIB_ROTATE = {
    id = "crossplay_lib_rotate",
    ratio_x = 0.84, ratio_y = 0, ratio_w = 0.16, ratio_h = 0.12,
}

--- The reader under the shelf: Bookshelf keeps a book open there for a while after it was left (its "park"), and
-- KOReader has no FileManager as long as a book is open. Nil when there is none.
local function parkedReader()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local rui = ReaderUI and ReaderUI.instance
    return rui and rui.document and rui or nil
end

--- One tap in the library's top-left corner: the front light, as the bottom-left does in a book.
function Corner.onLightTap()
    -- Send directly to the host when the shelf is covering FileManager, or the book just left.
    local host = require("apps/filemanager/filemanager").instance or parkedReader()
    if not host then return false end
    local ok, err = pcall(host.handleEvent, host, Event:new("ToggleFrontlight"))
    if not ok then logger.warn("CrossPlay CORNER front light failed:", err) end
    logger.info("CrossPlay CORNER library top left: front light toggled")
    return true
end

--- Registers the two library targets (once; the FileManager UI is made anew at each start).
function Corner.installLibrary(ui)
    if not ui or ui._crossplay_lib_installed then return false end
    if type(ui.registerTouchZones) ~= "function" then return false end
    -- A UI that never built the zone tables itself (the FileManager builds them only on a touch screen).
    if not ui._zones then ui._zones, ui._ordered_touch_zones = {}, {} end
    ui._crossplay_lib_installed = true
    ui:registerTouchZones({
        {
            id = LIB_LIGHT.id,
            ges = "tap",
            screen_zone = {
                ratio_x = LIB_LIGHT.ratio_x, ratio_y = LIB_LIGHT.ratio_y,
                ratio_w = LIB_LIGHT.ratio_w, ratio_h = LIB_LIGHT.ratio_h,
            },
            handler = Corner.onLightTap,
        },
        {
            id = LIB_ROTATE.id,
            ges = "tap",
            screen_zone = {
                ratio_x = LIB_ROTATE.ratio_x, ratio_y = LIB_ROTATE.ratio_y,
                ratio_w = LIB_ROTATE.ratio_w, ratio_h = LIB_ROTATE.ratio_h,
            },
            handler = Corner.onLibraryTap,
        },
    })
    -- Zones on the app UI are checked only after every child widget had the event, and on the home
    -- screen a tap in the corner is taken by the shelf under it first (measured headless: the zone
    -- matches the touch, but the widget stack swallows it). So the same two areas are taken at
    -- UIManager:sendEvent, before anything can consume the tap, and only while the library itself is on
    -- top (no menu, no dialog, no book).
    Corner.lib_zones = { light = ui._zones[LIB_LIGHT.id], rotate = ui._zones[LIB_ROTATE.id] }
    Corner.lib_ui = ui
    Corner.installTapHook()
    logger.info("CrossPlay CORNER library: top left front light, top right rotation menu (two taps night mode)")
    return true
end

--- The visible library surface only. Bookshelf is a separate full-screen
-- widget above FileManager. Never intercept touches through a menu or reader.
local function libraryOnTop()
    -- Once per start, after Bookshelf made its widget: is it still the widget the check below knows (hook health)?
    if not Corner.bs_probed and package.loaded["lib/bookshelf_widget"] then
        Corner.bs_probed = true
        local okh, Hooks = pcall(require, "crossplay_hooks")
        if okh then pcall(Hooks.probe, "bookshelf.library_corners") end
    end
    local FM = package.loaded["apps/filemanager/filemanager"]
    local inst = FM and FM.instance
    if inst and not inst._crossplay_lib_installed then return nil end
    -- No FileManager: the shelf may still be up, over the book just left (parkedReader).
    if not inst and not (Corner.lib_zones and parkedReader()) then return nil end
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if not w.toast then
            if (inst and w == inst) or (w.name == "bookshelf" and w.onSetRotationMode) then return w end
            return nil
        end
    end
    return nil
end
Corner.libraryOnTop = libraryOnTop

--- True when a tap lands on Bookshelf's row of tabs (the book icon, HOME, RECENT, ..., search). With the shelf
-- full screen (a swipe up), that row moves up into both top corners, and the corners took its first and last
-- tab: the book icon that brings the home back toggled the light, and search opened the rotation menu
-- (Asir, Dec 14: "I somehow did this and idk how to get the old home screen back"). The row's own rectangle,
-- as Bookshelf last drew it; the corners keep the strip above it (the clock line) in both layouts.
function Corner.onShelfTabs(w, pos)
    if type(w) ~= "table" or w.name ~= "bookshelf" then return false end
    local bar = rawget(w, "_chip_bar")
    local d = type(bar) == "table" and bar.dimen
    if not (d and d.x and d.y and d.w and d.h and pos.x and pos.y) then return false end
    return pos.x >= d.x and pos.x < d.x + d.w and pos.y >= d.y and pos.y < d.y + d.h
end

-- The Bookshelf start menu, when it is the top window (toasts aside): its full-screen overlay sits over the
-- shelf's footer corners. Returns the menu and the bookshelf widget it was opened from.
function Corner.bookshelfStartMenuOnTop()
    local stack = UIManager._window_stack
    if not stack then return nil end
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if not (type(w) == "table" and w.toast) then
            if type(w) == "table" and type(w.bw) == "table" and w.bw.name == "bookshelf"
                    and type(w._root_region) == "table" and type(w._root_rows) == "table"
                    and type(w._close) == "function" then
                return w, w.bw
            end
            return nil
        end
    end
    return nil
end

local function tapInDimen(pos, d)
    return d and d.x and pos.x >= d.x and pos.x <= d.x + d.w and pos.y >= d.y and pos.y <= d.y + d.h
end

-- A tap on a footer corner button while the start menu is open. Bookshelf's start menu hands a tap outside its
-- panel to KOReader's own gestures before its own dismissal (bookshelf_gesture_zones.tryLiveZones), and the
-- file manager's default for the bottom-left corner is ToggleFrontlight: the tap turned the light on or off and
-- left the menu up (Asir, Dec 17: "when the bottom right hamburger menu in bookshelf is open and I try and
-- click the bottom left menu, it toggles the light instead of opening the bottom left menu"). The footer buttons
-- are Bookshelf's own rects (the hamburger, and the grid button opposite it when Full-screen button is on):
--   * the hamburger's corner is the start menu's own close X while it is open -> close the menu;
--   * the opposite corner is the other footer menu -> close the start menu and open it in one tap.
-- A tap there that was made before the menu could be seen is one more try at opening it, not a wish to close it: it is
-- taken and does nothing. While a book closes (3 s on the Libra) taps wait, and the first opened the menu and the next
-- closed it, undrawn or just drawn (Asir, Dec 31: "As can be pressing the hamburger menu"; his log, 13:04:12 to 13:04:15,
-- has it closed from its own button four times).
Corner.MENU_SEEN_MS = 600 -- from the menu's first paint: the panel shows it in about 0.4 s, and nobody aims that fast

function Corner.startMenuUnseen(menu)
    if not menu._open_painted then return true end
    local at = menu._crossplay_painted_at
    return at ~= nil and time.to_ms(time.monotonic() - at) < Corner.MENU_SEEN_MS
end

function Corner.onBookshelfStartMenuTap(menu, bw, pos)
    if not (menu and bw and pos) then return false end
    if tapInDimen(pos, bw._burger_dimen) and Corner.startMenuUnseen(menu) then
        logger.info("CrossPlay CORNER bookshelf: a tap from before the start menu was drawn; it stays open")
        return true
    end
    if tapInDimen(pos, bw._burger_dimen) then
        menu:_close()
        logger.info("CrossPlay CORNER bookshelf: start menu closed from its own button")
        return true
    end
    if tapInDimen(pos, bw._micromod_dimen) and type(bw._openMicroModulesFullscreen) == "function" then
        menu:_close()
        bw:_openMicroModulesFullscreen()
        logger.info("CrossPlay CORNER bookshelf: the other footer menu opened over the start menu")
        return true
    end
    return false
end

--- Is the tap in this library corner? The zones belong to the FileManager and turn with it; over a book just left there
-- is none, and the screen may have been turned since: then by the same shares of the screen as it is now.
local function inCorner(zone, at, ges)
    local FM = package.loaded["apps/filemanager/filemanager"]
    if FM and FM.instance then return zone ~= nil and zone.gs_range:match(ges) and true or false end
    local Screen = require("device").screen
    local w, h = Screen:getWidth(), Screen:getHeight()
    local x, y = ges.pos.x, ges.pos.y
    return x >= at.ratio_x * w and x <= (at.ratio_x + at.ratio_w) * w and y >= at.ratio_y * h and y <= (at.ratio_y + at.ratio_h) * h
end

--- Takes the two library corner taps before the widget stack can (once): the "corners" stage of CrossPlay's input
-- router (crossplay_input.lua), which runs after the lock and the power key and before button shortcuts.
function Corner.installTapHook()
    if Corner.tap_hooked then return true end
    local Input = require("crossplay_input")
    Corner.tap_hooked = true
    Input.register("corners", function(event, handler)
        local zones = Corner.lib_zones
        if zones and event and handler == "onGesture" then
            local ges = event.args and event.args[1]
            if type(ges) == "table" and ges.ges == "tap" and ges.pos then
                -- Bookshelf's open start menu sits over the footer corners: its own buttons there
                -- win over KOReader's bottom-left tap (which is ToggleFrontlight in the file manager).
                local sm, bw = Corner.bookshelfStartMenuOnTop()
                if sm and Corner.onBookshelfStartMenuTap(sm, bw, ges.pos) then return true end
            end
            local lib = type(ges) == "table" and ges.ges == "tap" and ges.pos and libraryOnTop()
            if lib and not Corner.onShelfTabs(lib, ges.pos) then
                if inCorner(zones.light, LIB_LIGHT, ges) then
                    Corner.onLightTap()
                    return true
                end
                if inCorner(zones.rotate, LIB_ROTATE, ges) then
                    Corner.onLibraryTap(ges)
                    return true
                end
            end
        end
        return false
    end)
    return true
end

--- Removes them (the switch was turned off, or the UI went away).
function Corner.removeLibrary(ui)
    if not ui or not ui._crossplay_lib_installed then return end
    Corner.cancel()
    ui._crossplay_lib_installed = nil
    ui:unRegisterTouchZones({ { id = LIB_LIGHT.id }, { id = LIB_ROTATE.id } })
    logger.info("CrossPlay CORNER library off")
end

return Corner
