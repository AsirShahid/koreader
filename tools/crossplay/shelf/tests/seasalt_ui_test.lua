-- UI test for Sea Salt & Paper in headless KOReader.
--   KO_DISPLAY=:110 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/seasalt_ui_test.lua <shots dir> 300
-- Plays whole games through taps and keys: against the computer to a finish, then staged scenarios for the
-- crab dig, keep and place, LAST CHANCE, four mermaids, two players with the cover screen, paging, the
-- tutorial, history, level choice, and save and resume.
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/seasalt/core")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")

local K, P, STEP, PHASE = Core.K, Core.P, Core.STEP, Core.PHASE
local NO_CARD = Core.NO_CARD

Store.clear("seasalt")
local S
local probe

-- Helpers -----------------------------------------------------------------------------------------------------

local function repaint() UIManager:forceRePaint() end

local function findHit(label)
    for i = #S.hits, 1, -1 do
        if S.hits[i].label == label then return S.hits[i] end
    end
end

local function tapLabel(label)
    repaint()
    local h = findHit(label)
    if not h then return false end
    H.tap(h.x + h.w / 2, h.y + h.h / 2)
    return true
end

local function cardsOf(kind, n, from)
    local list = {}
    local first = Core.firstCardOf(kind) + (from or 0)
    for i = 0, n - 1 do list[#list + 1] = first + i end
    return list
end

local function cat(...)
    local out = {}
    for _i, t in ipairs({ ... }) do for _j, c in ipairs(t) do out[#out + 1] = c end end
    return out
end

--- Builds a position: spec = { hand0 = {cards}, hand1 = {...}, table0 = {...}, pileA = {bottom..top}, pileB = {...},
--- turn = 0, step = STEP.PLAY, phase = ..., score = {a, b} }. The deck order is arranged so the books balance.
local function stage(spec)
    local g = Core.new()
    g:newGame(S:nextSeed(), 0)
    local order, used = {}, {}
    local function push(c) if not used[c] then used[c] = true; order[#order + 1] = c end end
    for _i, c in ipairs(spec.pileA or {}) do push(c) end
    for _i, c in ipairs(spec.pileB or {}) do push(c) end
    for _i, key in ipairs({ "hand0", "hand1", "table0", "table1" }) do
        for _j, c in ipairs(spec[key] or {}) do push(c) end
    end
    local dealt = #order
    for c = 0, 57 do push(c) end
    g.order = {}
    for i, c in ipairs(order) do g.order[i - 1] = c end
    g.deckNext = dealt
    for c = 0, 57 do g.place[c] = P.DECK; g.seq[c] = 0 end
    g.seqNext = 1
    for _i, c in ipairs(spec.pileA or {}) do g.place[c] = P.PILEA; g.seq[c] = g.seqNext; g.seqNext = g.seqNext + 1 end
    for _i, c in ipairs(spec.pileB or {}) do g.place[c] = P.PILEB; g.seq[c] = g.seqNext; g.seqNext = g.seqNext + 1 end
    for key, where in pairs({ hand0 = P.HAND0, hand1 = P.HAND1, table0 = P.TABLE0, table1 = P.TABLE1 }) do
        for _i, c in ipairs(spec[key] or {}) do g.place[c] = where end
    end
    g.turn = spec.turn or 0
    g.roundStarter = g.turn
    g.step = spec.step or STEP.PLAY
    g.score = spec.score or { 0, 0 }
    g.round = spec.round or 1
    S.game = g
    S.actor = g.turn
    S.sel = {}
    S.tab, S.page = 0, 0
    S.events, S.report = {}, ""
    S.thinking = false
    S.view = "board"
    S.last_step = g.step
    return g
end

local function board()
    S.status = ""
    S:update("full")
    repaint()
end

local function conserved(g)
    local count = {}
    for c = 0, 57 do count[g.place[c]] = (count[g.place[c]] or 0) + 1 end
    local deck = count[P.DECK] or 0
    return deck == 58 - g.deckNext
end

-- A simple human player, all through taps ---------------------------------------------------------------------
local game_done = false
local bot_actions = 0
local last_round_shot = false
local seen = { crab = false, bet = false, stop = false, pair = false, deckout = false }

local function botAct()
    local g = S.game
    if S.view == "round" then
        if g.phase == PHASE.GAME_OVER then game_done = true; return "done" end
        if not last_round_shot then H.shot("ss-07-round-result"); last_round_shot = true end
        if g.ender == NO_CARD or g.ender == Core.NO_SEAT then seen.deckout = true end
        return tapLabel("Next round") and "tapped" or "stuck"
    elseif S.view == "call" then
        local lc = (g.round % 2 == 0)
        return tapLabel(lc and "LAST CHANCE" or "STOP") and "tapped" or "stuck"
    elseif S.view ~= "board" then
        return "stuck"
    end
    if S.thinking or g.turn ~= 0 then return "wait" end
    local step = g.step
    if step == STEP.TAKE then
        if not g:canTake() then return tapLabel("primary") and "tapped" or "stuck" end
        if g:deckRemaining() > 0 and (bot_actions % 3 ~= 0 or (g:pileTop(0) == NO_CARD and g:pileTop(1) == NO_CARD)) then
            return tapLabel("deck") and "tapped" or "stuck"
        end
        local p = g:pileTop(0) ~= NO_CARD and 0 or 1
        return tapLabel("pile" .. p) and "tapped" or "stuck"
    elseif step == STEP.CHOOSE_KEEP then
        return tapLabel("card" .. g.drawn[1 + (bot_actions % 2)]) and "tapped" or "stuck"
    elseif step == STEP.CHOOSE_PILE then
        return tapLabel("pile" .. (bot_actions % 2)) and "tapped" or "stuck"
    elseif step == STEP.CRAB_PILE then
        seen.crab = true
        return tapLabel(g:pileSize(0) > 0 and "pile0" or "pile1") and "tapped" or "stuck"
    elseif step == STEP.CRAB_PICK then
        return tapLabel("card" .. g:pileCards(g.crabPile)[1]) and "tapped" or "stuck"
    end
    -- Play: lay a pair if there is one, then call at 7 points, else end the turn.
    if #S.sel == 2 and Core.isPair(S.sel[1], S.sel[2]) then
        seen.pair = true
        return tapLabel("primary") and "tapped" or "stuck"
    end
    for _i, kind in ipairs({ K.BOAT, K.FISH, K.CRAB, K.SWIMMER }) do
        if g:playablePairs(0, kind) > 0 then
            local a, b
            local kb = kind == K.SWIMMER and K.SHARK or kind
            for c = 0, 57 do
                if g.place[c] == P.HAND0 then
                    if Core.kindOf(c) == kind and not a then a = c
                    elseif Core.kindOf(c) == kb and not b and c ~= a then b = c end
                end
            end
            if #S.sel == 0 then return tapLabel("card" .. a) and "tapped" or "stuck" end
            if #S.sel == 1 then return tapLabel("card" .. b) and "tapped" or "stuck" end
        end
    end
    if #S.sel > 0 then S.sel = {}; repaint() end
    if g.phase == PHASE.PLAYING and g:mayEndRound(0) then
        return tapLabel("call") and "tapped" or "stuck"
    end
    return tapLabel("primary") and "tapped" or "stuck"
end

local function botStep()
    if game_done then return end
    for _i = 1, 60 do
        local r = botAct()
        bot_actions = bot_actions + 1
        if r == "wait" then return "wait" end
        if r == "done" then return end
        if r == "stuck" then
            H.check("bot found something to tap", false, string.format("view=%s step=%s turn=%s", S.view, S.game.step, S.game.turn))
            game_done = true
            return
        end
    end
    return "wait"
end

-- The run --------------------------------------------------------------------------------------------------------------
local steps = {}
local function add(delay, fn) steps[#steps + 1] = { delay, fn } end

add(0.5, function()
    local shelf = H.shelf()
    H.check("shelf plugin loaded", shelf ~= nil)
    local games = shelf:items("games")
    local found
    for _i, d in ipairs(games) do if d.id == "seasalt" then found = d end end
    H.check("Sea Salt & Paper is listed under Games", found ~= nil)
    shelf:showFolder("games")
end)
add(1, function()
    H.shot("ss-00-games-shelf")
    H.closeDialogs()
    S = H.open("seasalt")
    H.check("screen opened", S and S.item_id == "seasalt")
    H.check("starts at the start menu", S.view == "menu")
    H.check("no Continue row without a saved game", not S.in_progress)
    repaint()
    H.check("menu has new game, two players, how to play", findHit("New game against the computer") and findHit("New game for two players") and findHit("How to play"))
    H.shot("ss-01-menu")
end)
add(0.5, function()
    -- level choice from the start menu
    H.check("default computer is the Navigator", S.level == 1)
    tapLabel("Computer: Navigator (hard)")
end)
add(0.5, function()
    H.check("tap switches to Beachcomber", S.level == 0)
    repaint()
    tapLabel("Computer: Beachcomber (easy)")
end)
add(0.5, function()
    H.check("tap switches back to Navigator", S.level == 1)
    -- how to play, all pages
    repaint()
    tapLabel("How to play")
end)
add(0.4, function()
    H.check("how to play opened", S.view == "tutorial" and S.tutorial_page == 1)
    H.shot("ss-02-tutorial-1")
    tapLabel("Next")
end)
add(0.4, function()
    H.check("next page", S.tutorial_page == 2)
    H.shot("ss-02-tutorial-2")
    H.key("LPgFwd")
end)
add(0.4, function()
    H.check("page key goes to the next page", S.tutorial_page == 3)
    tapLabel("Next")
end)
add(0.4, function()
    H.shot("ss-02-tutorial-4")
    tapLabel("Next")
end)
add(0.4, function()
    tapLabel("Next")
end)
add(0.4, function()
    tapLabel("Next")
end)
add(0.4, function()
    H.check("colours page reached", S.tutorial_page == 7)
    H.shot("ss-02-tutorial-colours")
    tapLabel("Next")
end)
add(0.4, function()
    H.check("last page", S.tutorial_page == 8)
    H.shot("ss-02-tutorial-8")
    tapLabel("Done")
end)
add(0.4, function()
    H.check("done returns to the menu", S.view == "menu")
    repaint()
    tapLabel("New game against the computer")
end)
add(0.5, function()
    H.check("new game opens the board with you to move", S.view == "board" and S.game.turn == 0 and S.mode == "computer")
    H.check("the deal turns up two piles and no hands", S.game:pileSize(0) == 1 and S.game:pileSize(1) == 1 and S.game:handSize(0) == 0)
    repaint()
    H.shot("ss-03-start")
    -- draw two: the keep screen
    tapLabel("deck")
end)
add(0.5, function()
    H.check("deck tap draws two and asks which to keep", S.game.step == STEP.CHOOSE_KEEP and S.game.drawn[1] ~= NO_CARD and S.game.drawn[2] ~= NO_CARD)
    repaint()
    H.shot("ss-04-keep-one")
    local c = S.game.drawn[2]
    tapLabel("card" .. c)
    H.check("tapping a card keeps it", S.game.place[c] == P.HAND0)
end)
add(0.5, function()
    H.check("then asks for a pile", S.game.step == STEP.CHOOSE_PILE and S.game.pendingDiscard ~= NO_CARD)
    repaint()
    H.shot("ss-05-place-it")
    local c = S.game.pendingDiscard
    tapLabel("pile1")
    H.check("the other card is on pile B", S.game.pileTop(S.game, 1) == c)
    H.check("play step reached", S.game.step == STEP.PLAY)
    repaint()
    H.shot("ss-06-play-step")
    tapLabel("primary")
end)
add(0.6, function()
    if S.thinking then return "wait" end
    H.check("end turn hands over; the computer replied", S.game.turn == 0 and S.game.step == STEP.TAKE and S.report ~= "")
    H.check("the report says what the computer did", S.report:find("Computer:") ~= nil, S.report)
    H.check("computer turn took under 0.3 s CPU", S.last_cpu and S.last_cpu < 0.3, S.last_cpu and string.format("%.4f", S.last_cpu))
    H.check("the books balance", conserved(S.game))
    repaint()
    H.shot("ss-06b-after-computer")
end)

-- A whole game through taps.
for _i = 1, 14 do add(0.15, botStep) end
add(0.5, function()
    H.check("game against the computer finished", game_done and S.game.phase == PHASE.GAME_OVER, S.game.phase)
    local g = S.game
    H.check("someone reached 40 (or four mermaids)", g.score[1] >= 40 or g.score[2] >= 40 or g:mermaidsHeld(0) == 4 or g:mermaidsHeld(1) == 4,
        g.score[1] .. "-" .. g.score[2])
    H.check("record counted once", S.stats.played == 1 and S.stats.won + S.stats.lost == 1, string.format("%d/%d/%d", S.stats.played, S.stats.won, S.stats.lost))
    H.check("round history logged each round", #S.history == g.round, #S.history .. " vs " .. g.round)
    repaint()
    H.shot("ss-08-game-over")
end)
add(0.5, function()
    tapLabel("Menu")
end)
add(0.5, function()
    H.check("Menu button goes to the start screen", S.view == "menu")
    repaint()
    H.shot("ss-09-menu-after")
    tapLabel("Round history")
end)
add(0.5, function()
    H.check("round history opens", S.view == "history")
    H.shot("ss-10-history")
    tapLabel("Back")
end)

-- Save and resume mid-game ---------------------------------------------------------------------------------------------
add(0.5, function()
    repaint()
    tapLabel("New game against the computer")
end)
add(0.5, function()
    tapLabel("pile0")
end)
add(0.5, function()
    H.check("took the top of pile A", S.game.step == STEP.PLAY and S.game:handSize(0) == 1)
    tapLabel("primary")
end)
add(0.6, function()
    if S.thinking then return "wait" end
    probe = { hand = S.game:handSize(0), deck = S.game:deckRemaining(), turn = S.game.turn, round = S.game.round, seed = S.game.seed,
        pileA = S.game:pileTop(0), pileB = S.game:pileTop(1), report = S.report, played = S.stats.played }
    S:showMenu()
end)
add(0.8, function()
    H.shot("ss-11-menu")
    H.closeDialogs()
    S:close()
end)
add(0.5, function()
    local saved = Store.load("seasalt")
    H.check("state saved on close", saved ~= nil and saved.game ~= nil and saved.stats ~= nil)
    S = H.open("seasalt")
    H.check("reopened at the start menu with a game to continue", S.view == "menu" and S.in_progress)
    H.check("the saved game came back exactly", probe and S.game.seed == probe.seed and S.game:handSize(0) == probe.hand
        and S.game:deckRemaining() == probe.deck and S.game:pileTop(0) == probe.pileA and S.game:pileTop(1) == probe.pileB and S.report == probe.report)
    repaint()
    H.check("Continue row is offered", findHit("Continue (Round 1, 0 - 0, computer)") ~= nil)
    H.shot("ss-12-reopened-menu")
    tapLabel("Continue (Round 1, 0 - 0, computer)")
end)
add(0.5, function()
    H.check("Continue returns to the board", S.view == "board" and S.game.turn == 0)
    H.check("hand and deck restored", S.game:handSize(0) >= 1 and S.game.round == 1 and S.stats.played == 1)
    H.check("record survives", S.stats.played == 1)
    repaint()
    H.shot("ss-13-resumed-board")
end)

-- Scenario: crabs dig through a pile -------------------------------------------------------------------------------------------
add(0.5, function()
    local crab = cardsOf(K.CRAB, 2)
    stage({ hand0 = cat(crab, cardsOf(K.SHELL, 2)), hand1 = cardsOf(K.OCTOPUS, 3),
        pileA = cat(cardsOf(K.MERMAID, 1), cardsOf(K.BOAT, 1)), pileB = cat(cardsOf(K.FISH, 1), cardsOf(K.SHARK, 1)), turn = 0, step = STEP.PLAY })
    board()
    H.shot("ss-14-hand-play")
    tapLabel("card" .. crab[1])
end)
add(0.4, function()
    H.check("one card selected", #S.sel == 1)
    repaint()
    H.shot("ss-14b-one-selected")
    tapLabel("card" .. cardsOf(K.CRAB, 2)[2])
end)
add(0.4, function()
    H.check("two cards selected", #S.sel == 2)
    repaint()
    H.check("primary says play the pair", findHit("primary") ~= nil)
    H.shot("ss-15-pair-selected")
    tapLabel("primary")
end)
add(0.4, function()
    H.check("crab pair asks which pile to dig", S.game.step == STEP.CRAB_PILE)
    H.check("the pair is on the table", S.game:tableSize(0) == 2)
    repaint()
    H.shot("ss-16-dig-which")
    tapLabel("pile0")
end)
add(0.4, function()
    H.check("pile chosen, now pick a card", S.game.step == STEP.CRAB_PICK and S.game.crabPile == 0)
    repaint()
    H.shot("ss-17-dig-pick")
    tapLabel("card" .. cardsOf(K.MERMAID, 1)[1])
end)
add(0.4, function()
    H.check("took the mermaid from the pile", S.game.place[cardsOf(K.MERMAID, 1)[1]] == P.HAND0 and S.game.step == STEP.PLAY)
    H.check("pile A lost it", S.game:pileSize(0) == 1)
    H.check("books balance", conserved(S.game))
    -- tab views: yours and theirs
    tapLabel("tab1")
end)
add(0.4, function()
    H.check("YOURS tab shows the table", S.tab == 1)
    repaint()
    H.shot("ss-18-yours-tab")
    tapLabel("tab2")
end)
add(0.4, function()
    H.check("THEIRS tab", S.tab == 2)
    tapLabel("tab0")
end)

-- Scenario: LAST CHANCE bet through the call screen ------------------------------------------------------------------------
add(0.4, function()
    stage({ hand0 = cardsOf(K.SHELL, 5), hand1 = cat(cardsOf(K.CRAB, 1), cardsOf(K.FISH, 1)), pileA = cardsOf(K.BOAT, 1), pileB = cardsOf(K.SHARK, 1),
        turn = 0, step = STEP.PLAY, score = { 12, 9 }, round = 3 })
    board()
    H.check("8 points: call button live", S.game:cardPoints(0) == 8)
    H.shot("ss-19-call-ready")
    tapLabel("call")
end)
add(0.4, function()
    H.check("call screen opened", S.view == "call")
    H.shot("ss-20-call-screen")
    tapLabel("LAST CHANCE")
end)
add(0.6, function()
    if S.thinking then return "wait" end
    local g = S.game
    H.check("the computer took its final turn and the round banked", g.phase == PHASE.ROUND_OVER or g.phase == PHASE.GAME_OVER, g.phase)
    H.check("round result shown", S.view == "round")
    local d0, d1 = g:roundDetail(0), g:roundDetail(1)
    H.check("banked equals the score change", g.score[1] == 12 + d0.banked and g.score[2] == 9 + d1.banked,
        string.format("%d/%d vs %d/%d", g.score[1], g.score[2], 12 + d0.banked, 9 + d1.banked))
    H.check("bet recorded in the history", S.history[#S.history].how == "bet")
    repaint()
    H.shot("ss-21-bet-result")
end)
add(0.4, function()
    tapLabel("Next round")
end)
add(0.5, function()
    if S.thinking then return "wait" end
    H.check("next round: the player after the ender starts", S.game.round == 4 and S.game.phase == PHASE.PLAYING)
    H.check("history grew", #S.history >= 1)
end)

-- Scenario: STOP with exactly 7 points; below 7 the call is refused ------------------------------------------------------------
add(0.4, function()
    stage({ hand0 = cat(cardsOf(K.SHELL, 4)), hand1 = cardsOf(K.CRAB, 2), pileA = cardsOf(K.BOAT, 1), pileB = cardsOf(K.SHARK, 1), turn = 0, step = STEP.PLAY })
    board()
    H.check("6 points: no call", S.game:cardPoints(0) == 6 and findHit("call") == nil)
    H.shot("ss-22-call-disabled")
    local g = S.game
    g.place[cardsOf(K.CRAB, 1)[1]] = P.HAND0
    g.place[cardsOf(K.CRAB, 1, 1)[1]] = P.HAND0
    board()
    H.check("7 points: call live", g:cardPoints(0) == 7 and findHit("call") ~= nil)
    tapLabel("call")
end)
add(0.4, function()
    tapLabel("STOP")
end)
add(0.5, function()
    H.check("STOP ends the round and banks cards only", S.game.phase == PHASE.ROUND_OVER and S.game.score[1] == 7 and S.game.betWasLastChance == 0)
    H.check("headline", S:headline():find("STOP") ~= nil, S:headline())
    repaint()
    H.shot("ss-23-stop-result")
end)

-- Scenario: four mermaids win on arrival ------------------------------------------------------------------------------------------
add(0.4, function()
    local before = { S.stats.played, S.stats.won }
    S.mermaid_before = before
    stage({ hand0 = cardsOf(K.MERMAID, 3), hand1 = cardsOf(K.OCTOPUS, 2), pileA = cat(cardsOf(K.BOAT, 1), cardsOf(K.MERMAID, 1, 3)), pileB = cardsOf(K.FISH, 1),
        turn = 0, step = STEP.TAKE })
    S.counted, S.round_logged = false, false
    board()
    H.shot("ss-24-three-mermaids")
    tapLabel("pile0")
end)
add(0.5, function()
    H.check("fourth mermaid ends the game at once", S.game.phase == PHASE.GAME_OVER and S.game:matchWinner() == 0)
    H.check("result screen", S.view == "round")
    H.check("win counted in the record", S.stats.played == S.mermaid_before[1] + 1 and S.stats.won == S.mermaid_before[2] + 1)
    H.check("headline names the mermaids", S:headline() == "You hold all four mermaids and win the game!", S:headline())
    repaint()
    H.shot("ss-25-mermaid-win")
end)

-- Scenario: deck runs out -----------------------------------------------------------------------------------------------------------
add(0.4, function()
    S:newGame("computer")
    local g = stage({ hand0 = cardsOf(K.SHELL, 2), hand1 = cardsOf(K.OCTOPUS, 2), pileA = cardsOf(K.BOAT, 1), pileB = cardsOf(K.SHARK, 1), turn = 0, step = STEP.PLAY })
    g.deckNext = 58
    for c = 0, 57 do
        if g.place[c] == P.DECK then g.place[c] = Core.kindOf(c) == K.MERMAID and P.TABLE1 or P.HAND1 end
    end
    S.counted, S.round_logged, S.in_progress = false, false, true
    board()
    tapLabel("primary")
end)
add(0.5, function()
    H.check("an empty deck at the end of a turn ends the round", S.game.phase == PHASE.ROUND_OVER and S.game.ender == Core.NO_SEAT)
    H.check("nobody scores", S.game.score[1] == 0 and S.game.score[2] == 0)
    H.check("headline", S:headline():find("deck ran out") ~= nil, S:headline())
    repaint()
    H.shot("ss-26-deck-out")
end)

-- Paint cost: a full board with a big hand, off screen ------------------------------------------------------------------------------
add(0.4, function()
    S:newGame("computer")
    local hand = {}
    for c = 0, 40 do hand[#hand + 1] = c end
    stage({ hand0 = { table.unpack(hand, 1, 12) }, hand1 = cardsOf(K.OCTOPUS, 2), pileA = { 57 }, pileB = { 56 }, turn = 0, step = STEP.PLAY })
    board()
    local Blitbuffer = require("ffi/blitbuffer")
    local Screen = require("device").screen
    local w, h = S:bodySize()
    local bb = Blitbuffer.new(w, h, Screen.bb:getType())
    local ox, oy = S.ox, S.oy
    local t0 = os.clock()
    for _i = 1, 5 do S:paintBody(bb, 0, 0, w, h) end
    local per = (os.clock() - t0) / 5
    bb:free()
    S.ox, S.oy = ox, oy
    print(string.format("TIME paint of a 12-card board: %.3fs", per))
    H.check("a full board paints in under 0.25 s of CPU here", per < 0.25, string.format("%.3f", per))
    repaint()
end)

-- Scenario: hand paging with page keys ----------------------------------------------------------------------------------------------------
add(0.4, function()
    S:newGame("computer")
    local hand = {}
    for c = 0, 57 do
        local k = Core.kindOf(c)
        if k ~= K.MERMAID then hand[#hand + 1] = c end
        if #hand == 19 then break end
    end
    stage({ hand0 = hand, hand1 = cardsOf(K.OCTOPUS, 2), pileA = { 57 }, pileB = { 56 }, turn = 0, step = STEP.PLAY })
    board()
    H.check("19 cards need two pages", S.grid_pages == 2, S.grid_pages)
    H.shot("ss-27-big-hand-p1")
    H.key("LPgFwd")
end)
add(0.4, function()
    repaint()
    H.check("page key turns the page", S.page == 1)
    H.shot("ss-28-big-hand-p2")
    H.key("LPgBack")
end)
add(0.4, function()
    H.check("page back", S.page == 0)
    H.swipe(500, 600, "west")
end)
add(0.4, function()
    H.check("swipe turns the page", S.page == 1)
    H.key("LPgFwd")
end)
add(0.4, function()
    H.check("past the last page goes to the next tab", S.tab == 1 and S.page == 0)
    H.key("LPgBack")
end)
add(0.4, function()
    H.check("and back again", S.tab == 0)
end)

-- Scenario: swimmer and shark steal; revealed hands are safe -------------------------------------------------------------------------------
add(0.4, function()
    S:newGame("computer")
    local g = stage({ hand0 = cat(cardsOf(K.SWIMMER, 1), cardsOf(K.SHARK, 1)), hand1 = cardsOf(K.OCTOPUS, 3), pileA = cardsOf(K.BOAT, 1), pileB = cardsOf(K.FISH, 1),
        turn = 0, step = STEP.PLAY })
    board()
    tapLabel("card" .. cardsOf(K.SWIMMER, 1)[1])
end)
add(0.4, function()
    tapLabel("card" .. cardsOf(K.SHARK, 1)[1])
end)
add(0.4, function()
    repaint()
    H.check("pair hint mentions stealing", S:hintText():find("steal") ~= nil, S:hintText())
    tapLabel("primary")
end)
add(0.4, function()
    H.check("a card was stolen", S.game:handSize(1) == 2 and S.game:handSize(0) == 1)
    H.check("note recorded", S.events[1] and S.events[1]:find("stole") ~= nil)
    repaint()
    H.shot("ss-29-after-steal")
end)

-- Scenario: two players on one device ---------------------------------------------------------------------------------------------------------
add(0.4, function()
    S:newGame("two")
    H.check("two-player game starts on the cover", S.view == "cover" and S.cover_seat == 0)
    repaint()
    H.shot("ss-30-cover-p1")
    tapLabel("I am Player 1")
end)
add(0.5, function()
    H.check("Player 1 sees the board", S.view == "board" and S.viewer == 0 and S:canAct())
    repaint()
    H.shot("ss-31-two-board")
    tapLabel("deck")
end)
add(0.4, function()
    local c = S.game.drawn[1]
    tapLabel("card" .. c)
end)
add(0.4, function()
    tapLabel("pile0")
end)
add(0.4, function()
    H.check("player 1 reached the play step", S.game.step == STEP.PLAY and S.game.turn == 0)
    tapLabel("primary")
end)
add(0.5, function()
    H.check("turn passes: the cover for Player 2 hides the hands", S.view == "cover" and S.cover_seat == 1 and S.game.turn == 1)
    H.check("the viewer is still Player 1 behind the cover", not S:canAct())
    repaint()
    H.shot("ss-32-cover-p2")
    tapLabel("I am Player 2")
end)
add(0.5, function()
    H.check("Player 2 now sees their own board", S.view == "board" and S.viewer == 1 and S:canAct())
    H.check("report tells Player 2 what Player 1 did", S.report:find("Player 1:") ~= nil, S.report)
    repaint()
    H.shot("ss-33-two-board-p2")
    tapLabel("pile1")
end)
add(0.4, function()
    tapLabel("primary")
end)
add(0.5, function()
    H.check("back to Player 1 through the cover", S.view == "cover" and S.cover_seat == 0)
    H.key("LPgFwd")
end)
add(0.4, function()
    H.check("page key also dismisses the cover", S.view == "board" and S.viewer == 0)
    -- Player 1 calls STOP; both players' result screen
    local g = stage({ hand0 = cardsOf(K.SHELL, 5), hand1 = cat(cardsOf(K.CRAB, 4), cardsOf(K.BOAT, 2)), table1 = {}, pileA = cardsOf(K.FISH, 1), pileB = cardsOf(K.SHARK, 1),
        turn = 0, step = STEP.PLAY })
    S.viewer = 0
    S.mode = "two"
    board()
    tapLabel("call")
end)
add(0.4, function()
    tapLabel("LAST CHANCE")
end)
add(0.4, function()
    H.check("last chance in two-player: cover for Player 2", S.view == "cover" and S.cover_seat == 1 and S.game.phase == PHASE.LAST_CHANCE)
    tapLabel("I am Player 2")
end)
add(0.5, function()
    H.check("Player 2 is told it is the final turn", S:hintText():find("LAST CHANCE") ~= nil, S:hintText())
    repaint()
    H.shot("ss-34-two-last-chance")
    -- Player 2 draws and ends; the round resolves
    tapLabel("pile0")
end)
add(0.4, function()
    tapLabel("primary")
end)
add(0.5, function()
    H.check("final turn ends the round", S.view == "round" and S.game.phase == PHASE.ROUND_OVER)
    H.check("two-player games do not touch the computer record", S.stats.played == S.mermaid_before[1] + 1)
    repaint()
    H.shot("ss-35-two-result")
    tapLabel("Next round")
end)
add(0.5, function()
    H.check("next round opens on a cover", S.view == "cover")
    tapLabel("I am Player " .. (S.cover_seat + 1))
end)

-- Beachcomber also finishes a game --------------------------------------------------------------------------------------------------------------
add(0.4, function()
    S.level = 0
    S:newGame("computer")
    S.game.score = { 36, 36 }
    game_done = false
    last_round_shot = true
end)
for _i = 1, 6 do add(0.15, botStep) end
add(0.5, function()
    H.check("a game against the Beachcomber finishes", game_done and S.game.phase == PHASE.GAME_OVER)
    H.check("record counted both games", S.stats.played == 3, S.stats.played)
    S.level = 1
    S:showMenu()
end)
add(0.8, function()
    H.shot("ss-36-menu-dialog")
    H.closeDialogs()
    S:showRules()
end)
add(0.8, function()
    H.shot("ss-37-rules-text")
    H.closeDialogs()
    S:newGame("computer")
    S:close()
end)
add(0.5, function()
    S = H.open("seasalt")
    H.check("reopens after close", S.view == "menu")
    H.check("record survives close", S.stats.played == 3, S.stats.played)
    S:close()
end)

H.run(steps)
