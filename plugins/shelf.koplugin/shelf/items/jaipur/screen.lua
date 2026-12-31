--[[--
Jaipur screen. Port of CrossPlay's JaipurActivity and JaipurScreens, minus two-device link play.

Views: menu (continue, new game, level, how to play, price list), board, cover (pass the device, two players
on one device), round (scores and seals), rules (eight illustrated pages).

The board is one screen and selling is not a separate view. You tap cards and the big button at the bottom names
the one action your selection means: one market card is a take, two or more is an exchange, a hand selection is a
sale. The button is live when that action is legal and washed out when it is not, and the line above it says why.
]]

local Brain = require("shelf/items/jaipur/brain")
local Core = require("shelf/items/jaipur/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Pages = require("shelf/items/jaipur/pages")
local Store = require("shelf/lib/store")
local W = require("shelf/items/jaipur/widgets")
local _ = require("gettext")

local LEVEL_NAMES = { merchant = _("Merchant"), maharaja = _("Maharaja") }
local LEVEL_NOTES = {
    merchant = _("easier"),
    maharaja = _("stronger"),
}
local LEVEL_DETAIL = {
    merchant = _("plays the board in front of it. Tap to change."),
    maharaja = _("also races the round's end. Tap to change."),
}

local RULES = _([[Jaipur is a trading game for two. Win two seals of excellence (a match is two or three rounds).

On your turn you either TAKE cards or SELL cards.

TAKE, in one of three ways:
- One good: take one goods card from the market. A card from the deck fills the gap.
- All the camels: take every camel in the market into your herd. The deck fills all the gaps.
- Exchange: take two or more goods from the market and give back the same number from your hand and your herd (camels may be given). You cannot give a good you are taking, and camels can never be taken in an exchange. What you give fills the gaps; nothing is drawn.
You may never hold more than 7 cards in hand at the end of your turn. Camels live in your herd and do not count.

SELL: sell any number of cards of one good. Take that many tokens from the top of that good's pile, highest first. Diamonds, gold and silver must be sold two or more at a time. Selling 3, 4, or 5 or more cards also earns a bonus token (3, 4 and 5+ stacks). Bonus values are face down until the round is scored.

The round ends at once when three goods piles are empty, or when the deck cannot refill the market. The player with more camels takes the camel token (5 rupees; equal herds, nobody). The richer trader takes a seal. Ties go to the most bonus tokens, then the most goods tokens, then the most camels. The loser starts the next round. First to two seals wins.

Here: tap market cards to pick what to take. One card is a take, two or more is an exchange (then tap cards in your hand, or your camels, to pay for it). To sell, tap a good in your hand: each tap adds one card, a long press picks them all. Then press the big button at the bottom. Clear drops your selection. Page buttons: next confirms, previous clears.

"Them 34+2?" means their visible score plus 2 bonus tokens whose values you cannot see yet.

Two players on one device: a cover screen asks you to pass the device between turns, so nobody sees the other hand. Against the computer, a finished match counts in your record.]])

local Jaipur = GameScreen:extend{
    item_id = "jaipur",
    title = _("Jaipur"),
    rules = RULES,
}

-- State ------------------------------------------------------------------------------------------------

function Jaipur:setup()
    local saved = Store.load(self.item_id) or {}
    self.mode = saved.mode == "two" and "two" or "computer"
    self.level = saved.level == "merchant" and "merchant" or "maharaja"
    self.stats = saved.stats or { played = 0, won = 0 }
    self.game = nil
    if saved.game and Core.valid(saved.game) and saved.game.phase ~= Core.GAME_OVER then self.game = saved.game end
    self.history = (self.game and saved.history) or {}
    self.report = (self.game and saved.report) or ""
    self.counted = saved.counted or false
    local now = math.floor(os.time() * 1000 + os.clock() * 1000000) % 4294967296
    self.seedState = saved.seedState or now
    self.rng = { s = saved.rng or ((now * 2654435761 + 1) % 4294967296) }
    if self.rng.s == 0 then self.rng.s = 1 end
    self.view = "menu"
    self.page = 1
    self.thinking = false
    self.coverFor = 1
    self:clearSel()
    self.status = _("Trade goods, win two seals")
end

function Jaipur:save()
    local keep = self.game
    if keep and keep.phase == Core.GAME_OVER then keep = nil end
    Store.save(self.item_id, {
        mode = self.mode, level = self.level, stats = self.stats, game = keep,
        history = keep and self.history or nil, report = keep and self.report or nil,
        counted = self.counted, seedState = self.seedState, rng = self.rng.s,
    })
end

function Jaipur:nextSeed()
    self.seedState = (self.seedState * 1664525 + 1013904223) % 4294967296
    return self.seedState
end

function Jaipur:hasSaved() return self.game ~= nil and self.game.phase ~= Core.GAME_OVER end

function Jaipur:names()
    if self.mode == "two" then return { "Player 1", "Player 2" } end
    return { _("You"), _("The computer") }
end

--- Short column heads, seat 1 then seat 2.
function Jaipur:heads()
    if self.mode == "two" then return { _("Player 1"), _("Player 2") } end
    return { _("You"), _("Computer") }
end

--- The seat whose hand is on screen.
function Jaipur:viewer()
    if self.mode == "computer" then return 1 end
    local g = self.game
    if g.phase == Core.PLAYING then return g.turn end
    return g.last and g.last.mover or g.turn
end

function Jaipur:computerTurn()
    return self.mode == "computer" and self.game ~= nil and self.game.phase == Core.PLAYING and self.game.turn == 2
end

function Jaipur:updateStatus()
    local text
    if self.view == "menu" or self.view == "rules" or not self.game then
        text = _("Trade goods, win two seals")
    elseif self.mode == "two" then
        text = string.format(_("Round %d, two players"), self.game.round)
    else
        text = string.format(_("Round %d, against the computer (%s)"), self.game.round, LEVEL_NAMES[self.level])
    end
    if self.title_bar then self:setStatus(text) else self.status = text end
end

function Jaipur:setView(view)
    self.view = view
    self:updateStatus()
end

-- Selection --------------------------------------------------------------------------------------------

function Jaipur:clearSel()
    self.sel = { market = {}, hand = { 0, 0, 0, 0, 0, 0 }, camels = 0, camelTake = false }
end

function Jaipur:marketPicked()
    local n = 0
    for i = 1, Core.SLOTS do if self.sel.market[i] then n = n + 1 end end
    return n
end

function Jaipur:selMask()
    local mask = 0
    for i = 1, Core.SLOTS do if self.sel.market[i] then mask = mask + 2 ^ (i - 1) end end
    return mask
end

--- Cards picked from the hand, the one good they are if only one, and the number of kinds.
function Jaipur:handPicked()
    local total, only, kinds = 0, nil, 0
    for gd = 1, Core.GOODS do
        local n = self.sel.hand[gd]
        if n > 0 then total = total + n; only = gd; kinds = kinds + 1 end
    end
    return total, (kinds == 1) and only or nil, kinds
end

function Jaipur:selectionEmpty()
    local s = self.sel
    if s.camelTake or s.camels > 0 or self:marketPicked() > 0 then return false end
    return (self:handPicked()) == 0
end

function Jaipur:tapMarket(slot)
    local g, sel = self.game, self.sel
    local card = g.market[slot]
    if card == Core.EMPTY then return false end
    if card == Core.CAMEL then
        local was = sel.camelTake
        self:clearSel()
        self.sel.camelTake = not was
        return true
    end
    if sel.camelTake then self:clearSel(); sel = self.sel end
    sel.market[slot] = (not sel.market[slot]) or nil
    if self:marketPicked() > 0 then
        for gd = 1, Core.GOODS do sel.hand[gd] = 0 end
    else
        sel.camels = 0
    end
    return true
end

function Jaipur:tapHand(good)
    local g, sel = self.game, self.sel
    if sel.camelTake then self:clearSel(); sel = self.sel end
    local v = self:viewer()
    local held = g.hand[v][good]
    if held == 0 then return false end
    local picked = self:marketPicked()
    local most = held
    if picked > 0 then most = math.min(most, picked) end
    sel.hand[good] = (sel.hand[good] >= most) and 0 or sel.hand[good] + 1
    if picked == 0 then
        for gd = 1, Core.GOODS do if gd ~= good then sel.hand[gd] = 0 end end
        sel.camels = 0
    end
    return true
end

--- Long press on a good in your hand: pick every card of it.
function Jaipur:holdHand(good)
    local g, sel = self.game, self.sel
    if sel.camelTake then self:clearSel(); sel = self.sel end
    local held = g.hand[self:viewer()][good]
    if held == 0 then return false end
    local picked = self:marketPicked()
    sel.hand[good] = picked > 0 and math.min(held, picked) or held
    if picked == 0 then
        for gd = 1, Core.GOODS do if gd ~= good then sel.hand[gd] = 0 end end
        sel.camels = 0
    end
    return true
end

function Jaipur:tapHerd()
    local g, sel = self.game, self.sel
    if sel.camelTake then self:clearSel(); sel = self.sel end
    local picked = self:marketPicked()
    if picked == 0 then return false end
    local most = math.min(g.herd[self:viewer()], picked)
    sel.camels = (sel.camels >= most) and 0 or sel.camels + 1
    return true
end

--- The move the current selection means, or nil when it means nothing yet.
function Jaipur:selectionMove()
    local sel = self.sel
    if sel.camelTake then return Core.takeCamels() end
    local marketPicked = self:marketPicked()
    local handTotal, onlyGood = self:handPicked()
    if marketPicked == 1 and handTotal == 0 and sel.camels == 0 then
        for i = 1, Core.SLOTS do if sel.market[i] then return Core.takeOne(i) end end
    end
    if marketPicked >= 1 then
        return Core.exchange(self:selMask(), sel.hand, sel.camels)
    end
    if onlyGood then return Core.sell(onlyGood, sel.hand[onlyGood]) end
    return nil
end

--- The reason the current selection is not a legal move, or nil.
function Jaipur:selectionWhy()
    if self:selectionEmpty() then return nil end
    local move = self:selectionMove()
    if not move then return nil end
    local g = self.game
    if move.kind == "exchange" then
        local taken = Core.maskCount(move.mask)
        local handTotal = self:handPicked()
        local given = handTotal + move.camels
        if taken >= 2 and given < taken then
            local n = taken - given
            return string.format(n == 1 and _("Pick 1 more card to give, from your hand or your camels.") or _("Pick %d more cards to give, from your hand or your camels."), n)
        end
    end
    return Core.whyNot(g, move)
end

--- The big button: label, whether it can be pressed, and what it does ("scores", "move" or nil).
function Jaipur:capsule()
    local g = self.game
    local names = self:heads()
    if g.phase ~= Core.PLAYING then return _("See scores"), true, "scores" end
    if self.thinking or self:computerTurn() then return _("The computer is trading"), false, nil end
    local sel = self.sel
    local v = self:viewer()
    local move = self:selectionMove()
    local live = move ~= nil and Core.isLegal(g, move)
    local label
    if sel.camelTake then
        local n = Core.marketCamels(g)
        label = string.format(n == 1 and _("Take %d camel") or _("Take %d camels"), n)
    elseif move and move.kind == "take" then
        label = string.format(_("Take %s"), Core.GOOD_NAMES[g.market[move.slot]] or "")
    elseif move and move.kind == "exchange" then
        local handTotal = self:handPicked()
        label = string.format(_("Exchange %d for %d"), handTotal + sel.camels, Core.maskCount(move.mask))
    elseif move and move.kind == "sell" then
        local gd = move.good
        if Core.sellsInPairs(gd) and move.count < 2 then
            label = string.format(_("%s sells in pairs"), W.GOOD_TITLE[gd])
        else
            label = string.format(_("Sell %d %s for %d"), move.count, Core.GOOD_NAMES[gd], Core.saleValue(g, gd, move.count))
            if move.count >= 3 then label = label .. _(" + bonus") end
        end
    else
        label = self.mode == "two" and string.format(_("%s, your move"), names[v]) or _("Your move")
    end
    return label, live, live and "move" or nil
end

function Jaipur:commit()
    local g = self.game
    local move = self:selectionMove()
    if not move or not Core.isLegal(g, move) then return false end
    Core.apply(g, move)
    self.report = Core.describeLast(g, self:names())
    self:clearSel()
    self:afterMove()
    return true
end

-- Turns ------------------------------------------------------------------------------------------------

function Jaipur:roundEnded()
    local g = self.game
    table.insert(self.history, { Core.score(g, 1), Core.score(g, 2), Core.roundWinner(g) })
    if g.phase == Core.GAME_OVER and self.mode == "computer" and not self.counted then
        self.counted = true
        self.stats.played = self.stats.played + 1
        if Core.matchWinner(g) == 1 then self.stats.won = self.stats.won + 1 end
        self:safeSave()
    end
end

--- After any move: end of round bookkeeping, the cover for the next player, or the computer's reply.
function Jaipur:afterMove()
    local g = self.game
    if g.phase ~= Core.PLAYING then
        self:roundEnded()
    elseif self.mode == "two" then
        self.coverFor = g.turn
        self.view = "cover"
    else
        self:maybeComputer()
    end
end

function Jaipur:maybeComputer()
    if self:computerTurn() and not self.thinking then
        self.thinking = true
        self:later(0.25, function() self:computerMove() end)
    end
end

function Jaipur:computerMove()
    self.thinking = false
    if self.view == "menu" or not self:computerTurn() then return end
    local g = self.game
    local t0 = os.clock()
    local move = Brain.chooseMove(Core.observe(g, 2), self.level, self.rng)
    self.lastThink = os.clock() - t0
    if not Core.apply(g, move) then
        -- Cannot happen (the computer only offers legal moves); fall back to anything legal rather than hang.
        local ok = false
        for _i, m in ipairs(Brain.legalMoves(Core.observe(g, 2))) do
            if Core.apply(g, m) then ok = true break end
        end
        if not ok then return end
    end
    self.report = Core.describeLast(g, self:names())
    self:afterMove()
    self:refreshBody()
end

function Jaipur:enterPlay()
    local g = self.game
    if g.phase ~= Core.PLAYING then
        self:setView("round")
    elseif self.mode == "two" then
        self.coverFor = g.turn
        self:setView("cover")
    else
        self:setView("board")
        self:maybeComputer()
    end
end

function Jaipur:startMatch(mode)
    self.mode = mode or self.mode
    self.game = Core.new()
    Core.newGame(self.game, self:nextSeed(), 1)
    self.history = {}
    self.report = ""
    self.counted = false
    self.thinking = false
    self:clearSel()
    self:enterPlay()
    self:refresh("full")
end

function Jaipur:askStart(mode)
    if self:hasSaved() then
        self:ask(_("Start a new game? The game in progress will be lost."), _("New game"), function() self:startMatch(mode) end)
    else
        self:startMatch(mode)
    end
end

function Jaipur:nextRound()
    local g = self.game
    if g.phase ~= Core.ROUND_OVER then return end
    Core.startNextRound(g, self:nextSeed())
    self.report = ""
    self:clearSel()
    self:enterPlay()
    self:refresh("full")
end

function Jaipur:continue()
    if not self:hasSaved() then return end
    self:clearSel()
    self.thinking = false
    self:enterPlay()
    self:refresh("full")
end

function Jaipur:goMenu()
    self.thinking = false
    self:clearSel()
    self:safeSave()
    self:setView("menu")
    self:refresh("full")
end

function Jaipur:setLevel(level)
    self.level = level
    self:refreshBody()
end

-- Geometry ---------------------------------------------------------------------------------------------

function Jaipur:boardLayout(w, h)
    local u = h / 1000
    local m = math.floor(w * 0.015)
    local gap = 24 * u
    local y = 4 * u
    local L = {}
    local function row(hh)
        local r = { x = m, y = math.floor(y), w = w - 2 * m, h = math.floor(hh * u) }
        y = y + hh * u + gap
        return r
    end
    L.strip = row(46)
    L.report = row(42)
    L.market = row(206)
    L.piles = row(142)
    L.bonus = row(46)
    L.hand = row(172)
    L.herdrow = row(62)
    L.cap = row(86)
    L.marketCards, L.pileCards, L.handCards = {}, {}, {}
    for i = 1, Core.SLOTS do L.marketCards[i] = W.cell(L.market, Core.SLOTS, i, math.floor(w * 0.012)) end
    for gd = 1, Core.GOODS do
        L.pileCards[gd] = W.cell(L.piles, Core.GOODS, gd, math.floor(w * 0.008))
        L.handCards[gd] = W.cell(L.hand, Core.GOODS, gd, math.floor(w * 0.008))
    end
    L.bonusChips = {}
    for b = 1, Core.BONUS_STACKS do L.bonusChips[b] = W.cell(L.bonus, Core.BONUS_STACKS, b, math.floor(w * 0.012)) end
    L.herd = W.cell(L.herdrow, 2, 1, math.floor(w * 0.02))
    L.theirs = W.cell(L.herdrow, 2, 2, math.floor(w * 0.02))
    local clearW = math.floor(L.cap.w * 0.22)
    L.clear = { x = L.cap.x, y = L.cap.y, w = clearW, h = L.cap.h }
    L.commit = { x = L.cap.x + clearW + math.floor(w * 0.015), y = L.cap.y, w = L.cap.w - clearW - math.floor(w * 0.015), h = L.cap.h }
    return L
end

function Jaipur:menuLayout(w, h)
    local m = math.floor(w * 0.04)
    local rows = {}
    if self:hasSaved() then
        local g = self.game
        local detail
        if g.phase ~= Core.PLAYING then
            detail = string.format(_("Round %d scores, seals %d-%d"), g.round, g.seals[1], g.seals[2])
        else
            detail = string.format(_("Round %d, seals %d-%d"), g.round, g.seals[1], g.seals[2])
        end
        rows[#rows + 1] = { id = "continue", label = _("Continue"), detail = detail }
    end
    rows[#rows + 1] = { id = "new", label = _("New game against the computer") }
    rows[#rows + 1] = { id = "two", label = _("New game, two players here") }
    rows[#rows + 1] = { id = "level", label = string.format(_("Computer: %s"), LEVEL_NAMES[self.level]), detail = LEVEL_DETAIL[self.level] }
    rows[#rows + 1] = { id = "rules", label = _("How to play") }
    local top = math.floor(h * 0.13)
    local rowH = math.floor(math.min(110, h * 0.085))
    local gap = math.floor(rowH * 0.14)
    for i, r in ipairs(rows) do
        r.rect = { x = m, y = top + (i - 1) * (rowH + gap), w = w - 2 * m, h = rowH }
    end
    local listTop = top + #rows * (rowH + gap) + math.floor(h * 0.03)
    return { rows = rows, record = { x = m, y = math.floor(h * 0.07), w = w - 2 * m, h = math.floor(h * 0.04) },
        list = { x = m, y = listTop, w = w - 2 * m, h = h - listTop - math.floor(h * 0.02) } }
end

function Jaipur:roundLayout(w, h)
    local m = math.floor(w * 0.04)
    local bh = math.floor(math.min(110, h * 0.09))
    local y = h - bh - math.floor(h * 0.015)
    local g = self.game
    if g.phase == Core.GAME_OVER then
        local half = math.floor((w - 2 * m - 20) / 2)
        return { again = { x = m, y = y, w = half, h = bh }, menu = { x = m + half + 20, y = y, w = half, h = bh }, top = y }
    end
    return { next = { x = m, y = y, w = w - 2 * m, h = bh }, top = y }
end

-- Painting ---------------------------------------------------------------------------------------------

function Jaipur:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == "menu" or not self.game and self.view ~= "rules" then
        self:paintMenu(bb, x, y, w, h)
    elseif self.view == "rules" then
        Pages.paint(bb, x, y, w, h, self.page)
    elseif self.view == "cover" then
        self:paintCover(bb, x, y, w, h)
    elseif self.view == "round" then
        self:paintRound(bb, x, y, w, h)
    else
        self:paintBoard(bb, x, y, w, h)
    end
end

function Jaipur:paintMenu(bb, x, y, w, h)
    local L = self:menuLayout(w, h)
    Draw.text(bb, _("Jaipur"), x + w / 2, y + h * 0.015, { size = W.fs(h * 0.055), bold = true, align = "center" })
    local r = L.record
    Draw.text(bb, string.format(_("%d played, %d won against the computer"), self.stats.played, self.stats.won),
        x + w / 2, y + r.y + r.h / 2 + h * 0.015, { size = W.fs(r.h * 0.8), align = "center", valign = "middle" })
    for _i, row in ipairs(L.rows) do
        local rr = row.rect
        local rect = { x = x + rr.x, y = y + rr.y, w = rr.w, h = rr.h }
        Draw.box(bb, rect.x, rect.y, rect.w, rect.h, { fill = Draw.WHITE, border = math.max(3, math.floor(rect.h / 22)), r = math.floor(rect.h * 0.25) })
        if row.detail then
            Draw.text(bb, row.label, rect.x + rect.w * 0.04, rect.y + rect.h * 0.3, { size = W.fs(rect.h * 0.4), bold = true, valign = "middle", maxw = rect.w * 0.9 })
            Draw.text(bb, row.detail, rect.x + rect.w * 0.04, rect.y + rect.h * 0.72, { size = W.fs(rect.h * 0.27), valign = "middle", maxw = rect.w * 0.92 })
        else
            Draw.text(bb, row.label, rect.x + rect.w * 0.04, rect.y + rect.h / 2, { size = W.fs(rect.h * 0.42), bold = true, valign = "middle", maxw = rect.w * 0.92 })
        end
    end
    Pages.priceList(bb, x + L.list.x, y + L.list.y, L.list.w, L.list.h)
end

function Jaipur:paintCover(bb, x, y, w, h)
    local names = self:names()
    local seat = self.coverFor
    local cx = x + w / 2
    W.mark(bb, "camel", cx, y + h * 0.17, h * 0.15)
    Draw.text(bb, _("Pass the device to"), cx, y + h * 0.29, { size = W.fs(h * 0.04), align = "center" })
    Draw.text(bb, names[seat], cx, y + h * 0.35, { size = W.fs(h * 0.09), bold = true, align = "center" })
    local g = self.game
    if self.report ~= "" then
        Draw.para(bb, self.report .. ".", x + w * 0.08, y + h * 0.5, w * 0.84, { size = W.fs(h * 0.032), align = "center" })
    end
    Draw.text(bb, string.format(_("Seals %d-%d, round %d"), g.seals[1], g.seals[2], g.round), cx, y + h * 0.6, { size = W.fs(h * 0.028), align = "center" })
    local br = { x = x + w * 0.1, y = y + h * 0.7, w = w * 0.8, h = h * 0.12 }
    W.button(bb, br, string.format(_("%s is ready"), names[seat]), true, { solid = true })
    Draw.text(bb, _("Tap the button, or anywhere, to show the cards."), cx, y + h * 0.86, { size = W.fs(h * 0.026), align = "center" })
end

-- One market card.
function Jaipur:paintMarketCard(bb, r, card, selected, dim)
    if card == Core.EMPTY then
        Draw.frame(bb, r.x, r.y, r.w, r.h, 2, Draw.GRAY, math.floor(r.w * 0.08))
        return
    end
    local border = selected and math.max(6, math.floor(r.w / 22)) or math.max(2, math.floor(r.w / 60))
    local name = W.markName(card)
    Draw.box(bb, r.x, r.y, r.w, r.h, { fill = W.ground(name, selected and Draw.LIGHT or Draw.WHITE, selected), border = border, r = math.floor(r.w * 0.08) })
    W.mark(bb, name, r.x + r.w / 2, r.y + r.h * 0.42, math.min(r.w * 0.62, r.h * 0.52))
    local label = card == Core.CAMEL and _("Camel") or W.GOOD_TITLE[card]
    Draw.text(bb, label, r.x + r.w / 2, r.y + r.h * 0.9, { size = W.fs(r.h * 0.12), bold = true, align = "center", valign = "middle", maxw = r.w - 8 })
    if dim then Draw.dim(bb, r.x + border, r.y + border, r.w - 2 * border, r.h - 2 * border, 0.4) end
end

function Jaipur:paintPile(bb, r, good)
    local g = self.game
    local depth = #g.goodsOwner[good]
    local total = Core.PILE_DEPTH[good]
    local left = total - depth
    Draw.box(bb, r.x, r.y, r.w, r.h, { fill = left == 0 and Draw.LIGHT or W.ground(W.GOOD_ART[good], Draw.WHITE), border = 2, r = 8 })
    local cx = r.x + r.w / 2
    local value = left > 0 and tostring(Core.nextTokenValue(good, depth)) or "-"
    Draw.text(bb, value, cx, r.y + r.h * 0.07, { size = W.fs(r.h * 0.25), bold = true, align = "center" })
    W.mark(bb, W.GOOD_ART[good], cx, r.y + r.h * 0.5, r.h * 0.3)
    Draw.text(bb, W.GOOD_TITLE[good], cx, r.y + r.h * 0.7, { size = W.fs(r.h * 0.11), align = "center", valign = "middle", maxw = r.w - 6 })
    -- Depth pips: spent ones hollow, what is left solid.
    local gapPx = 3
    local pip = math.min(math.floor((r.w - 12 - (total - 1) * gapPx) / total), math.floor(r.h * 0.085))
    local span = total * pip + (total - 1) * gapPx
    local px = cx - span / 2
    local py = r.y + r.h - pip - r.h * 0.07
    for i = 1, total do
        local ix = px + (i - 1) * (pip + gapPx)
        if i <= depth then
            Draw.frame(bb, ix, py, pip, pip, 2, Draw.BLACK)
        else
            Draw.rect(bb, ix, py, pip, pip, Draw.BLACK)
        end
    end
end

function Jaipur:paintBonus(bb, r, stack)
    local g = self.game
    local left = Core.BONUS_DEPTH[stack] - #g.bonusOwner[stack]
    Draw.box(bb, r.x, r.y, r.w, r.h, { fill = Draw.WHITE, border = 2, r = 8 })
    local sold = stack == 3 and "5+" or tostring(stack + 2)
    W.mark(bb, "bonus", r.x + r.h * 0.6, r.y + r.h / 2, r.h * 0.72)
    Draw.text(bb, string.format(_("Sell %s: %d left"), sold, left), r.x + r.h * 1.05, r.y + r.h / 2, {
        size = W.fs(r.h * 0.5), valign = "middle", maxw = r.w - r.h * 1.15,
    })
end

function Jaipur:paintHandCard(bb, r, good, held, picked)
    local border = picked > 0 and math.max(6, math.floor(r.w / 22)) or 2
    local fill = picked > 0 and Draw.LIGHT or Draw.WHITE
    if held > 0 then fill = W.ground(W.GOOD_ART[good], fill, picked > 0) end
    Draw.box(bb, r.x, r.y, r.w, r.h, { fill = fill, border = border, r = 8 })
    local cx = r.x + r.w / 2
    local count = picked > 0 and string.format("%d/%d", picked, held) or tostring(held)
    Draw.text(bb, count, cx, r.y + r.h * 0.04, { size = W.fs(r.h * 0.26), bold = true, align = "center", color = held == 0 and Draw.GRAY or Draw.BLACK })
    W.mark(bb, W.GOOD_ART[good], cx, r.y + r.h * 0.57, r.h * 0.33)
    Draw.text(bb, W.GOOD_TITLE[good], cx, r.y + r.h * 0.86, { size = W.fs(r.h * 0.11), align = "center", valign = "middle", maxw = r.w - 6 })
    if held == 0 then Draw.dim(bb, r.x + border, r.y + border, r.w - 2 * border, r.h - 2 * border, 0.6) end
end

function Jaipur:paintBoard(bb, x, y, w, h)
    local g = self.game
    local L = self:boardLayout(w, h)
    local v = self:viewer()
    local them = 3 - v
    local over = g.phase ~= Core.PLAYING
    local mine = not over and g.turn == v and not self.thinking and not self:computerTurn()
    local heads = self:heads()
    local function at(r) return { x = x + r.x, y = y + r.y, w = r.w, h = r.h } end

    -- Running strip: seals, both totals, the deck. Bonus tokens you cannot see are shown as "+N?".
    local line
    do
        local parts = {}
        for seat = 1, 2 do
            local text = string.format("%s %d", heads[seat], Core.visibleScore(g, v, seat))
            if seat ~= v and Core.bonusTokenCount(g, seat) > 0 then text = text .. string.format("+%d?", Core.bonusTokenCount(g, seat)) end
            parts[seat] = text
        end
        line = string.format(_("Seals %d-%d    %s    %s    Deck %d"), g.seals[1], g.seals[2], parts[1], parts[2], Core.deckRemaining(g))
    end
    local s = at(L.strip)
    W.fit(bb, line, s, { bold = true })
    Draw.rect(bb, s.x, s.y + s.h + 2, s.w, 3, Draw.BLACK)

    -- Report line: what just happened, or why the selection cannot be played.
    local report
    local why = (not over) and mine and self:selectionWhy() or nil
    if self.thinking or self:computerTurn() then
        report = _("The computer is thinking\u{2026}")
    elseif over then
        report = self.report
    elseif why then
        report = why
    elseif self.report ~= "" then
        report = self.report
    elseif self.mode == "two" then
        report = string.format(_("%s to move. Tap cards, then the big button."), self:names()[v])
    else
        report = _("Your move. Tap cards, then the big button.")
    end
    W.fit(bb, report, at(L.report), { max = W.fs(34), color = Draw.BLACK, bold = why ~= nil })

    -- Market.
    local handFull = Core.handSize(g, v) >= Core.HAND_LIMIT
    for i = 1, Core.SLOTS do
        local card = g.market[i]
        local selected = (card == Core.CAMEL) and self.sel.camelTake or (self.sel.market[i] == true)
        local dim = not mine or (card ~= Core.CAMEL and handFull and self:marketPicked() == 0 and not self.sel.camelTake)
        self:paintMarketCard(bb, at(L.marketCards[i]), card, selected, dim)
    end

    -- Goods piles and bonus stacks.
    for gd = 1, Core.GOODS do self:paintPile(bb, at(L.pileCards[gd]), gd) end
    for b = 1, Core.BONUS_STACKS do self:paintBonus(bb, at(L.bonusChips[b]), b) end

    -- Your hand.
    for gd = 1, Core.GOODS do
        self:paintHandCard(bb, at(L.handCards[gd]), gd, g.hand[v][gd], self.sel.hand[gd])
    end

    -- Your herd (tap to pay for an exchange) and their side.
    do
        local r = at(L.herd)
        local camels = g.herd[v]
        local picked = self.sel.camels
        local tappable = mine and self:marketPicked() > 0 and camels > 0
        Draw.box(bb, r.x, r.y, r.w, r.h, { fill = picked > 0 and Draw.LIGHT or Draw.WHITE, border = picked > 0 and 6 or 2, r = 8 })
        W.mark(bb, "camel", r.x + r.h * 0.55, r.y + r.h / 2, r.h * 0.78)
        local label = picked > 0 and string.format(_("Your camels %d/%d"), picked, camels)
            or string.format(camels == 1 and _("Your %d camel") or _("Your %d camels"), camels)
        Draw.text(bb, label, r.x + r.h * 1.05, r.y + r.h / 2, { size = W.fs(r.h * 0.46), bold = true, valign = "middle", maxw = r.w - r.h * 1.15 })
        if not tappable and picked == 0 then Draw.dim(bb, r.x + 2, r.y + 2, r.w - 4, r.h - 4, 0.45) end

        local t = at(L.theirs)
        Draw.box(bb, t.x, t.y, t.w, t.h, { fill = Draw.WHITE, border = 2, r = 8 })
        local theirCamels = g.herd[them]
        local info = string.format(theirCamels == 1 and _("%s: %d cards, %d camel") or _("%s: %d cards, %d camels"),
            heads[them], Core.handSize(g, them), theirCamels)
        Draw.text(bb, info, t.x + t.w / 2, t.y + t.h / 2, { size = W.fs(t.h * 0.42), align = "center", valign = "middle", maxw = t.w - 16 })
    end

    -- Clear and the big button.
    local label, live, kind = self:capsule()
    local cl = at(L.clear)
    W.button(bb, cl, _("Clear"), mine and not self:selectionEmpty(), { max = W.fs(40) })
    W.button(bb, at(L.commit), label, live, { solid = kind == "scores" or live, max = W.fs(46) })
end

function Jaipur:roundReason()
    local g = self.game
    if Core.roundWinner(g) == 0 then return _("Everything is level, so nobody takes a seal and the round is replayed.") end
    local a, b = Core.score(g, 1), Core.score(g, 2)
    if a ~= b then return nil end
    if Core.bonusTokenCount(g, 1) ~= Core.bonusTokenCount(g, 2) then return _("Level on rupees: more bonus tokens wins.") end
    if Core.goodsTokenCount(g, 1) ~= Core.goodsTokenCount(g, 2) then return _("Level on rupees and bonus tokens: more goods tokens wins.") end
    return _("Level on everything else: more camels wins.")
end

function Jaipur:paintRound(bb, x, y, w, h)
    local g = self.game
    local heads = self:heads()
    local m = math.floor(w * 0.04)
    local L = self:roundLayout(w, h)
    local s = math.min(w / 1072, h / 1190)
    local over = g.phase == Core.GAME_OVER
    local winner = Core.roundWinner(g)
    local cx = x + w / 2
    local py = y + 6 * s

    Draw.text(bb, over and _("Game over") or string.format(_("Round %d"), g.round), cx, py, { size = W.fs(62 * s), bold = true, align = "center" })
    py = py + 82 * s

    local markW = w * 0.36
    local col = (w - 2 * m - markW) / 2
    local colX = { x + m + markW + col / 2, x + m + markW + col + col / 2 }
    for seat = 1, 2 do
        Draw.text(bb, heads[seat], colX[seat], py, { size = W.fs(38 * s), bold = true, align = "center", maxw = col - 6 })
    end
    py = py + 52 * s
    Draw.rect(bb, x + m, py, w - 2 * m, 3, Draw.BLACK)
    py = py + 5

    local rows = 8
    local below = 76 * s + 90 * s + 56 * s + 64 * s + 56 * s + 16 * s
    local rowH = math.min(66 * s, (L.top - py - below) / rows)
    local camelSeat = Core.camelTokenSeat(g)
    local function row(i, art, label, a, b, subA, subB)
        local ry = py + (i - 1) * rowH
        W.mark(bb, art, x + m + rowH * 0.5, ry + rowH / 2, rowH * 0.78)
        Draw.text(bb, label, x + m + rowH * 1.1, ry + rowH / 2, { size = W.fs(rowH * 0.42), valign = "middle", maxw = markW - rowH * 1.1 })
        local vals, subs = { a, b }, { subA, subB }
        for seat = 1, 2 do
            if subs[seat] then
                Draw.text(bb, tostring(vals[seat]), colX[seat] - col * 0.12, ry + rowH / 2, { size = W.fs(rowH * 0.56), bold = true, align = "center", valign = "middle" })
                Draw.text(bb, subs[seat], colX[seat] + col * 0.22, ry + rowH / 2, { size = W.fs(rowH * 0.3), align = "left", valign = "middle", maxw = col * 0.4 })
            else
                Draw.text(bb, tostring(vals[seat]), colX[seat], ry + rowH / 2, { size = W.fs(rowH * 0.56), bold = true, align = "center", valign = "middle" })
            end
        end
        if i < rows then Draw.rect(bb, x + m, ry + rowH - 1, w - 2 * m, 1, Draw.GRAY) end
    end
    for gd = 1, Core.GOODS do
        row(gd, W.GOOD_ART[gd], W.GOOD_TITLE[gd], Core.goodsRupees(g, 1, gd), Core.goodsRupees(g, 2, gd))
    end
    local function plural(n, one, many) return string.format(n == 1 and one or many, n) end
    row(7, "bonus", _("Bonus tokens"), Core.bonusRupees(g, 1), Core.bonusRupees(g, 2),
        plural(Core.bonusTokenCount(g, 1), _("(%d token)"), _("(%d tokens)")), plural(Core.bonusTokenCount(g, 2), _("(%d token)"), _("(%d tokens)")))
    row(8, "camel", _("Camel token"), camelSeat == 1 and Core.CAMEL_TOKEN or 0, camelSeat == 2 and Core.CAMEL_TOKEN or 0,
        plural(g.herd[1], _("(%d camel)"), _("(%d camels)")), plural(g.herd[2], _("(%d camel)"), _("(%d camels)")))
    py = py + rows * rowH + 3
    Draw.rect(bb, x + m, py, w - 2 * m, 4, Draw.BLACK)
    py = py + 12 * s

    -- Totals.
    Draw.text(bb, _("Rupees"), x + m, py + 34 * s, { size = W.fs(38 * s), valign = "middle" })
    for seat = 1, 2 do
        Draw.text(bb, tostring(Core.score(g, seat)), colX[seat], py + 34 * s, { size = W.fs(72 * s), bold = true, align = "center", valign = "middle" })
    end
    py = py + 76 * s

    -- Verdict.
    local verdict
    if over then
        local win = Core.matchWinner(g)
        if self.mode == "two" then
            verdict = string.format(_("Player %d wins the game"), win)
        else
            verdict = win == 1 and _("You win the game") or _("The computer wins the game")
        end
    elseif winner == 0 then
        verdict = _("A dead heat, no seal")
    elseif self.mode == "two" then
        verdict = string.format(_("Player %d takes the seal"), winner)
    else
        verdict = winner == 1 and _("You take the seal") or _("The computer takes the seal")
    end
    local bh = 80 * s
    Draw.box(bb, x + m, py, w - 2 * m, bh, { fill = Draw.BLACK, r = bh * 0.3 })
    W.fit(bb, verdict, { x = x + m + 40 * s, y = py + 8 * s, w = w - 2 * m - 80 * s, h = bh - 16 * s }, { bold = true, color = Draw.WHITE })
    py = py + bh + 12 * s

    -- Seals.
    for seat = 1, 2 do
        for k = 1, Core.SEALS_TO_WIN do
            W.seal(bb, colX[seat] + (k - 1.5) * 56 * s, py + 22 * s, 20 * s, k <= g.seals[seat])
        end
    end
    Draw.text(bb, _("Seals"), x + m, py + 22 * s, { size = W.fs(38 * s), valign = "middle" })
    py = py + 56 * s

    local reason = self:roundReason()
    if reason then
        Draw.para(bb, reason, x + m, py, w - 2 * m, { size = W.fs(30 * s), align = "center" })
        py = py + 64 * s
    end

    -- Rounds so far.
    if #self.history > 1 then
        local parts = {}
        for i, hr in ipairs(self.history) do parts[#parts + 1] = string.format(_("Round %d: %d to %d"), i, hr[1], hr[2]) end
        Draw.para(bb, table.concat(parts, "     "), x + m, py, w - 2 * m, { size = W.fs(28 * s), align = "center" })
    end

    -- Buttons.
    if over then
        W.button(bb, { x = x + L.again.x, y = y + L.again.y, w = L.again.w, h = L.again.h }, _("Play again"), true, { solid = true })
        W.button(bb, { x = x + L.menu.x, y = y + L.menu.y, w = L.menu.w, h = L.menu.h }, _("Menu"), true)
    else
        W.button(bb, { x = x + L.next.x, y = y + L.next.y, w = L.next.w, h = L.next.h }, _("Next round"), true, { solid = true })
    end
end

-- Input ------------------------------------------------------------------------------------------------

function Jaipur:onBodyTap(lx, ly, w, h)
    if self.view == "menu" then
        local L = self:menuLayout(w, h)
        for _i, row in ipairs(L.rows) do
            if W.hit(row.rect, lx, ly) then
                if row.id == "continue" then self:continue()
                elseif row.id == "new" then self:askStart("computer")
                elseif row.id == "two" then self:askStart("two")
                elseif row.id == "level" then
                    self.level = self.level == "maharaja" and "merchant" or "maharaja"
                    return true
                elseif row.id == "rules" then self.page = 1; self:setView("rules"); self:refresh("full") end
                return false
            end
        end
        return false
    elseif self.view == "rules" then
        if lx < w * 0.22 then
            if self.page > 1 then self.page = self.page - 1 else self:goMenu() return false end
        elseif self.page < Pages.COUNT then
            self.page = self.page + 1
        else
            self:goMenu()
            return false
        end
        return true
    elseif self.view == "cover" then
        self:setView("board")
        self:refresh()
        return false
    elseif self.view == "round" then
        local L = self:roundLayout(w, h)
        if L.next and W.hit(L.next, lx, ly) then self:nextRound()
        elseif L.again and W.hit(L.again, lx, ly) then self:startMatch(self.mode)
        elseif L.menu and W.hit(L.menu, lx, ly) then self:goMenu() end
        return false
    end
    return self:tapBoard(lx, ly, w, h)
end

function Jaipur:tapBoard(lx, ly, w, h)
    local g = self.game
    local L = self:boardLayout(w, h)
    if g.phase ~= Core.PLAYING then
        if W.hit(L.commit, lx, ly) then
            self:setView("round")
            self:refresh()
        end
        return false
    end
    if self.thinking or self:computerTurn() then return false end
    if W.hit(L.commit, lx, ly) then return self:commit() end
    if W.hit(L.clear, lx, ly) then
        if self:selectionEmpty() then return false end
        self:clearSel()
        return true
    end
    for i = 1, Core.SLOTS do
        if W.hit(L.marketCards[i], lx, ly) then return self:tapMarket(i) end
    end
    for gd = 1, Core.GOODS do
        if W.hit(L.handCards[gd], lx, ly) then return self:tapHand(gd) end
    end
    if W.hit(L.herd, lx, ly) then return self:tapHerd() end
    -- A tap on nothing clears the selection: the cheapest undo there is.
    if not self:selectionEmpty() then
        self:clearSel()
        return true
    end
    return false
end

function Jaipur:onBodyHold(lx, ly, w, h)
    if self.view ~= "board" or self.game.phase ~= Core.PLAYING or self.thinking or self:computerTurn() then return false end
    local L = self:boardLayout(w, h)
    for gd = 1, Core.GOODS do
        if W.hit(L.handCards[gd], lx, ly) then return self:holdHand(gd) end
    end
    return false
end

function Jaipur:onKeyNext()
    if self.view == "rules" then
        if self.page < Pages.COUNT then self.page = self.page + 1 return true end
        self:goMenu()
        return false
    elseif self.view == "cover" then
        self:setView("board")
        self:refresh()
        return false
    elseif self.view == "round" then
        if self.game.phase == Core.ROUND_OVER then self:nextRound() end
        return false
    elseif self.view == "board" then
        if self.game.phase ~= Core.PLAYING then
            self:setView("round")
            self:refresh()
            return false
        end
        if self.thinking or self:computerTurn() then return false end
        return self:commit()
    end
    return false
end

function Jaipur:onKeyPrev()
    if self.view == "rules" then
        if self.page > 1 then self.page = self.page - 1 return true end
        return false
    elseif self.view == "board" and not self:selectionEmpty() then
        self:clearSel()
        return true
    end
    return false
end

--- The Back key leaves a game for the menu; from the menu it leaves Jaipur.
function Jaipur:onShelfClose()
    if self.view ~= "menu" and self.game ~= nil or self.view == "rules" then
        self:goMenu()
    else
        self:close()
    end
    return true
end

function Jaipur:getMenuItems()
    local items = {}
    if self.view ~= "menu" then
        table.insert(items, { text = _("Back to the menu"), callback = function() self:goMenu() end })
    end
    for _i, level in ipairs({ "merchant", "maharaja" }) do
        table.insert(items, {
            text = string.format(_("Computer: %s (%s)"), LEVEL_NAMES[level], LEVEL_NOTES[level]) .. (self.level == level and "  \u{2713}" or ""),
            callback = function() self:setLevel(level) end,
        })
    end
    table.insert(items, { text = _("Pictures: how to play"), callback = function() self.page = 1; self:setView("rules"); self:refresh("full") end })
    table.insert(items, { text = _("Reset record"), callback = function()
        self.stats = { played = 0, won = 0 }
        self:refreshBody()
    end })
    return items
end

return Jaipur
