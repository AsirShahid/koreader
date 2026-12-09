--[[--
Murdle helpers: pagination, and the little pictures (category icons, marks) drawn with shelf/lib/draw.
Nothing here knows about the rules; screen.lua feeds it sizes and cells.
]]

local Draw = require("shelf/lib/draw")

local Art = {}

---------------------------------------------------------------------------------------------------
-- Flow: split a list of blocks (each with a height `h`) into pages that fit `availH`.

--- Returns a list of pages { first, last, y = { [i] = offset } }. A block taller than a page gets a page to itself.
function Art.paginate(blocks, availH, gap)
    gap = gap or 0
    local pages = {}
    local cur = { first = 1, last = 0, y = {} }
    local y = 0
    for i, b in ipairs(blocks) do
        if cur.last >= cur.first and y + b.h > availH then
            pages[#pages + 1] = cur
            cur = { first = i, last = i - 1, y = {} }
            y = 0
        end
        cur.y[i] = y
        cur.last = i
        y = y + b.h + gap
    end
    pages[#pages + 1] = cur
    return pages
end

---------------------------------------------------------------------------------------------------
-- Category icons: suspects (person), weapons (dagger), places (map pin), motives (heart).

--- Draws the icon for category `cat` (0 suspects, 1 weapons, 2 places, 3 motives) centred on (cx, cy), `s` px square.
function Art.categoryIcon(bb, cat, cx, cy, s, color)
    color = color or Draw.BLACK
    if cat == 0 then
        Draw.disc(bb, cx, cy - s * 0.22, s * 0.19, color)
        Draw.box(bb, cx - s * 0.32, cy + s * 0.02, s * 0.64, s * 0.42, { fill = color, r = math.floor(s * 0.2) })
    elseif cat == 1 then
        local t = math.max(3, math.floor(s * 0.15))
        Draw.line(bb, cx - s * 0.36, cy + s * 0.36, cx + s * 0.34, cy - s * 0.34, t, color)
        Draw.line(bb, cx - s * 0.30, cy - s * 0.04, cx + s * 0.04, cy + s * 0.30, math.max(3, math.floor(s * 0.11)), color)
        Draw.disc(bb, cx - s * 0.40, cy + s * 0.40, s * 0.1, color)
    elseif cat == 2 then
        local r = s * 0.27
        local top = cy - s * 0.14
        Draw.disc(bb, cx, top, r, color)
        local tipY = cy + s * 0.44
        local steps = math.floor(tipY - top)
        for i = 0, steps do
            local f = i / steps
            local half = r * (1 - f)
            Draw.rect(bb, cx - half, top + i, half * 2, 1, color)
        end
        Draw.disc(bb, cx, top, r * 0.4, Draw.WHITE)
    else
        Draw.symbol(bb, "\u{2665}", cx, cy, Draw.px2size(s * 1.15), color)
    end
end

---------------------------------------------------------------------------------------------------
-- Marks inside a square of side `cell` at (x, y).

--- A cross: heavy and black when the player made it, light and gray when the grid worked it out.
function Art.cross(bb, x, y, cell, derived)
    local inset = cell * 0.24
    local a, b = x + inset, y + inset
    local c, d = x + cell - inset, y + cell - inset
    if derived then
        local t = math.max(2, math.floor(cell * 0.045))
        Draw.line(bb, a, b, c, d, t, Draw.GRAY)
        Draw.line(bb, a, d, c, b, t, Draw.GRAY)
    else
        local t = math.max(5, math.floor(cell * 0.12))
        Draw.line(bb, a, b, c, d, t, Draw.BLACK)
        Draw.line(bb, a, d, c, b, t, Draw.BLACK)
    end
end

--- A locked-in square: a solid dot.
function Art.dot(bb, x, y, cell)
    Draw.disc(bb, x + cell / 2, y + cell / 2, cell * 0.29, Draw.BLACK)
end

return Art
