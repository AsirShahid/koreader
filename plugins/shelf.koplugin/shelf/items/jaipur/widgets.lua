--[[--
Small drawing helpers for the Jaipur screens: cards with a mark, token chips, arrows, fitted text.
All take absolute pixel coordinates and paint into a Blitbuffer.
]]

local Art = require("shelf/items/jaipur/art")
local Core = require("shelf/items/jaipur/core")
local Draw = require("shelf/lib/draw")

local W = {}

W.GOOD_ART = { "diamond", "gold", "silver", "cloth", "spice", "leather" }
W.GOOD_TITLE = { "Diamond", "Gold", "Silver", "Cloth", "Spice", "Leather" }

local GOOD_HUE = { diamond = "red", gold = "yellow", silver = "teal", cloth = "purple", spice = "green", leather = "brown", camel = "orange" }

--- The ground of a card: `gray` on a gray screen, the good's own pale colour on a colour one (deeper when chosen).
function W.ground(name, gray, chosen)
    local hue = GOOD_HUE[name]
    return hue and Draw.ink(hue, gray, chosen and 0xB0 or 0xD8) or gray
end

function W.fs(px) return Draw.px2size(px) end

function W.hit(r, x, y) return r and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

--- Splits a band into `count` cells with `gap` between them and returns cell `index` (1-based).
function W.cell(band, count, index, gap)
    local cw = math.floor((band.w - (count - 1) * gap) / count)
    return { x = band.x + (index - 1) * (cw + gap), y = band.y, w = cw, h = band.h }
end

--- One line of text centred in a box, at the largest size (up to opts.max) that fits.
function W.fit(bb, str, r, opts)
    opts = opts or {}
    local size = Draw.fitSize(str, r.w, r.h, { bold = opts.bold, max = opts.max })
    Draw.text(bb, str, r.x + r.w / 2, r.y + r.h / 2, {
        size = size, bold = opts.bold, align = "center", valign = "middle", color = opts.color,
    })
    return size
end

--- A mark (good name, "camel" or "bonus") centred at cx, cy; falls back to a letter if the art is missing.
function W.mark(bb, name, cx, cy, size, color)
    if not Art.paint(bb, name, cx, cy, size) then
        Draw.text(bb, name:sub(1, 1):upper(), cx, cy, { size = Draw.px2size(size), bold = true, align = "center", valign = "middle", color = color })
    end
end

function W.markName(card)
    if card == Core.CAMEL then return "camel" end
    return W.GOOD_ART[card]
end

--- Solid arrow pointing down, from (cx, y), `len` long.
function W.arrowDown(bb, cx, y, len, thick)
    thick = thick or 5
    local head = math.floor(len * 0.35)
    Draw.rect(bb, cx - thick / 2, y, thick, len - head + 2, Draw.BLACK)
    for i = 0, head do
        Draw.rect(bb, cx - (head - i), y + len - head + i, 2 * (head - i) + 1, 1, Draw.BLACK)
    end
end

function W.arrowRight(bb, x, cy, len, thick)
    thick = thick or 5
    local head = math.floor(len * 0.3)
    Draw.rect(bb, x, cy - thick / 2, len - head + 2, thick, Draw.BLACK)
    for i = 0, head do
        Draw.rect(bb, x + len - head + i, cy - (head - i), 1, 2 * (head - i) + 1, Draw.BLACK)
    end
end

function W.arrowLeft(bb, x, cy, len, thick)
    thick = thick or 5
    local head = math.floor(len * 0.3)
    Draw.rect(bb, x + head - 2, cy - thick / 2, len - head + 2, thick, Draw.BLACK)
    for i = 0, head do
        Draw.rect(bb, x + i, cy - i, 1, 2 * i + 1, Draw.BLACK)
    end
end

--- A card with one mark in the middle, as the market draws one.
function W.card(bb, r, name, opts)
    opts = opts or {}
    local border = opts.border or math.max(2, math.floor(r.w / 28))
    Draw.box(bb, r.x, r.y, r.w, r.h, { fill = W.ground(name, opts.fill or Draw.WHITE), border = border, r = math.floor(r.w * 0.08) })
    local size = math.min(r.w, r.h) * 0.62
    W.mark(bb, name, r.x + r.w / 2, r.y + r.h / 2, size)
    if opts.dim then Draw.dim(bb, r.x + border, r.y + border, r.w - 2 * border, r.h - 2 * border, 0.6) end
end

--- A goods token: its value in a chip. Solid black when it is the one being taken.
function W.chip(bb, r, value, taken)
    local rad = math.floor(r.h * 0.22)
    if taken then
        Draw.box(bb, r.x, r.y, r.w, r.h, { fill = Draw.BLACK, r = rad })
    else
        Draw.box(bb, r.x, r.y, r.w, r.h, { fill = Draw.WHITE, border = math.max(2, math.floor(r.h / 16)), r = rad })
    end
    Draw.text(bb, tostring(value), r.x + r.w / 2, r.y + r.h / 2, {
        size = Draw.px2size(r.h * 0.55), bold = true, align = "center", valign = "middle", color = taken and Draw.WHITE or Draw.BLACK,
    })
end

--- A round seal: filled when won, a ring when not.
function W.seal(bb, cx, cy, radius, won)
    if won then
        Draw.disc(bb, cx, cy, radius, Draw.BLACK)
        Draw.disc(bb, cx, cy, radius * 0.55, Draw.WHITE)
        Draw.disc(bb, cx, cy, radius * 0.28, Draw.BLACK)
    else
        Draw.circle(bb, cx, cy, radius, math.max(2, math.floor(radius / 7)), Draw.BLACK)
    end
end

--- Rounded button: live is black on white with a heavy outline (or solid black), dead is washed out.
function W.button(bb, r, label, live, opts)
    opts = opts or {}
    local rad = math.floor(r.h * 0.3)
    local inner = { x = r.x + 14, y = r.y + 6, w = r.w - 28, h = r.h - 12 }
    if opts.solid and live then
        Draw.box(bb, r.x, r.y, r.w, r.h, { fill = Draw.BLACK, r = rad })
        W.fit(bb, label, inner, { bold = true, color = Draw.WHITE, max = opts.max })
    else
        Draw.box(bb, r.x, r.y, r.w, r.h, {
            fill = Draw.WHITE, border = live and math.max(4, math.floor(r.h / 14)) or 2, r = rad,
            border_color = live and Draw.BLACK or Draw.GRAY,
        })
        W.fit(bb, label, inner, { bold = live, color = live and Draw.BLACK or Draw.GRAY, max = opts.max })
    end
end

return W
