--[[--
Toy Battle drawing: the marks (one alphabet shared by cards and bases), the board, the small board, the card
faces and the how-to scenes. Port of ToyBattleScreens / ToyBattleMenus / ToyBattleHowTo drawing, rebuilt for a
grayscale 1072x1448 panel. All sizes are in pixels and passed in; nothing here knows about the shelf screen.

The two sides must read apart in grayscale: YOURS is a black plate with a white numeral, THEIRS is a white plate
ringed in black with a black numeral. An empty base is light gray, a base with anyone on it is mid gray.
]]

local Core = require("shelf/items/toybattle/core")
local Draw = require("shelf/lib/draw")
local bit = require("bit")
local band, lshift = bit.band, bit.lshift

local Art = {}

local BLACK, WHITE, LIGHT, GRAY, DARK = Draw.BLACK, Draw.WHITE, Draw.LIGHT, Draw.GRAY, Draw.DARK

--- The plate of a side: yours black, theirs white; blue and pale red on a colour screen.
local function plate(mine) return mine and Draw.ink("blue", BLACK, 0x48) or Draw.ink("red", WHITE, 0xB8) end
local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

local function fs(px) return Draw.px2size(px) end
Art.fs = fs

-- Primitives ------------------------------------------------------------------------

--- Filled triangle by scanlines.
function Art.tri(bb, x1, y1, x2, y2, x3, y3, color)
    local ymin, ymax = floor(min(y1, y2, y3)), ceil(max(y1, y2, y3))
    local e = { { x1, y1, x2, y2 }, { x2, y2, x3, y3 }, { x3, y3, x1, y1 } }
    for y = ymin, ymax - 1 do
        local yc = y + 0.5
        local lo, hi
        for i = 1, 3 do
            local xa, ya, xb, yb = e[i][1], e[i][2], e[i][3], e[i][4]
            if (ya <= yc and yc < yb) or (yb <= yc and yc < ya) then
                local x = xa + (yc - ya) * (xb - xa) / (yb - ya)
                if not lo or x < lo then lo = x end
                if not hi or x > hi then hi = x end
            end
        end
        if lo and hi then Draw.rect(bb, floor(lo), y, max(1, ceil(hi) - floor(lo)), 1, color) end
    end
end
local tri = Art.tri

--- Four corner brackets around a box.
function Art.bracket(bb, x, y, w, h, arm, t, color)
    color = color or BLACK
    t = max(2, floor(t or 4))
    arm = floor(arm)
    local r, b = x + w, y + h
    Draw.rect(bb, x, y, arm, t, color) Draw.rect(bb, x, y, t, arm, color)
    Draw.rect(bb, r - arm, y, arm, t, color) Draw.rect(bb, r - t, y, t, arm, color)
    Draw.rect(bb, x, b - t, arm, t, color) Draw.rect(bb, x, b - arm, t, arm, color)
    Draw.rect(bb, r - arm, b - t, arm, t, color) Draw.rect(bb, r - t, b - arm, t, arm, color)
end

-- The alphabet ------------------------------------------------------------------------
--
-- A SILHOUETTE says whether a slot restricts what may be placed on it (square corners). A BADGE says what a base
-- does after a troop lands (filled disc, glyph knocked out white, pinned top right).

--- A special-base glyph centred on (cx, cy), `size` pixels across. `white` draws it knocked out of black.
function Art.glyph(bb, cx, cy, size, what, white)
    local ink = white and WHITE or BLACK
    local h = size / 2
    local t = max(2, floor(size / 7))
    if what == Core.RECALL then
        tri(bb, cx, cy - h, cx - h, cy + h, cx + h, cy + h, ink)
    elseif what == Core.DRAW then
        tri(bb, cx, cy + h, cx - h, cy - h, cx + h, cy - h, ink)
    elseif what == Core.EXHUME then
        tri(bb, cx, cy - h, cx - h, cy + h - t, cx + h, cy + h - t, ink)
        Draw.rect(bb, cx - h, cy + h - t + 1, size, t, ink)
    elseif what == Core.SHOVE then
        tri(bb, cx + h, cy, cx - h, cy - h, cx - h, cy + h, ink)
    elseif what == Core.SUPPRESS then
        Draw.box(bb, cx - h, cy - h + 1, size, size - 2, { fill = ink, r = max(1, floor(size / 6)) })
    elseif what == Core.GATE then
        Draw.rect(bb, cx - h, cy - h, size, t, ink)
        Draw.rect(bb, cx - h, cy + h - t, size, t, ink)
    elseif what == Core.NULLIFY then
        Draw.line(bb, cx - h, cy - h, cx + h, cy + h, t + 1, ink)
        Draw.line(bb, cx + h, cy - h, cx - h, cy + h, t + 1, ink)
    end
end
local glyph = Art.glyph

--- What a troop does, in the same alphabet. Nothing for Kwak and Roxy.
function Art.troopMark(bb, cx, cy, size, kind)
    local h = size / 2
    local t = max(2, floor(size / 8))
    if kind == Core.SKULLY then
        glyph(bb, cx - h + 1, cy, size, Core.DRAW, false)
        glyph(bb, cx + h - 1, cy, size, Core.DRAW, false)
    elseif kind == Core.STAR then
        glyph(bb, cx, cy, size, Core.DRAW, false)
    elseif kind == Core.CAPN then
        -- Go again: a shaft with a riser at its far end and a head pointing back the way you came.
        local bar = cy + h / 2
        Draw.rect(bb, cx - h / 2, bar, h + h / 2, t, BLACK)
        Draw.rect(bb, cx + h - t, cy - h, t, h + h / 2 + t, BLACK)
        tri(bb, cx - h, bar + t / 2, cx - h / 3, bar - h / 2 + t / 2, cx - h / 3, bar + h / 2 + t * 1.5, BLACK)
    elseif kind == Core.JUMBO then
        glyph(bb, cx, cy, size, Core.NULLIFY, false)
    elseif kind == Core.HOOK then
        glyph(bb, cx, cy, size, Core.SHOVE, false)
    elseif kind == Core.XB42 then
        Draw.circle(bb, cx, cy, h, t, BLACK)
        Draw.disc(bb, cx, cy, max(2, t), BLACK)
    end
end

--- The numeral and mark of a troop on a card of w x h at (x, y). `ground` is a Draw colour.
function Art.cardFace(bb, x, y, w, h, kind, ground, edge)
    Draw.box(bb, x, y, w, h, { fill = ground, border = edge or 2, r = max(4, floor(w * 0.09)) })
    local pip = Core.PIPS[kind]
    local marked = kind ~= Core.KWAK and kind ~= Core.ROXY
    local numeral = fs(h * (marked and 0.34 or 0.5))
    if kind == Core.KWAK then numeral = fs(h * 0.7) end
    if marked then
        Draw.text(bb, pip, x + w / 2, y + h * 0.09 + h * 0.26 / 2 + (kind == Core.KWAK and h * 0.1 or 0),
            { size = numeral, bold = true, align = "center", valign = "middle" })
        Art.troopMark(bb, x + w / 2, y + h - h * 17 / 64, w * 12 / 48, kind)
    else
        local dy = kind == Core.KWAK and h * 0.1 or 0
        Draw.text(bb, pip, x + w / 2, y + h / 2 + dy, { size = numeral, bold = true, align = "center", valign = "middle" })
    end
end

--- What a gate admits, in as few characters as fit under a base: a range when the values run on.
function Art.gateLabel(admits)
    local lo, hi, count = -1, -1, 0
    for k = 1, 7 do
        if band(admits, lshift(1, k)) ~= 0 then
            if lo < 0 then lo = k end
            hi = k
            count = count + 1
        end
    end
    local joker = band(admits, 1) ~= 0
    local run = count > 1 and (hi - lo + 1) == count
    local s = joker and "*" or ""
    if count == 0 then
        return s
    elseif run then
        return s .. lo .. "-" .. hi
    end
    for k = 1, 7 do
        if band(admits, lshift(1, k)) ~= 0 then s = s .. k end
    end
    return s
end

-- The board ---------------------------------------------------------------------------

--- Pixel geometry of a terrain inside the box (bx, by, bw, bh), turned round for seat 1. The slot size adapts to
--- the closest pair of slots so no two ever touch.
function Art.boardGeometry(t, bx, by, bw, bh, seat)
    local geo = { terrain = t, seat = seat, bx = bx, by = by, bw = bw, bh = bh }
    local function layout(slot)
        local pad = 6
        local inset = slot / 2 + pad
        local topInset, botInset = inset, inset + (Art.hasGate(t) and floor(slot * 0.3) or 0)
        local uw, uh = bw - 2 * inset, bh - topInset - botInset
        local function nx(i) local v = t.x[i]; return seat == 0 and v or 1000 - v end
        local function ny(i) local v = t.y[i]; return seat == 0 and v or 1000 - v end
        local px, py = {}, {}
        for i = 0, t.slotCount - 1 do
            px[i] = bx + inset + nx(i) * uw / 1000
            py[i] = by + topInset + ny(i) * uh / 1000
        end
        return px, py
    end
    local slot = min(bw, bh) * 0.13
    local px, py
    for _i = 1, 3 do
        px, py = layout(slot)
        local md = 1e9
        for i = 0, t.slotCount - 1 do
            for j = i + 1, t.slotCount - 1 do
                local d = math.sqrt((px[i] - px[j]) ^ 2 + (py[i] - py[j]) ^ 2)
                if d < md then md = d end
            end
        end
        slot = max(60, min(0.78 * md, min(bw, bh) * 0.14, 128))
    end
    px, py = layout(slot)
    geo.slot = floor(slot)
    geo.px, geo.py = px, py
    geo.radius = floor(slot / 2) + 16
    local inset = slot / 2 + 6
    local topInset, botInset = inset, inset + (Art.hasGate(t) and floor(slot * 0.3) or 0)
    --- Normalised board coordinates (0..1000, seat 0's view) to pixels, the way the slots are mapped.
    geo.map = function(nx, ny)
        if seat == 1 then nx, ny = 1000 - nx, 1000 - ny end
        return bx + inset + nx * (bw - 2 * inset) / 1000, by + topInset + ny * (bh - topInset - botInset) / 1000
    end
    return geo
end

function Art.hasGate(t)
    for slot = 0, t.slotCount - 1 do
        if t.gate[slot] ~= 0 then return true end
    end
    return false
end

--- The slot under (x, y): nearest centre within reach, or nil.
function Art.slotAt(geo, x, y)
    local best, bd
    for slot = 0, geo.terrain.slotCount - 1 do
        local d = math.sqrt((x - geo.px[slot]) ^ 2 + (y - geo.py[slot]) ^ 2)
        if d <= geo.radius and (not bd or d < bd) then best, bd = slot, d end
    end
    return best
end

local function numeralFont(slot) return fs(slot * 0.56) end

-- One base, drawn where the geometry says it is.
local function drawSlot(bb, geo, game, slot, candidate, viewer, cursor)
    local b = geo.terrain
    local S = geo.slot
    local cx, cy = floor(geo.px[slot]), floor(geo.py[slot])
    local x, y = cx - floor(S / 2), cy - floor(S / 2)
    local isHq = slot >= b.baseCount
    local holder = (not isHq) and Core.occupantSeat(game, slot) or 255
    local special = (game.specialBases == 1 and slot < b.baseCount) and b.special[slot] or 0
    local gated = game.specialBases == 1 and b.gate[slot] ~= 0
    local restricts = gated or special == Core.GATE
    local r = restricts and 0 or max(6, floor(S * 0.15))
    local edge = isHq and 7 or (special ~= 0 and 6 or 4)

    -- A square corner means the SLOT has a rule about what may land on it. The weight of the edge says "this does
    -- something" from across the board.
    local ground = (holder == 255) and LIGHT or GRAY
    if isHq then ground = LIGHT end
    Draw.box(bb, x, y, S, S, { fill = ground, border = edge, r = r })

    if gated then
        local label = Art.gateLabel(b.gate[slot])
        local fsz = fs(S * 0.24)
        local tw, th = Draw.textSize(label, { size = fsz, bold = true })
        local tabW, tabH = max(floor(S * 0.62), tw + 14), th + 4
        local below = y + S - 2 + tabH <= geo.by + geo.bh + floor(S * 0.3)
        local ty = below and (y + S - 2) or (y - tabH + 2)
        Draw.box(bb, cx - floor(tabW / 2), ty, tabW, tabH, { fill = WHITE, border = 3, r = 8 })
        Draw.text(bb, label, cx, ty + 2, { size = fsz, bold = true, align = "center" })
    end

    if isHq then
        local mine = b.hqSeat[slot - b.baseCount] == viewer
        local inset = floor(S * 0.17)
        Draw.box(bb, x + inset, y + inset, S - 2 * inset, S - 2 * inset, { fill = plate(mine), border = 3, r = 6 })
        Draw.text(bb, mine and "H" or "E", cx, cy, { size = numeralFont(S), bold = true, align = "center", valign = "middle",
            color = mine and WHITE or BLACK })
    elseif holder ~= 255 then
        local kind = Core.occupantTroop(game, slot)
        local ours = holder == viewer
        local inset = floor(S * 0.16)
        local ix, iy, iw = x + inset, y + inset, S - 2 * inset
        if ours then
            Draw.box(bb, ix, iy, iw, iw, { fill = plate(true), r = max(4, floor(S * 0.12)) })
        else
            Draw.box(bb, ix, iy, iw, iw, { fill = plate(false), border = 4, r = max(4, floor(S * 0.12)) })
        end
        local dy = kind == Core.KWAK and S * 0.1 or 0
        Draw.text(bb, Core.PIPS[kind], cx, cy + dy, { size = kind == Core.KWAK and fs(S * 0.9) or numeralFont(S), bold = true,
            align = "center", valign = "middle", color = ours and WHITE or BLACK })
        -- Stack depth as a small count at the bottom corner: the buried troops are the whole reason this is not draughts.
        local depth = Core.stackDepth(game, slot)
        if depth > 1 then
            local br = max(13, floor(S * 0.16))
            Draw.disc(bb, x + S - 4, y + S - 4, br + 2, BLACK)
            Draw.disc(bb, x + S - 4, y + S - 4, br - 1, WHITE)
            Draw.text(bb, tostring(depth), x + S - 4, y + S - 4, { size = fs(br * 1.25), bold = true, align = "center", valign = "middle" })
        end
    end

    if special ~= 0 and not isHq then
        local br = max(11, floor(S * 0.17))
        local bx2, by2 = x + S - 3, y + 3
        Draw.disc(bb, bx2, by2, br + 2, WHITE)
        Draw.disc(bb, bx2, by2, br, BLACK)
        glyph(bb, bx2, by2, br * 1.1, special, true)
    end

    if candidate then
        Art.bracket(bb, x - 9, y - 9, S + 18, S + 18, floor(S * 0.3), 6)
    end
    if cursor then
        Draw.frame(bb, x - 14, y - 14, S + 28, S + 28, 4, BLACK, 14)
    end
end

--- The whole board: paths, medals, bases. `game` is the position to show (the projected one mid-move).
function Art.drawBoard(bb, geo, game, candidates, viewer, cursorSlot, lastTaken)
    local b = geo.terrain
    -- Paths first, so the bases sit on top of them.
    for e = 0, b.edgeCount - 1 do
        local a, z = b.edges[e][1], b.edges[e][2]
        Draw.line(bb, geo.px[a], geo.py[a], geo.px[z], geo.py[z], max(5, floor(geo.slot * 0.08)), BLACK)
    end
    -- Medals sit in the region they belong to. Without these the board is a graph, not a game.
    local pipR = max(7, floor(geo.slot * 0.12))
    for r = 0, b.regionCount - 1 do
        if band(game.regionsTaken, lshift(1, r)) == 0 then
            -- Same mapping as the slots, so a medal cannot land where a base would not.
            local at_x, at_y = geo.map(b.regions[r].x, b.regions[r].y)
            local count = b.regions[r].medals
            local span = count * (pipR * 2 + 4) - 4
            Draw.box(bb, at_x - span / 2 - 7, at_y - pipR - 6, span + 14, pipR * 2 + 12, { fill = WHITE, r = 10 })
            for i = 0, count - 1 do
                Draw.disc(bb, at_x - span / 2 + pipR + i * (pipR * 2 + 4), at_y, pipR, BLACK)
            end
        end
    end
    for slot = 0, b.slotCount - 1 do
        drawSlot(bb, geo, game, slot, candidates ~= 0 and band(candidates, lshift(1, slot)) ~= 0, viewer, cursorSlot == slot)
    end
    -- An H.Q. capture is a place, so it is marked in place.
    if lastTaken then
        local S = geo.slot
        local cx, cy = geo.px[lastTaken], geo.py[lastTaken]
        local arm = floor(S / 2) + 14
        Art.bracket(bb, cx - arm, cy - arm, arm * 2, arm * 2, 26, 7)
    end
end

-- The board, small: used by the menu, setup, map list and the base briefing -------------------

function Art.miniBoard(bb, x, y, w, h, t, game, spotlight)
    local slots = t.slotCount
    local shorter = min(w, h)
    local node = max(9, min(floor(shorter / 8), 34))
    local pad = floor(node / 2) + 8
    local left, top = x + pad, y + pad
    local uw, uh = w - 2 * pad, h - 2 * pad
    if uw <= 0 or uh <= 0 then return end
    local function px(slot) return left + t.x[slot] * uw / 1000 end
    local function py(slot) return top + t.y[slot] * uh / 1000 end
    local lw = max(2, floor(node / 7))
    for e = 0, t.edgeCount - 1 do
        local a, z = t.edges[e][1], t.edges[e][2]
        Draw.line(bb, px(a), py(a), px(z), py(z), lw, BLACK)
    end
    for slot = 0, slots - 1 do
        local cx, cy = floor(px(slot)), floor(py(slot))
        local nx0, ny0 = cx - floor(node / 2), cy - floor(node / 2)
        local isHq = slot >= t.baseCount
        local held = (game and not isHq) and Core.occupantSeat(game, slot) or 255
        local r = (node >= 18 and t.gate[slot] ~= 0) and 0 or max(3, floor(node / 4))
        if held == 0 then
            Draw.box(bb, nx0, ny0, node, node, { fill = BLACK, r = r })
        elseif held == 1 then
            Draw.box(bb, nx0, ny0, node, node, { fill = WHITE, border = max(2, lw), r = r })
        else
            Draw.box(bb, nx0, ny0, node, node, { fill = LIGHT, border = max(2, lw), r = r })
        end
        if isHq then
            Draw.frame(bb, nx0 - 5, ny0 - 5, node + 10, node + 10, max(2, lw), BLACK, 5)
        end
        if spotlight and band(spotlight, lshift(1, slot)) ~= 0 then
            local arm = floor(node / 2) + 7
            Art.bracket(bb, cx - arm, cy - arm, arm * 2, arm * 2, floor(arm * 0.7), 3)
        end
    end
end

-- Troop reference: a grid of card faces with what each does ----------------------------------

function Art.troopReference(bb, x, y, w, h, columns, blurbs)
    local cols = max(1, columns)
    local rows = ceil(8 / cols)
    local gut = 18
    local colW = floor((w - gut * (cols - 1)) / cols)
    local rowH = floor(h / rows)
    local cardH = min(rowH - 12, cols == 1 and 130 or 150)
    local cardW = floor(cardH * 48 / 64)
    local namePx, blurbPx = cols == 1 and 38 or 32, cols == 1 and 30 or 26
    local textW = colW - cardW - gut
    for k = 0, 7 do
        local col, row = floor(k / rows), k % rows
        local cx, cy = x + col * (colW + gut), y + row * rowH
        Art.cardFace(bb, cx, cy + floor((rowH - cardH) / 2), cardW, cardH, k, LIGHT, 3)
        local tx = cx + cardW + gut
        local blurbH = Draw.paraHeight(blurbs[k], textW, { size = fs(blurbPx) })
        local top = cy + floor((rowH - (namePx * 1.3 + blurbH)) / 2)
        Draw.text(bb, Core.TROOP_NAMES[k], tx, top, { size = fs(namePx), bold = true, maxw = textW })
        Draw.para(bb, blurbs[k], tx, top + namePx * 1.3, textW, { size = fs(blurbPx) })
    end
end

-- How-to scenes -------------------------------------------------------------------------------

local function verdictMark(bb, cx, cy, size, yes)
    local r = size / 2
    local h = size / 4
    Draw.disc(bb, cx, cy, r + 3, WHITE)
    Draw.disc(bb, cx, cy, r, BLACK)
    local t = max(3, floor(size / 8))
    if yes then
        Draw.line(bb, cx - h, cy, cx - h / 3, cy + h, t, WHITE)
        Draw.line(bb, cx - h / 3, cy + h, cx + h, cy - h, t, WHITE)
    else
        Draw.line(bb, cx - h, cy - h, cx + h, cy + h, t, WHITE)
        Draw.line(bb, cx + h, cy - h, cx - h, cy + h, t, WHITE)
    end
end

-- Draws one scene page into the box. Nodes are inset by their own radius plus what hangs outside them.
function Art.drawScene(bb, x, y, w, h, page, node, Howto)
    local extra = floor(node / 6 + node / 4 + 6)
    local pad = floor(node / 2) + extra
    local uw, uh = w - 2 * pad, h - 2 * pad
    if uw <= 0 or uh <= 0 then return end
    local function at(nx, ny) return x + pad + nx * uw / 1000, y + pad + ny * uh / 1000 end
    for i, l in ipairs(Howto.links) do
        local a, b = page.nodes[l[1]], page.nodes[l[2]]
        local ax, ay = at(a.x, a.y)
        local bx, by = at(b.x, b.y)
        local held = page.held and Howto.heldLinks[i]
        Draw.line(bb, ax, ay, bx, by, held and max(10, floor(node * 0.16)) or max(3, floor(node / 18)), BLACK)
    end
    for _i, m in ipairs(page.medals or {}) do
        local mx, my = at(m.x, m.y)
        local pipR = max(8, floor(node / 6 + 2))
        local span = m.count * (pipR * 2 + 4) - 4
        Draw.box(bb, mx - span / 2 - 7, my - pipR - 6, span + 14, pipR * 2 + 12, { fill = WHITE, r = 10 })
        for i = 0, m.count - 1 do Draw.disc(bb, mx - span / 2 + pipR + i * (pipR * 2 + 4), my, pipR, BLACK) end
        if band(m.mark, Howto.RING) ~= 0 then
            Art.bracket(bb, mx - span / 2 - 14, my - pipR - 13, span + 28, pipR * 2 + 26, 14, 4)
        end
    end
    for i, n in ipairs(page.nodes) do
        local cx, cy = at(n.x, n.y)
        cx, cy = floor(cx), floor(cy)
        local half = floor(node / 2)
        local bx0, by0 = cx - half, cy - half
        local hq = n.face == "E" or n.face == "H"
        local restricts = n.badge == Core.GATE or n.badge == Core.NULLIFY
        local corner = restricts and 0 or floor(node / 6)
        local empty = n.owner == Howto.NOBODY or n.face == " "
        Draw.box(bb, bx0, by0, node, node, { fill = empty and LIGHT or GRAY, border = hq and 6 or (n.badge ~= 0 and 5 or 4), r = corner })
        local fsz = fs(node * 0.58)
        if hq then
            local mine = n.face == "H"
            local inset = floor(node / 6)
            Draw.box(bb, bx0 + inset, by0 + inset, node - 2 * inset, node - 2 * inset, { fill = plate(mine), border = 3, r = 6 })
            Draw.text(bb, n.face, cx, cy, { size = fsz, bold = true, align = "center", valign = "middle", color = mine and WHITE or BLACK })
        elseif n.face ~= " " then
            local ours = n.owner == Howto.YOURS
            local inset = floor(node / 6)
            if ours then
                Draw.box(bb, bx0 + inset, by0 + inset, node - 2 * inset, node - 2 * inset, { fill = plate(true), r = 8 })
            else
                Draw.box(bb, bx0 + inset, by0 + inset, node - 2 * inset, node - 2 * inset, { fill = plate(false), border = 4, r = 8 })
            end
            Draw.text(bb, n.face, cx, cy, { size = fsz, bold = true, align = "center", valign = "middle", color = ours and WHITE or BLACK })
        end
        if n.badge ~= 0 then
            local br = max(11, floor(node / 5 + 2))
            Draw.disc(bb, bx0 + node - 3, by0 + 3, br + 2, WHITE)
            Draw.disc(bb, bx0 + node - 3, by0 + 3, br, BLACK)
            glyph(bb, bx0 + node - 3, by0 + 3, br * 1.1, n.badge, true)
        end
        if band(n.mark, Howto.RING) ~= 0 then
            local arm = half + 10
            Art.bracket(bb, cx - arm, cy - arm, arm * 2, arm * 2, floor(arm * 0.55), 5)
        end
        local vx, vy = bx0 + node + floor(node / 6), by0 + node + floor(node / 6)
        if band(n.mark, Howto.TICK) ~= 0 then verdictMark(bb, vx, vy, floor(node / 2), true) end
        if band(n.mark, Howto.CROSS) ~= 0 then verdictMark(bb, vx, vy, floor(node / 2), false) end
    end
end

return Art
