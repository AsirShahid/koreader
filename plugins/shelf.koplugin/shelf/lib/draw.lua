--[[--
Drawing helpers for shelf games. Every function paints straight into a Blitbuffer `bb`
at absolute pixel coordinates (what a widget's paintTo(bb, x, y) receives).

Text sizes are in KOReader font units (Font:getFace scales them by screen DPI). Use
Draw.px2size(px) to get a font size whose line height is about `px` pixels.

    local Draw = require("shelf/lib/draw")
    Draw.rect(bb, x, y, w, h, Draw.BLACK)
    Draw.text(bb, "Your turn", x + w / 2, y + 10, { size = 22, bold = true, align = "center" })
    Draw.card(bb, x, y, cw, ch, { rank = 12, suit = "H" }, { selected = true })
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local Screen = Device.screen

local Draw = {
    BLACK = Blitbuffer.COLOR_BLACK,
    WHITE = Blitbuffer.COLOR_WHITE,
    DARK = Blitbuffer.COLOR_DARK_GRAY,
    GRAY = Blitbuffer.COLOR_GRAY,
    LIGHT = Blitbuffer.COLOR_LIGHT_GRAY,
    -- Font names: KOReader fontmap keys or files under fonts/.
    FACES = {
        sans = "cfont",                    -- Noto Sans Regular
        bold = "tfont",                    -- Noto Sans Bold
        serif = "NotoSerif-Regular.ttf",
        serifbold = "NotoSerif-Bold.ttf",
        mono = "scfont",                   -- Droid Sans Mono
        symbol = "freefont/FreeSerif.ttf", -- has card suits, chess pieces and dice faces
    },
    SUIT_GLYPH = { S = "\u{2660}", H = "\u{2665}", D = "\u{2666}", C = "\u{2663}" },
    RANK_LABEL = { [1] = "A", [11] = "J", [12] = "Q", [13] = "K", [14] = "A" },
}

-- Colour ----------------------------------------------------------------------------------------------------
-- For a colour screen (Asir's Libra Colour, Dec 30: "We can also adjust the apps to have color as needed?"). An app
-- names a hue AND the gray it stands in for: Draw.ink("green", Draw.DARK). A gray screen gets that gray back, the
-- same object as before, so nothing on the Verta changes by a pixel. A colour screen gets the hue at the brightness
-- of the gray (or `shade`, 0 black to 255 white, where the gray is plain black or white), so text on it reads as well
-- as it did.
local HUE = {
    red = { 214, 24, 24 }, orange = { 240, 120, 0 }, yellow = { 250, 200, 0 }, green = { 0, 160, 60 },
    teal = { 0, 150, 150 }, blue = { 0, 92, 214 }, purple = { 130, 40, 180 }, pink = { 236, 80, 150 }, brown = { 150, 84, 30 },
}
Draw.HUES = HUE
local inks = {}

--- Is this a colour screen with colour switched on (KOReader's own setting)?
function Draw.colour()
    return Screen.isColorEnabled ~= nil and Screen:isColorEnabled() == true
end

function Draw.ink(name, gray, shade)
    if not Draw.colour() then return gray end
    local level = shade or gray:getColor8().a
    local night = Screen.night_mode == true
    local key = name .. level .. (night and "n" or "")
    local ink = inks[key]
    if not ink then
        local c = assert(HUE[name], name)
        local own = 0.299 * c[1] + 0.587 * c[2] + 0.114 * c[3]
        local rgb = {}
        for i = 1, 3 do
            local v = level > own and c[i] + (255 - c[i]) * (level - own) / (255 - own) or c[i] * level / own
            rgb[i] = math.floor(math.min(255, v) + 0.5)
        end
        if night then
            -- Night mode turns every colour into its opposite on the way to the panel: hand it the opposite hue at
            -- the same lightness, so red comes out as a red on black.
            local around = math.max(rgb[1], rgb[2], rgb[3]) + math.min(rgb[1], rgb[2], rgb[3])
            for i = 1, 3 do rgb[i] = around - rgb[i] end
        end
        ink = Blitbuffer.ColorRGB32(rgb[1], rgb[2], rgb[3], 0xFF)
        inks[key] = ink
    end
    return ink
end

--- True for a Draw.ink colour. While a screen paints (Draw.track is its list) where the colour goes is noted:
-- GameScreen gives those places, and only those, the slower refresh that shows colour in full.
local function tinted(color, x, y, w, h)
    if not color or Blitbuffer.isColor8(color) then return false end -- not `== nil`: a colour compares itself, and fails
    local t = Draw.track
    if t then
        x, y, w, h = math.floor(x), math.floor(y), math.ceil(w), math.ceil(h)
        t[string.format("%d,%d,%d,%d,%d,%d,%d", x, y, w, h, color.r, color.g, color.b)] = { x, y, w, h }
    end
    return true
end

--- Has this picture colour in it? Looks at every few pixels; always false on a gray screen.
function Draw.pictureHasColour(pic)
    if not Draw.colour() or not pic:isRGB() then return false end
    local w, h = pic:getWidth(), pic:getHeight()
    local step = math.max(1, math.floor(math.min(w, h) / 160))
    for y = 0, h - 1, step do
        for x = 0, w - 1, step do
            local c = pic:getPixel(x, y):getColorRGB32()
            if math.max(c.r, c.g, c.b) - math.min(c.r, c.g, c.b) > 24 then return true end
        end
    end
    return false
end

--- Notes a coloured picture painted at this place, as the drawing helpers do for their inks. `key` says which picture
-- and which part of it, so turning to another one is seen as a change.
function Draw.picturePainted(key, x, y, w, h)
    if Draw.track then
        Draw.track["picture:" .. key] = { math.floor(x), math.floor(y), math.ceil(w), math.ceil(h) }
    end
end

--- The box round every coloured place that is in one of two such lists and not in the other; nil when they are alike.
function Draw.changed(old, new)
    local x0, y0, x1, y1
    local function take(from, other)
        for key, r in pairs(from) do
            if not other[key] then
                x0, y0 = math.min(x0 or r[1], r[1]), math.min(y0 or r[2], r[2])
                x1, y1 = math.max(x1 or r[1] + r[3], r[1] + r[3]), math.max(y1 or r[2] + r[4], r[2] + r[4])
            end
        end
    end
    take(old, new)
    take(new, old)
    return x0 and { x = x0, y = y0, w = x1 - x0, h = y1 - y0 } or nil
end

--- Screen-independent size in pixels (design units at 160 dpi).
function Draw.S(n) return Screen:scaleBySize(n) end

--- Font size whose rendered line is roughly `px` pixels tall.
function Draw.px2size(px)
    local per_unit = Screen:scaleBySize(1000) / 1000
    return math.max(6, math.floor(px / per_unit / 1.35 + 0.5))
end

function Draw.face(opts)
    opts = opts or {}
    local name = Draw.FACES[opts.face or (opts.bold and "bold" or "sans")] or opts.face
    return Font:getFace(name, opts.size or 20)
end

function Draw.rect(bb, x, y, w, h, color)
    if w <= 0 or h <= 0 then return end
    if tinted(color, x, y, w, h) then
        bb:paintRectRGB32(math.floor(x), math.floor(y), math.floor(w), math.floor(h), color)
        return
    end
    bb:paintRect(math.floor(x), math.floor(y), math.floor(w), math.floor(h), color or Draw.BLACK)
end

--- Outline. `t` thickness in px, optional corner radius `r`.
function Draw.frame(bb, x, y, w, h, t, color, r)
    t = t or 1
    if r and r > 0 then
        if tinted(color, x, y, w, h) then
            bb:paintBorderRGB32(math.floor(x), math.floor(y), math.floor(w), math.floor(h), t, color, r)
            return
        end
        bb:paintBorder(math.floor(x), math.floor(y), math.floor(w), math.floor(h), t, color or Draw.BLACK, r)
        return
    end
    Draw.rect(bb, x, y, w, t, color)
    Draw.rect(bb, x, y + h - t, w, t, color)
    Draw.rect(bb, x, y, t, h, color)
    Draw.rect(bb, x + w - t, y, t, h, color)
end

--- Filled rectangle with an optional outline: Draw.box(bb, x, y, w, h, { fill = Draw.LIGHT, border = 2, r = 8 })
function Draw.box(bb, x, y, w, h, opts)
    opts = opts or {}
    if opts.r and opts.r > 0 and tinted(opts.fill, x, y, w, h) then
        bb:paintRoundedRectRGB32(math.floor(x), math.floor(y), math.floor(w), math.floor(h), opts.fill, opts.r)
    elseif opts.r and opts.r > 0 then
        bb:paintRoundedRect(math.floor(x), math.floor(y), math.floor(w), math.floor(h), opts.fill or Draw.WHITE, opts.r)
    else
        Draw.rect(bb, x, y, w, h, opts.fill or Draw.WHITE)
    end
    if opts.border and opts.border > 0 then
        Draw.frame(bb, x, y, w, h, opts.border, opts.border_color or Draw.BLACK, opts.r)
    end
end

--- Straight line of thickness t (any angle).
function Draw.line(bb, x0, y0, x1, y1, t, color)
    t = math.max(1, math.floor(t or 1))
    color = color or Draw.BLACK
    x0, y0, x1, y1 = math.floor(x0), math.floor(y0), math.floor(x1), math.floor(y1)
    local half = math.floor(t / 2)
    if x0 == x1 then
        Draw.rect(bb, x0 - half, math.min(y0, y1), t, math.abs(y1 - y0) + 1, color)
        return
    elseif y0 == y1 then
        Draw.rect(bb, math.min(x0, x1), y0 - half, math.abs(x1 - x0) + 1, t, color)
        return
    end
    local dx, dy = math.abs(x1 - x0), -math.abs(y1 - y0)
    local sx, sy = x0 < x1 and 1 or -1, y0 < y1 and 1 or -1
    local err = dx + dy
    local paint = tinted(color, math.min(x0, x1) - half, math.min(y0, y1) - half, dx + t, -dy + t) and bb.paintRectRGB32 or bb.paintRect
    while true do
        paint(bb, x0 - half, y0 - half, t, t, color)
        if x0 == x1 and y0 == y1 then break end
        local e2 = 2 * err
        if e2 >= dy then err = err + dy; x0 = x0 + sx end
        if e2 <= dx then err = err + dx; y0 = y0 + sy end
    end
end

--- Ring of thickness t.
function Draw.circle(bb, cx, cy, r, t, color)
    tinted(color, cx - r, cy - r, 2 * r + 1, 2 * r + 1)
    bb:paintCircle(math.floor(cx), math.floor(cy), math.floor(r), color or Draw.BLACK, math.max(1, math.floor(t or 1)))
end

--- Filled circle.
function Draw.disc(bb, cx, cy, r, color)
    r = math.floor(r)
    if r <= 0 then return end
    tinted(color, cx - r, cy - r, 2 * r + 1, 2 * r + 1)
    bb:paintCircle(math.floor(cx), math.floor(cy), r, color or Draw.BLACK, r)
end

function Draw.invert(bb, x, y, w, h)
    bb:invertRect(math.floor(x), math.floor(y), math.floor(w), math.floor(h))
end

--- Washes a region toward white (for "disabled" or "not yours").
function Draw.dim(bb, x, y, w, h, by)
    bb:lightenRect(math.floor(x), math.floor(y), math.floor(w), math.floor(h), by or 0.5)
end

local function textWidget(str, opts)
    return TextWidget:new{
        text = tostring(str),
        face = Draw.face(opts),
        fgcolor = opts.color or Draw.BLACK,
        max_width = opts.maxw,
        truncate_with_ellipsis = opts.maxw ~= nil,
    }
end

--- Size of a single line of text: w, h.
function Draw.textSize(str, opts)
    local tw = textWidget(str, opts or {})
    local s = tw:getSize()
    tw:free()
    return s.w, s.h
end

--[[--
One line of text. opts: size, bold, face, color, maxw (truncate with an ellipsis),
align = "left" | "center" | "right" (x is the left edge, centre or right edge),
valign = "top" | "middle" | "bottom" (y is the top, middle or bottom of the line box).
Returns w, h.
]]
function Draw.text(bb, str, x, y, opts)
    opts = opts or {}
    local tw = textWidget(str, opts)
    local s = tw:getSize()
    local px = x
    if opts.align == "center" then px = x - s.w / 2 elseif opts.align == "right" then px = x - s.w end
    local py = y
    if opts.valign == "middle" then py = y - s.h / 2 elseif opts.valign == "bottom" then py = y - s.h end
    px, py = math.floor(px), math.floor(py)
    if tinted(opts.color, px, py, s.w, s.h) and s.w > 0 and s.h > 0 then
        -- KOReader's one-line text knows grays only (TextWidget paints with colorblitFrom, which takes the brightness
        -- of a colour): the letters go white on black into a mask, and the colour through it.
        local pad = 4
        local mask = Blitbuffer.new(s.w + 2 * pad, s.h + 2 * pad, Blitbuffer.TYPE_BB8)
        mask:fill(Draw.BLACK)
        tw.fgcolor = Draw.WHITE
        tw:paintTo(mask, pad, pad)
        bb:colorblitFromRGB32(mask, px - pad, py - pad, 0, 0, s.w + 2 * pad, s.h + 2 * pad, opts.color)
        mask:free()
    else
        tw:paintTo(bb, px, py)
    end
    tw:free()
    return s.w, s.h
end

--- Wrapped paragraph inside width w. opts as Draw.text plus align for the lines. Returns height.
function Draw.para(bb, str, x, y, w, opts)
    opts = opts or {}
    local tb = TextBoxWidget:new{
        text = tostring(str),
        face = Draw.face(opts),
        width = math.floor(w),
        alignment = opts.align or "left",
        fgcolor = opts.color or Draw.BLACK,
        height = opts.maxh,
        height_adjust = opts.maxh ~= nil,
    }
    local h = tb:getSize().h
    tinted(opts.color, x, y, w, h)
    tb:paintTo(bb, math.floor(x), math.floor(y))
    tb:free()
    return h
end

--- Height a paragraph would take.
function Draw.paraHeight(str, w, opts)
    opts = opts or {}
    local tb = TextBoxWidget:new{ text = tostring(str), face = Draw.face(opts), width = math.floor(w) }
    local h = tb:getSize().h
    tb:free()
    return h
end

--- Largest font size (<= max) at which one line fits in w x h.
function Draw.fitSize(str, w, h, opts)
    opts = opts or {}
    local size = opts.max or Draw.px2size(h)
    local o = { face = opts.face, bold = opts.bold }
    while size > 6 do
        o.size = size
        local tw, th = Draw.textSize(str, o)
        if tw <= w and th <= h then break end
        size = size - 1
    end
    return size
end

--- A symbol from FreeSerif (suits, chess pieces U+2654..265F, dice U+2680..2685), centred on (cx, cy).
function Draw.symbol(bb, glyph, cx, cy, size, color)
    return Draw.text(bb, glyph, cx, cy, { face = "symbol", size = size, align = "center", valign = "middle", color = color })
end

--- Rank label: 1/14 -> A, 11 J, 12 Q, 13 K, else the number. Also accepts strings.
function Draw.rankLabel(rank)
    if type(rank) == "string" then return rank end
    return Draw.RANK_LABEL[rank] or tostring(rank)
end

--[[--
A playing card. card = { rank = 1..14 or "A", suit = "S"|"H"|"D"|"C" } (or nil with opts.back = true).
opts: back (face down), selected (thick frame and inverted corner), dim (washed out), label (replaces rank/suit text).
Hearts and diamonds are drawn hollow-ish (dark gray) so the two colours stay apart on grayscale; red on a colour screen.
]]
function Draw.card(bb, x, y, w, h, card, opts)
    opts = opts or {}
    local r = math.floor(math.min(w, h) * 0.08)
    local border = math.max(1, math.floor(w / 40))
    if opts.back then
        Draw.box(bb, x, y, w, h, { fill = Draw.WHITE, border = border, r = r })
        local inset = math.floor(w * 0.1)
        Draw.box(bb, x + inset, y + inset, w - 2 * inset, h - 2 * inset, { fill = Draw.GRAY, r = r })
        return
    end
    Draw.box(bb, x, y, w, h, { fill = Draw.WHITE, border = opts.selected and border * 3 or border, r = r })
    local color = (card and (card.suit == "H" or card.suit == "D")) and Draw.ink("red", Draw.DARK, 0x50) or Draw.BLACK
    if opts.label then
        Draw.para(bb, opts.label, x + 4, y + h * 0.3, w - 8, { size = Draw.px2size(h * 0.16), align = "center", color = color })
    elseif card then
        local corner = Draw.px2size(math.min(h * 0.22, w * 0.42))
        Draw.text(bb, Draw.rankLabel(card.rank), x + w * 0.08, y + h * 0.03, { size = corner, bold = true, color = color })
        Draw.symbol(bb, Draw.SUIT_GLYPH[card.suit] or "?", x + w * 0.5, y + h * 0.6, Draw.px2size(h * 0.42), color)
    end
    if opts.selected then
        Draw.invert(bb, x + border * 3, y + border * 3, w * 0.42, h * 0.26)
    end
    if opts.dim then Draw.dim(bb, x, y, w, h, 0.6) end
end

--- A die showing 1..6 with pips. opts: selected (inverted, on `ink` instead of black), held (thick frame).
function Draw.die(bb, x, y, s, value, opts)
    opts = opts or {}
    local r = math.floor(s * 0.15)
    local fg, bg = Draw.BLACK, Draw.WHITE
    if opts.selected then fg, bg = Draw.WHITE, opts.ink or Draw.BLACK end
    Draw.box(bb, x, y, s, s, { fill = bg, border = opts.held and math.max(3, math.floor(s / 12)) or math.max(1, math.floor(s / 30)), r = r })
    local p = {
        [1] = { { 2, 2 } }, [2] = { { 1, 1 }, { 3, 3 } }, [3] = { { 1, 1 }, { 2, 2 }, { 3, 3 } },
        [4] = { { 1, 1 }, { 3, 1 }, { 1, 3 }, { 3, 3 } }, [5] = { { 1, 1 }, { 3, 1 }, { 2, 2 }, { 1, 3 }, { 3, 3 } },
        [6] = { { 1, 1 }, { 3, 1 }, { 1, 2 }, { 3, 2 }, { 1, 3 }, { 3, 3 } },
    }
    for _, pip in ipairs(p[value] or {}) do
        Draw.disc(bb, x + s * pip[1] / 4, y + s * pip[2] / 4, s * 0.09, fg)
    end
end

--- Evenly spaced grid lines for a cols x rows board.
function Draw.grid(bb, x, y, cols, rows, cw, ch, t, color)
    t = t or 1
    for c = 0, cols do Draw.rect(bb, x + c * cw - math.floor(t / 2), y, t, rows * ch, color) end
    for r = 0, rows do Draw.rect(bb, x, y + r * ch - math.floor(t / 2), cols * cw, t, color) end
end

return Draw
