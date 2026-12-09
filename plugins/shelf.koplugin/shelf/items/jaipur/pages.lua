--[[--
Jaipur's illustrated how-to-play (eight pages, one idea each, as in the C++ app) and the price list the menu shows.
Every diagram is made of the game's own pieces: the same cards, tokens, camels and bonus mark.
]]

local Core = require("shelf/items/jaipur/core")
local Draw = require("shelf/lib/draw")
local W = require("shelf/items/jaipur/widgets")
local _ = require("gettext")

local Pages = {}

Pages.COUNT = 8

local function center(bb, str, cx, y, size, opts)
    opts = opts or {}
    Draw.text(bb, str, cx, y, { size = size, bold = opts.bold, align = "center", color = opts.color, maxw = opts.maxw })
end

-- The caption: wrapped, centred in the space between `top` and the footer.
local function caption(bb, x, w, top, floor, text, u)
    local size = W.fs(34 * u)
    local width = w - 40 * u
    local h = Draw.paraHeight(text, width, { size = size })
    local y = top
    if h < floor - top then y = top + (floor - top - h) / 2 end
    Draw.para(bb, text, x + 20 * u, y, width, { size = size, align = "center" })
end

local function title(bb, text, cx, y, u)
    center(bb, text, cx, y, W.fs(56 * u), { bold = true })
end

local function note(bb, text, cx, y, u, maxw)
    center(bb, text, cx, y, W.fs(26 * u), { maxw = maxw })
end

local function smallPrint(bb, x, w, y, text, u)
    local size = W.fs(26 * u)
    Draw.disc(bb, x + 7 * u, y + 15 * u, 6 * u, Draw.BLACK)
    local h = Draw.para(bb, text, x + 26 * u, y, w - 26 * u, { size = size })
    return y + h + 8 * u
end

--- Paints page `page` (1..8) into the body rect.
function Pages.paint(bb, x, y, w, h, page)
    local u = w / 480
    local midX = x + w / 2
    local dotsY = y + h - 20 * u
    -- Footer: tap line and page dots.
    local dot, gap = 14 * u, 10 * u
    local row = Pages.COUNT * dot + (Pages.COUNT - 1) * gap
    for i = 1, Pages.COUNT do
        local dx = x + (w - row) / 2 + (i - 1) * (dot + gap) + dot / 2
        if i == page then
            Draw.disc(bb, dx, dotsY, dot / 2, Draw.BLACK)
        else
            Draw.circle(bb, dx, dotsY, dot / 2, math.max(2, math.floor(2 * u)), Draw.GRAY)
        end
    end
    note(bb, page == Pages.COUNT and _("Tap to finish") or _("Tap to continue (left edge: back)"), midX, y + h - 62 * u, u)
    local floor = y + h - 74 * u
    local capTop = y + 420 * u
    local top = y + 88 * u

    if page == 1 then
        title(bb, _("The goal"), midX, y + 8 * u, u)
        local col = w / 2
        local who = { _("You"), _("Them") }
        local rupees = { "74", "61" }
        for i = 1, 2 do
            local cx = x + (i - 1) * col + col / 2
            note(bb, who[i], cx, top, u)
            Draw.text(bb, rupees[i], cx, top + 34 * u, { size = W.fs(70 * u), bold = true, align = "center" })
            for s = 1, 2 do
                W.seal(bb, cx + (s - 1.5) * 44 * u, top + 215 * u, 17 * u, i == 1 and s == 1)
            end
        end
        W.arrowDown(bb, x + col / 2, top + 125 * u, 44 * u)
        caption(bb, x, w, capTop, floor, _("The richer trader takes a seal of excellence. Two seals wins the game, so a match is two or three rounds."), u)
    elseif page == 2 then
        title(bb, _("Your turn"), midX, y + 8 * u, u)
        local panel = (w - 24 * u) / 2
        local cw, ch = 72 * u, 100 * u
        local lx = x + panel / 2
        note(bb, _("Take"), lx, top, u)
        W.card(bb, { x = lx - cw / 2, y = top + 36 * u, w = cw, h = ch }, "diamond")
        W.arrowDown(bb, lx, top + 150 * u, 44 * u)
        note(bb, _("into your hand"), lx, top + 204 * u, u)
        local rx = x + panel + 24 * u + panel / 2
        note(bb, _("Or sell"), rx, top, u)
        W.card(bb, { x = rx - cw / 2, y = top + 36 * u, w = cw, h = ch }, "spice")
        W.arrowDown(bb, rx, top + 150 * u, 44 * u)
        W.chip(bb, { x = rx - 32 * u, y = top + 196 * u, w = 64 * u, h = 50 * u }, 5, true)
        caption(bb, x, w, capTop, floor, _("Every turn is one or the other. Take cards from the market, or sell cards from your hand."), u)
    elseif page == 3 then
        title(bb, _("Taking"), midX, y + 8 * u, u)
        local rowH = 96 * u
        local cw, ch = 50 * u, 70 * u
        local labelW = w / 3
        local labels = { _("One good"), _("Every camel"), _("Or exchange") }
        for r = 1, 3 do
            local ry = top + (r - 1) * rowH
            Draw.text(bb, labels[r], x + labelW / 2, ry + ch / 2, { size = W.fs(28 * u), align = "center", valign = "middle", maxw = labelW - 8 * u })
            local x0 = x + labelW
            if r == 1 then
                W.card(bb, { x = x0, y = ry, w = cw, h = ch }, "cloth")
            elseif r == 2 then
                for i = 0, 2 do W.card(bb, { x = x0 + i * (cw + 6 * u), y = ry, w = cw, h = ch }, "camel") end
            else
                W.card(bb, { x = x0, y = ry, w = cw, h = ch }, "diamond")
                W.card(bb, { x = x0 + cw + 6 * u, y = ry, w = cw, h = ch }, "leather")
                local sx = x0 + 2 * (cw + 6 * u) + 2 * u
                W.arrowRight(bb, sx, ry + ch / 2 - 12 * u, 34 * u, 4 * u)
                W.arrowLeft(bb, sx, ry + ch / 2 + 12 * u, 34 * u, 4 * u)
                W.card(bb, { x = sx + 42 * u, y = ry, w = cw, h = ch }, "spice")
                W.card(bb, { x = sx + 42 * u + cw + 6 * u, y = ry, w = cw, h = ch }, "camel")
            end
        end
        caption(bb, x, w, capTop - 40 * u, floor, _("Take one good, or every camel at once, or exchange at least two cards for two. Camels count as payment."), u)
    elseif page == 4 then
        title(bb, _("Selling"), midX, y + 8 * u, u)
        local cw, ch = 62 * u, 86 * u
        for i = 0, 1 do
            W.card(bb, { x = midX - cw - 5 * u + i * (cw + 10 * u), y = top, w = cw, h = ch }, "diamond")
        end
        W.arrowDown(bb, midX, top + ch + 10 * u, 40 * u)
        note(bb, _("The diamond pile, highest first"), midX, top + ch + 62 * u, u)
        local chipW, chipH = 56 * u, 46 * u
        local depth = Core.PILE_DEPTH[1]
        local span = depth * chipW + (depth - 1) * 8 * u
        for i = 1, depth do
            W.chip(bb, { x = midX - span / 2 + (i - 1) * (chipW + 8 * u), y = top + ch + 94 * u, w = chipW, h = chipH }, Core.GOODS_TOKENS[1][i], i <= 2)
        end
        note(bb, _("The top two are now yours"), midX, top + ch + 148 * u, u)
        caption(bb, x, w, capTop, floor, _("Sell any number of one good. Its tokens come off the top, so selling early pays more."), u)
    elseif page == 5 then
        title(bb, _("The bonus"), midX, y + 8 * u, u)
        local how = { _("Sell 3"), _("Sell 4"), _("Sell 5+") }
        local bw, gap = 122 * u, 16 * u
        local span = 3 * bw + 2 * gap
        for i = 1, 3 do
            local bx = midX - span / 2 + (i - 1) * (bw + gap)
            Draw.box(bb, bx, top, bw, 130 * u, { fill = Draw.WHITE, border = math.max(2, math.floor(3 * u)), r = 10 * u })
            W.mark(bb, "bonus", bx + bw / 2, top + 50 * u, 56 * u)
            note(bb, how[i], bx + bw / 2, top + 88 * u, u)
        end
        note(bb, _("Bigger sale, bigger token"), midX, top + 160 * u, u)
        caption(bb, x, w, capTop, floor, _("Sell three or more of one good at once and take a bonus token. It stays face down until the round is scored."), u)
    elseif page == 6 then
        title(bb, _("Camels"), midX, y + 8 * u, u)
        local cw, ch = 48 * u, 70 * u
        local col = w / 2
        local herd = { 4, 2 }
        local who = { _("You"), _("Them") }
        for s = 1, 2 do
            local cx = x + (s - 1) * col + col / 2
            note(bb, who[s], cx, top, u)
            local step = cw + 4 * u
            local span = herd[s] * step - 4 * u
            for i = 1, herd[s] do
                W.card(bb, { x = cx - span / 2 + (i - 1) * step, y = top + 34 * u, w = cw, h = ch }, "camel")
            end
        end
        W.arrowDown(bb, x + col / 2, top + 120 * u, 44 * u)
        W.chip(bb, { x = x + col / 2 - 38 * u, y = top + 174 * u, w = 76 * u, h = 52 * u }, Core.CAMEL_TOKEN, true)
        caption(bb, x, w, capTop, floor, _("Camels never sell and never count against your hand. The bigger herd takes five rupees when the round ends."), u)
    elseif page == 7 then
        title(bb, _("The end"), midX, y + 8 * u, u)
        note(bb, _("Three piles run out"), midX, top, u)
        local cw, ch = 60 * u, 84 * u
        local names = { "diamond", "cloth", "spice" }
        local span = 3 * cw + 2 * 12 * u
        for i = 1, 3 do
            W.card(bb, { x = midX - span / 2 + (i - 1) * (cw + 12 * u), y = top + 34 * u, w = cw, h = ch }, names[i], { fill = Draw.LIGHT })
        end
        note(bb, _("Or the deck runs dry"), midX, top + 142 * u, u)
        Draw.frame(bb, midX - cw / 2, top + 176 * u, cw, ch, math.max(2, math.floor(3 * u)), Draw.GRAY, 8 * u)
        caption(bb, x, w, capTop, floor, _("Either one ends the round on the spot. Count up, take the seal, and deal again, with the loser going first."), u)
    else
        title(bb, _("The small print"), midX, y + 8 * u, u)
        local py = top - 14 * u
        local items = {
            _("Seven cards in hand, no more. Camels sit in your herd and never count."),
            _("Diamond, gold and silver go two or more at a time, never one on its own."),
            _("An exchange cannot take and give the same good."),
            _("Camels can be given in an exchange. They can never be taken in one."),
            _("Taking camels takes every camel in the market."),
            _("A pile with too few tokens pays what is left, and still pays the bonus."),
            _("Equal herds: nobody takes the five rupees."),
            _("Taking refills the market from the deck. Exchanging does not."),
        }
        for _i, t in ipairs(items) do py = smallPrint(bb, x + 10 * u, w - 20 * u, py, t, u) end
    end
end

--- The static price list: every good and every token it will ever pay, best first.
function Pages.priceList(bb, x, y, w, h)
    local headH = math.floor(h * 0.1)
    local rowH = math.floor((h - headH) / 6)
    local markW = math.floor(w * 0.2)
    local deepest = Core.PILE_DEPTH[6]
    local cellW = (w - markW) / deepest
    W.fit(bb, _("What each good pays, best first"), { x = x, y = y, w = w, h = headH }, { bold = true, max = W.fs(36) })
    Draw.rect(bb, x, y + headH, w, 3, Draw.BLACK)
    for g = 1, 6 do
        local ry = y + headH + (g - 1) * rowH
        W.mark(bb, W.GOOD_ART[g], x + markW * 0.2, ry + rowH / 2, rowH * 0.7)
        Draw.text(bb, W.GOOD_TITLE[g], x + markW * 0.36, ry + rowH / 2, { size = W.fs(rowH * 0.36), valign = "middle", maxw = markW * 0.64 })
        for i = 1, Core.PILE_DEPTH[g] do
            Draw.text(bb, tostring(Core.GOODS_TOKENS[g][i]), x + markW + (i - 0.5) * cellW, ry + rowH / 2, {
                size = W.fs(rowH * 0.5), bold = true, align = "center", valign = "middle",
            })
        end
        if g < 6 then Draw.rect(bb, x, ry + rowH - 1, w, 1, Draw.GRAY) end
    end
end

return Pages
