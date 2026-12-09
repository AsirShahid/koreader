-- UI test for Solitaire in headless KOReader.
--   KO_DISPLAY=:105 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/solitaire_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/solitaire/core")
local Deck = require("shelf/items/solitaire/deck")
local Store = require("shelf/lib/store")

Store.clear("solitaire")
local S
local STOCK, WASTE, FF, FT = Core.STOCK, Core.WASTE, Core.FIRST_FOUNDATION, Core.FIRST_TABLEAU

-- Body-local pixel position of card `c` of pile `p` (the card whose strip a finger would hit).
local function pos(p, c)
    local w, h = S:bodySize()
    local L = S:layout(w, h)
    if p == STOCK then return S:colX(L, 0) + L.card_w / 2, L.top_y + L.card_h / 2 end
    if p == WASTE then return S:colX(L, 1) + L.card_w / 2 + (S.game.draw_three and math.min(#S.game.piles[WASTE], 3) - 1 or 0) * L.waste_fan, L.top_y + L.card_h / 2 end
    if Core.isFoundation(p) then return S:colX(L, 3 + p - FF) + L.card_w / 2, L.top_y + L.card_h / 2 end
    local offs = S:offsets(L, p)
    local pile = S.game.piles[p]
    c = c or #pile
    if #pile == 0 then return S:colX(L, p - FT) + L.card_w / 2, L.tab_y + L.card_h / 2 end
    local bottom = c == #pile and L.card_h or (offs[c + 1] - offs[c])
    return S:colX(L, p - FT) + L.card_w / 2, L.tab_y + offs[c] + math.min(bottom, L.card_h) / 2 - (c == #pile and 0 or 0)
end

local function tapPile(p, c)
    local x, y = pos(p, c)
    H.tapBody(x, y)
end

local function button(key)
    local w, h = S:bodySize()
    local r = S:menuRects(w, h)[key]
    H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
end

local function legalMoves(g)
    local options = {}
    for from = WASTE, Core.PILE_COUNT do
        local pile = g.piles[from]
        if not Core.isFoundation(from) then
            for idx = 1, #pile do
                local run = Core.runLength(g, from, idx)
                if run > 0 then
                    for to = FF, Core.PILE_COUNT do
                        if Core.canMove(g, from, to, run) then options[#options + 1] = { from = from, to = to, idx = idx } end
                    end
                end
            end
        end
    end
    return options
end

local function allFaceUpBoard(ace_home)
    local piles = {}
    for i = 1, Core.PILE_COUNT do piles[i] = {} end
    for suit = 0, 3 do
        local top = ace_home and 8 or 12
        if ace_home then
            for rank = 0, 4 do piles[FF + suit][#piles[FF + suit] + 1] = Deck.faceUp(Deck.make(suit, rank)) end
        end
        for rank = 12, ace_home and 5 or 0, -1 do
            local col = piles[FT + suit]
            col[#col + 1] = Deck.faceUp(Deck.make(suit, rank))
        end
    end
    return Core.restore({ seed = 7, moves = 61, draw_three = false, piles = piles })
end

local moves_before_undo, saved_moves

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found
        for _i, it in ipairs(shelf:items("games")) do if it.id == "solitaire" then found = it end end
        H.check("Solitaire is listed under Games", found ~= nil)
        shelf:showFolder("games")
    end },
    { 1, function()
        H.shot("sol-00-games-shelf")
        H.closeDialogs()
        S = H.open("solitaire")
        H.check("screen opened", S and S.item_id == "solitaire" and not S.setup_error, S and S.setup_error)
        H.check("starts on the menu with no game", S.view == "menu" and not S.has_game)
        H.shot("sol-01-menu-fresh")
    end },
    { 0.5, function()
        button("deal")
        H.check("Deal starts a game on the board", S.view == "board" and S.game ~= nil and S.game.moves == 0)
        H.check("fresh deal has 24 in the stock", #S.game.piles[STOCK] == 24)
        H.check("title is still Solitaire", S.title == "Solitaire")
    end },
    { 0.8, function()
        H.shot("sol-02-start")
        tapPile(STOCK)
        H.check("tapping the stock turns a card", #S.game.piles[WASTE] == 1 and S.game.moves == 1, S.game.moves)
        -- Tap the waste card: a card that cannot go home is picked up (or sent if it can).
        local before = S.game.moves
        local top = S.game.piles[WASTE][1]
        tapPile(WASTE)
        if S.game.moves == before then
            H.check("tapping the waste card picks it up", S.selected ~= nil and S.selected.pile == WASTE)
            tapPile(WASTE)
            H.check("tapping the held pile puts it down", S.selected == nil)
        else
            H.check("an ace on the waste went straight to a foundation", Deck.rankOf(top) == 0)
        end
    end },
    { 0.5, function()
        -- Play 45 guided moves through taps: legal move if any, else turn the stock.
        S.rng_state = 99
        local n = 0
        local tapped_moves = 0
        for _step = 1, 45 do
            local g = S.game
            if Core.won(g) then break end
            local options = legalMoves(g)
            local before = g.moves
            if #options > 0 and _step % 5 ~= 0 then
                S.rng_state = Deck.nextRandom(S.rng_state)
                local o = options[S.rng_state % #options + 1]
                tapPile(o.from, o.idx)
                if S.selected then tapPile(o.to) end
                tapped_moves = tapped_moves + ((S.game.moves > before) and 1 or 0)
            else
                tapPile(STOCK)
                tapped_moves = tapped_moves + ((S.game.moves > before) and 1 or 0)
            end
            S.selected = nil
        end
        H.check("guided taps made moves", tapped_moves >= 20, tapped_moves)
        H.check("board has 52 cards", (function()
            local n = 0
            for p = 1, Core.PILE_COUNT do n = n + #S.game.piles[p] end
            return n == 52
        end)())
        H.shot("sol-03-mid-game")
    end },
    { 0.5, function()
        -- Select a card or run and look at the highlight.
        local picked
        for p = FT, Core.PILE_COUNT do
            local pile = S.game.piles[p]
            for idx = 1, #pile do
                if Core.runLength(S.game, p, idx) >= 2 then picked = { p, idx } break end
            end
            if picked then break end
        end
        picked = picked or { FT + 6, #S.game.piles[FT + 6] }
        S.selected = nil
        local before_moves = S.game.moves
        tapPile(picked[1], picked[2])
        H.check("tapping a run picks it up (or sends it home)", S.selected ~= nil or S.game.moves == before_moves + 1)
        H.shot("sol-04-selected")
        S.selected = nil
        moves_before_undo = S.game.moves
        H.press("Undo")
        H.check("Undo takes back a move", S.game.moves == moves_before_undo - 1, S.game.moves)
        H.check("page key forward turns the stock", (function()
            local before = S.game.moves
            H.key("LPgFwd")
            return S.game.moves == before + 1
        end)())
        H.key("LPgBack")
        H.check("page key back is undo", S.game.moves == moves_before_undo - 1, S.game.moves)
    end },
    { 0.5, function()
        -- Tap-to-foundation: an ace on the waste goes home when tapped.
        local piles = {}
        for i = 1, Core.PILE_COUNT do piles[i] = {} end
        local pick = {}
        for suit = 0, 3 do for rank = 0, 12 do pick[#pick + 1] = Deck.make(suit, rank) end end
        -- ace of hearts face up on the waste, everything else face down in the stock and one column
        local ah = Deck.make(Deck.HEARTS, 0)
        piles[WASTE][1] = Deck.faceUp(ah)
        for _i, c in ipairs(pick) do
            if c ~= ah then
                local dest = #piles[STOCK] < 24 and STOCK or (#piles[FT + 6] < 24 and FT + 6 or FT + 5)
                piles[dest][#piles[dest] + 1] = Deck.faceDown(c)
            end
        end
        S.game = Core.restore({ seed = 1, moves = 3, draw_three = false, piles = piles })
        H.check("crafted board loads", S.game ~= nil)
        S.has_game = true
        S.selected = nil
        S:refreshBody()
        tapPile(WASTE)
        H.check("tapping an ace sends it to a foundation", #S.game.piles[WASTE] == 0 and #S.game.piles[FF] == 1, #S.game.piles[FF])
    end },
    { 0.5, function()
        -- Worst case column: six face-down cards under a full king-to-ace run. It must fit the body, every
        -- rank must stay readable, and a tap on a middle card must hit that card.
        local piles = {}
        for i = 1, Core.PILE_COUNT do piles[i] = {} end
        local used = {}
        local col = piles[FT + 6]
        local run = { { Deck.SPADES, 12 }, { Deck.HEARTS, 11 }, { Deck.SPADES, 10 }, { Deck.HEARTS, 9 }, { Deck.SPADES, 8 }, { Deck.HEARTS, 7 },
                      { Deck.SPADES, 6 }, { Deck.HEARTS, 5 }, { Deck.SPADES, 4 }, { Deck.HEARTS, 3 }, { Deck.SPADES, 2 }, { Deck.HEARTS, 1 }, { Deck.SPADES, 0 } }
        local rest = {}
        for suit = 0, 3 do for rank = 0, 12 do rest[Deck.make(suit, rank)] = true end end
        for _i, r in ipairs(run) do rest[Deck.make(r[1], r[2])] = nil end
        local pool = {}
        for suit = 0, 3 do for rank = 0, 12 do local c = Deck.make(suit, rank); if rest[c] then pool[#pool + 1] = c end end end
        for k = 1, 6 do col[#col + 1] = Deck.faceDown(table.remove(pool)) end
        for _i, r in ipairs(run) do col[#col + 1] = Deck.faceUp(Deck.make(r[1], r[2])) end
        while #pool > 0 do
            local dest = #piles[STOCK] < 24 and STOCK or (#piles[FT + 5] < 12 and FT + 5 or FT + 4)
            piles[dest][#piles[dest] + 1] = Deck.faceDown(table.remove(pool))
        end
        S.game = Core.restore({ seed = 3, moves = 9, draw_three = false, piles = piles })
        H.check("tall-column board loads", S.game ~= nil)
        S.has_game = true
        S.selected = nil
        S:refreshBody()
        local w, h = S:bodySize()
        local L = S:layout(w, h)
        local offs = S:offsets(L, FT + 6)
        H.check("the tallest column fits the body", L.tab_y + offs[#offs] + L.card_h <= h, L.tab_y + offs[#offs] + L.card_h .. " of " .. h)
        local min_step = 1e9
        for c = 7, #offs - 1 do min_step = math.min(min_step, offs[c + 1] - offs[c]) end
        H.check("every covered rank keeps a readable strip", min_step >= 40, min_step)
        local pile, card = S:hit(S:colX(L, 6) + 20, L.tab_y + offs[10] + 5, w, h)
        H.check("a tap on a middle card of the run hits that card", pile == FT + 6 and card == 10, tostring(card))
        tapPile(FT + 6, 10)
        H.check("tapping a middle card picks up the run from there", S.selected and S.selected.index == 10)
    end },
    { 0.8, function()
        H.shot("sol-04b-tall-column")
        S.selected = nil
    end },
    { 0.5, function()
        -- The Finish button appears only when the game is decided.
        H.check("no Finish while cards are hidden", not S.finish_shown)
        S.game = allFaceUpBoard(true)
        S.has_game = true
        S.recorded = false
        S:syncFooter()
        H.check("Finish appears when everything is face up", S.finish_shown)
        S:refresh()
    end },
    { 0.8, function()
        H.shot("sol-05-finish-offered")
        local wins_before = S:stats().wins
        H.press("Finish")
        H.check("Finish sends all cards home and shows the win", S.view == "won" and Core.won(S.game), S.view)
        H.check("win recorded once", S:stats().wins == wins_before + 1 and S:stats().streak == 1)
        H.check("finished game is no longer saved", not S.has_game)
    end },
    { 0.8, function()
        H.shot("sol-06-won")
        button("table")
        H.check("Back to the table opens the menu", S.view == "menu")
        H.shot("sol-07-menu-after-win")
        -- Draw three.
        button("mode")
        H.check("mode button toggles turning three", S.draw_three == true)
        H.shot("sol-08-menu-three")
        button("deal")
        H.check("new deal is draw three", S.view == "board" and S.game.draw_three == true)
        tapPile(STOCK)
        H.check("draw three turns three cards", #S.game.piles[WASTE] == 3 and #S.game.piles[STOCK] == 21)
        tapPile(STOCK)
        tapPile(STOCK)
        H.shot("sol-09-draw-three")
    end },
    { 0.5, function()
        -- Abandoning a game in progress counts as a loss.
        local before = S:stats()
        H.press("New deal")
    end },
    { 0.8, function()
        H.shot("sol-10-confirm-new")
        local before = S:stats()
        H.press("New deal")
        local after = S:stats()
        H.check("abandoned game counts as played, not cleared", after.played == before.played + 1 and after.wins == before.wins and after.streak == 0)
        H.check("a fresh deal is on the board", S.view == "board" and S.game.moves == 0)
        tapPile(STOCK)
        saved_moves = S.game.moves
    end },
    { 0.5, function()
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("sol-11-screen-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("sol-12-rules")
        H.closeDialogs()
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("solitaire")
        H.check("state saved on close", saved and saved.game and saved.results and #saved.results == 2, saved and saved.results and #saved.results)
        S = H.open("solitaire")
        H.check("reopens on the menu offering the game in play", S.view == "menu" and S.has_game, S.view)
        H.check("saved game came back with its move count", S.game.moves == saved_moves, S.game and S.game.moves)
        H.check("draw-three setting came back", S.draw_three == true)
        H.check("record came back", S:stats().played == 2 and S:stats().wins == 1)
        H.shot("sol-13-reopened-menu")
        button("resume")
        H.check("Pick it up returns to the board", S.view == "board")
        H.shot("sol-14-resumed")
    end },
    { 0.5, function() S:close() end },
})
