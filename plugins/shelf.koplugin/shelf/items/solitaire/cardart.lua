--[[--
Playing-card drawing shared by Solitaire and Hearts (port of CrossPlay's cards/CardArt, redrawn for the
Verta). Black suits are solid, red suits (hearts, diamonds) are outlines, so the two colours stay apart on
a grayscale screen; on a colour screen they are red and solid. Cards are the integers from deck.lua.

    CardArt.face(bb, x, y, w, h, card, { visible = 58, fan = "down" })   -- index fits the visible strip
    CardArt.face(bb, x, y, w, h, card, { visible = 56, fan = "sideways" })
    CardArt.face(bb, x, y, w, h, card, { dim = true })                   -- washed out: "the rules refuse this"
    CardArt.back(bb, x, y, w, h)
    CardArt.slot(bb, x, y, w, h, "K")                                    -- empty place
]]

local Deck = require("shelf/items/solitaire/deck")
local Draw = require("shelf/lib/draw")

local CardArt = {}

local SOLID = { [Deck.SPADES] = "\u{2660}", [Deck.CLUBS] = "\u{2663}" }
local OUTLINE = { [Deck.HEARTS] = "\u{2661}", [Deck.DIAMONDS] = "\u{2662}" }
local RED = { [Deck.HEARTS] = "\u{2665}", [Deck.DIAMONDS] = "\u{2666}" }

--- The suit glyph for a card or suit number: solid for black suits, outline for red ones.
function CardArt.glyph(suit)
    return SOLID[suit] or (Draw.colour() and RED[suit]) or OUTLINE[suit] or "?"
end

local function radius(w, h) return math.max(3, math.floor(math.min(w, h) * 0.07)) end

function CardArt.back(bb, x, y, w, h)
    local r = radius(w, h)
    local border = math.max(2, Draw.S(1))
    Draw.box(bb, x, y, w, h, { fill = Draw.WHITE, border = border, r = r })
    local inset = math.max(5, math.floor(w * 0.09))
    Draw.box(bb, x + inset, y + inset, w - 2 * inset, h - 2 * inset, { fill = Draw.ink("blue", Draw.GRAY, 0x70), r = math.max(2, r - 2) })
    -- Light diamond lattice so a back never reads as a flat grey slab.
    local step = math.max(10, math.floor(w / 7))
    for k = -h, w, step do
        local x0, y0 = x + inset + math.max(0, k), y + inset + math.max(0, -k)
        local len = math.min(w - 2 * inset - math.max(0, k), h - 2 * inset - math.max(0, -k))
        if len > 4 then Draw.line(bb, x0, y0, x0 + len - 1, y0 + len - 1, 1, Draw.LIGHT) end
    end
end

--- Empty place with a faint hint letter ("A" on a foundation, "K" on a tableau column).
function CardArt.slot(bb, x, y, w, h, letter)
    local r = radius(w, h)
    Draw.frame(bb, x + 1, y + 1, w - 2, h - 2, math.max(2, Draw.S(1)), Draw.GRAY, r)
    if letter then
        Draw.text(bb, letter, x + w / 2, y + h / 2, { size = Draw.px2size(h * 0.34), bold = true, align = "center", valign = "middle", color = Draw.LIGHT })
    end
end

--- A face-up card. opts: visible (px of the card still showing along the fan), fan ("down" | "sideways"),
-- selected (thick frame), dim (washed out), label (replaces the big centre suit; e.g. nothing).
function CardArt.face(bb, x, y, w, h, card, opts)
    opts = opts or {}
    local r = radius(w, h)
    local border = math.max(2, Draw.S(1))
    x, y = math.floor(x), math.floor(y)
    Draw.box(bb, x, y, w, h, { fill = Draw.WHITE, border = opts.selected and border * 3 or border, r = r })
    local suit, rank = Deck.suitOf(card), Deck.rankOf(card)
    local label = Deck.rankLabel(rank)
    local glyph = CardArt.glyph(suit)
    local ink = RED[suit] and Draw.ink("red", Draw.BLACK, 0x4C) or Draw.BLACK
    local pad = math.max(5, math.floor(w * 0.07))
    local visible = opts.visible
    if opts.fan == "sideways" and visible and visible < w then
        -- Narrow tall sliver: rank above suit.
        local px = math.max(16, math.min(math.floor(visible * 0.78), math.floor(h * 0.2)))
        local rw, rh = Draw.text(bb, label, x + pad, y + pad, { size = Draw.px2size(px), bold = true, color = ink })
        Draw.symbol(bb, glyph, x + pad + math.min(rw, visible - pad) / 2, y + pad + rh + px * 0.5, Draw.px2size(px * 1.2), ink)
    else
        local full = not (opts.fan == "down" and visible and visible < h)
        if full then
            -- Whole card: corner index (rank over a small suit) and a big suit low in the middle.
            local px = math.max(14, math.floor(h * 0.25))
            local rw = Draw.text(bb, label, x + pad, y + math.floor(pad * 0.4), { size = Draw.px2size(px), bold = true, color = ink })
            Draw.symbol(bb, glyph, x + pad + math.min(rw, w * 0.5) / 2, y + pad * 0.4 + px * 1.42, Draw.px2size(px * 1.1), ink)
            Draw.symbol(bb, glyph, x + w * 0.6, y + h * 0.68, Draw.px2size(h * 0.36), ink)
        else
            -- Covered card: one line, rank then suit, inside the strip that still shows.
            local strip = visible
            local px = math.max(14, math.min(math.floor(h * 0.27), strip - 2 * math.floor(pad * 0.7)))
            local ty = y + math.max(2, math.floor((strip - px) / 2))
            local rw = Draw.text(bb, label, x + pad, ty, { size = Draw.px2size(px), bold = true, color = ink })
            Draw.symbol(bb, glyph, x + pad + rw + px * 0.5, ty + px * 0.52, Draw.px2size(px * 1.3), ink)
        end
    end
    if opts.dim then Draw.dim(bb, x, y, w, h, 0.62) end
end

return CardArt
