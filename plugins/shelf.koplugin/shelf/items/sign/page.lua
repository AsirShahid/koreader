--[[--
The sign page: one full-screen widget with no title bar. Port of SignActivity's Display page.

The sign is drawn upright into a temporary buffer the size of the turned page (1448x1072 for the landscape
turns), rotated, and blitted to the screen. KOReader's own screen rotation is never touched, so the Sign menu
and everything else stay upright.

A tap anywhere, or Back, closes it. While it is shown it tells SleepStatus to keep the screen as it is, so the
e-ink panel goes on showing the sign while the reader sleeps. It clears that in onCloseWidget.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Core = require("shelf/items/sign/core")
local Device = require("device")
local Draw = require("shelf/lib/draw")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local RenderText = require("ui/rendertext")
local SleepStatus = require("shelf/lib/sleepstatus")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Screen = Device.screen

-- Font sizes (KOReader units, scaled by dpi) the sign is tried at, ascending.
local SIZES = {}
for size = 8, 320, 2 do SIZES[#SIZES + 1] = size end
local STAMP_SIZE = 20

local SignPage = InputContainer:extend{
    name = "sign_page",
    covers_fullscreen = true,
    sign = nil,          -- { text, dark, set_at, turn }
    twelve_hour = false,
    on_close = nil,
}

function SignPage:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.key_events = {}
    if Device:hasKeys() then
        self.key_events.SignBack = { { Device.input.group.Back } }
    end
    self.ges_events = {
        SignTap = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
    }
    self.metrics = {}
end

-- Text measuring ----------------------------------------------------------------

function SignPage:widthAt(size, str)
    local key = size .. ":" .. str
    local w = self.metrics[key]
    if not w then
        local tw = TextWidget:new{ text = str, face = Draw.face{ bold = true, size = size } }
        w = tw:getSize().w
        tw:free()
        self.metrics[key] = w
    end
    return w
end

--- Height of a capital in pixels at `size` (the sign is capitals, digits and punctuation).
function SignPage:inkAt(size)
    local key = "ink" .. size
    local h = self.metrics[key]
    if not h then
        local face = Draw.face{ bold = true, size = size }
        local glyph = RenderText:getGlyph(face, string.byte("H"), true)
        h = glyph and glyph.bb and glyph.bb:getHeight() or math.floor(face.size * 0.714)
        self.metrics[key] = h
    end
    return h
end

--- Draws `str` with the top of its capitals at `top` (not the top of the line box), left edge at `x`.
function SignPage:capText(bb, str, x, top, size, color)
    local tw = TextWidget:new{ text = str, face = Draw.face{ bold = true, size = size }, fgcolor = color }
    local drop = tw:getBaseline() - self:inkAt(size)
    tw:paintTo(bb, math.floor(x), math.floor(top - drop))
    tw:free()
end

-- Drawing -----------------------------------------------------------------------

--- Paints the sign, upright, into `bb` (w x h). Returns the layout it used (for tests).
function SignPage:drawSign(bb, w, h)
    local sign = self.sign
    local dark = sign.dark
    local fg, bg = Draw.BLACK, Draw.WHITE
    if dark then fg, bg = Draw.WHITE, Draw.BLACK end
    Draw.rect(bb, 0, 0, w, h, bg)

    -- A dark sign fills the panel; a light one gets a heavy frame, so it reads as a sign and not an empty page.
    local inset = Draw.S(14)
    if not dark then Draw.frame(bb, inset, inset, w - 2 * inset, h - 2 * inset, Draw.S(8), fg) end
    local pad = inset + Draw.S(22)

    local stamp_h = self:inkAt(STAMP_SIZE)
    local area_top = pad
    local area_bottom = h - pad - stamp_h - Draw.S(10)
    local area_w, area_h = w - 2 * pad, area_bottom - area_top
    local size, lines, ink, pitch = Core.fit(sign.text, area_w, area_h, SIZES,
        function(s, str) return self:widthAt(s, str) end, function(s) return self:inkAt(s) end)
    if not size then
        size, lines = SIZES[1], { sign.text }
        ink = self:inkAt(size)
        pitch = math.floor(ink * Core.LINE_PITCH)
    end
    local total = ink + (#lines - 1) * pitch
    local y = area_top + math.floor((area_h - total) / 2)
    for _i, line in ipairs(lines) do
        local lw = self:widthAt(size, line)
        self:capText(bb, line, math.floor((w - lw) / 2), y, size, fg)
        y = y + pitch
    end

    -- When it was put up, bottom right (bottom left in the landscape turn whose corner the CrossPlay lock marks).
    local stamp
    if sign.set_at and sign.set_at > 0 then
        local t = os.date("*t", sign.set_at)
        stamp = Core.formatStamp(t.hour, t.min, self.twelve_hour)
        local sw = self:widthAt(STAMP_SIZE, stamp)
        local x = Core.stampOnLeft(sign.turn) and pad or (w - pad - sw)
        self:capText(bb, stamp, x, h - pad - stamp_h, STAMP_SIZE, fg)
    end
    return { size = size, lines = lines, stamp = stamp, area = { area_top, area_bottom }, pad = pad }
end

--- Renders the page picture (turned) once; paintTo only blits it.
function SignPage:render()
    if self.picture then self.picture:free() self.picture = nil end
    local W, H = self.dimen.w, self.dimen.h
    local turn = self.sign.turn
    local bw, bh = W, H
    if Core.isLandscape(turn) then bw, bh = H, W end
    local btype = Screen.bb and Screen.bb:getType() or Blitbuffer.TYPE_BBRGB32
    local up = Blitbuffer.new(bw, bh, btype)
    self.layout = self:drawSign(up, bw, bh)
    local degrees = Core.turnDegrees(turn)
    if degrees == 0 then
        self.picture = up
    else
        -- BlitBuffer:rotatedCopy turns counterclockwise; the sign's turns are clockwise.
        self.picture = up:rotatedCopy((360 - degrees) % 360)
        up:free()
    end
    self.picture_size = { w = W, h = H }
end

--- The turned picture, made when it is first needed (or the screen size changed).
function SignPage:ensureRendered()
    if not self.picture or not self.picture_size or self.picture_size.w ~= self.dimen.w
        or self.picture_size.h ~= self.dimen.h then
        self:render()
    end
    return self.picture
end

function SignPage:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    self:ensureRendered()
    bb:blitFrom(self.picture, x, y, 0, 0, self.dimen.w, self.dimen.h)
end

-- Events ------------------------------------------------------------------------

function SignPage:onShow()
    -- This screen IS the sleep screen: nothing is drawn over it while the reader sleeps.
    SleepStatus.set("sign", { keep = true })
end

function SignPage:leave()
    UIManager:close(self, "full")
end

function SignPage:onSignTap()
    self:leave()
    return true
end

function SignPage:onSignBack()
    self:leave()
    return true
end

function SignPage:onScreenResize(dimen)
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.picture_size = nil
    UIManager:setDirty(self, "full")
end
SignPage.onSetRotationMode = SignPage.onScreenResize

function SignPage:onCloseWidget()
    SleepStatus.clear("sign")
    if self.picture then self.picture:free() self.picture = nil end
    if self.on_close then
        local cb = self.on_close
        self.on_close = nil
        cb()
    end
end

return SignPage
