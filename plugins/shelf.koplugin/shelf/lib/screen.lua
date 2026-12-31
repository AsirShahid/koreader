--[[--
GameScreen: the full-screen base every shelf game and app extends.

Layout, top to bottom: a TitleBar (menu icon left, title + status line, close X right), the body
(your drawing area), and an optional footer row of buttons.

Subclass it:

    local GameScreen = require("shelf/lib/screen")
    local MyGame = GameScreen:extend{ title = "My game", item_id = "mygame" }

    function MyGame:setup()             -- once, before the first layout: create or load state
    function MyGame:paintBody(bb, x, y, w, h)   -- draw the body (absolute coords)
    function MyGame:onBodyTap(lx, ly, w, h)     -- tap inside the body, body-local coords; return true to repaint
    function MyGame:onBodyHold(lx, ly, w, h)    -- long press (optional)
    function MyGame:onBodySwipe(direction, lx, ly) -- "west"/"east"/"north"/"south" (optional)
    function MyGame:onKeyNext() / onKeyPrev()  -- page buttons (optional; return true to repaint)
    function MyGame:getButtons()        -- footer: { { text = "New", callback = fn }, ... } or nil
    function MyGame:getMenuItems()      -- extra entries for the left menu: { { text, callback }, ... }
    function MyGame:save()              -- persist state (called on close and on suspend)
    MyGame.rules = "How to play text"    -- adds "How to play" to the menu ("How to use" in an app)

Helpers: self:refresh(mode) repaints (mode "ui" default, "fast" for quick cursor moves, "full" to clean
ghosting), self:rebuild() re-lays out (after footer buttons change), self:setStatus(text) sets the
line under the title, self:later(secs, fn) schedules work that is cancelled when the screen closes,
self:think(fn) shows "Thinking..." then runs fn on the next tick (for AI moves; a download inside fn
shows the CrossPlay download meter and can be cancelled, see shelf/lib/netmeter.lua), self:message(text),
self:ask(text, ok_text, on_ok), self:choose(title, entries), self:input(title, initial, on_done),
self:close().
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ButtonTable = require("ui/widget/buttontable")
local ConfirmBox = require("ui/widget/confirmbox")
local FrameContainer = require("ui/widget/container/framecontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local LineWidget = require("ui/widget/linewidget")
local Size = require("ui/size")
local TextViewer = require("ui/widget/textviewer")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local Widget = require("ui/widget/widget")
local logger = require("logger")
local _ = require("gettext")
local Screen = Device.screen

local Blitbuffer = require("ffi/blitbuffer")

local Canvas = Widget:extend{ screen = nil }

function Canvas:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    local Draw = require("shelf/lib/draw")
    Draw.track = Draw.colour() and {} or nil
    local ok, err = pcall(self.screen.paintBody, self.screen, bb, x, y, self.dimen.w, self.dimen.h)
    local coloured = Draw.track
    Draw.track = nil
    if coloured then
        self.screen:colourPainted(coloured)
    elseif self.screen._coloured then
        self.screen._coloured, self.screen.dithered = nil, nil -- colour was switched off under it
    end
    if not ok then
        logger.err("shelf: paintBody failed in", self.screen.item_id, err)
        require("shelf/lib/draw").para(bb, "Drawing failed:\n" .. tostring(err), x + 20, y + 20, self.dimen.w - 40, { size = 16 })
    end
end

function Canvas:getSize() return self.dimen end

local GameScreen = InputContainer:extend{
    name = "shelf_screen",
    covers_fullscreen = true,
    title = "",
    status = nil,
    item_id = "item",
    rules = nil,
}

function GameScreen:init()
    self._timers = {}
    self.key_events = {}
    if Device:hasKeys() then
        local group = Device.input.group
        self.key_events.ShelfClose = { { group.Back } }
        self.key_events.ShelfNext = { { group.PgFwd } }
        self.key_events.ShelfPrev = { { group.PgBack } }
        self.key_events.ShelfMenu = { { "Menu" } }
        -- Home (once PocketBook's own Home action is set to None): leave the shelf for the library.
        self.key_events.ShelfHome = { { "Home" } }
    end
    self.ges_events = {
        ShelfTap = { GestureRange:new{ ges = "tap", range = function() return self.body_dimen end } },
        ShelfHold = { GestureRange:new{ ges = "hold", range = function() return self.body_dimen end } },
        ShelfSwipe = { GestureRange:new{ ges = "swipe", range = function() return self.body_dimen end } },
    }
    local ok, err = pcall(self.setup, self)
    if not ok then
        logger.err("shelf: setup failed in", self.item_id, err)
        self.setup_error = tostring(err)
    end
    self:rebuild()
end

-- Overridables ------------------------------------------------------------

function GameScreen:setup() end
function GameScreen:paintBody(bb, x, y, w, h)
    if self.setup_error then
        require("shelf/lib/draw").para(bb, "Could not start:\n" .. self.setup_error, x + 20, y + 20, w - 40, { size = 16 })
    end
end
function GameScreen:onBodyTap(lx, ly, w, h) end
function GameScreen:onBodyHold(lx, ly, w, h) end
function GameScreen:onBodySwipe(direction, lx, ly, w, h) end
function GameScreen:onKeyNext() end
function GameScreen:onKeyPrev() end
function GameScreen:getButtons() return nil end
function GameScreen:getMenuItems() return {} end
function GameScreen:save() end

-- Layout ----------------------------------------------------------------

function GameScreen:rebuild()
    local W, H = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = W, h = H }
    self.title_bar = TitleBar:new{
        width = W,
        fullscreen = true,
        align = "center",
        title = self.title,
        subtitle = self.status or "",
        with_bottom_line = true,
        left_icon = "appbar.menu",
        left_icon_tap_callback = function() self:showMenu() end,
        close_callback = function() self:close() end,
        show_parent = self,
    }
    local group = VerticalGroup:new{ align = "left", self.title_bar }
    local used = self.title_bar:getHeight()
    local rows = self:getButtons()
    local footer
    if rows and #rows > 0 then
        if type(rows[1].text) == "string" or rows[1].callback then rows = { rows } end
        footer = ButtonTable:new{ width = W, buttons = rows, zero_sep = true, show_parent = self }
        used = used + footer:getSize().h + Size.line.medium
    end
    self.body_dimen = Geom:new{ x = 0, y = self.title_bar:getHeight(), w = W, h = H - used }
    self.canvas = Canvas:new{ screen = self, dimen = Geom:new{ x = 0, y = self.body_dimen.y, w = W, h = self.body_dimen.h } }
    table.insert(group, self.canvas)
    if footer then
        table.insert(group, LineWidget:new{ dimen = Geom:new{ w = W, h = Size.line.medium }, background = Blitbuffer.COLOR_BLACK })
        table.insert(group, footer)
    end
    -- Opaque white backdrop: without it the title bar is transparent and whatever is underneath
    -- (the shelf list, the previous status line) shows through.
    self[1] = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        margin = 0,
        dimen = Geom:new{ w = W, h = H },
        group,
    }
end

--- Body size in pixels (w, h).
function GameScreen:bodySize() return self.body_dimen.w, self.body_dimen.h end

function GameScreen:refresh(mode)
    UIManager:setDirty(self, function() return self:refreshMode(mode or "ui"), self.dimen end)
end

--- The refresh a paint really gets, noted for colourPainted (UIManager asks for it once the paint is done). "fast" is
-- black and white only on the Libra Colour: a pixel that should be gray, or a colour, is left as it was. There the
-- timers and cursors that ask for it get "ui".
function GameScreen:refreshMode(mode)
    if mode == "fast" then
        local ok, Caps = pcall(require, "crossplay_device")
        if ok and type(Caps) == "table" and Caps.has("fast_is_two_tone") then mode = "ui" end
    end
    self._refresh_mode = mode
    return mode
end

--- Colour that came, went or moved is refreshed once more, in the panel's colour mode. A Kaleido panel (the Libra
-- Colour) shows colour in full only with a "partial" or "full" refresh that says there is colour in it
-- (framebuffer_mxcfb.lua: "that leaves ui & flashui alone"), and those blink. So a tap keeps its quick "ui" refresh,
-- and right after it only the box round the coloured places that changed gets the colour one: a disc that dropped
-- blinks, not the board. Sent to the screen itself, because UIManager makes a "partial" of a part of the screen a
-- plain "ui" again when "Avoid mandatory black flashes in UI" is on, and counts it towards the next full flash.
function GameScreen:colourPainted(now)
    local before = self._coloured or {}
    self._coloured = now
    self.dithered = next(now) ~= nil or nil -- a "partial" or "full" refresh of this screen has colour in it
    local box = require("shelf/lib/draw").changed(before, now)
    if not box then return end
    local waiting = self._colour_box
    if waiting then
        local x1, y1 = math.max(box.x + box.w, waiting.x + waiting.w), math.max(box.y + box.h, waiting.y + waiting.h)
        box.x, box.y = math.min(box.x, waiting.x), math.min(box.y, waiting.y)
        box.w, box.h = x1 - box.x, y1 - box.y
    end
    self._colour_box = box
    if waiting then return end
    UIManager:nextTick(function()
        local b, mode = self._colour_box, self._refresh_mode
        self._colour_box, self._refresh_mode = nil, nil
        if not b or not UIManager:isWidgetShown(self) then return end
        if mode == "full" or (mode == "partial" and not G_reader_settings:isTrue("avoid_flashing_ui")) then return end
        local x0, y0 = math.max(0, b.x), math.max(0, b.y)
        local w, h = math.min(Screen:getWidth(), b.x + b.w) - x0, math.min(Screen:getHeight(), b.y + b.h) - y0
        if w > 0 and h > 0 then Screen:refreshPartial(x0, y0, w, h, true) end
    end)
end

--- Repaint only the body (faster than refresh on e-ink).
function GameScreen:refreshBody(mode)
    UIManager:setDirty(self, function() return self:refreshMode(mode or "ui"), self.body_dimen end)
end

function GameScreen:setTitle(title)
    self.title = title
    self.title_bar:setTitle(title, true)
    self:refresh()
end

function GameScreen:setStatus(text)
    self.status = text or ""
    self.title_bar:setSubTitle(self.status, true)
    self:refresh()
end

-- Events ----------------------------------------------------------------

function GameScreen:onShelfTap(_, ges)
    if self.setup_error then return true end
    local b = self.body_dimen
    if self:onBodyTap(ges.pos.x - b.x, ges.pos.y - b.y, b.w, b.h) then self:refreshBody() end
    return true
end

function GameScreen:onShelfHold(_, ges)
    local b = self.body_dimen
    if self:onBodyHold(ges.pos.x - b.x, ges.pos.y - b.y, b.w, b.h) then self:refreshBody() end
    return true
end

function GameScreen:onShelfSwipe(_, ges)
    local b = self.body_dimen
    if self:onBodySwipe(ges.direction, ges.pos.x - b.x, ges.pos.y - b.y, b.w, b.h) then self:refreshBody() end
    return true
end

function GameScreen:onShelfNext()
    if self:onKeyNext() then self:refreshBody() end
    return true
end

function GameScreen:onShelfPrev()
    if self:onKeyPrev() then self:refreshBody() end
    return true
end

function GameScreen:onShelfHome()
    self:close()
    if self.shelf and self.shelf.closeFolders then self.shelf:closeFolders() end
    return true
end

function GameScreen:onShelfMenu()
    self:showMenu()
    return true
end

function GameScreen:onShelfClose()
    self:close()
    return true
end

function GameScreen:onSuspend()
    self:safeSave()
end

function GameScreen:onSetRotationMode()
    self:rebuild()
    self:refresh("full")
    -- Events go from the top widget down, so the library or the reader under this screen turns the display
    -- after this handler ran: the layout above was made for the old size, and stayed (a screen open across a
    -- turn kept its portrait layout on a landscape display). Once every handler is done, lay out again if the
    -- display is no longer the size this was built for.
    UIManager:nextTick(function()
        local shown = false
        for _i, w in ipairs(UIManager._window_stack or {}) do
            if w.widget == self then shown = true break end
        end
        if not shown or not self.dimen then return end
        if self.dimen.w ~= Screen:getWidth() or self.dimen.h ~= Screen:getHeight() then
            self:rebuild()
            self:refresh("full")
        end
    end)
end
GameScreen.onScreenResize = GameScreen.onSetRotationMode

function GameScreen:onCloseWidget()
    for fn in pairs(self._timers) do UIManager:unschedule(fn) end
    self._timers = {}
    self:safeSave()
end

function GameScreen:safeSave()
    if self.setup_error then return end
    local ok, err = pcall(self.save, self)
    if not ok then logger.err("shelf: save failed in", self.item_id, err) end
end

function GameScreen:show()
    -- Asks for the whole display itself. Shown without a refresh of its own, a screen is only painted into the
    -- framebuffer and appears when UIManager, finding no refresh waiting, adds a full-screen "partial" one. When
    -- something else is waiting (Bookshelf's start menu closes with a refresh of its own rectangle, then runs the
    -- tapped row on the next tick) that never happens, and e-ink shows the new screen in that rectangle only, the
    -- home screen still around it (Asir, Dec 17: Reading Stats from the Reading streak card). Same mode as the
    -- one UIManager added until now.
    UIManager:show(self, function() return self:refreshMode("partial"), self.dimen end)
    return self
end

function GameScreen:close()
    UIManager:close(self, "full")
end

-- Helpers ---------------------------------------------------------------

function GameScreen:later(secs, fn)
    local wrapped
    wrapped = function()
        self._timers[wrapped] = nil
        local ok, err = pcall(fn)
        if not ok then logger.err("shelf: timer failed in", self.item_id, err) end
    end
    self._timers[wrapped] = true
    UIManager:scheduleIn(secs, wrapped)
    return wrapped
end

function GameScreen:cancel(timer)
    if timer then
        self._timers[timer] = nil
        UIManager:unschedule(timer)
    end
end

--- Shows "Thinking..." (or `label`), paints, then runs fn shortly after so the screen updates first.
function GameScreen:think(fn, label)
    self:setStatus(label or _("Thinking\u{2026}"))
    UIManager:forceRePaint()
    self:later(0.05, function() require("shelf/lib/netmeter").wrap(fn) end)
end

function GameScreen:message(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

function GameScreen:ask(text, ok_text, on_ok, cancel_text, on_cancel)
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = ok_text or _("OK"),
        ok_callback = on_ok,
        cancel_text = cancel_text or _("Cancel"),
        cancel_callback = on_cancel,
    })
end

--- entries = { { text = "Easy", callback = fn }, ... } shown as a vertical list of buttons.
function GameScreen:choose(title, entries)
    local dialog
    local buttons = {}
    for _, e in ipairs(entries) do
        table.insert(buttons, { {
            text = e.text,
            enabled = e.enabled ~= false,
            callback = function()
                UIManager:close(dialog)
                if e.callback then e.callback() end
            end,
        } })
    end
    dialog = ButtonDialog:new{ title = title, title_align = "center", buttons = buttons }
    UIManager:show(dialog)
    return dialog
end

-- KOReader's keyboard deletes everything left of the cursor when its backspace key is HELD (VirtualKey: hold_callback
-- is delToStartOfLine). A hold is any press longer than the long-press interval, 900 ms on Asir's Verta, which a slow
-- e-ink press reaches, so a search field emptied itself when one letter was meant (Asir, 2026-12-26: "the backspace
-- button on the search for wiki like deleted everything instead if the last character"). In the dialogs this screen
-- opens (Wikipedia and xkcd search, Notes' names, the custom sign), a held backspace deletes one character, like a
-- tap; a swipe on it still deletes a word, and KOReader's own dialogs keep their behaviour. The keyboard builds
-- its keys again on every layer change (shift, symbols) and layout change, so the keys are fixed after each build.
local BACKSPACE_LABEL = "\238\157\173" -- U+E76D, the backspace key's label in KOReader's keyboard layouts

function GameScreen.holdBackspaceDeletesOne(dialog)
    local input = dialog and dialog._input_widget
    local kb = input and input.keyboard
    if not kb or kb._crossplay_backspace then return false end
    kb._crossplay_backspace = true
    local function fix()
        for _i, row in ipairs(kb.layout or {}) do
            for _j, key in ipairs(row) do
                if key.label == BACKSPACE_LABEL and key.hold_callback then
                    key.hold_callback = function()
                        key.ignore_key_release = true -- the tap's delChar must not run again on release
                        kb:delChar()
                    end
                end
            end
        end
    end
    local addKeys = kb.addKeys
    kb.addKeys = function(self, ...)
        local r = addKeys(self, ...)
        fix()
        return r
    end
    fix()
    return true
end

function GameScreen:input(title, initial, on_done, hint)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = initial or "",
        input_hint = hint,
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("OK"), is_enter_default = true, callback = function()
                local text = dialog:getInputText()
                UIManager:close(dialog)
                on_done(text)
            end },
        } },
    }
    GameScreen.holdBackspaceDeletesOne(dialog)
    UIManager:show(dialog)
    dialog:onShowKeyboard()
    return dialog
end

--- What the menu calls the help in `rules`: a game is played, an app is used. Every shelf item is a GameScreen, apps
-- too, and they all said "How to play" (Asir, Dec 27, in Wikipedia's menu: "Let's fix the how to play for
-- everything. Why is it even play"). Read from the item's own description, `shelf/items/<id>/main.lua`, whose
-- `folder` puts it in Games or Apps (the shelf names an item by its folder, and one with no `folder` is a game).
function GameScreen.helpLabel(item_id)
    local ok, desc = pcall(require, "shelf/items/" .. tostring(item_id) .. "/main")
    if ok and type(desc) == "table" and desc.folder == "apps" then return _("How to use") end
    return _("How to play")
end

function GameScreen:showRules()
    UIManager:show(TextViewer:new{ title = GameScreen.helpLabel(self.item_id) .. ": " .. self.title, text = self:rulesText() })
end

--- The help. `rules_colour` = { { what the text says of a gray screen, what a colour screen shows }, ... }.
function GameScreen:rulesText()
    local text = self.rules
    if self.rules_colour and require("shelf/lib/draw").colour() then
        for _i, pair in ipairs(self.rules_colour) do
            local a, b = text:find(pair[1], 1, true)
            if a then text = text:sub(1, a - 1) .. pair[2] .. text:sub(b + 1) end
        end
    end
    return text
end

function GameScreen:showMenu()
    local entries = {}
    for _, e in ipairs(self:getMenuItems() or {}) do table.insert(entries, e) end
    if self.rules then
        table.insert(entries, { text = GameScreen.helpLabel(self.item_id), callback = function() self:showRules() end })
    end
    -- The light, which the corners switch in a book and in the library (crossplay_screenlight.lua).
    local okl, ScreenLight = pcall(require, "crossplay_screenlight")
    local light = okl and type(ScreenLight) == "table" and ScreenLight.menuItem()
    if light then table.insert(entries, light) end
    table.insert(entries, { text = _("Refresh screen"), callback = function() self:refresh("full") end })
    table.insert(entries, { text = _("Close"), callback = function() self:close() end })
    self:choose(self.title, entries)
end

return GameScreen