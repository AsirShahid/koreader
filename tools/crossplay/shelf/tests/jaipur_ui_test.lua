-- UI test for Jaipur in headless KOReader.
--   KO_DISPLAY=:109 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/jaipur_ui_test.lua <shots dir> 300
--
-- Plays through taps and keys only: menu, the illustrated rules, hand-made positions that exercise every kind of
-- selection and refusal, a two-player round with cover screens, then a whole match against the computer (taking
-- every kind of move), with a close and reopen in the middle and at the end of a round.
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/jaipur/core")
local Brain = require("shelf/items/jaipur/brain")
local Store = require("shelf/lib/store")

Store.clear("jaipur")
local S

local D, G, SI, CL, SP, LE = 1, 2, 3, 4, 5, 6
local CAMEL = Core.CAMEL

local function layout() local w, h = S:bodySize(); return S:boardLayout(w, h), w, h end
local function tapR(r) H.tapBody(r.x + r.w / 2, r.y + r.h / 2) end
local function holdR(r) H.holdBody(r.x + r.w / 2, r.y + r.h / 2) end
local function tapRow(id)
    local w, h = S:bodySize()
    for _i, row in ipairs(S:menuLayout(w, h).rows) do
        if row.id == id then tapR(row.rect) return true end
    end
    return false
end

local function sameMove(a, b)
    if not a or not b or a.kind ~= b.kind then return false end
    if a.kind == "take" then return a.slot == b.slot end
    if a.kind == "camels" then return true end
    if a.kind == "sell" then return a.good == b.good and a.count == b.count end
    if a.mask ~= b.mask or a.camels ~= b.camels then return false end
    for gd = 1, 6 do if a.give[gd] ~= b.give[gd] then return false end end
    return true
end

local function blank(seat1hand, market, herd1)
    local g = Core.new()
    Core.newGame(g, 4242, 1)
    for s = 1, 2 do for gd = 1, 6 do g.hand[s][gd] = 0 end g.herd[s] = 0 end
    for gd = 1, 6 do g.sold[gd] = 0 end
    g.hand[1] = seat1hand or { 0, 0, 0, 0, 0, 0 }
    g.hand[2] = { 1, 0, 0, 1, 1, 0 }
    g.herd[1] = herd1 or 0
    g.market = market or { CAMEL, CAMEL, CAMEL, CL, SP }
    g.deckTaken = 12
    return g
end

local function showBoard(g, mode)
    S.mode = mode or "computer"
    S.game = g
    S.history = {}
    S.report = ""
    S:clearSel()
    S.thinking = false
    S.view = "board"
    S:updateStatus()
    S:refresh("full")
end

-- Human driver: turns a move into taps and presses the big button. Returns true if the selection matched.
local function playMove(mv)
    local L = layout()
    local g = S.game
    if mv.kind == "take" then
        tapR(L.marketCards[mv.slot])
    elseif mv.kind == "camels" then
        for i = 1, 5 do if g.market[i] == CAMEL then tapR(L.marketCards[i]) break end end
    elseif mv.kind == "sell" then
        if mv.count == g.hand[1][mv.good] and mv.count > 1 then
            holdR(L.handCards[mv.good])
        else
            for _i = 1, mv.count do tapR(L.handCards[mv.good]) end
        end
    else
        for i = 1, 5 do if Core.maskHas(mv.mask, i) then tapR(L.marketCards[i]) end end
        for gd = 1, 6 do for _i = 1, mv.give[gd] do tapR(L.handCards[gd]) end end
        for _i = 1, mv.camels do tapR(L.herd) end
    end
    local matched = sameMove(S:selectionMove(), mv)
    tapR(L.commit)
    return matched
end

local steps = {}
local function add(delay, fn) steps[#steps + 1] = { delay, fn } end

-- 1. The shelf and the menu -----------------------------------------------------------------------------
add(0.5, function()
    local shelf = H.shelf()
    H.check("shelf plugin loaded", shelf ~= nil)
    local found
    for _i, d in ipairs(shelf:items("games")) do if d.id == "jaipur" then found = d end end
    H.check("Jaipur is listed under Games", found ~= nil and found.title == "Jaipur")
    shelf:showFolder("games")
end)
add(1, function()
    H.shot("jp-00-games-shelf")
    H.closeDialogs()
    S = H.open("jaipur")
    H.check("screen opened", S and S.item_id == "jaipur")
    H.check("opens on the menu with no game to continue", S.view == "menu" and not S:hasSaved())
    H.check("menu has new game, two players, level and how to play", #S:menuLayout(S:bodySize()).rows == 4)
end)
add(0.8, function()
    H.shot("jp-01-menu")
    -- Level toggle by tapping its row.
    local before = S.level
    tapRow("level")
    H.check("tapping the level row switches the computer's level", S.level ~= before and (S.level == "merchant" or S.level == "maharaja"))
    tapRow("level")
    H.check("and back again (default Maharaja)", S.level == before and before == "maharaja")
end)

-- 2. Illustrated rules --------------------------------------------------------------------------------------
add(0.5, function()
    tapRow("rules")
    H.check("how to play opens page 1", S.view == "rules" and S.page == 1)
end)
for p = 1, 8 do
    add(0.7, function()
        H.shot(string.format("jp-02-rules-%d", p))
        H.check("rules page " .. p .. " is showing", S.page == p and S.view == "rules")
        H.tapBody(700, 600)
    end)
end
add(0.6, function()
    H.check("tapping past the last page returns to the menu", S.view == "menu")
end)

-- 3. Hand-made positions: selections and refusals through taps ------------------------------------------
add(0.5, function()
    -- Seven cards in hand: single takes are refused, camels and sales are fine.
    showBoard(blank({ 2, 2, 1, 1, 1, 0 }, { CAMEL, CAMEL, CAMEL, CL, SP }, 1))
end)
add(0.8, function()
    local L = layout()
    H.shot("jp-03-full-hand")
    tapR(L.marketCards[4])
    local label, live = S:capsule()
    H.check("full hand: taking a card is refused (button washed out)", live == false and label:find("Take"))
    H.check("the reason is shown", tostring(S:selectionWhy()):find("full") ~= nil, S:selectionWhy())
    tapR(L.commit)
    H.check("pressing a dead button changes nothing", Core.handSize(S.game, 1) == 7 and S.game.turn == 1)
end)
add(0.5, function()
    local L = layout()
    -- Clear, then take the camels.
    tapR(L.clear)
    H.check("Clear drops the selection", S:selectionEmpty())
    tapR(L.marketCards[1])
    local label, live = S:capsule()
    H.check("tapping a camel means 'take all the camels'", S.sel.camelTake and live and label == "Take 3 camels", label)
    H.shot("jp-04-camels-selected")
    tapR(L.commit)
    H.check("camels taken into the herd", S.game.herd[1] == 4)
    H.check("the cover is not used against the computer", S.view == "board")
end)
add(0.8, function()
    -- Computer replies by itself; wait for it.
    if S.thinking or S:computerTurn() then return "wait" end
    H.check("computer replied with a legal move", S.game.turn == 1 and S.game.last and S.game.last.mover == 2, S.game.turn)
    H.check("the report line narrates the computer's move", S.report:find("The computer") ~= nil, S.report)
    H.shot("jp-05-after-reply")
end)
add(0.5, function()
    -- Sale refusal: diamonds in pairs.
    local g = blank({ 1, 0, 0, 4, 0, 0 }, { CL, SP, LE, D, G }, 0)
    g.goodsOwner[CL] = { 2 }
    showBoard(g)
end)
add(0.6, function()
    local L = layout()
    tapR(L.handCards[D])
    local label, live = S:capsule()
    H.check("one diamond cannot be sold alone", not live and label:find("pairs"), label)
    tapR(L.clear)
    tapR(L.handCards[CL])
    tapR(L.handCards[CL])
    tapR(L.handCards[CL])
    label, live = S:capsule()
    H.check("three cloth: the button names the sale and its bonus", live and label == "Sell 3 cloth for 8 + bonus", label)
    holdR(L.handCards[CL])
    H.check("long press picks every card of that good", S.sel.hand[CL] == 4)
    H.shot("jp-06-sale-selected")
    H.key("LPgBack")
    H.check("previous page button clears the selection", S:selectionEmpty())
    tapR(L.handCards[CL]); tapR(L.handCards[CL]); tapR(L.handCards[CL])
    H.key("LPgFwd")
    H.check("next page button confirms the sale", S.game.hand[1][CL] == 1 and #S.game.bonusOwner[1] == 1 and S.game.turn == 2)
end)
add(0.8, function()
    if S.thinking or S:computerTurn() then return "wait" end
    -- Exchange built by taps: take cloth and spice, give leather + a camel.
    local g = blank({ 0, 0, 0, 0, 0, 3 }, { CL, SP, LE, D, G }, 2)
    showBoard(g)
end)
add(0.6, function()
    local L = layout()
    tapR(L.marketCards[1])
    local label, live = S:capsule()
    H.check("one market card selected means a take", label == "Take cloth" and live, label)
    tapR(L.marketCards[2])
    label, live = S:capsule()
    H.check("two market cards mean an exchange, not yet payable", label == "Exchange 0 for 2" and not live, label)
    H.check("and it says what is missing", tostring(S:selectionWhy()):find("2 more") ~= nil, S:selectionWhy())
    tapR(L.handCards[LE])
    tapR(L.herd)
    label, live = S:capsule()
    H.check("a leather and a camel pay for two goods", label == "Exchange 2 for 2" and live, label)
    H.shot("jp-07-exchange-selected")
    tapR(L.commit)
    local g = S.game
    H.check("exchange applied: cloth and spice in hand, one leather and a camel gone",
        g.hand[1][CL] == 1 and g.hand[1][SP] == 1 and g.hand[1][LE] == 2 and g.herd[1] == 1)
    H.check("the exchange refilled the market from what was given", g.market[1] == LE and g.market[2] == CAMEL and g.deckTaken == 12)
end)

-- 4. Two players on one device -----------------------------------------------------------------------------
add(0.8, function()
    if S.thinking or S:computerTurn() then return "wait" end
    S.view = "menu"
    S:setView("menu")
    S:refresh("full")
end)
add(0.5, function()
    tapRow("two")
    -- An unfinished game exists, so the confirm box asks first.
    H.check("starting over asks first when a game is in progress", H.top() ~= S)
    H.shot("jp-08-confirm-new")
    H.press("New game")
end)
add(0.8, function()
    H.check("two-player match begins on a cover for Player 1", S.mode == "two" and S.view == "cover" and S.coverFor == 1, S.view)
    H.shot("jp-09-cover-p1")
    H.tapBody(500, 500)
    H.check("tapping the cover shows Player 1's cards", S.view == "board" and S:viewer() == 1)
    H.shot("jp-10-two-board-p1")
    local g = S.game
    local mine = Core.handSize(g, 1)
    -- Player 1 takes one good.
    local slot
    for i = 1, 5 do if g.market[i] <= 6 then slot = i break end end
    if slot then
        local L = layout()
        tapR(L.marketCards[slot])
        tapR(L.commit)
    else
        local L = layout(); tapR(L.marketCards[1]); tapR(L.commit)
    end
    H.check("after Player 1 moves the cover for Player 2 hides the hand", S.view == "cover" and S.coverFor == 2, S.view)
    H.shot("jp-11-cover-p2")
    H.tapBody(500, 500)
    H.check("Player 2 now sees their own hand", S:viewer() == 2 and S.view == "board")
    H.shot("jp-12-two-board-p2")
end)
add(0.5, function()
    -- A crafted end of round for two players: Player 2 sells the last silver and the round ends.
    local g = blank({ 1, 0, 0, 2, 0, 0 }, { CL, SP, LE, D, G }, 0)
    g.goodsOwner[D] = { 1, 1, 1, 1, 1 }
    g.goodsOwner[G] = { 1, 1, 1, 1, 1 }
    g.goodsOwner[SI] = { 1, 1, 1 }
    g.hand[2] = { 0, 0, 2, 0, 0, 0 }
    g.turn = 2
    showBoard(g, "two")
    S.coverFor = 2
    S.view = "cover"
    S:refresh("full")
end)
add(0.5, function()
    H.tapBody(500, 500)
    local L = layout()
    tapR(L.handCards[SI]); tapR(L.handCards[SI])
    local label, live = S:capsule()
    H.check("two silver sell for the last tokens", live and label == "Sell 2 silver for 10", label)
    tapR(L.commit)
    H.check("three empty piles end the round at once", S.game.phase ~= Core.PLAYING, S.game.phase)
    H.check("the board stays up with a button for the scores", S.view == "board" and select(3, S:capsule()) == "scores")
    H.shot("jp-13-round-over-board")
    tapR(L.commit)
    H.check("the button opens the scores", S.view == "round")
end)
add(0.8, function()
    H.shot("jp-14-round-scores")
    local g = S.game
    H.check("the winner banked a seal", g.seals[1] + g.seals[2] == 1)
    local w, h = S:bodySize()
    local RL = S:roundLayout(w, h)
    tapR(RL.next)
    H.check("next round deals and the loser starts, behind a cover", S.game.round == 2 and S.view == "cover" and S.coverFor == S.game.turn)
    H.check("loser starts", S.game.turn == (S.game.seals[1] == 1 and 2 or 1), S.game.turn)
end)

-- 5. A whole match against the computer -------------------------------------------------------------------
add(0.8, function()
    S:goMenu()
end)
add(0.6, function()
    H.check("back on the menu", S.view == "menu")
    S.level = "maharaja"
    tapRow("new")
    if H.top() ~= S then
        H.shot("jp-08b-confirm-new-computer")
        H.press("New game")
    end
end)

local P = { moves = 0, matched = 0, bad = {}, kinds = {}, rounds = 0, done = false, stage = "play", shots = {}, round1 = false, resumed = false, thinkWorst = 0 }
local prng = 77

local function rnd(n)
    prng = Core.nextRandom(prng)
    return (prng % n) + 1
end
local brainRng = { s = 99 }

local function humanMove()
    local obs = Core.observe(S.game, 1)
    if rnd(100) <= 25 then
        local all = Brain.legalMoves(obs)
        return all[rnd(#all)]
    end
    return Brain.chooseMove(obs, "merchant", brainRng)
end

local function playStep()
    if P.done then return end
    local g = S.game
    if P.stage == "reopen" then
        S = H.open("jaipur")
        local saved = Store.load("jaipur")
        H.check("reopened game starts on the menu with Continue offered", S.view == "menu" and S:hasSaved())
        H.check("the saved game came back exactly", saved and saved.game and S.game.deckTaken == P.snapshot.deckTaken
            and S.game.turn == P.snapshot.turn and Core.handSize(S.game, 1) == P.snapshot.hand and S.game.seals[1] == P.snapshot.s1)
        H.shot(P.snapshot.over and "jp-20-reopen-menu-roundover" or "jp-19-reopen-menu")
        tapRow("continue")
        if P.snapshot.over then
            H.check("Continue on a finished round returns to its scores", S.view == "round", S.view)
        else
            H.check("Continue returns to the board", S.view == "board", S.view)
            H.check("the position is the same after Continue", S.game.deckTaken == P.snapshot.deckTaken and Core.handSize(S.game, 1) == P.snapshot.hand)
        end
        P.stage = "play"
        return
    end
    if g.phase ~= Core.PLAYING then
        if S.view == "board" then
            P.rounds = P.rounds + 1
            if P.rounds == 1 then H.shot("jp-15-round-over-vs-computer") end
            local L = layout()
            tapR(L.commit)
            H.check("see scores opens the round screen", S.view == "round")
            return
        end
        if S.view == "round" then
            if not P.shots[g.round] then
                P.shots[g.round] = true
                H.shot(g.phase == Core.GAME_OVER and "jp-17-match-over" or ("jp-16-round-" .. g.round .. "-scores"))
            end
            if g.phase == Core.GAME_OVER then
                P.done = true
                return
            end
            if P.rounds == 1 and not P.resumed then
                -- Close on the scores and come back: Continue must return to them.
                P.resumed = true
                P.snapshot = { deckTaken = g.deckTaken, turn = g.turn, hand = Core.handSize(g, 1), s1 = g.seals[1], over = true }
                S:close()
                P.stage = "reopen"
                return
            end
            local w, h = S:bodySize()
            tapR(S:roundLayout(w, h).next)
        end
        return
    end
    if S.thinking or S:computerTurn() then return "wait" end
    if S.view ~= "board" then error("expected the board, got " .. tostring(S.view)) end
    if P.moves == 12 then H.shot("jp-18-mid-game") end
    if P.moves == 14 and not P.mid then
        P.mid = true
        P.snapshot = { deckTaken = g.deckTaken, turn = g.turn, hand = Core.handSize(g, 1), s1 = g.seals[1] }
        S:close()
        P.stage = "reopen"
        return
    end
    local mv = humanMove()
    P.kinds[mv.kind] = (P.kinds[mv.kind] or 0) + 1
    local before = g.turn
    local ok = playMove(mv)
    P.moves = P.moves + 1
    if ok then P.matched = P.matched + 1 else P.bad[#P.bad + 1] = mv.kind end
    if S.lastThink and S.lastThink > P.thinkWorst then P.thinkWorst = S.lastThink end
end

for _i = 1, 700 do add(0.05, playStep) end

add(0.5, function()
    H.check("the match finished", S.game.phase == Core.GAME_OVER, S.game.phase)
    H.check("someone holds two seals", S.game.seals[1] == 2 or S.game.seals[2] == 2)
    H.check("every tap sequence produced the intended move", P.matched == P.moves and P.moves > 20, string.format("%d of %d, bad: %s", P.matched, P.moves, table.concat(P.bad, ",")))
    H.say(string.format("moves by kind: take %d, camels %d, exchange %d, sell %d; rounds %d; computer worst think %.3fs",
        P.kinds.take or 0, P.kinds.camels or 0, P.kinds.exchange or 0, P.kinds.sell or 0, P.rounds, P.thinkWorst))
    H.check("the human tried every kind of move", (P.kinds.take or 0) > 0 and (P.kinds.camels or 0) > 0 and (P.kinds.sell or 0) > 0 and (P.kinds.exchange or 0) > 0)
    H.check("computer's slowest move is under 0.3s CPU", P.thinkWorst < 0.3, P.thinkWorst)
    local s = S.stats
    H.check("the finished match is counted once in the record", s.played == 1 and (s.won == 1) == (S.game.seals[1] == 2), string.format("%d/%d", s.played, s.won))
    H.check("the history lists every round", #S.history == S.game.round, #S.history .. " vs " .. S.game.round)
end)
add(0.8, function()
    H.shot("jp-21-match-over-again")
    local w, h = S:bodySize()
    local RL = S:roundLayout(w, h)
    H.check("match over offers play again and menu", RL.again ~= nil and RL.menu ~= nil)
    tapR(RL.menu)
    H.check("Menu returns to the menu", S.view == "menu")
    H.check("a finished match leaves nothing to continue", not S:hasSaved())
    H.shot("jp-22-menu-after")
    S:showMenu()
end)
add(0.8, function()
    H.shot("jp-23-hamburger-menu")
    H.closeDialogs()
    S:showRules()
end)
add(0.8, function()
    H.shot("jp-24-rules-text")
    H.closeDialogs()
    S:close()
end)
add(0.6, function()
    local saved = Store.load("jaipur")
    H.check("record kept on close", saved and saved.stats and saved.stats.played == 1)
    H.check("a finished match is not saved as a game to continue", saved and saved.game == nil)
    S = H.open("jaipur")
    H.check("reopened: record restored and no Continue row", S.stats.played == 1 and not S:hasSaved())
    -- A fresh game, tap Play against the computer, and check the computer moves first if it should.
    tapRow("new")
    H.check("new game: you move first", S.view == "board" and S.game.turn == 1)
    H.shot("jp-25-new-game-board")
end)

H.run(steps)
