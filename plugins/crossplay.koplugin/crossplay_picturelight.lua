--[[--
The light for a picture opened full screen in an AMBOSS or Rads article.

Asir, Dec 30: "I read with like war light or backlight low a lot. Or maybe dark mode. I think if I open a picture
fullscreen in an amboss article or maybe rads too, then it should change the lighting to be what's best for viewing the
image (max/high brightness, no/low warmth? Idk). Just because when the image is open, my typical on screen
brightness/warmth controls don't work (instead functioning as zoom in/out)".

A radiograph's grays and a slide's colours need a bright, white light: a warm one tints both, and a dim one loses the
dark grays. So when KOReader's picture viewer covers the screen over such an article:

  * the warmth goes to 0 and the brightness to the picture level (80 % until he picks another), never below what he
    reads with, once the picture is drawn;
  * closing the picture puts back what he read with: level, warmth, and off if the light was off. Leaving KOReader with
    the picture up does that too, so the picture's light is never what the next start finds;
  * a tap on the picture shows its buttons, as before, with a row for the light over them: less, more, and between them
    the level, which switches between the picture's light and the one he reads with. Both choices are kept.

The slides along the edges stay the picture's zoom. Other books are left alone: their pictures are not worth a bright
light in the dark.

In dark mode KOReader shows a picture in its own colours, but turns the empty space around it back too: a black
radiograph in a white field, which this light would make glare. That space stays black (darkSurround).
]]

local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local PictureLight = {
    KEY = "crossplay_picture_light", -- { off = true when he switched it off, level = percent }
    LEVEL = 80,
    STEP = 10,
    MIN = 10,
    DELAY_S = 0.3, -- the picture is on the panel first; the light on the page's white before that would only glare
    active = nil,  -- { viewer, was = { on, level, warmth }, lit }
}

local function device() return require("device") end
local function powerd() return device():getPowerDevice() end

function PictureLight.conf()
    local c = G_reader_settings:readSetting(PictureLight.KEY)
    return type(c) == "table" and c or {}
end

local function save(changes)
    local c = PictureLight.conf()
    for k, v in pairs(changes) do c[k] = v end
    G_reader_settings:saveSetting(PictureLight.KEY, c)
end

--- Is this viewer a picture over an AMBOSS or Rads article?
function PictureLight.applies(viewer)
    if not viewer.fullscreen or not device():hasFrontlight() then return false end
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local ui = ReaderUI and ReaderUI.instance
    local file = ui and ui.document and ui.document.file
    return file ~= nil and require("crossplay_dict").isAmbossBook(file) == true
end

--- Percent of the reader's own scale (0-100 on the Verta and the Kobos).
local function native(percent)
    local pd = powerd()
    return math.floor(pd.fl_min + (pd.fl_max - pd.fl_min) * percent / 100 + 0.5)
end
local function percent(level)
    local pd = powerd()
    return math.floor((level - pd.fl_min) * 100 / (pd.fl_max - pd.fl_min) + 0.5)
end

--- The level the picture gets now, in percent: his choice, or what he reads with when that is brighter.
function PictureLight.level()
    local level = tonumber(PictureLight.conf().level) or PictureLight.LEVEL
    local was = PictureLight.active and PictureLight.active.was
    if was and was.on and not PictureLight.active.chosen then level = math.max(level, percent(was.level)) end
    return math.min(100, math.max(PictureLight.MIN, level))
end

local function read()
    local pd = powerd()
    local on = pd:isFrontlightOn() and true or false
    return {
        on = on,
        level = on and pd:frontlightIntensity() or pd.fl_intensity, -- off: the level it comes back to
        warmth = device():hasNaturalLight() and pd:frontlightWarmth() or nil,
    }
end

local function light()
    local a, pd = PictureLight.active, powerd()
    if a.was.warmth then pd:setWarmth(0) end
    pd:setIntensity(native(PictureLight.level()))
    pd:updateResumeFrontlightState() -- asleep with the picture up, it wakes with the picture's light
    a.lit = true
end

--- What he read with. The level first, so a warm light is never bright on the way; then off, if it was off (switched
-- off only now: a PocketBook keeps the last level it was given, and that is the one the next toggle brings back).
local function restore()
    local a, pd = PictureLight.active, powerd()
    if not (a and a.lit) then return end
    a.lit = false
    if a.was.level then pd:setIntensity(a.was.level) end
    if a.was.warmth then pd:setWarmth(a.was.warmth) end
    if not a.was.on then pd:turnOffFrontlight() end
    pd:updateResumeFrontlightState()
end

local function guarded(what, fn)
    local ok, err = pcall(fn)
    if not ok then logger.warn("CrossPlay PICTURE LIGHT " .. what .. " failed:", err) end
end

function PictureLight.enter(viewer)
    if PictureLight.active then return end
    local a = { viewer = viewer, was = read() }
    PictureLight.active = a
    a.start = function()
        a.start = nil
        if PictureLight.active ~= a or PictureLight.conf().off then return end
        guarded("on", light)
        logger.info(string.format("CrossPlay PICTURE LIGHT %d%%, warmth 0 (reading: %s, level %s, warmth %s)", PictureLight.level(),
            a.was.on and "on" or "off", tostring(a.was.level), tostring(a.was.warmth)))
    end
    require("ui/uimanager"):scheduleIn(PictureLight.DELAY_S, a.start)
end

function PictureLight.leave(viewer)
    local a = PictureLight.active
    if not a or (viewer and a.viewer ~= viewer) then return end
    if a.start then require("ui/uimanager"):unschedule(a.start) end
    guarded("back", restore)
    PictureLight.active = nil
end

-- The row over the viewer's own buttons ------------------------------------------------------------------------

function PictureLight.text()
    if PictureLight.conf().off then return _("Light: as you read") end
    return T(_("Light: %1 %"), PictureLight.level())
end

local function refresh(viewer)
    local button = viewer.button_table and viewer.button_table:getButtonById("crossplay_light")
    if button then button:setText(PictureLight.text(), button.width) end
    require("ui/uimanager"):setDirty(viewer, function() return "ui", viewer.button_table.dimen or viewer.main_frame.dimen end)
end

--- One step up or down from what is lit; from "as you read" the picture's light comes back on at its level.
function PictureLight.step(viewer, by)
    local a = PictureLight.active
    if not a then return end
    if a.start then require("ui/uimanager"):unschedule(a.start) a.start = nil end
    if PictureLight.conf().off then
        save({ off = false })
    else
        local level = PictureLight.level() + by
        a.chosen = true -- from here on his choice counts, also below the light he reads with
        save({ level = math.min(100, math.max(PictureLight.MIN, level)) })
    end
    guarded("step", light)
    refresh(viewer)
end

function PictureLight.toggle(viewer)
    local a = PictureLight.active
    if not a then return end
    if a.start then require("ui/uimanager"):unschedule(a.start) a.start = nil end
    local off = not PictureLight.conf().off
    save({ off = off })
    guarded("switch", off and restore or light)
    refresh(viewer)
end

local function addRow(viewer)
    local ButtonTable = require("ui/widget/buttontable")
    local rows = { {
        { text = "−", callback = function() PictureLight.step(viewer, -PictureLight.STEP) end },
        { id = "crossplay_light", text = PictureLight.text(), callback = function() PictureLight.toggle(viewer) end },
        { text = "+", callback = function() PictureLight.step(viewer, PictureLight.STEP) end },
    } }
    for _i, row in ipairs(viewer.button_table.buttons) do rows[#rows + 1] = row end
    local new = ButtonTable:new{ width = viewer.width - 2 * viewer.button_padding, buttons = rows, zero_sep = true, show_parent = viewer }
    viewer.button_table:free()
    viewer.button_table = new
    viewer.button_container[1] = new
    viewer.button_container.dimen.h = new:getSize().h
end

--- In dark mode, the space around the picture stays black. ImageWidget:paintTo inverts its whole box, so that the picture
-- shows in its own colours; the part of the box the picture does not fill is inverted once more here.
local function darkSurround(wg)
    local paint = wg.paintTo
    wg.paintTo = function(self, bb, x, y)
        paint(self, bb, x, y)
        if not (device().screen.night_mode and self.original_in_nightmode and self._bb) then return end
        local size = self:getSize()
        local left, top = math.max(0, -self._offset_x), math.max(0, -self._offset_y)
        local right = math.min(size.w, self._bb:getWidth() - self._offset_x)
        local bottom = math.min(size.h, self._bb:getHeight() - self._offset_y)
        if top > 0 then bb:invertRect(x, y, size.w, top) end
        if bottom < size.h then bb:invertRect(x, y + bottom, size.w, size.h - bottom) end
        if left > 0 then bb:invertRect(x, y + top, left, bottom - top) end
        if right < size.w then bb:invertRect(x + right, y + top, size.w - right, bottom - top) end
    end
end

--- Once per start, on a reader with a front light.
function PictureLight.install(Device)
    if not Device:hasFrontlight() then return false end
    local ImageViewer = require("ui/widget/imageviewer")
    if ImageViewer._crossplay_picture_light then return true end
    ImageViewer._crossplay_picture_light = true
    local init, show, close = ImageViewer.init, ImageViewer.onShow, ImageViewer.onCloseWidget
    local new_image = ImageViewer._new_image_wg
    ImageViewer.init = function(self)
        guarded("check", function() self.crossplay_light = PictureLight.applies(self) or nil end)
        init(self)
        if self.crossplay_light then guarded("row", function() addRow(self) end) end
    end
    ImageViewer._new_image_wg = function(self, ...)
        new_image(self, ...)
        if self.crossplay_light then darkSurround(self._image_wg) end
    end
    ImageViewer.onShow = function(self, ...)
        if self.crossplay_light then guarded("start", function() PictureLight.enter(self) end) end
        return show(self, ...)
    end
    ImageViewer.onCloseWidget = function(self, ...)
        if self.crossplay_light then PictureLight.leave(self) end
        return close(self, ...)
    end
    -- KOReader ends or restarts with the picture up: no CloseWidget comes before the light's settings are written.
    for _i, name in ipairs({ "onExit", "onRestart", "onPowerOff", "onReboot" }) do
        local orig = ImageViewer[name]
        ImageViewer[name] = function(self, ...)
            if self.crossplay_light then PictureLight.leave(self) end
            if orig then return orig(self, ...) end
        end
    end
    return true
end

return PictureLight
