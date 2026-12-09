--[[--
Underhand's screens, drawn from plain models: the card with its options, the panels that replace the options
(what a choice did, foresight, paying), the menu, the end of a run and the how-to guide. A port of CrossPlay's
UnderhandScreens.cpp, laid out for the Verta (1072 x 1448, 300 dpi).

Every function takes a Ui.Painter `P` (body-local coordinates, records tap areas) and the model. Models are built
by screen.lua; their fields are described there. Nothing here changes the game.

Tap actions recorded (value in brackets): "option" (k), "way" ({ k, way }), "continue", "seen" (i), "pay" (k),
"pick" (resource), "unpick" (resource), "cancel", "help", "helppage", "main", "newrun", "menu", "givegup",
"endrun", "startover", "replay", "forget".
]]

local Ui = require("shelf/items/underhand/ui")
local View = require("shelf/items/underhand/view")

local Paint = {}

local INK, PAPER, GREY = Ui.INK, Ui.PAPER, Ui.GREY
local TOKEN, BETWEEN, ROW_H = Ui.TOKEN, Ui.BETWEEN, Ui.ROW_H
local CHIP_PAD, CHIP_GAP = Ui.CHIP_PAD, Ui.CHIP_GAP
local MARGIN, GAP = Ui.MARGIN, Ui.GAP
local SMALL, BODY, NUMBER = Ui.SMALL, Ui.BODY, Ui.NUMBER
local RELIC, MONEY, CULTIST, FOOD, PRISONER, SUSPICION = 1, 2, 3, 4, 5, 6
local RESOURCES = 6

-- Where the last card was drawn, so a guide page brackets the real pieces.
local drawn = {}
Paint.drawn = drawn

local function reset()
    for k in pairs(drawn) do drawn[k] = nil end
    drawn.box, drawn.row, drawn.cost, drawn.gains, drawn.chips, drawn.note = {}, {}, {}, {}, {}, {}
end
reset()

local function rect(x, y, w, h) return { x = x, y = y, w = w, h = h } end

-- Tokens: a signed count and a symbol ---------------------------------------------------------

local function numberText(t, sign)
    if t.kind == "symbol" then return nil end
    return (sign or "") .. t.amount
end

-- Draws a token with its left edge at x, centred on midY, and returns its width. With P nil it only measures.
local function token(P, x, midY, t, sign, color)
    local at = x
    local num = numberText(t, sign)
    if num then
        local w = Ui.textSize(num, NUMBER, true)
        if P then P:text(num, at, midY, { px = NUMBER, bold = true, valign = "middle", color = color }) end
        at = at + w + 4
    end
    local function symbol(resource)
        if P then P:resource(resource, at, midY - TOKEN / 2, TOKEN, color) end
        at = at + TOKEN
    end
    if t.kind == "count" or t.kind == "symbol" then
        symbol(t.resource)
    elseif t.kind == "either" then
        symbol(CULTIST)
        local w = Ui.textSize("/", NUMBER, true)
        if P then P:text("/", at + 2, midY, { px = NUMBER, bold = true, valign = "middle", color = color }) end
        at = at + w + 4
        symbol(PRISONER)
    elseif t.kind == "random" then
        at = at + 6
        local w = Ui.textSize("AT RANDOM", SMALL, true)
        if P then P:text("AT RANDOM", at, midY, { px = SMALL, bold = true, valign = "middle", color = color }) end
        at = at + w + 2
    end
    return at - x
end

local function tokensWidth(list, sign)
    local total = 0
    for i, t in ipairs(list) do total = total + token(nil, 0, 0, t, sign) + (i > 1 and BETWEEN or 0) end
    return total
end

-- A row of tokens from x, or ending at x when fromRight.
local function tokens(P, x, midY, list, sign, fromRight, color)
    if fromRight then x = x - tokensWidth(list, sign) end
    for _i, t in ipairs(list) do x = x + token(P, x, midY, t, sign, color) + BETWEEN end
end

Paint.tokensWidth = tokensWidth

-- Bar, status, header ---------------------------------------------------------------------------

-- One cell per resource, its symbol and its count side by side. Food and suspicion invert while they invite a
-- punishment. While paying, the counts are what will be left, each symbol that can go toward the cost is a tap
-- target, and the rest are greyed, or black when what the payment leaves invites one.
local function bar(P, area, m)
    local paying = m.panel == "paying"
    P:fill(area.x, area.y, area.w, 4)
    local cell = math.floor(area.w / RESOURCES)
    local count = {}
    local widest = 0
    for r = 1, RESOURCES do
        count[r] = tostring(m.held[r] - (paying and m.picked[r] or 0))
        widest = math.max(widest, (Ui.textSize(count[r], 60, true)))
    end
    local size = Ui.BAR_ICON
    local numberPx = 60
    if size + 6 + widest > cell - 6 then
        size = TOKEN
        numberPx = 48
    end
    for r = 1, RESOURCES do
        local bx, by, bw, bh = area.x + (r - 1) * cell, area.y + 8, cell, area.h - 8
        local pickable = paying and m.pickable[r]
        -- By each roll's own chance: a certain Greed hides the others from the warning line, not from the
        -- roll after it. A symbol that can still be picked keeps its outline: picking it lowers the count.
        local alarm = not pickable and ((r == FOOD and m.rolls.desperate > 0) or (r == SUSPICION and m.rolls.police > 0))
        local ink = alarm and PAPER or INK
        if alarm then
            P:fill(bx + 2, by, bw - 4, bh, INK)
        elseif pickable then
            P:frame(bx + 2, by, bw - 4, bh, 4)
        elseif paying then
            P:fill(bx + 2, by, bw - 4, bh, GREY)
        end
        if pickable then P:hit(bx, area.y - 10, bw, area.h + 10, "pick", r) end
        local numberWidth = Ui.textSize(count[r], numberPx, true)
        local group = size + 6 + numberWidth
        local x = bx + (bw - group) / 2
        P:resource(r, x, by + (bh - size) / 2, size, ink)
        P:text(count[r], x + size + 6, by + bh / 2, { px = numberPx, bold = true, valign = "middle", color = ink })
    end
end

-- The line above the bar: each punishment the hand invites with its chance, then what the last choice paid and
-- gained if there is room, and a mark that says the symbols can be explained.
local function status(P, area, m)
    local midY = area.y + area.h / 2
    if m.panel == "paying" then
        P:text(m.picked_exactly and "TAP PAY, OR A CHIP TO TAKE IT BACK" or "TAP A SYMBOL BELOW TO PAY WITH IT",
            area.x, midY, { px = SMALL, bold = true, valign = "middle", maxw = area.w })
        return
    end
    local endx = area.x + area.w - TOKEN - 10
    local x = area.x
    local odds = m.odds
    if odds.greed > 0 or odds.police > 0 or odds.desperate > 0 then
        local parts = {}
        if odds.greed > 0 then parts[#parts + 1] = "GREED " .. odds.greed .. "%" end
        if odds.police > 0 then parts[#parts + 1] = "RAID " .. odds.police .. "%" end
        if odds.desperate > 0 then parts[#parts + 1] = "DESPERATE " .. odds.desperate .. "%" end
        local text = table.concat(parts, " ")
        P:icon("alert", 24, 2, x, midY - TOKEN / 2, INK)
        x = x + TOKEN + 8
        local width = Ui.textSize(text, SMALL, true)
        drawn.warning = rect(area.x, area.y, TOKEN + 8 + width + 6, area.h)
        if x + width > endx then endx = area.x + area.w end
        P:text(text, x, midY, { px = SMALL, bold = true, valign = "middle" })
        x = x + width + 28
    end
    if endx < area.x + area.w then
        P:icon("help", 24, 2, area.x + area.w - TOKEN, midY - TOKEN / 2, INK)
    end
    if #m.last_paid == 0 and #m.last_gained == 0 then return end
    -- The last turn takes what is left: with its label, without it, or not at all beside a danger.
    local labelWidth = Ui.textSize("LAST", SMALL, true) + 14
    local paid = tokensWidth(m.last_paid, "-")
    local gained = tokensWidth(m.last_gained, "+")
    local both = (paid > 0 and gained > 0) and BETWEEN * 2 or 0
    local room = endx - x
    if labelWidth + paid + both + gained <= room then
        P:text("LAST", x, midY, { px = SMALL, bold = true, valign = "middle" })
        x = x + labelWidth
    elseif paid + both + gained > room then
        return
    end
    tokens(P, x, midY, m.last_paid, "-", false)
    if gained > 0 then tokens(P, x + paid + both, midY, m.last_gained, "+", false) end
end

local function header(P, w, m, y, h)
    -- What is left to draw, and everything held beside a hand symbol: Greed counts the total from 16.
    local total = 0
    for r = 1, RESOURCES do total = total + m.held[r] end
    local deck = "DECK " .. m.deck
    local held = tostring(total)
    local greed = m.rolls.greed > 0
    local heldW = Ui.textSize(held, NUMBER, true)
    local rightEdge = w - MARGIN
    local pad = greed and 8 or 0
    local boxW = pad + TOKEN + 4 + heldW + pad
    local deckW = Ui.textSize(deck, SMALL, true)
    local midY = y + h / 2
    if greed then P:fill(rightEdge - boxW, midY - TOKEN / 2 - 4, boxW, TOKEN + 8, INK) end
    local ink = greed and PAPER or INK
    local x = rightEdge - boxW + pad
    P:icon("hand", 24, 2, x, midY - TOKEN / 2, ink)
    P:text(held, x + TOKEN + 4, midY, { px = NUMBER, bold = true, valign = "middle", color = ink })
    local deckX = rightEdge - boxW - 24 - deckW
    P:text(deck, deckX, midY, { px = SMALL, bold = true, valign = "middle" })
    return deckX - 20
end

-- The panel of options --------------------------------------------------------------------------

-- The chips after the card's cost (view.chips): a chip per way showing what it pays that the others do not, or
-- for a single way the payment its relics stand in for, the first filled black. The rest of the option pays the
-- black one, so every option is one tap and no relic is spent unseen. False, drawing nothing, when the chips
-- do not fit: CHOOSE and the paying panel instead.
local function oneTap(P, m, o, k, row, reach, box, giveW, getW)
    local midY = row.y + row.h / 2
    local start = row.x + giveW + BETWEEN + (m.guide and 20 or 0)
    local gains = row.x + row.w - getW - (getW > 0 and BETWEEN or 0)
    local part = {}
    for i = 1, o.ways do part[i] = o.way_parts[i] end
    local function fits()
        local e = start
        for i = 1, o.ways do e = e + tokensWidth(part[i], "") + CHIP_PAD * 2 + (i > 1 and CHIP_GAP or 0) end
        return e <= gains
    end
    if not fits() and o.ways == 1 then
        -- One way whose whole payment does not fit: the relics in it, at least.
        local relics = {}
        for _i, t in ipairs(part[1]) do
            if t.resource == RELIC then relics[#relics + 1] = t end
        end
        part[1] = relics
    end
    if not fits() then return false end
    tokens(P, row.x, midY, o.give, "-", false)

    -- A finger is wider than a chip: each answers over the band from the option's words to its bottom, to
    -- halfway to its neighbours, and the last one out to what the option gives. A miss beside the black chip
    -- lands on the rest of the option, which pays the same way.
    local x = start
    for i = 1, o.ways do
        if i > 1 then x = x + CHIP_GAP end
        local w = tokensWidth(part[i], "") + CHIP_PAD * 2
        local first = i == 1
        if first then
            P:fill(x, row.y + 2, w, row.h - 4, INK)
        else
            P:frame(x, row.y + 2, w, row.h - 4, 4)
        end
        tokens(P, x + CHIP_PAD, midY, part[i], "", false, first and PAPER or INK)
        drawn.chips[k] = rect(start, row.y, x + w - start, row.h)
        local left = first and box.x or (x - CHIP_GAP / 2)
        local rightEdge = (i == o.ways) and math.max(gains, x + w) or (x + w + CHIP_GAP / 2)
        P:hit(left, reach.y, rightEdge - left, reach.h, "way", { k = k, way = i })
        x = x + w
    end
    -- The rest of the option: above the band, below it, and past the chips.
    local pays = { k = k, way = 1 }
    local answered = math.max(gains, x)
    P:hit(box.x, box.y, box.w, reach.y - box.y, "way", pays)
    if reach.y + reach.h < box.y + box.h then
        P:hit(box.x, reach.y + reach.h, box.w, box.y + box.h - reach.y - reach.h, "way", pays)
    end
    if answered < box.x + box.w then P:hit(answered, reach.y, box.x + box.w - answered, reach.h, "way", pays) end
    return true
end

-- All of a card's options, or with `only` just that one, in the first slot.
local function options(P, area, m, only, cursor)
    -- Three to a card, or halves when there are fewer: every option text long enough to need a third line is
    -- on a card of one or two.
    local rows = (m.option_count == 3 and not only) and 3 or 2
    local slot = math.floor((area.h - (rows - 1) * GAP) / rows)
    -- The Verta has room to spare: a box is never taller than 340 px (the guide, which needs room for its
    -- brackets, keeps what it asks for).
    if not m.guide and slot > 340 then slot = 340 end
    local first, last = (only or 1), (only or m.option_count)
    local smallLine = select(2, Ui.textSize("Ag", SMALL, true))
    for k = first, last do
        local o = m.options[k]
        local at = only and 0 or (k - 1)
        local box = rect(area.x, area.y + at * (slot + GAP), area.w, slot)
        local open = o.state == "open"
        if open then
            P:frame(box.x, box.y, box.w, box.h, 4)
        else
            P:fill(box.x, box.y, box.w, box.h, GREY)
            P:frame(box.x, box.y, box.w, box.h, 2)
        end
        if cursor == k then P:frame(box.x - 8, box.y - 8, box.w + 16, box.h + 16, 6) end
        -- For the guide, room round the row for a bracket.
        local side = m.guide and 36 or 22
        local inner = rect(box.x + side, box.y + 10, box.w - 2 * side, box.h - 20)
        -- From the bottom: why it cannot be taken (a closed option), what else it does, the row of what it takes
        -- and gives, and its words above. What it does gives way first when the words need the room.
        local whyH = (open or o.why.words == "") and 0 or smallLine + 6
        local noteH = 0
        if o.note ~= "" then noteH = Ui.paraHeight(o.note, inner.w, SMALL, true) end
        local textMax = inner.h - ROW_H - noteH - whyH - 8 - (m.guide and 24 or 0)
        local textPx, textH = Ui.fitPara(o.text, inner.w, math.max(textMax, 40), 54, 30)
        if not open and noteH > 0 and textH > inner.h - ROW_H - noteH - whyH - 8 then noteH = 0 end
        local rowY = inner.y + inner.h - ROW_H - noteH - whyH - (m.guide and (24 + (noteH > 0 and 14 or 0)) or 0)
        local row = rect(inner.x, rowY, inner.w, ROW_H)
        drawn.box[k], drawn.row[k] = box, row
        local paper = open and PAPER or GREY
        P:para(o.text, inner.x, inner.y, inner.w, { px = textPx, bg = paper })
        local textBottom = inner.y + textH
        if noteH > 0 then
            local noteY = row.y + row.h + (m.guide and 14 or 0)
            P:para(o.note, inner.x, noteY, inner.w, { px = SMALL, bold = true, bg = paper })
            drawn.note[k] = rect(inner.x, noteY, math.min(inner.w, (Ui.textSize(o.note, SMALL, true)) + 6), noteH)
        end
        if whyH > 0 then
            local line = rect(inner.x, inner.y + inner.h - whyH + 2, inner.w, whyH - 2)
            local wordsW = Ui.textSize(o.why.words, SMALL, true)
            P:text(o.why.words, line.x, line.y + line.h / 2, { px = SMALL, bold = true, valign = "middle" })
            tokens(P, line.x + wordsW + 12, line.y + line.h / 2, o.why.tokens, "", false)
        end

        local midY = row.y + row.h / 2
        local getW = tokensWidth(o.get, "+")
        tokens(P, row.x + row.w, midY, o.get, "+", true)
        local giveW = tokensWidth(o.give, "-")
        drawn.cost[k] = rect(row.x, row.y, giveW, row.h)
        drawn.gains[k] = rect(row.x + row.w - getW, row.y, getW, row.h)
        if not open then
            tokens(P, row.x, midY, o.give, "-", false)
        else
            -- A tap answers over the band from the option's words to the note: a finger aiming at a chip lands
            -- in its column even when it lands high.
            local reachTop = math.min(textBottom + 2, row.y)
            local reachBottom = noteH > 0 and (row.y + row.h + 8) or (box.y + box.h)
            local reach = rect(box.x, reachTop, box.w, reachBottom - reachTop)
            if not (o.ways > 0 and not o.guarded and oneTap(P, m, o, k, row, reach, box, giveW, getW)) then
                -- The card's own cost, and CHOOSE when a tap opens the paying panel.
                tokens(P, row.x, midY, o.give, "-", false)
                if o.chooses then
                    local w = Ui.textSize("CHOOSE", SMALL, true) + CHIP_PAD * 2
                    local tag = rect(row.x + giveW + (giveW > 0 and BETWEEN or 0), row.y + 6, w, row.h - 12)
                    P:frame(tag.x, tag.y, tag.w, tag.h, 4)
                    P:text("CHOOSE", tag.x + tag.w / 2, tag.y + tag.h / 2, { px = SMALL, bold = true, align = "center", valign = "middle" })
                end
                P:hit(box.x, box.y, box.w, box.h, "option", k)
            end
        end
    end
end

-- What a choice did: the options step aside for it.
local function outcomePanel(P, area, m)
    P:frame(area.x, area.y, area.w, area.h, 4)
    local inner = rect(area.x + 24, area.y + 20, area.w - 48, area.h - 40)
    local go = rect(inner.x, inner.y + inner.h - Ui.BUTTON_H, inner.w, Ui.BUTTON_H)
    P:text("YOU CHOSE", inner.x, inner.y, { px = SMALL, bold = true })
    local y = inner.y + SMALL + 14
    local px, h = Ui.fitPara(m.chose, inner.w, 3 * BODY * 1.3, BODY, 32)
    P:para(m.chose, inner.x, y, inner.w, { px = px })
    y = y + h + 12
    P:fill(inner.x, y, inner.w, 3)
    y = y + 14
    if #m.paid > 0 or #m.gained > 0 then
        tokens(P, inner.x, y + ROW_H / 2, m.paid, "-", false)
        tokens(P, inner.x + inner.w, y + ROW_H / 2, m.gained, "+", true)
        y = y + ROW_H + 10
    end
    if #m.lost > 0 then
        P:text("LOST AT RANDOM", inner.x, y, { px = SMALL, bold = true })
        y = y + SMALL + 10
        tokens(P, inner.x, y + ROW_H / 2, m.lost, "-", false)
        y = y + ROW_H + 10
    end
    if m.outcome ~= "" then
        local room = go.y - GAP - y - 8
        local opx, oh = Ui.fitPara(m.outcome, inner.w, room, BODY, 28)
        P:para(m.outcome, inner.x, y + 8, inner.w, { px = opx })
    end
    P:fill(go.x, go.y, go.w, go.h, INK)
    P:text("CONTINUE", go.x + go.w / 2, go.y + go.h / 2, { px = SMALL + 4, bold = true, align = "center", valign = "middle", color = PAPER })
    -- The bar says where to tap; the whole panel answers.
    P:hit(area.x, area.y, area.w, area.h, "continue")
end

-- Foresight: the next cards, top first. With discard, a tap flips a card between KEPT and OUT.
local function foresightPanel(P, area, m)
    P:frame(area.x, area.y, area.w, area.h, 4)
    local inner = rect(area.x + 24, area.y + 20, area.w - 48, area.h - 40)
    P:text(m.may_discard and "TAP A CARD TO DISCARD IT" or "THE NEXT CARDS, IN ORDER", inner.x, inner.y, { px = SMALL, bold = true })
    local rowH = 118
    local top = inner.y + SMALL + 20
    for i = 1, m.seen_count do
        local row = rect(inner.x, top + (i - 1) * (rowH + GAP), inner.w, rowH)
        local marked = m.discard[i]
        if marked then P:fill(row.x, row.y, row.w, row.h, GREY) end
        P:frame(row.x, row.y, row.w, row.h, marked and 2 or 4)
        P:text(tostring(i), row.x + 22, row.y + row.h / 2, { px = NUMBER, bold = true, valign = "middle" })
        local tagW = m.may_discard and (Ui.textSize("KEPT", SMALL, true) + 4) or 0
        local textRight = m.may_discard and (row.x + row.w - tagW - 30) or (row.x + row.w - 16)
        local tx = row.x + 72
        local tw = textRight - tx
        local px, th = Ui.fitPara(m.seen_titles[i], tw, row.h - 16, BODY, 30)
        P:para(m.seen_titles[i], tx, row.y + (row.h - th) / 2, tw, { px = px, bg = marked and GREY or PAPER })
        if m.may_discard then
            P:text(marked and "OUT" or "KEPT", row.x + row.w - 22, row.y + row.h / 2, { px = SMALL, bold = true, align = "right", valign = "middle" })
            P:hit(row.x, row.y, row.w, row.h, "seen", i)
        end
    end
    local last = top + m.seen_count * (rowH + GAP)
    if m.may_discard then
        P:text("DISCARDS RETURN AT A RESHUFFLE", inner.x, last + 4, { px = SMALL, bold = true })
    end
    P:button(inner.x, inner.y + inner.h - Ui.BUTTON_H, inner.w, Ui.BUTTON_H, "CONTINUE", "continue", nil, true)
end

-- Paying: the panel an option with a choice of what pays opens: its words, its cost, what has been picked from the
-- bar so far (a tap takes one back), and PAY, which lights up when the picks cover the cost exactly.
local function payingPanel(P, area, m)
    local o = m.options[m.paying_for]
    P:frame(area.x, area.y, area.w, area.h, 4)
    local inner = rect(area.x + 24, area.y + 20, area.w - 48, area.h - 40)
    P:text("PAY FOR", inner.x, inner.y, { px = SMALL, bold = true })
    local y = inner.y + SMALL + 14
    local px, h = Ui.fitPara(o.text, inner.w, 3 * BODY * 1.3, BODY, 32)
    P:para(o.text, inner.x, y, inner.w, { px = px })
    y = y + h + 12
    P:fill(inner.x, y, inner.w, 3)
    y = y + 16

    local label = Ui.textSize("PAYING", SMALL, true) + 24
    P:text("COST", inner.x, y + ROW_H / 2, { px = SMALL, bold = true, valign = "middle" })
    tokens(P, inner.x + label, y + ROW_H / 2, o.give, "-", false)
    y = y + ROW_H + 14

    P:text("PAYING", inner.x, y + ROW_H / 2, { px = SMALL, bold = true, valign = "middle" })
    local x = inner.x + label
    local any = false
    for r = 1, RESOURCES do
        if m.picked[r] > 0 then
            any = true
            local one = { { kind = "count", resource = r, amount = m.picked[r] } }
            local w = tokensWidth(one, "-") + CHIP_PAD * 2
            P:frame(x, y, w, ROW_H, 4)
            tokens(P, x + CHIP_PAD, y + ROW_H / 2, one, "-", false)
            P:hit(x - 6, y - 10, w + 12, ROW_H + 20, "unpick", r)
            x = x + w + GAP
        end
    end
    if not any then P:text("NOTHING YET", x, y + ROW_H / 2, { px = SMALL, bold = true, valign = "middle" }) end
    y = y + ROW_H + 18
    local why = o.guarded and "YOU HOLD NO SUSPICION: RELICS WOULD BUY NOTHING"
        or (m.saves_last_food and "A RELIC CAN PAY INSTEAD OF YOUR LAST FOOD") or nil
    if why then
        local wh = P:para(why, inner.x, y, inner.w, { px = SMALL, bold = true })
        y = y + wh + 8
    end
    local buttons = rect(inner.x, inner.y + inner.h - Ui.BUTTON_H, inner.w, Ui.BUTTON_H)
    local half = math.floor((buttons.w - GAP) / 2)
    P:button(buttons.x, buttons.y, half, buttons.h, "BACK", "cancel", nil, false)
    local pay = rect(buttons.x + half + GAP, buttons.y, half, buttons.h)
    if m.picked_exactly then
        P:button(pay.x, pay.y, pay.w, pay.h, "PAY", "pay", m.paying_for, true)
    else
        P:fill(pay.x, pay.y, pay.w, pay.h, GREY)
        P:frame(pay.x, pay.y, pay.w, pay.h, 2)
        P:text("PAY", pay.x + pay.w / 2, pay.y + pay.h / 2, { px = SMALL + 4, bold = true, align = "center", valign = "middle" })
    end
end

-- The card ----------------------------------------------------------------------------------------

--- The whole play screen for a card model.
function Paint.card(P, w, h, m, cursor)
    reset()
    local x, width = MARGIN, w - 2 * MARGIN
    local barArea = rect(4, h - Ui.BAR_H - 6, w - 8, Ui.BAR_H)
    local statusArea = rect(x, barArea.y - Ui.STATUS_H - 4, width, Ui.STATUS_H)

    -- The card's name, with what is left to draw and what is held at the right.
    local y = 10
    local titleRoom = header(P, w, m, y, 60) - x
    P:text(m.title, x, y + 30, { px = SMALL, bold = true, valign = "middle", maxw = titleRoom })
    y = y + 68
    local lineH = select(2, Ui.textSize("Ag", BODY))
    local fpx, fh = Ui.fitPara(m.flavor, width, 3 * lineH + 8, BODY, 30)
    local reserve = math.max(fh, 2 * select(2, Ui.textSize("Ag", fpx)))
    P:para(m.flavor, x, y, width, { px = fpx })
    y = y + reserve + 12
    drawn.card = rect(x, 4, width, y - 12)
    drawn.status = statusArea
    drawn.bar = barArea
    drawn.warning = nil

    local panel = rect(x, y, width, statusArea.y - GAP - y)
    if m.panel == "options" then
        options(P, panel, m, nil, cursor)
    elseif m.panel == "outcome" then
        outcomePanel(P, panel, m)
    elseif m.panel == "foresight" then
        foresightPanel(P, panel, m)
    else
        payingPanel(P, panel, m)
    end
    status(P, statusArea, m)
    bar(P, barArea, m)
    -- What the symbols and the warnings mean is one tap away, except while paying, when the symbols are tapped.
    if m.panel ~= "paying" then
        P:hit(barArea.x, statusArea.y, barArea.w, barArea.y + barArea.h - statusArea.y, "help")
    end
end

-- Menu and end ----------------------------------------------------------------------------------

--- The menu model: { in_run, confirm_give_up, confirm_start_over, may_start_over, tutorial, save_set_aside, turn,
--- gods = { { name, summoned }, ... } }.
function Paint.menu(P, w, h, m)
    local x, width = MARGIN, w - 2 * MARGIN
    local half = math.floor((width - GAP) / 2)
    local primary = h - MARGIN - Ui.BUTTON_H
    local secondary = primary - GAP - Ui.BUTTON_H

    if m.confirm_give_up then
        P:text("GIVE UP?", x, 30, { px = Ui.DISPLAY, bold = true })
        P:para(string.format("The run on turn %d ends. It cannot be undone.", m.turn), x, 150, width, { px = BODY })
        P:button(x, primary, half, Ui.BUTTON_H, "KEEP PLAYING", "cancel", nil, true)
        P:button(x + half + GAP, primary, half, Ui.BUTTON_H, "GIVE UP", "endrun", nil, false)
        return
    end
    if m.confirm_start_over then
        P:text("START OVER?", x, 30, { px = Ui.DISPLAY, bold = true })
        local sub = m.tutorial and "Forget every god you have summoned and begin again. It cannot be undone."
            or "Replay the tutorial and keep your gods, or forget everything and begin again. It cannot be undone."
        P:para(sub, x, 150, width, { px = BODY })
        if m.tutorial then
            P:button(x, secondary, width, Ui.BUTTON_H, "FORGET ALL", "forget", nil, false)
        else
            P:button(x, secondary, half, Ui.BUTTON_H, "REPLAY TUTORIAL", "replay", nil, false)
            P:button(x + half + GAP, secondary, half, Ui.BUTTON_H, "FORGET ALL", "forget", nil, false)
        end
        P:button(x, primary, width, Ui.BUTTON_H, "BACK", "cancel", nil, true)
        return
    end

    local headline, sub, go = "NEW RUN", "Summon a god to win a run. Gods you summon stay.", "START"
    if m.in_run then
        headline, sub, go = string.format("TURN %d", m.turn), "Summon a god to win this run.", "CONTINUE"
    elseif m.tutorial then
        -- The tutorial is next until it is won, which is not only the first run.
        headline, sub, go = "TUTORIAL", "It teaches the game, and comes back until you win it.", "BEGIN"
    end
    if m.save_set_aside then sub = "The last save could not be read, and was kept aside." end
    P:text(headline, x, 30, { px = Ui.DISPLAY, bold = true })
    local subH = P:para(sub, x, 150, width, { px = BODY })
    local y = 150 + subH + 24
    P:fill(x, y, width, 4)
    y = y + 24
    local summoned = 0
    for _i, g in ipairs(m.gods) do if g.summoned then summoned = summoned + 1 end end
    P:text(string.format("GODS SUMMONED  %d OF %d", summoned, #m.gods), x, y, { px = SMALL, bold = true })
    y = y + SMALL + 24
    -- A record, not a list of controls: a skull by each god already summoned, a dash for each still to come.
    local rowH = math.min(78, math.floor((secondary - GAP - y) / math.max(1, #m.gods)))
    for i, g in ipairs(m.gods) do
        local ry = y + (i - 1) * rowH
        if g.summoned then
            P:icon("skull", 24, 2, x, ry + (rowH - TOKEN) / 2, INK)
        else
            P:fill(x + 8, ry + rowH / 2 - 2, TOKEN - 16, 4)
        end
        P:text(g.name, x + TOKEN + 24, ry + rowH / 2, { px = BODY - 4, valign = "middle", bold = g.summoned })
    end

    if m.in_run then
        P:button(x, secondary, half, Ui.BUTTON_H, "HOW TO PLAY", "help", nil, false)
        P:button(x + half + GAP, secondary, half, Ui.BUTTON_H, "GIVE UP", "givegup", nil, false)
    elseif m.may_start_over then
        P:button(x, secondary, half, Ui.BUTTON_H, "HOW TO PLAY", "help", nil, false)
        P:button(x + half + GAP, secondary, half, Ui.BUTTON_H, "START OVER", "startover", nil, false)
    else
        P:button(x, secondary, width, Ui.BUTTON_H, "HOW TO PLAY", "help", nil, false)
    end
    P:button(x, primary, width, Ui.BUTTON_H, go, "main", nil, true)
end

--- The end of a run: { won, headline, detail = { "...", "..." } }.
function Paint.finish(P, w, h, m)
    local x, width = MARGIN, w - 2 * MARGIN
    -- The headline in the display face, on a second line when a god's name needs one.
    local px = Ui.DISPLAY
    local headH = Ui.paraHeight(m.headline, width, px, true)
    while headH > 2 * (px + 20) and px > 60 do
        px = px - 4
        headH = Ui.paraHeight(m.headline, width, px, true)
    end
    P:para(m.headline, x, 30, width, { px = px, bold = true })
    local y = 30 + headH + 20
    P:fill(x, y, width, 4)
    y = y + 28
    local buttons = h - MARGIN - Ui.BUTTON_H
    for _i, d in ipairs(m.detail) do
        if d ~= "" then
            local dpx, dh = Ui.fitPara(d, width, math.max(60, buttons - y - 20), BODY, 30)
            P:para(d, x, y, width, { px = dpx })
            y = y + dh + 24
        end
    end
    local half = math.floor((width - GAP) / 2)
    P:button(x, buttons, half, Ui.BUTTON_H, "PLAY AGAIN", "newrun", nil, true)
    P:button(x + half + GAP, buttons, half, Ui.BUTTON_H, "MENU", "menu", nil, false)
end

-- How to play ---------------------------------------------------------------------------------------

-- The symbols with their names, and the two marks the screen adds.
local function symbolList(P, x, y, width)
    local entries = {
        { "relic", "RELIC", "PAYS IN PLACE OF ANYTHING" },
        { "money", "MONEY", "BUYS AND BRIBES" },
        { "cultist", "CULTIST", "ONE OF YOUR FOLLOWERS" },
        { "food", "FOOD", "NONE LEFT: DESPERATE MEASURES" },
        { "prisoner", "PRISONER", "ONE OF THEIRS, HELD CAPTIVE" },
        { "suspicion", "SUSPICION", "AT 5 OR MORE: A POLICE RAID" },
        { "hand", "ALL YOU HOLD, UP TOP", "AT 16 OR MORE: GREED" },
        { "alert", "A PUNISHMENT MAY COME", "WITH ITS CHANCE BESIDE IT" },
    }
    local entryH = 100
    local widest = 0
    for _i, e in ipairs(entries) do
        widest = math.max(widest, (Ui.textSize(e[2], SMALL, true)), (Ui.textSize(e[3], SMALL - 4, false)))
    end
    local block = Ui.BAR_ICON + 28 + widest
    local left = x + math.max(0, math.floor((width - block) / 2))
    for i, e in ipairs(entries) do
        local ey = y + (i - 1) * entryH
        P:icon(e[1], 32, 2, left, ey + (entryH - Ui.BAR_ICON) / 2, INK)
        local tx = left + Ui.BAR_ICON + 28
        P:text(e[2], tx, ey + 14, { px = SMALL, bold = true })
        P:text(e[3], tx, ey + 14 + SMALL + 6, { px = SMALL - 4 })
    end
end

-- A bracket round one piece of an option's row: the full height of the row and a little either side.
local function bracketIn(P, piece, k, height, above)
    above = above or 8
    P:brackets(piece.x - 14, piece.y - above, piece.w + 28, height + above * 2, 24, 5)
end

--- One page of the guide. g = { page, pages, lesson, title, caption, option, card = card model }.
function Paint.guide(P, w, h, g)
    local m = g.card
    local x, width = MARGIN, w - 2 * MARGIN
    P:text(string.format("%d OF %d", g.page, g.pages), w - MARGIN, 24, { px = SMALL, bold = true, align = "right" })
    local titleH = 84
    P:text(g.title, w / 2, 30, { px = 78, bold = true, align = "center", maxw = width })

    local lineH = select(2, Ui.textSize("Ag", BODY))
    local footH = 170
    local captionPx = SMALL + 4
    local captionH = 0
    if g.caption ~= "" then captionH = Ui.paraHeight(g.caption, width, captionPx, false) end
    local pieceH = 330  -- one option on its own
    if g.lesson == "chain" or g.lesson == "win" then
        pieceH = 400
    elseif g.lesson == "turn" then
        pieceH = 40 + lineH * 2 + 12 + 3 * 250 + 2 * GAP
    elseif g.lesson == "symbols" then
        pieceH = 8 * 100
    elseif g.lesson == "danger" then
        pieceH = Ui.STATUS_H + 16 + Ui.BAR_H
    end
    local space = 36
    local top = 30 + titleH
    local foot = h - footH
    local block = pieceH + (captionH > 0 and (space + captionH) or 0)
    local y = top + math.max(0, math.floor((foot - top - block) / 2))
    reset()
    drawn.warning = nil

    if g.lesson == "turn" then
        P:text(m.title, x, y, { px = SMALL, bold = true })
        P:para(m.flavor, x, y + 40, width, { px = BODY })
        options(P, rect(x, y + 40 + lineH * 2 + 12, width, 3 * 250 + 2 * GAP), m)
    elseif g.lesson == "symbols" then
        symbolList(P, x, y, width)
    elseif g.lesson == "danger" then
        local area = rect(x, y, width, Ui.STATUS_H)
        status(P, area, m)
        bar(P, rect(4, y + Ui.STATUS_H + 16, w - 8, Ui.BAR_H), m)
    else
        options(P, rect(x, y, width, pieceH * 2 + GAP), m, g.option)
    end

    -- The part the page is about.
    local k = g.option or 1
    if g.lesson == "choice" then
        bracketIn(P, drawn.cost[k], k, drawn.row[k].h)
        bracketIn(P, drawn.gains[k], k, drawn.row[k].h)
    elseif g.lesson == "twoways" or g.lesson == "relic" then
        bracketIn(P, drawn.chips[k], k, drawn.row[k].h)
    elseif g.lesson == "grey" then
        bracketIn(P, drawn.cost[k], k, drawn.row[k].h)
    elseif (g.lesson == "chain" or g.lesson == "win") and drawn.note[k] then
        bracketIn(P, drawn.note[k], k, drawn.note[k].h, 6)
    elseif g.lesson == "danger" and drawn.warning then
        local wr = drawn.warning
        P:brackets(wr.x - 12, wr.y, wr.w + 24, wr.h, 18, 5)
    end
    if captionH > 0 then
        P:para(g.caption, x, y + pieceH + space, width, { px = captionPx, align = "center" })
    end
    -- Page dots and the tap line.
    local dot, gap = 22, 16
    local row = g.pages * dot + (g.pages - 1) * gap
    local dx = (w - row) / 2
    local dy = h - MARGIN - dot
    for i = 1, g.pages do
        local cx, cy = dx + (i - 1) * (dot + gap) + dot / 2, dy + dot / 2
        if i == g.page then
            P:disc(cx, cy, dot / 2, INK)
        else
            P:circle(cx, cy, dot / 2, 3, INK)
        end
    end
    P:text(g.page == g.pages and "TAP TO FINISH" or "TAP TO CONTINUE", w / 2, dy - 22, { px = SMALL, bold = true, align = "center", valign = "bottom" })
    P:hit(0, 0, w, h, "helppage", g.page)
end

return Paint
