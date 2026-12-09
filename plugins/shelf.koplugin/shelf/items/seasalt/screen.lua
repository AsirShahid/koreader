--[[--
Sea Salt & Paper screen. Port of CrossPlay's SeaSaltActivity and SeaSaltScreens, minus two-device link
play. Modes: against the computer (Beachcomber or Navigator, as the C++ brain offers) or two players on
one device with a "pass the device" cover screen between turns.

Screens: start menu (with the deck card), board (facts, deck and piles, hand and tables in three tabs, hint
and buttons), call (STOP or LAST CHANCE), round result (full breakdown per player), cover, how to play,
round history. Everything is touch; the page buttons turn pages and tabs.
]]

local Art = require("shelf/items/seasalt/art")
local Brain = require("shelf/items/seasalt/brain")
local Core = require("shelf/items/seasalt/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local Text = require("shelf/items/seasalt/text")
local _ = require("gettext")

local K, P, STEP, PHASE = Core.K, Core.P, Core.STEP, Core.PHASE
local NO_CARD = Core.NO_CARD
local ACT = Brain.ACT
local u, fs = Art.u, Art.fs
local BLACK, WHITE, GRAY, DARK = Draw.BLACK, Draw.WHITE, Draw.GRAY, Draw.DARK

local HUMAN = 0
local PILE_LETTER = { [0] = "A", "B" }

local LEVEL_NAME = {
    [Brain.BEACHCOMBER] = _("Beachcomber (easy)"),
    [Brain.NAVIGATOR] = _("Navigator (hard)"),
}

local SeaSalt = GameScreen:extend{
    item_id = "seasalt",
    title = _("Sea Salt & Paper"),
    rules = Text.RULES,
}

-- Setup, saving ---------------------------------------------------------------------------------------------

function SeaSalt:setup()
    local saved = Store.load(self.item_id) or {}
    self.mode = saved.mode == "two" and "two" or "computer"
    self.level = saved.level == Brain.BEACHCOMBER and Brain.BEACHCOMBER or Brain.NAVIGATOR
    self.stats = saved.stats or { played = 0, won = 0, lost = 0 }
    self.stats.lost = self.stats.lost or 0
    self.history = saved.history or {}
    self.seed = saved.seed or os.time()
    self.game = saved.game and Core.restore(saved.game) or nil
    self.counted = saved.counted or false
    self.round_logged = saved.round_logged or false
    self.report = saved.report or ""
    self.events = saved.events or {}
    self.actor = saved.actor or 0
    self.viewer = saved.viewer or 0
    self.in_progress = self.game ~= nil and (saved.in_progress ~= false) and self.game.phase ~= PHASE.GAME_OVER
    if not self.game then
        self.game = Core.new()
        self.game:newGame(self:nextSeed(), 0)
        self.in_progress = false
    end
    self.view = "menu"
    self.tab, self.page = 0, 0
    self.sel = {}
    self.thinking = false
    self.tutorial_page = 1
    self.status = ""
end

function SeaSalt:save()
    Store.save(self.item_id, {
        mode = self.mode, level = self.level, stats = self.stats, history = self.history, seed = self.seed,
        game = Core.serialize(self.game), counted = self.counted, round_logged = self.round_logged,
        report = self.report, events = self.events, actor = self.actor, viewer = self.viewer,
        in_progress = self.in_progress,
    })
end

function SeaSalt:nextSeed()
    self.seed = (self.seed * 1664525 + 1013904223 + math.floor(os.clock() * 1000000)) % 4294967296
    local s = self.seed
    if s % 2 == 0 then s = s + 1 end
    return s
end

-- Names, status -----------------------------------------------------------------------------------------------

function SeaSalt:name(seat)
    if self.mode == "computer" then return seat == HUMAN and _("You") or _("Computer") end
    return seat == 0 and _("Player 1") or _("Player 2")
end

--- The seat as the subject of a sentence ("You", "The computer", "Player 1").
function SeaSalt:subject(seat)
    if self.mode == "computer" then return seat == HUMAN and _("You") or _("The computer") end
    return self:name(seat)
end

--- Verb agreement: "You hold" but "The computer holds".
function SeaSalt:verb(seat, plural, singular)
    if self.mode == "computer" and seat == HUMAN then return plural end
    return singular
end

function SeaSalt:possessive(seat)
    if self.mode == "computer" then return seat == HUMAN and _("Your") or _("Computer's") end
    return seat == 0 and _("Player 1's") or _("Player 2's")
end

--- The seat whose point of view the board shows.
function SeaSalt:pov()
    if self.mode == "computer" then return HUMAN end
    return self.viewer
end

function SeaSalt:over() return self.game.phase >= PHASE.ROUND_OVER end

--- True when the person holding the device may act on the board right now.
function SeaSalt:canAct()
    local g = self.game
    if self.view ~= "board" or self.thinking or self:over() then return false end
    return g.turn == self:pov()
end

function SeaSalt:statusText()
    if self.view == "menu" or self.view == "tutorial" or self.view == "history" then return "" end
    local g = self.game
    local scores = string.format("%s %d, %s %d", self:name(0), g.score[1], self:name(1), g.score[2])
    local head = string.format(_("Round %d   %s"), g.round, scores)
    if self.view == "round" then return head end
    if self.view == "cover" then return head end
    local turn
    if self.thinking then
        turn = _("The computer is thinking\u{2026}")
    elseif g.phase == PHASE.LAST_CHANCE then
        turn = self.mode == "computer" and _("LAST CHANCE: your final turn") or _("LAST CHANCE: final turn")
    elseif self.mode == "computer" then
        turn = _("Your turn")
    else
        turn = string.format(_("%s to play"), self:name(g.turn))
    end
    return head .. "   " .. turn
end

--- Repaint, updating the status line only when it changed.
function SeaSalt:update(mode)
    local text = self:statusText()
    if text ~= self.status then
        self.status = text
        if self.title_bar then self.title_bar:setSubTitle(text, true) end
        self:refresh(mode)
    else
        self:refreshBody(mode)
    end
end

-- Events: what a turn did, told to whoever plays next -------------------------------------------------------

function SeaSalt:note(text) self.events[#self.events + 1] = text end

function SeaSalt:handover()
    local text = table.concat(self.events, " ")
    if text == "" then
        self.report = ""
    else
        self.report = self:name(self.actor) .. ": " .. text
    end
    self.events = {}
    self.actor = self.game.turn
end

-- Actions: each does one rules call, notes what happened, returns ok -----------------------------------------

function SeaSalt:actTakeDeck()
    if not self.game:takeFromDeck() then return false end
    return true
end

function SeaSalt:actTakePile(pile)
    local g = self.game
    local card = g:pileTop(pile)
    if not g:takeFromPile(pile) then return false end
    self:note(string.format(_("Took the %s from pile %s."), Core.KIND_NAME[Core.kindOf(card)], PILE_LETTER[pile]))
    return true
end

function SeaSalt:actKeep(which)
    local g = self.game
    local reject = g.drawn[(1 - which) + 1]
    if not g:keepDrawn(which) then return false end
    if g.pendingDiscard == NO_CARD and reject ~= NO_CARD then
        local pile = g.place[reject] - P.PILEA
        self:note(string.format(_("Drew two, kept one, put the %s on pile %s."), Core.KIND_NAME[Core.kindOf(reject)], PILE_LETTER[pile]))
    end
    return true
end

function SeaSalt:actDiscard(pile)
    local g = self.game
    local card = g.pendingDiscard
    if not g:discardTo(pile) then return false end
    self:note(string.format(_("Drew two, kept one, put the %s on pile %s."), Core.KIND_NAME[Core.kindOf(card)], PILE_LETTER[pile]))
    return true
end

function SeaSalt:actPair(a, b)
    local g = self.game
    local ok, info = g:playDuo(a, b)
    if not ok then return false end
    local k = info.kind
    if k == K.BOAT then
        self:note(_("Played 2 Boats (another turn)."))
    elseif k == K.FISH then
        self:note(_("Played 2 Fish (drew a card)."))
    elseif k == K.CRAB then
        self:note(_("Played 2 Crabs (digging through a pile)."))
    else
        if info.stolen then
            self:note(_("Played Swimmer and Shark (stole a card from the other hand)."))
        else
            self:note(_("Played Swimmer and Shark (nothing to steal)."))
        end
    end
    return true
end

function SeaSalt:actDigPile(pile) return self.game:chooseCrabPile(pile) end

function SeaSalt:actDigCard(card)
    local pile = self.game.crabPile
    if not self.game:takeCrabCard(card) then return false end
    self:note(string.format(_("Took a card from pile %s."), PILE_LETTER[pile]))
    return true
end

function SeaSalt:actEndTurn() return self.game:endTurn() end

function SeaSalt:actCall(lastChance)
    if not self.game:endRound(lastChance) then return false end
    if lastChance then
        self:note(_("Bet LAST CHANCE: one more turn for the other player."))
    else
        self:note(_("Called STOP."))
    end
    return true
end

-- Finding the two cards for a pair of a kind (swimmer means swimmer + shark).
local function findPair(g, seat, kind)
    local ka, kb = kind, kind == K.SWIMMER and K.SHARK or kind
    local a, b = NO_CARD, NO_CARD
    for c = 0, 57 do
        if g.place[c] == Core.handOf(seat) then
            local k = Core.kindOf(c)
            if k == ka and a == NO_CARD then
                a = c
            elseif k == kb and b == NO_CARD and c ~= a then
                b = c
            end
        end
    end
    return a, b
end

function SeaSalt:applyDecision(d)
    if d.act == ACT.TAKE_DECK then return self:actTakeDeck()
    elseif d.act == ACT.TAKE_PILE then return self:actTakePile(d.a)
    elseif d.act == ACT.KEEP then return self:actKeep(d.a)
    elseif d.act == ACT.DISCARD_TO then return self:actDiscard(d.a)
    elseif d.act == ACT.LAY_DUO then
        local a, b = findPair(self.game, self.game.turn, d.kind)
        if a == NO_CARD or b == NO_CARD then return false end
        return self:actPair(a, b)
    elseif d.act == ACT.END_TURN then return self:actEndTurn()
    elseif d.act == ACT.STOP then return self:actCall(false)
    elseif d.act == ACT.LAST_CHANCE then return self:actCall(true)
    elseif d.act == ACT.DIG_PILE then return self:actDigPile(d.a)
    elseif d.act == ACT.DIG_CARD then return self:actDigCard(d.a)
    end
    return false
end

-- Flow ----------------------------------------------------------------------------------------------------------

function SeaSalt:afterAction()
    local g = self.game
    self.sel = {}
    if self:over() then
        self:roundEnded()
        return
    end
    if g.turn ~= self.actor then self:handover() end
    local st = g.step
    if st == STEP.CHOOSE_KEEP or st == STEP.CHOOSE_PILE or st == STEP.CRAB_PICK then self.tab = 0 end
    if st ~= self.last_step then self.page = 0 end
    self.last_step = st
    if self.mode == "computer" then
        self.view = "board"
        if g.turn ~= HUMAN then
            self:startComputer()
            return
        end
    elseif g.turn ~= self.viewer then
        self.view = "cover"
        self.cover_seat = g.turn
        self.tab, self.page = 0, 0
        self:update("ui")
        return
    else
        self.view = "board"
    end
    self:update()
end

function SeaSalt:startComputer()
    self.view = "board"
    self.thinking = true
    self:update()
    self:later(0.1, function() self:computerTurn() end)
end

--- The computer plays its whole turn (a LAST CHANCE final turn, boat extra turns and all).
function SeaSalt:computerTurn()
    local g = self.game
    local me = 1 - HUMAN
    if self.mode ~= "computer" or self:over() or g.turn ~= me then
        self.thinking = false
        return
    end
    local t0 = os.clock()
    local guard = 0
    while not self:over() and g.turn == me and guard < 200 do
        guard = guard + 1
        local d = Brain.decide(Core.observe(g, me), self.level)
        if not self:applyDecision(d) then
            require("logger").err("seasalt: the computer chose a move the rules refused", d.act)
            break
        end
    end
    self.last_cpu = os.clock() - t0
    self.thinking = false
    if g.turn == me and not self:over() then
        -- Defensive: never leave the game stuck on the computer's turn.
        g:endTurn()
    end
    self:afterAction()
end

function SeaSalt:logRound()
    local g = self.game
    local entry = { round = g.round, totals = { g.score[1], g.score[2] } }
    if g:matchWinner() >= 0 and (g:mermaidsHeld(0) == 4 or g:mermaidsHeld(1) == 4) then
        entry.how = "mermaids"
        entry.ender = g:mermaidsHeld(0) == 4 and 0 or 1
        entry.banked = { 0, 0 }
    elseif g.ender == Core.NO_SEAT then
        entry.how = "deck"
        entry.banked = { 0, 0 }
    else
        entry.how = g.betWasLastChance == 1 and "bet" or "stop"
        entry.ender = g.ender
        entry.won = g:betWon()
        local a, b = g:roundDetail(0), g:roundDetail(1)
        entry.banked = { a.banked, b.banked }
    end
    self.history[#self.history + 1] = entry
end

function SeaSalt:roundEnded()
    local g = self.game
    if not self.round_logged then
        self:logRound()
        self.round_logged = true
    end
    if g.phase == PHASE.GAME_OVER and not self.counted then
        self.counted = true
        if self.mode == "computer" then
            self.stats.played = self.stats.played + 1
            if g:matchWinner() == HUMAN then self.stats.won = self.stats.won + 1 else self.stats.lost = self.stats.lost + 1 end
        end
    end
    self.in_progress = g.phase ~= PHASE.GAME_OVER
    self.events = {}
    self.report = ""
    self.view = "round"
    self.thinking = false
    self:update("full")
end

function SeaSalt:newGame(mode)
    self.mode = mode or self.mode
    self.game = Core.new()
    self.game:newGame(self:nextSeed(), 0)
    self.history = {}
    self.counted = false
    self.round_logged = false
    self.events, self.report = {}, ""
    self.actor, self.viewer = 0, 0
    self.sel = {}
    self.tab, self.page = 0, 0
    self.last_step = nil
    self.in_progress = true
    self.thinking = false
    self:beginTurn()
end

--- Shows the right screen for the game's current state (after a new round, new game, or Continue).
function SeaSalt:beginTurn()
    local g = self.game
    self.actor = g.turn
    if self:over() then
        self.view = "round"
    elseif self.mode == "computer" then
        self.view = "board"
        if g.turn ~= HUMAN then
            self.status = ""
            self:startComputer()
            return
        end
    else
        self.view = "cover"
        self.cover_seat = g.turn
    end
    self.status = ""
    self:update("full")
end

function SeaSalt:nextRound()
    local g = self.game
    g:nextRound(self:nextSeed())
    self.round_logged = false
    self.events, self.report = {}, ""
    self.sel = {}
    self.tab, self.page = 0, 0
    self.last_step = nil
    self:beginTurn()
end

function SeaSalt:goMenu()
    self.view = "menu"
    self.thinking = false
    self.status = ""
    if self.title_bar then self.title_bar:setSubTitle("", true) end
    self:refresh("full")
end

function SeaSalt:resume()
    if not self.in_progress then return end
    local g = self.game
    self.sel = {}
    self.last_step = g.step
    if self:over() then
        self.view = "round"
    elseif self.mode == "computer" then
        self.view = "board"
        if g.turn ~= HUMAN then
            self.status = ""
            self:startComputer()
            return
        end
    else
        self.view = "cover"
        self.cover_seat = g.turn
    end
    self.status = ""
    self:update("full")
end

function SeaSalt:openHistory()
    if self.view ~= "history" then self.history_from = self.view end
    self.view = "history"
    self:update("full")
end

-- Hit areas -----------------------------------------------------------------------------------------------------

function SeaSalt:hit(x, y, w, h, fn, label)
    self.hits[#self.hits + 1] = { x = x, y = y, w = w, h = h, fn = fn, label = label }
end

function SeaSalt:onBodyTap(lx, ly)
    local ax, ay = lx + (self.ox or 0), ly + (self.oy or 0)
    for i = #(self.hits or {}), 1, -1 do
        local h = self.hits[i]
        if ax >= h.x and ax < h.x + h.w and ay >= h.y and ay < h.y + h.h then
            local ok, res = pcall(h.fn)
            if not ok then require("logger").err("seasalt: tap failed", res) end
            return res == true
        end
    end
    return false
end

-- Painting ------------------------------------------------------------------------------------------------------

function SeaSalt:paintBody(bb, x, y, w, h)
    self.hits = {}
    self.ox, self.oy = x, y
    self.bw, self.bh = w, h
    local v = self.view
    if v == "menu" then self:paintMenu(bb, x, y, w, h)
    elseif v == "board" then self:paintBoard(bb, x, y, w, h)
    elseif v == "call" then self:paintCall(bb, x, y, w, h)
    elseif v == "round" then self:paintRound(bb, x, y, w, h)
    elseif v == "cover" then self:paintCover(bb, x, y, w, h)
    elseif v == "tutorial" then self:paintTutorial(bb, x, y, w, h)
    elseif v == "history" then self:paintHistory(bb, x, y, w, h)
    end
end

--- A list button: draws it and registers the tap.
function SeaSalt:button(bb, x, y, w, h, text, opts, fn)
    Art.button(bb, x, y, w, h, text, opts)
    if (not opts or opts.enabled ~= false) and fn then self:hit(x, y, w, h, fn, text) end
end

-- Start menu ------------------------------------------------------------------------------------------------------

function SeaSalt:paintMenu(bb, x, y, w, h)
    local pad = u(18)
    local cy = y + u(10)
    local s = self.stats
    Art.label(bb, string.format(_("Against the computer: %d played, %d won"), s.played, s.won), x + pad, cy, w - 2 * pad, u(46), { px = 34, align = "center" })
    cy = cy + u(56)
    Draw.rect(bb, x + pad, cy, w - 2 * pad, u(3), BLACK)
    cy = cy + u(14)

    local bh, gap = u(98), u(12)
    local g = self.game
    if self.in_progress then
        local detail = string.format(_("Round %d, %d - %d"), g.round, g.score[1], g.score[2])
        local who = self.mode == "two" and _("two players") or _("computer")
        self:button(bb, x + pad, cy, w - 2 * pad, bh, string.format(_("Continue (%s, %s)"), detail, who), { px = 40 }, function()
            self:resume()
        end)
        cy = cy + bh + gap
    end
    self:button(bb, x + pad, cy, w - 2 * pad, bh, _("New game against the computer"), { filled = not self.in_progress, px = 40 }, function()
        self:newGame("computer")
    end)
    cy = cy + bh + gap
    self:button(bb, x + pad, cy, w - 2 * pad, bh, _("New game for two players"), { filled = false, px = 40 }, function()
        self:newGame("two")
    end)
    cy = cy + bh + gap
    self:button(bb, x + pad, cy, w - 2 * pad, bh, string.format(_("Computer: %s"), LEVEL_NAME[self.level]), { filled = false, px = 40 }, function()
        self.level = self.level == Brain.NAVIGATOR and Brain.BEACHCOMBER or Brain.NAVIGATOR
        return true
    end)
    cy = cy + bh + gap
    local half = (w - 2 * pad - gap) / 2
    self:button(bb, x + pad, cy, half, bh, _("How to play"), { filled = false, px = 40 }, function()
        self.view = "tutorial"
        self.tutorial_page = 1
        self:update("full")
    end)
    self:button(bb, x + pad + half + gap, cy, half, bh, _("Round history"), { filled = false, px = 40, enabled = #self.history > 0 }, function()
        self:openHistory()
    end)
    cy = cy + bh + gap * 2

    -- The deck: every face and how many of it there are (the box's distribution card).
    Art.label(bb, _("The deck: 58 cards"), x + pad, cy, w - 2 * pad, u(44), { px = 36, bold = true })
    cy = cy + u(50)
    local rows = 7
    local avail = y + h - cy - u(8)
    local rh = math.min(u(62), math.floor(avail / rows))
    local colw = (w - 2 * pad) / 2
    for kind = 0, 13 do
        local col = math.floor(kind / rows)
        local row = kind % rows
        local rx = x + pad + col * colw + (col == 1 and u(10) or 0)
        local ry = cy + row * rh
        local isz = math.min(rh - u(6), u(54))
        Art.drawIcon(bb, kind, rx, ry + (rh - isz) / 2, isz)
        Art.label(bb, Core.KIND_NAME[kind], rx + isz + u(14), ry, colw - isz - u(130), rh, { px = 34 })
        Art.label(bb, "x" .. Core.KIND_SUPPLY[kind], rx + colw - u(110), ry, u(90), rh, { px = 34, bold = true, align = "right" })
    end
end

-- Board -------------------------------------------------------------------------------------------------------------

function SeaSalt:boardLayout(w, h)
    local pad, gap = u(14), u(10)
    local L = { pad = pad, gap = gap }
    local y = u(8)
    L.facts = { pad, y, w - 2 * pad, u(76) }
    y = y + u(76) + gap
    L.piles = { pad, y, w - 2 * pad, u(176) }
    y = y + u(176) + gap
    L.tabs = { pad, y, w - 2 * pad, u(76) }
    y = y + u(76) + gap
    local by = h - u(8)
    L.buttons = { pad, by - u(104), w - 2 * pad, u(104) }
    by = by - u(104) - gap
    L.hint = { pad, by - u(150), w - 2 * pad, u(150) }
    by = by - u(150) - gap
    L.grid = { pad, y, w - 2 * pad, by - y }
    return L
end

--- What the hint box says right now.
function SeaSalt:hintText()
    local g = self.game
    local me = self:pov()
    if self.thinking then return _("The computer is taking its turn.") end
    if g.turn ~= me then return self.report ~= "" and self.report or "" end
    local st = g.step
    if st == STEP.TAKE then
        if not g:canTake() then return _("There is nothing left to take. End your turn.") end
        local base = g.phase == PHASE.LAST_CHANCE and _("LAST CHANCE: this is your final turn. ") or ""
        if self.report ~= "" then return base .. self.report end
        return base .. _("Take a card: tap the deck (draw two, keep one) or the top of a pile.")
    elseif st == STEP.CHOOSE_KEEP then
        return _("Tap the card you keep. The other goes face up on a pile.")
    elseif st == STEP.CHOOSE_PILE then
        local card = g.pendingDiscard
        return string.format(_("The %s goes face up. Tap a pile to put it on."), card ~= NO_CARD and Core.KIND_NAME[Core.kindOf(card)] or _("card"))
    elseif st == STEP.CRAB_PILE then
        return _("Your crabs dig. Tap a pile to search it.")
    elseif st == STEP.CRAB_PICK then
        return _("Take any one card from this pile.")
    end
    -- Play
    if self.tab == 1 then return _("Pairs laid here already did their work. Their points count either way.") end
    if self.tab == 2 then return _("Pairs they have laid. Only pairs are ever laid down, so their other cards stay hidden.") end
    local sel = self.sel
    if #sel == 2 then
        if Core.isPair(sel[1], sel[2]) then
            local k = Core.kindOf(sel[1])
            return Text.PAIR_HINT[k <= 4 and k or 0]
        end
        return _("These two do not pair. A pair is two crabs, boats or fish, or a swimmer and a shark.")
    elseif #sel == 1 then
        return Text.KIND_HINT[Core.kindOf(sel[1])]
    end
    local pairs_ = {}
    for _i, k in ipairs({ K.BOAT, K.FISH, K.CRAB }) do
        if g:playablePairs(me, k) > 0 then pairs_[#pairs_ + 1] = Core.KIND_NAME_PLURAL[k] end
    end
    if g:playablePairs(me, K.SWIMMER) > 0 then pairs_[#pairs_ + 1] = _("Swimmer + Shark") end
    if #pairs_ > 0 then
        return string.format(_("You can play a pair: %s. Tap two matching cards."), table.concat(pairs_, ", "))
    end
    if self.report ~= "" then return self.report end
    return _("Tap a card to see what it does. End your turn when you are done.")
end

--- The primary button: label, whether it is live, and what it does.
function SeaSalt:primary()
    local g = self.game
    if not self:canAct() then
        return self.thinking and _("Computer's turn") or _("Wait"), false, nil
    end
    local st = g.step
    if st == STEP.TAKE then
        if not g:canTake() then
            return _("End turn"), true, function() if self:actEndTurn() then self:afterAction() end end
        end
        return _("Take a card"), false, nil
    elseif st == STEP.CHOOSE_KEEP then return _("Keep one: tap it"), false, nil
    elseif st == STEP.CHOOSE_PILE then return _("Tap a pile"), false, nil
    elseif st == STEP.CRAB_PILE then return _("Tap a pile to dig"), false, nil
    elseif st == STEP.CRAB_PICK then return _("Tap a card to take"), false, nil
    end
    local sel = self.sel
    if #sel == 2 and Core.isPair(sel[1], sel[2]) then
        return _("Play the pair"), true, function()
            if self:actPair(sel[1], sel[2]) then self:afterAction() end
        end
    end
    local label = g.extraTurns > 0 and _("End turn (go again)") or _("End turn")
    return label, true, function()
        if self:actEndTurn() then self:afterAction() end
    end
end

function SeaSalt:cardsFor(where)
    local list = self.game:cardsAt(where)
    return list
end

function SeaSalt:paintBoard(bb, x, y, w, h)
    local g = self.game
    local me = self:pov()
    local op = 1 - me
    local L = self:boardLayout(w, h)
    local act = self:canAct()
    local step = g.step

    -- facts strip
    local fx, fy, fw, fh = x + L.facts[1], y + L.facts[2], L.facts[3], L.facts[4]
    Draw.frame(bb, fx, fy, fw, fh, u(2), BLACK, u(8))
    local cell = fw / 4
    local facts = {
        { _("Their hand"), g:handSize(op) },
        { _("Their table"), g:tableSize(op) },
        { _("Your table"), g:tableSize(me) },
    }
    for i, f in ipairs(facts) do
        local cx = fx + (i - 1) * cell
        if i > 1 then Draw.rect(bb, cx, fy + u(8), u(2), fh - u(16), GRAY) end
        Art.label(bb, f[1], cx + u(10), fy, cell - u(60), fh, { px = 30 })
        Art.label(bb, tostring(f[2]), cx + cell - u(56), fy, u(46), fh, { px = 46, bold = true, align = "right" })
    end
    do
        local cx = fx + 3 * cell
        Draw.rect(bb, cx, fy + u(8), u(2), fh - u(16), GRAY)
        local colour, count = g:bestColour(me)
        Art.label(bb, _("Best"), cx + u(10), fy, u(80), fh, { px = 30 })
        if colour then Art.mark(bb, colour, cx + u(122), fy + fh / 2, u(30)) end
        Art.label(bb, tostring(count), cx + cell - u(56), fy, u(46), fh, { px = 46, bold = true, align = "right" })
    end

    -- deck and piles
    local px_, py_, pw_, ph_ = x + L.piles[1], y + L.piles[2], L.piles[3], L.piles[4]
    local tw = (pw_ - 2 * L.gap) / 3
    local takeNow = act and step == STEP.TAKE
    local placeNow = act and step == STEP.CHOOSE_PILE
    local digNow = act and step == STEP.CRAB_PILE
    Art.deck(bb, px_, py_, tw, ph_, g:deckRemaining(), { highlight = takeNow and g:deckRemaining() > 0 })
    if act then
        self:hit(px_, py_, tw, ph_, function()
            if step == STEP.TAKE and self:actTakeDeck() then self:afterAction() end
        end, "deck")
    end
    for p = 0, 1 do
        local tx = px_ + (p + 1) * (tw + L.gap)
        local top = g:pileTop(p)
        local size = g:pileSize(p)
        local live = (takeNow and size > 0) or placeNow or (digNow and size > 0) or (act and step == STEP.CRAB_PICK and g.crabPile == p)
        Art.pile(bb, tx, py_, tw, ph_, string.format(_("Pile %s"), PILE_LETTER[p]), top ~= NO_CARD and top or nil, size, { highlight = live })
        if act then
            self:hit(tx, py_, tw, ph_, function()
                local ok
                if step == STEP.TAKE then ok = self:actTakePile(p)
                elseif step == STEP.CHOOSE_PILE then ok = self:actDiscard(p)
                elseif step == STEP.CRAB_PILE then
                    ok = self:actDigPile(p)
                    if ok then self.page = 0; self.last_step = g.step; self:update(); return false end
                end
                if ok then self:afterAction() end
            end, "pile" .. p)
        end
    end

    -- tabs
    local tx0, ty0, tw0, th0 = x + L.tabs[1], y + L.tabs[2], L.tabs[3], L.tabs[4]
    local handLabel = string.format(_("Hand %d"), g:handSize(me))
    if act then
        if step == STEP.CHOOSE_KEEP then handLabel = _("Keep one")
        elseif step == STEP.CHOOSE_PILE then handLabel = _("Place it")
        elseif step == STEP.CRAB_PICK then handLabel = _("Take one") end
    end
    local labels = { handLabel, string.format(_("Yours %d"), g:tableSize(me)), string.format(_("Theirs %d"), g:tableSize(op)) }
    local segw = tw0 / 3
    Draw.frame(bb, tx0, ty0, tw0, th0, u(3), BLACK, u(8))
    for i = 0, 2 do
        local sx = tx0 + i * segw
        local active = self.tab == i
        if active then
            Draw.rect(bb, sx + u(3), ty0 + u(3), segw - u(6), th0 - u(6), BLACK)
        elseif i > 0 then
            Draw.rect(bb, sx, ty0 + u(6), u(2), th0 - u(12), GRAY)
        end
        Art.label(bb, labels[i + 1], sx + u(8), ty0, segw - u(16), th0, { px = 36, bold = active, align = "center", color = active and WHITE or BLACK })
        self:hit(sx, ty0, segw, th0, function()
            if self.tab ~= i then self.tab = i; self.page = 0; self.sel = {}; return true end
        end, "tab" .. i)
    end

    self:paintGrid(bb, x + L.grid[1], y + L.grid[2], L.grid[3], L.grid[4], me, act)

    -- hint
    local hx, hy, hw, hh = x + L.hint[1], y + L.hint[2], L.hint[3], L.hint[4]
    Draw.frame(bb, hx, hy, hw, hh, u(2), BLACK, u(8))
    Draw.para(bb, self:hintText(), hx + u(14), hy + u(8), hw - u(28), { size = fs(34), maxh = hh - u(14) })

    -- buttons
    local bx, by_, bw, bh = x + L.buttons[1], y + L.buttons[2], L.buttons[3], L.buttons[4]
    local label, live, fn = self:primary()
    local callw = u(330)
    Art.button(bb, bx, by_, bw - callw - L.gap, bh, label, { enabled = live, px = 44 })
    if live and fn then
        self:hit(bx, by_, bw - callw - L.gap, bh, function() fn(); return false end, "primary")
    end
    local pts = g:cardPoints(me)
    local canCall = act and step == STEP.PLAY and g.phase == PHASE.PLAYING and g:mayEndRound(me)
    Art.button(bb, bx + bw - callw, by_, callw, bh, canCall and string.format(_("%d pts: call it"), pts) or string.format(_("%d points"), pts),
        { enabled = canCall, filled = false, px = 38 })
    if canCall then
        self:hit(bx + bw - callw, by_, callw, bh, function()
            self.view = "call"
            self:update("ui")
            return false
        end, "call")
    end
end

--- The card grid: the decision cards (if any) in a top row, then the cards of the current tab.
function SeaSalt:paintGrid(bb, x, y, w, h, me, act)
    local g = self.game
    local step = g.step
    local decision, role = {}, nil
    local items = {}
    local owner = me
    local tab = self.tab
    if tab == 0 then
        if act and step == STEP.CHOOSE_KEEP then
            for i = 1, 2 do if g.drawn[i] ~= NO_CARD then decision[#decision + 1] = g.drawn[i] end end
            role = "keep"
        elseif act and step == STEP.CHOOSE_PILE and g.pendingDiscard ~= NO_CARD then
            decision = { g.pendingDiscard }
            role = "place"
        end
        if act and step == STEP.CRAB_PICK then
            items = g:pileCards(g.crabPile)
            table.sort(items)
            role = "dig"
        else
            items = g:cardsAt(Core.handOf(me))
        end
    elseif tab == 1 then
        items = g:cardsAt(Core.tableOf(me))
    else
        items = g:cardsAt(Core.tableOf(1 - me))
        owner = 1 - me
    end

    local cols, rowsMax, gap = 4, 3, u(10)
    local hasDec = #decision > 0
    local capacity = (hasDec and rowsMax - 1 or rowsMax) * cols
    local pages = math.max(1, math.ceil(#items / capacity))
    if self.page >= pages then self.page = pages - 1 end
    if self.page < 0 then self.page = 0 end
    local first = self.page * capacity
    local shown = {}
    for i = first + 1, math.min(#items, first + capacity) do shown[#shown + 1] = items[i] end
    local itemRows = math.ceil(#shown / cols)
    local R = (hasDec and 1 or 0) + math.max(itemRows, hasDec and 0 or 1)
    local pagerH = pages > 1 and u(52) or 0
    local capH = (hasDec and #shown > 0) and u(46) or 0
    local ch = math.min(math.floor((h - pagerH - capH - (R - 1) * gap) / R), u(330))
    local cw = math.floor((w - (cols - 1) * gap) / cols)

    local function pos(index, row0) -- index 0-based within a row-major list starting at row row0
        local col = index % cols
        local row = row0 + math.floor(index / cols)
        return x + col * (cw + gap), y + row * (ch + gap) + (row >= 1 and capH or 0)
    end

    local rowStart = 0
    if hasDec then
        for i, card in ipairs(decision) do
            local cx, cy = pos(i - 1, 0)
            Art.tile(bb, cx, cy, cw, ch, card, { pts = g:groupPoints(card, me), heavy = true })
            if role == "keep" then
                self:hit(cx, cy, cw, ch, function()
                    if self:actKeep(i - 1) then self:afterAction() end
                end, "card" .. card)
            end
        end
        local lx = x + #decision * (cw + gap)
        local label = role == "keep" and _("Keep one") or _("Place it on a pile")
        Draw.para(bb, label, lx + u(6), y + u(8), x + w - lx - u(6), { size = fs(42), bold = true, maxh = ch - u(10) })
        rowStart = 1
    end

    if capH > 0 then
        Art.label(bb, _("Your hand"), x + u(4), y + ch + gap, w, capH, { px = 30, bold = true })
    end
    if #shown == 0 and not hasDec then
        local msg = tab == 0 and _("Your hand is empty.") or (tab == 1 and _("You have not played any pairs.") or _("They have not played any pairs."))
        Art.label(bb, msg, x, y + u(20), w, u(60), { px = 40, align = "center" })
    end

    for i, card in ipairs(shown) do
        local cx, cy = pos(i - 1, rowStart)
        local selected = false
        for _j, s in ipairs(self.sel) do if s == card then selected = true end end
        local seatFor = tab == 2 and owner or me
        Art.tile(bb, cx, cy, cw, ch, card, { pts = g:groupPoints(card, seatFor), selected = selected })
        if act and tab == 0 then
            if role == "dig" then
                self:hit(cx, cy, cw, ch, function()
                    if self:actDigCard(card) then self:afterAction() end
                end, "card" .. card)
            elseif step == STEP.PLAY then
                self:hit(cx, cy, cw, ch, function() self:toggleSelect(card); return true end, "card" .. card)
            end
        end
    end

    if pages > 1 then
        local py = y + h - pagerH + u(4)
        local bw = u(110)
        Art.button(bb, x, py, bw, pagerH - u(6), "<", { enabled = self.page > 0, filled = false, px = 36 })
        Art.button(bb, x + w - bw, py, bw, pagerH - u(6), ">", { enabled = self.page < pages - 1, filled = false, px = 36 })
        Art.label(bb, string.format(_("Page %d of %d"), self.page + 1, pages), x + bw, py, w - 2 * bw, pagerH - u(6), { px = 30, align = "center" })
        self:hit(x, py, bw, pagerH, function() if self.page > 0 then self.page = self.page - 1; return true end end)
        self:hit(x + w - bw, py, bw, pagerH, function() if self.page < pages - 1 then self.page = self.page + 1; return true end end)
    end
    self.grid_pages = pages
end

--- Tap in the hand: select up to two cards; a third replaces the older pick; tap again to unselect.
function SeaSalt:toggleSelect(card)
    local sel = self.sel
    if sel[1] == card then
        sel[1], sel[2] = sel[2], nil
    elseif sel[2] == card then
        sel[2] = nil
    elseif sel[1] == nil then
        sel[1] = card
    elseif sel[2] == nil then
        sel[2] = card
    else
        sel[1], sel[2] = sel[2], card
    end
end

-- Call: STOP or LAST CHANCE ------------------------------------------------------------------------------------------

function SeaSalt:paintCall(bb, x, y, w, h)
    local g = self.game
    local me = self:pov()
    local pad = u(20)
    Art.label(bb, string.format(_("Your cards are worth %d points"), g:cardPoints(me)), x + pad, y + u(14), w - 2 * pad, u(60), { px = 42, bold = true, align = "center" })
    local boxh = math.floor((h - u(250)) / 2)
    local function choice(by, word, l1, l2, lastChance)
        Draw.box(bb, x + pad, by, w - 2 * pad, boxh, { fill = WHITE, border = u(4), r = u(14) })
        Art.label(bb, word, x + pad, by + u(18), w - 2 * pad, u(80), { px = 64, bold = true, align = "center" })
        Draw.para(bb, l1, x + pad + u(24), by + u(120), w - 2 * pad - u(48), { size = fs(38), align = "center", maxh = boxh - u(130) })
        self:hit(x + pad, by, w - 2 * pad, boxh, function()
            if self:actCall(lastChance) then self:afterAction() end
            return false
        end, word)
    end
    choice(y + u(90), _("STOP"),
        _("Everybody banks the points on their cards. Safe. No colour bonus is paid to anyone."), nil, false)
    choice(y + u(90) + boxh + u(20), _("LAST CHANCE"),
        _("A bet that you hold the most. They take one more turn. Win (a tie counts): you bank your cards plus your colour bonus and they bank only their bonus. Lose: you bank only your bonus and they bank their cards."), nil, true)
    self:button(bb, x + pad, y + h - u(110), w - 2 * pad, u(96), _("Keep playing"), { filled = false, px = 42 }, function()
        self.view = "board"
        self:update("ui")
        return false
    end)
end

-- Round result ---------------------------------------------------------------------------------------------------------

function SeaSalt:partLabel(row)
    local n = Core.KIND_NAME_PLURAL
    local k = row.kind
    if row.what == "pair" then
        local pairs_ = math.floor(row.count / 2)
        return string.format(pairs_ == 1 and _("%s x%d (1 pair)") or _("%s x%d (%d pairs)"), n[k], row.count, pairs_), true
    elseif row.what == "combo" then
        return string.format(_("Swimmer x%d, Shark x%d"), row.count, row.count2)
    elseif row.what == "set" then
        return string.format("%s x%d", n[k], row.count)
    elseif row.what == "colours" then
        return string.format(_("Mermaid x%d (colours)"), row.count)
    end
    return string.format("%s (%s)", n[k], row.what == "per boat" and _("per boat") or row.what == "per fish" and _("per fish")
        or row.what == "per gull" and _("per gull") or _("per sailor"))
end

function SeaSalt:headline()
    local g = self.game
    local w4 = g:mermaidsHeld(0) == 4 and 0 or (g:mermaidsHeld(1) == 4 and 1 or nil)
    if w4 ~= nil then
        return string.format(self:verb(w4, _("%s hold all four mermaids and win the game!"), _("%s holds all four mermaids and wins the game!")), self:subject(w4))
    end
    if g.ender == Core.NO_SEAT then return _("The deck ran out. Nobody scores.") end
    if g.betWasLastChance == 0 then return string.format(_("%s called STOP."), self:subject(g.ender)) end
    local who = g.ender == HUMAN and self.mode == "computer" and _("Your") or (self.mode == "computer" and _("The computer's") or self:possessive(g.ender))
    return string.format(g:betWon() and _("%s LAST CHANCE bet came off.") or _("%s LAST CHANCE bet failed."), who)
end

function SeaSalt:paintRound(bb, x, y, w, h)
    local g = self.game
    local pad = u(14)
    local gameOver = g.phase == PHASE.GAME_OVER
    local mermaid = g:mermaidsHeld(0) == 4 or g:mermaidsHeld(1) == 4
    local cy = y + u(8)

    local head = self:headline()
    local hh = Draw.para(bb, head, x + pad, cy, w - 2 * pad, { size = fs(40), bold = true, align = "center", maxh = u(112) })
    cy = cy + math.max(u(56), math.min(hh, u(112))) + u(8)

    local scored = true
    if scored then
        local colw = (w - 2 * pad - u(16)) / 2
        local rowh = u(58)
        -- how many rows the busiest side needs
        local maxrows = 0
        for s = 0, 1 do maxrows = math.max(maxrows, #g:parts(s)) end
        local footer = u(330)
        local avail = y + h - cy - footer - u(120) - u(20)
        rowh = math.max(u(34), math.min(rowh, math.floor((avail - u(60)) / math.max(1, maxrows))))
        for s = 0, 1 do
            local cx = x + pad + s * (colw + u(16))
            local d = g:roundDetail(s)
            if mermaid then d.paidCards, d.paidBonus, d.banked = false, false, 0 end
            Draw.box(bb, cx, cy, colw, u(52), { fill = BLACK, r = u(8) })
            Art.label(bb, self:name(s), cx + u(12), cy, colw - u(24), u(52), { px = 38, bold = true, color = WHITE })
            local ry = cy + u(58)
            for _i, row in ipairs(g:parts(s)) do
                local isz = math.min(rowh - u(4), u(44))
                Art.drawIcon(bb, row.kind, cx + u(4), ry + (rowh - isz) / 2, isz)
                Art.label(bb, (self:partLabel(row)), cx + isz + u(12), ry, colw - isz - u(80), rowh, { px = 32 })
                Art.label(bb, tostring(row.points), cx + colw - u(64), ry, u(56), rowh, { px = 36, bold = true, align = "right" })
                ry = ry + rowh
            end
            if #g:parts(s) == 0 then
                Art.label(bb, _("No scoring cards"), cx + u(8), ry, colw - u(16), rowh, { px = 30, color = DARK })
            end
            self["row_end_" .. s] = ry
            -- totals block at a common height
            local ty = cy + u(58) + maxrows * rowh + u(10)
            if #g:parts(s) == 0 then ty = math.max(ty, ry + rowh) end
            Draw.rect(bb, cx, ty, colw, u(3), BLACK)
            ty = ty + u(8)
            local lineh = u(54)
            local function line(label, value, paid, extra)
                Art.label(bb, paid and label or (label .. " " .. _("(not paid)")), cx + u(6), ty, colw - u(100), lineh, { px = 32, color = paid and BLACK or DARK })
                local txt = tostring(value)
                Art.label(bb, txt, cx + colw - u(120), ty, u(110), lineh, { px = 36, bold = paid, align = "right", color = paid and BLACK or DARK })
                ty = ty + lineh
            end
            if mermaid then
                line(_("Card points"), d.cards, false)
                Art.label(bb, _("Not scored: the game ended on the spot."), cx + u(6), ty, colw - u(12), u(80), { px = 30 })
                self.round_bottom = ty + u(80)
            else
                line(_("Card points"), d.cards, d.paidCards)
                local bcol = g:bestColour(s)
                line(_("Colour bonus"), d.bonus, d.paidBonus)
                if bcol then Art.mark(bb, bcol, cx + colw - u(150), ty - lineh / 2, u(22)) end
                Draw.rect(bb, cx, ty + u(4), colw, u(2), GRAY)
                ty = ty + u(10)
                Art.label(bb, _("Banked"), cx + u(6), ty, colw - u(130), u(56), { px = 38, bold = true })
                Art.label(bb, tostring(d.banked), cx + colw - u(120), ty, u(110), u(56), { px = 50, bold = true, align = "right" })
                self.round_bottom = ty + u(56)
            end
        end
        cy = self.round_bottom + u(30)
    else
        cy = cy + u(30)
    end

    -- running totals
    local line = string.format(_("%s %d     %s %d"), self:name(0), g.score[1], self:name(1), g.score[2])
    Art.label(bb, line, x + pad, cy, w - 2 * pad, u(70), { px = 56, bold = true, align = "center" })
    cy = cy + u(72)
    local sub
    if gameOver then
        local win = g:matchWinner()
        if mermaid then
            sub = string.format(_("%s wins with four mermaids."), self:name(win))
        else
            sub = string.format(_("%s wins the game (first to %d)."), self:name(win), Core.TARGET_SCORE)
        end
        if self.mode == "computer" then
            sub = win == HUMAN and _("You win the game!") or _("The computer wins the game.")
        end
    else
        sub = string.format(_("First to %d points wins."), Core.TARGET_SCORE)
    end
    Art.label(bb, sub, x + pad, cy, w - 2 * pad, u(46), { px = 38, align = "center", bold = gameOver })

    -- buttons
    local by = y + h - u(112)
    if gameOver then
        local half = (w - 2 * pad - u(14)) / 2
        self:button(bb, x + pad, by, half, u(100), _("Play again"), { px = 44 }, function()
            self:newGame(self.mode)
            return false
        end)
        self:button(bb, x + pad + half + u(14), by, half, u(100), _("Menu"), { filled = false, px = 44 }, function()
            self:goMenu()
            return false
        end)
    else
        local half = (w - 2 * pad - u(14)) / 2
        self:button(bb, x + pad, by, half * 1.4, u(100), _("Next round"), { px = 44 }, function()
            self:nextRound()
            return false
        end)
        self:button(bb, x + pad + half * 1.4 + u(14), by, w - 2 * pad - half * 1.4 - u(14), u(100), _("Menu"), { filled = false, px = 44 }, function()
            self:goMenu()
            return false
        end)
    end
end

-- Cover: pass the device -----------------------------------------------------------------------------------------------

function SeaSalt:paintCover(bb, x, y, w, h)
    local seat = self.cover_seat or self.game.turn
    local pad = u(30)
    Draw.box(bb, x + pad, y + u(60), w - 2 * pad, h - u(200), { fill = WHITE, border = u(6), r = u(16) })
    Art.label(bb, _("Pass the device to"), x + pad, y + h * 0.22, w - 2 * pad, u(70), { px = 52, align = "center" })
    Art.label(bb, self:name(seat), x + pad, y + h * 0.22 + u(90), w - 2 * pad, u(120), { px = 84, bold = true, align = "center" })
    Draw.para(bb, _("Hands are hidden until you tap. The other player should look away."), x + pad * 2, y + h * 0.22 + u(260), w - 4 * pad,
        { size = fs(40), align = "center" })
    local function go()
        self.viewer = seat
        self.view = "board"
        self.tab, self.page = 0, 0
        self.sel = {}
        self:update("full")
        return false
    end
    self:button(bb, x + pad, y + h - u(125), w - 2 * pad, u(104), string.format(_("I am %s"), self:name(seat)), { px = 46 }, go)
    self:hit(x, y, w, h - u(140), go)
    self.cover_go = go
end

-- History -------------------------------------------------------------------------------------------------------------------

function SeaSalt:paintHistory(bb, x, y, w, h)
    local pad = u(18)
    Art.label(bb, _("Rounds this game"), x + pad, y + u(10), w - 2 * pad, u(56), { px = 44, bold = true })
    local cy = y + u(76)
    local rowh = u(112)
    local maxrows = math.floor((h - u(76) - u(120)) / rowh)
    local first = math.max(1, #self.history - maxrows + 1)
    for i = first, #self.history do
        local e = self.history[i]
        local what
        if e.how == "mermaids" then what = string.format(_("%s held all four mermaids"), self:subject(e.ender))
        elseif e.how == "deck" then what = _("The deck ran out")
        elseif e.how == "stop" then what = string.format(_("%s called STOP"), self:subject(e.ender))
        else
            what = string.format(e.won and _("%s bet LAST CHANCE and won") or _("%s bet LAST CHANCE and lost"), self:subject(e.ender))
        end
        Draw.rect(bb, x + pad, cy, w - 2 * pad, u(2), GRAY)
        Art.label(bb, string.format(_("Round %d: %s"), e.round, what), x + pad, cy + u(6), w - 2 * pad, u(48), { px = 36, bold = true })
        Art.label(bb, string.format(_("Banked: %s %d, %s %d.   Total: %d - %d"), self:name(0), e.banked[1], self:name(1), e.banked[2], e.totals[1], e.totals[2]),
            x + pad, cy + u(56), w - 2 * pad, u(46), { px = 32 })
        cy = cy + rowh
    end
    self:button(bb, x + pad, y + h - u(110), w - 2 * pad, u(96), _("Back"), { px = 44 }, function()
        self.view = self.history_from or "menu"
        self:update("full")
        return false
    end)
end

-- How to play ------------------------------------------------------------------------------------------------------------------

function SeaSalt:paintTutorial(bb, x, y, w, h)
    local pages = Text.TUTORIAL
    local page = pages[self.tutorial_page]
    local pad = u(18)
    local cy = y + u(10)
    Art.label(bb, string.format(_("%d of %d"), self.tutorial_page, #pages), x + pad, cy, w - 2 * pad, u(36), { px = 28, color = DARK, align = "right" })
    Art.label(bb, page.title, x + pad, cy, w - 2 * pad, u(70), { px = 56, bold = true, align = "center" })
    cy = cy + u(90)

    if page.kinds then
        local n = #page.kinds
        local gap = u(10)
        local cw = math.floor((w - 2 * pad - 3 * gap) / 4)
        local ch = u(280)
        local total = n * cw + (n - 1) * gap
        local sx = x + (w - total) / 2
        for i, kind in ipairs(page.kinds) do
            local card = Core.firstCardOf(kind)
            Art.tile(bb, sx + (i - 1) * (cw + gap), cy, cw, ch, card, { pts = page.pts and page.pts[i] or nil })
        end
        cy = cy + ch + u(36)
    elseif page.colours then
        local rows, colw = 6, (w - 2 * pad) / 2
        local rh = u(64)
        for c = 0, 10 do
            local col, row = math.floor(c / rows), c % rows
            local rx, ry = x + pad + col * colw, cy + row * rh
            Art.mark(bb, c, rx + u(30), ry + rh / 2, u(34))
            Art.label(bb, Core.COLOUR_NAME[c], rx + u(70), ry, colw - u(180), rh, { px = 38 })
            Art.label(bb, "x" .. Core.COLOUR_SUPPLY[c], rx + colw - u(120), ry, u(100), rh, { px = 38, bold = true, align = "right" })
        end
        cy = cy + rows * rh + u(20)
    end
    for _i, line in ipairs(page.lines) do
        local hh = Draw.para(bb, line, x + pad, cy, w - 2 * pad, { size = fs(38), align = page.kinds and "center" or "left" })
        cy = cy + hh + u(16)
    end

    -- navigation
    local by = y + h - u(110)
    local half = (w - 2 * pad - u(14)) / 2
    self:button(bb, x + pad, by, half, u(96), self.tutorial_page > 1 and _("Back") or _("Menu"), { filled = false, px = 42 }, function()
        if self.tutorial_page > 1 then self.tutorial_page = self.tutorial_page - 1 else self.view = "menu" end
        self:update("full")
        return false
    end)
    self:button(bb, x + pad + half + u(14), by, half, u(96), self.tutorial_page < #pages and _("Next") or _("Done"), { px = 42 }, function()
        if self.tutorial_page < #pages then self.tutorial_page = self.tutorial_page + 1 else self.view = "menu"; self.tutorial_page = 1 end
        self:update("full")
        return false
    end)
end

-- Keys ----------------------------------------------------------------------------------------------------------------------------

function SeaSalt:onKeyNext()
    local v = self.view
    if v == "tutorial" then
        if self.tutorial_page < #Text.TUTORIAL then self.tutorial_page = self.tutorial_page + 1 else self.view = "menu"; self.tutorial_page = 1 end
        return true
    elseif v == "board" then
        if self.page < (self.grid_pages or 1) - 1 then
            self.page = self.page + 1
        else
            self.tab = (self.tab + 1) % 3
            self.page = 0
            self.sel = {}
        end
        return true
    elseif v == "cover" and self.cover_go then
        self.cover_go()
    end
    return false
end

function SeaSalt:onKeyPrev()
    local v = self.view
    if v == "tutorial" then
        if self.tutorial_page > 1 then self.tutorial_page = self.tutorial_page - 1 else self.view = "menu" end
        return true
    elseif v == "board" then
        if self.page > 0 then
            self.page = self.page - 1
        else
            self.tab = (self.tab + 2) % 3
            self.page = 0
            self.sel = {}
        end
        return true
    end
    return false
end

function SeaSalt:onBodySwipe(direction)
    if self.view == "board" and (self.grid_pages or 1) > 1 then
        if direction == "west" and self.page < self.grid_pages - 1 then self.page = self.page + 1; return true end
        if direction == "east" and self.page > 0 then self.page = self.page - 1; return true end
    end
    return false
end

-- Menu ------------------------------------------------------------------------------------------------------------------------------

function SeaSalt:getMenuItems()
    local items = {
        { text = _("Start screen"), callback = function() self:goMenu() end },
        { text = _("New game against the computer"), callback = function() self:newGame("computer") end },
        { text = _("New game for two players"), callback = function() self:newGame("two") end },
    }
    for _i, level in ipairs({ Brain.BEACHCOMBER, Brain.NAVIGATOR }) do
        items[#items + 1] = {
            text = string.format(_("Computer: %s"), LEVEL_NAME[level]) .. (self.level == level and "  \u{2713}" or ""),
            callback = function() self.level = level; self:update() end,
        }
    end
    if #self.history > 0 then
        items[#items + 1] = { text = _("Round history"), callback = function() self:openHistory() end }
    end
    items[#items + 1] = { text = _("How to play (with pictures)"), callback = function()
        self.view = "tutorial"; self.tutorial_page = 1; self:update("full")
    end }
    items[#items + 1] = { text = _("Reset record"), callback = function()
        self.stats = { played = 0, won = 0, lost = 0 }
        self:update()
    end }
    return items
end

return SeaSalt
