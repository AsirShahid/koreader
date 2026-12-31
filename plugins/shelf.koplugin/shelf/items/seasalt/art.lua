--[[--
Drawing for Sea Salt & Paper: card tiles, colour marks, pile and deck tiles, buttons.

Cards are drawn in grayscale-safe ways: every card shows its colour as a shape mark AND its name
(dark blue, light blue, ...), the face as a Lucide icon plus its name, and what its group is worth.

All sizes are written for the Verta's 1072 px width and scaled by `Art.u` for other widths.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Core = require("shelf/items/seasalt/core")
local Device = require("device")
local Draw = require("shelf/lib/draw")
local RenderImage = require("ui/renderimage")
local _ = require("gettext")
local Screen = Device.screen

local Art = {}

local BLACK, WHITE, GRAY, DARK = Draw.BLACK, Draw.WHITE, Draw.GRAY, Draw.DARK

--- Scales a design size (px at 1072 wide) to this screen.
function Art.u(n) return math.floor(n * Screen:getWidth() / 1072 + 0.5) end
local u = Art.u

-- Sizes below are the em size of the text in design pixels (1072 px wide, 300 dpi): 28 is about 6.7 pt,
-- 38 about 9 pt. A text line is TS times taller than its em.
local TS = 1.35
Art.TS = TS

--- Font size (KOReader units) for text whose em is `px` design pixels.
function Art.fs(px) return Draw.px2size(u(px) * TS) end

-- Icons (PNG, rendered from Lucide by gen/seasalt/gen_icons.py) --------------------------------------------
local here = (debug.getinfo(1, "S").source or ""):match("^@(.*)/[^/]*$") or "."
local icon_cache = {}

function Art.icon(kind, size)
    size = math.floor(size)
    local key = kind .. ":" .. size
    local bb = icon_cache[key]
    if bb == nil then
        bb = RenderImage:renderImageFile(here .. "/icons/k" .. kind .. ".png", false, size, size) or false
        icon_cache[key] = bb
    end
    return bb
end

function Art.drawIcon(bb, kind, x, y, size)
    local icon = Art.icon(kind, size)
    if icon then
        bb:blitFrom(icon, math.floor(x), math.floor(y), 0, 0, icon:getWidth(), icon:getHeight())
    end
end

-- Colour marks: eleven shapes (filled/hollow pairs, then three loose glyphs) ------------------------------
local function triangle(bb, cx, top, base, halfbase, color)
    local rows = math.max(1, math.floor(base - top))
    for i = 0, rows do
        local hw = halfbase * i / rows
        Draw.rect(bb, cx - hw, top + i, hw * 2 + 1, 1, color)
    end
end

local function diamond(bb, cx, cy, half, color)
    for i = -half, half do
        local hw = half - math.abs(i)
        Draw.rect(bb, cx - hw, cy + i, hw * 2 + 1, 1, color)
    end
end

-- The cards' own colours for a colour screen: the mark, and the band it stands on. Black, white and light grey (2, 5
-- and 7) are what they are on any screen.
local HUE = { [0] = { "blue", 0x40, 0xB8 }, { "blue", 0x88, 0xDC }, false, { "yellow", 0xA8, 0xD8 }, { "green", 0x80, 0xD0 }, false,
    { "purple", 0x50, 0xC0 }, false, { "orange", 0xA0, 0xDC }, { "pink", 0x90, 0xD8 }, { "orange", 0x78, 0xB4 } }

--- Draws colour `colour` (0..10) as a mark of about `s` px centred on cx, cy.
function Art.mark(bb, colour, cx, cy, s)
    local BLACK = HUE[colour] and Draw.ink(HUE[colour][1], Draw.BLACK, HUE[colour][2]) or BLACK
    s = math.floor(s)
    local half = s / 2
    local t = math.max(3, math.floor(s / 6))
    if colour == 0 then
        Draw.disc(bb, cx, cy, half, BLACK)
    elseif colour == 1 then
        Draw.disc(bb, cx, cy, half, BLACK)
        Draw.disc(bb, cx, cy, half - t, WHITE)
    elseif colour == 2 then
        Draw.rect(bb, cx - half, cy - half, s, s, BLACK)
    elseif colour == 3 then
        Draw.rect(bb, cx - half, cy - half, s, s, BLACK)
        Draw.rect(bb, cx - half + t, cy - half + t, s - 2 * t, s - 2 * t, WHITE)
    elseif colour == 4 or colour == 5 then
        triangle(bb, cx, cy - half, cy + half, half, BLACK)
        if colour == 5 then
            local f = (s - 3.4 * t) / s
            local cc = cy + s / 6
            triangle(bb, cx, cc - (cc - (cy - half)) * f, cc + ((cy + half) - cc) * f, half * f, WHITE)
        end
    elseif colour == 6 or colour == 7 then
        diamond(bb, cx, cy, math.floor(half), BLACK)
        if colour == 7 then diamond(bb, cx, cy, math.floor(half - t * 1.5), WHITE) end
    elseif colour == 8 then
        Draw.rect(bb, cx - half, cy - t / 2, s, t, BLACK)
        Draw.rect(bb, cx - t / 2, cy - half, t, s, BLACK)
    elseif colour == 9 then
        Draw.line(bb, cx - half, cy - half, cx + half, cy + half, t, BLACK)
        Draw.line(bb, cx - half, cy + half, cx + half, cy - half, t, BLACK)
    else
        local t2 = math.max(2, t - 1)
        Draw.rect(bb, cx - half, cy - t2 / 2, s, t2, BLACK)
        Draw.rect(bb, cx - t2 / 2, cy - half, t2, s, BLACK)
        local d = half * 0.72
        Draw.line(bb, cx - d, cy - d, cx + d, cy + d, t2, BLACK)
        Draw.line(bb, cx - d, cy + d, cx + d, cy - d, t2, BLACK)
    end
end

-- Text that fits ---------------------------------------------------------------------------------------------
local fit_cache = {}
--- Largest size (line <= linepx device px) at which `str` fits `w` wide.
function Art.fitText(str, w, linepx, bold)
    linepx = math.floor(linepx)
    local key = str .. "|" .. w .. "|" .. linepx .. (bold and "b" or "")
    local sz = fit_cache[key]
    if not sz then
        sz = Draw.fitSize(str, w, math.floor(linepx * 1.15), { max = Draw.px2size(linepx), bold = bold })
        fit_cache[key] = sz
    end
    return sz
end

--- One line of text in a box (shrinks to fit the width). opts: px (em in design px; default fills the height),
--- bold, color, align ("left"|"center"|"right").
function Art.label(bb, str, x, y, w, h, opts)
    opts = opts or {}
    local line = opts.px and u(opts.px) * TS or h
    local size = Art.fitText(str, math.floor(w), line, opts.bold)
    local align = opts.align or "left"
    local tx = x
    if align == "center" then tx = x + w / 2 elseif align == "right" then tx = x + w end
    Draw.text(bb, str, tx, y + h / 2, { size = size, bold = opts.bold, color = opts.color, align = align, valign = "middle", maxw = w })
end

-- Card tile ----------------------------------------------------------------------------------------------------
--- A card face in the box x,y,w,h. `card` is a card id; opts: pts (group points, or nil), selected (thick frame
--- and a black name band), heavy (thick frame only), dim, kind/colour (to draw a face without a card id).
function Art.tile(bb, x, y, w, h, card, opts)
    opts = opts or {}
    local kind = opts.kind or Core.kindOf(card)
    local colour = opts.colour or Core.colourOf(card)
    x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
    local k = math.min(1.35, math.max(1, h / u(190)))
    local r = u(8)
    local thick = (opts.selected or opts.heavy) and u(8) or u(2)
    Draw.box(bb, x, y, w, h, { fill = WHITE, border = thick, r = r })
    local pad = u(12)
    local topH = math.floor(u(46) * k)
    local midY = y + u(6) + topH / 2

    if Draw.colour() and HUE[colour] then
        Draw.rect(bb, x + thick, y + math.max(thick, r), w - 2 * thick, topH + u(6) - math.max(thick, r), Draw.ink(HUE[colour][1], WHITE, HUE[colour][3]))
    end

    -- colour mark and name, group points at the right
    local ms = math.floor(u(24) * k)
    Art.mark(bb, colour, x + pad + ms / 2 + u(2), midY, ms)
    local badgeR = math.floor(u(22) * k)
    local badge = opts.pts and (badgeR * 2 + u(18)) or 0
    Art.label(bb, Core.COLOUR_NAME[colour], x + pad + ms + u(10), y + u(6), w - 2 * pad - ms - u(10) - badge, topH, { px = 28 * k })
    if opts.pts then
        local bx = x + w - pad - badgeR
        Draw.circle(bb, bx, midY, badgeR, u(3), BLACK)
        Draw.text(bb, tostring(opts.pts), bx, midY, { size = Art.fs(34 * k), bold = true, align = "center", valign = "middle" })
    end

    -- name at the bottom (inverted when selected)
    local nameH = math.floor(u(54) * k)
    local nameY = y + h - u(4) - nameH
    local fg = BLACK
    if opts.selected then
        Draw.rect(bb, x + thick, nameY, w - 2 * thick, nameH + u(4) - thick, BLACK)
        fg = WHITE
    end
    Art.label(bb, Core.KIND_NAME[kind], x + pad, nameY, w - 2 * pad, nameH, { px = 38 * k, bold = true, align = "center", color = fg })

    -- face between
    local top = y + u(6) + topH
    local room = nameY - top
    local size = math.min(room - u(4), math.floor(u(130) * k), math.floor(w * 0.52))
    if size >= u(36) then
        Art.drawIcon(bb, kind, x + (w - size) / 2, top + (room - size) / 2, size)
        if opts.census ~= false then
            Draw.text(bb, "x" .. Core.KIND_SUPPLY[kind], x + w - pad, top + room / 2, { size = Art.fs(28 * k), align = "right", valign = "middle" })
        end
    end
    if opts.dim then Draw.dim(bb, x, y, w, h, 0.55) end
end

--- A discard pile: caption, depth, top card face. `card` nil = empty pile. opts: highlight, dim.
function Art.pile(bb, x, y, w, h, caption, card, depth, opts)
    opts = opts or {}
    x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
    Draw.box(bb, x, y, w, h, { fill = WHITE, border = opts.highlight and u(8) or u(2), r = u(8) })
    local pad = u(12)
    local topH = u(44)
    Art.label(bb, caption, x + pad, y + u(4), w * 0.45, topH, { px = 32, bold = true })
    if not card then
        Art.label(bb, _("Empty"), x + pad, y + topH, w - 2 * pad, h - topH - u(6), { px = 38, color = DARK, align = "center" })
        return
    end
    Art.label(bb, string.format(depth == 1 and _("%d card") or _("%d cards"), depth), x + w * 0.4, y + u(4), w * 0.6 - pad, topH, { px = 28, align = "right" })
    Draw.rect(bb, x + pad, y + topH + u(2), w - 2 * pad, u(2), GRAY)
    local kind, colour = Core.kindOf(card), Core.colourOf(card)
    local iy, ih = y + topH + u(8), h - topH - u(14)
    local isz = math.min(ih, u(112))
    Art.drawIcon(bb, kind, x + pad, iy + (ih - isz) / 2, isz)
    local tx = x + pad + isz + u(12)
    local tw = x + w - pad - tx
    Art.label(bb, Core.KIND_NAME[kind], tx, iy, tw - u(70), ih * 0.45, { px = 38, bold = true })
    Art.label(bb, "x" .. Core.KIND_SUPPLY[kind], x + w - pad - u(70), iy, u(70), ih * 0.45, { px = 28, align = "right" })
    local ms = u(24)
    Art.mark(bb, colour, tx + ms / 2, iy + ih * 0.72, ms)
    Art.label(bb, Core.COLOUR_NAME[colour], tx + ms + u(10), iy + ih * 0.72 - u(22), tw - ms - u(10), u(44), { px = 28 })
    if opts.dim then Draw.dim(bb, x, y, w, h, 0.55) end
end

--- The draw deck: a gray block with the cards left. opts.highlight outlines it as tappable.
function Art.deck(bb, x, y, w, h, count, opts)
    opts = opts or {}
    x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
    Draw.box(bb, x, y, w, h, { fill = Draw.LIGHT, border = opts.highlight and u(8) or u(2), r = u(8) })
    -- a card-back pattern: diagonal lines
    local step = u(14)
    for i = step, w + h, step do
        local x0, y0 = x + math.min(i, w - u(8)), y + math.max(0, i - w) + u(8)
        local x1, y1 = x + math.max(0, i - h) + u(8), y + math.min(i, h - u(8))
        if x0 > x1 + 1 then Draw.line(bb, x0, y0, x1, y1, 1, GRAY) end
    end
    Art.label(bb, _("DECK"), x, y + h * 0.06, w, h * 0.26, { px = 32, bold = true, align = "center" })
    local nw, nh = u(130), h * 0.46
    Draw.box(bb, x + (w - nw) / 2, y + h * 0.38, nw, nh, { fill = WHITE, border = u(2), r = u(6) })
    Art.label(bb, tostring(count), x + (w - nw) / 2, y + h * 0.38, nw, nh, { px = 56, bold = true, align = "center" })
end

--- A big touch button. opts: enabled (default true), filled (default true), px (em, default 44).
function Art.button(bb, x, y, w, h, text, opts)
    opts = opts or {}
    x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
    local enabled = opts.enabled ~= false
    local filled = opts.filled ~= false
    local r = u(12)
    local px = opts.px or 44
    if enabled and filled then
        Draw.box(bb, x, y, w, h, { fill = BLACK, r = r })
        Art.label(bb, text, x + u(12), y, w - u(24), h, { px = px, bold = true, color = WHITE, align = "center" })
    elseif enabled then
        Draw.box(bb, x, y, w, h, { fill = WHITE, border = u(4), r = r })
        Art.label(bb, text, x + u(12), y, w - u(24), h, { px = px, bold = true, align = "center" })
    else
        Draw.box(bb, x, y, w, h, { fill = WHITE, border = u(2), border_color = GRAY, r = r })
        Art.label(bb, text, x + u(12), y, w - u(24), h, { px = px, color = GRAY, align = "center" })
    end
end

return Art
