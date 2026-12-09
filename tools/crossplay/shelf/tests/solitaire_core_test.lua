-- Pure-logic tests for Solitaire (Klondike). Ports host-tests/solitaire/test_solitaire.cpp and checks the
-- deal and a scripted game against vectors generated from the C++ rules (solitaire_vectors.lua).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/solitaire_core_test.lua
local Core = require("shelf/items/solitaire/core")
local Deck = require("shelf/items/solitaire/deck")
local T = require("testlib")
local Vectors = require("solitaire_vectors")

local STOCK, WASTE, FF, FT = Core.STOCK, Core.WASTE, Core.FIRST_FOUNDATION, Core.FIRST_TABLEAU
local C, D, S, H = Deck.CLUBS, Deck.DIAMONDS, Deck.SPADES, Deck.HEARTS
local function card(suit, rank) return Deck.make(suit, rank) end

-- Every invariant a board must satisfy no matter what has been played. Returns nil or a message.
local function inconsistency(g)
    local seen, total = {}, 0
    for p = 1, Core.PILE_COUNT do
        for _i, c in ipairs(g.piles[p]) do
            local plain = Deck.faceDown(c)
            if Deck.rankOf(plain) >= 13 then return "rank out of range" end
            local index = Deck.index(plain)
            if seen[index] then return "card duplicated" end
            seen[index] = true
            total = total + 1
        end
    end
    if total ~= 52 then return "not 52 cards" end
    for f = 0, 3 do
        local pile = g.piles[FF + f]
        for k, c in ipairs(pile) do
            if Deck.rankOf(c) ~= k - 1 then return "foundation does not ascend from the ace" end
            if Deck.suitOf(c) ~= Deck.suitOf(pile[1]) then return "foundation mixes suits" end
        end
    end
    for t = 0, 6 do
        local pile = g.piles[FT + t]
        local saw_up = false
        for k, c in ipairs(pile) do
            local up = Deck.isFaceUp(c)
            if up then saw_up = true end
            if saw_up and not up then return "face-down card above a face-up one" end
            if k > 1 and up and Deck.isFaceUp(pile[k - 1]) then
                if Deck.rankOf(c) ~= Deck.rankOf(pile[k - 1]) - 1 then return "run does not descend" end
                if Deck.isRed(c) == Deck.isRed(pile[k - 1]) then return "run does not alternate" end
            end
        end
    end
    for _i, c in ipairs(g.piles[STOCK]) do if Deck.isFaceUp(c) then return "stock card face up" end end
    for _i, c in ipairs(g.piles[WASTE]) do if not Deck.isFaceUp(c) then return "waste card face down" end end
    return nil
end

local function consistent(g, name)
    local problem = inconsistency(g)
    T.ok(problem == nil, name .. (problem and (" (" .. problem .. ")") or ""))
end

-- A board builder: the whole deck parked face down in the stock and the last column, then cards
-- placed exactly where a test wants them (mirrors the C++ Board helper).
local Board = {}
Board.__index = Board
local SPARE = FT + 6

function Board.new()
    local b = setmetatable({ g = nil }, Board)
    local piles = {}
    for i = 1, Core.PILE_COUNT do piles[i] = {} end
    local pile = STOCK
    for suit = 0, 3 do
        for rank = 0, 12 do
            if #piles[pile] == 24 then pile = pile == STOCK and SPARE or pile - 1 end
            piles[pile][#piles[pile] + 1] = card(suit, rank)
        end
    end
    b.piles = piles
    b:commit()
    return b
end

function Board:commit()
    local data = { seed = 1, moves = 0, draw_three = false, piles = self.piles }
    self.g = Core.restore(data)
    assert(self.g, "board does not restore")
end

function Board:remove(c)
    local plain = Deck.faceDown(c)
    for p = 1, Core.PILE_COUNT do
        local pile = self.piles[p]
        for k = 1, #pile do
            if Deck.faceDown(pile[k]) == plain then table.remove(pile, k) return end
        end
    end
end

function Board:place(pile, c, up)
    self:remove(c)
    if up == nil then up = true end
    local list = self.piles[pile]
    list[#list + 1] = up and Deck.faceUp(c) or Deck.faceDown(c)
    self:commit()
end

function Board:placeOnly(pile, c, up)
    local list = self.piles[pile]
    while #list > 0 do
        local back = table.remove(list)
        local spare = self.piles[SPARE]
        spare[#spare + 1] = Deck.faceDown(back)
    end
    self:place(pile, c, up)
end

-- Deal ----------------------------------------------------------------------
do
    local g = Core.new(12345, false)
    consistent(g, "fresh deal is consistent")
    local ok = true
    for column = 0, 6 do
        local pile = g.piles[FT + column]
        ok = ok and #pile == column + 1
        for k, c in ipairs(pile) do ok = ok and (Deck.isFaceUp(c) == (k == #pile)) end
    end
    T.ok(ok, "tableau columns hold 1..7 cards with only the last face up")
    T.eq(#g.piles[STOCK], 24, "stock holds 24")
    T.eq(#g.piles[WASTE], 0, "waste starts empty")
    for f = 0, 3 do T.eq(#g.piles[FF + f], 0, "foundation " .. f .. " starts empty") end
    T.ok(not Core.won(g), "a fresh deal is not won")
    T.ok(not Core.canUndo(g), "nothing to undo on a fresh deal")
end

-- Seed ---------------------------------------------------------------------
do
    local a, b = Deck.shuffled(777), Deck.shuffled(777)
    local same = true
    for i = 1, 52 do same = same and a[i] == b[i] end
    T.ok(same, "the same seed shuffles the same deck")
    local o = Deck.shuffled(778)
    local diff = 0
    for i = 1, 52 do if o[i] ~= a[i] then diff = diff + 1 end end
    T.ok(diff > 20, "another seed shuffles differently (" .. diff .. " cards differ)")
    local z = Deck.shuffled(0)
    local in_order = 0
    for i = 1, 52 do if z[i] == Deck.make(math.floor((i - 1) / 13), (i - 1) % 13) then in_order = in_order + 1 end end
    T.ok(in_order < 52, "seed zero still shuffles")
    local fresh1, fresh2 = Deck.freshSeed(), Deck.freshSeed()
    T.ok(fresh1 ~= fresh2 and fresh1 > 0 and fresh1 < 2 ^ 32, "fresh seeds differ and fit 32 bits")
end

-- C++ vectors: deal and a scripted greedy game ------------------------------
local function step(g)
    -- Same policy as gen/solitaire/gen_vectors.cpp, with 1-based piles.
    for from = WASTE, Core.PILE_COUNT do
        if not Core.isFoundation(from) then
            local t = Core.foundationFor(g, from)
            if t and Core.move(g, from, t, 1) then return true end
        end
    end
    for from = WASTE, Core.PILE_COUNT do
        if not Core.isFoundation(from) then
            local pile = g.piles[from]
            for idx = 1, #pile do
                local run = Core.runLength(g, from, idx)
                if run > 0 then
                    for to = FT, Core.PILE_COUNT do
                        if to ~= from and not (#g.piles[to] == 0 and idx == 1) and Core.canMove(g, from, to, run) then
                            Core.move(g, from, to, run)
                            return true
                        end
                    end
                end
            end
        end
    end
    return Core.drawFromStock(g)
end

local function samePiles(g, want)
    for p = 1, Core.PILE_COUNT do
        local got, exp = g.piles[p], want[p]
        if #got ~= #exp then return false, "pile " .. p .. " length " .. #got .. " vs " .. #exp end
        for k = 1, #got do
            if got[k] ~= exp[k] then return false, "pile " .. p .. " card " .. k .. ": " .. got[k] .. " vs " .. exp[k] end
        end
    end
    return true
end

for _i, v in ipairs(Vectors) do
    local g = Core.new(v.seed, v.draw_three)
    local ok, why = samePiles(g, v.dealt)
    T.ok(ok, string.format("deal for seed %d (draw %d) matches the C++ deal%s", v.seed, v.draw_three and 3 or 1, ok and "" or (" " .. why)))
    local steps = 0
    while steps < 300 and not Core.won(g) and step(g) do steps = steps + 1 end
    ok, why = samePiles(g, v.played)
    T.ok(ok and g.moves == v.moves and steps == v.steps and Core.canAutoFinish(g) == v.can_finish,
        string.format("300-step scripted game for seed %d (draw %d) matches the C++ board%s", v.seed, v.draw_three and 3 or 1, ok and "" or (" " .. why)))
end

-- Tableau building ----------------------------------------------------------
do
    local b = Board.new()
    local A, B = FT, FT + 1
    b:place(A, card(S, 6))      -- black seven
    b:place(B, card(H, 5))      -- red six
    T.ok(Core.canMove(b.g, B, A, 1), "red six goes on black seven")
    T.ok(Core.move(b.g, B, A, 1), "move succeeds")
    consistent(b.g, "consistent after building")
    b:place(A, card(H, 5))      -- same stack in the builder: black seven, red six
    b:placeOnly(B, card(D, 4))
    T.ok(not Core.canMove(b.g, B, A, 1), "right rank, wrong colour is refused")
    b:placeOnly(B, card(S, 2))
    T.ok(not Core.canMove(b.g, B, A, 1), "right colour, wrong rank is refused")
    b:placeOnly(B, card(S, 4))
    T.ok(Core.canMove(b.g, B, A, 1), "black five on red six")
end

-- Empty column takes only a king -------------------------------------------
do
    local b = Board.new()
    local empty, source = FT + 3, FT
    local ok = true
    for rank = 0, 12 do
        b:place(source, card(H, rank))
        ok = ok and (Core.canMove(b.g, source, empty, 1) == (rank == 12))
    end
    T.ok(ok, "an empty column takes a king and nothing else")
end

-- Foundations ---------------------------------------------------------------
do
    local b = Board.new()
    local f, col = FF, FT
    b:placeOnly(col, card(H, 1))
    T.ok(not Core.canMove(b.g, col, f, 1), "a two cannot open a foundation")
    b:placeOnly(col, card(H, 0))
    T.ok(Core.move(b.g, col, f, 1), "an ace opens a foundation")
    b:placeOnly(f, card(H, 0))           -- same position in the builder
    b:placeOnly(col, card(D, 1))
    T.ok(not Core.canMove(b.g, col, f, 1), "wrong suit refused")
    b:placeOnly(col, card(H, 2))
    T.ok(not Core.canMove(b.g, col, f, 1), "skipping a rank refused")
    b:placeOnly(col, card(H, 1))
    T.ok(Core.canMove(b.g, col, f, 1), "next card of the suit accepted")
    -- A foundation never takes two cards at once.
    local b2 = Board.new()
    b2:placeOnly(FF, card(H, 0), true)    -- park an ace there to compare: put via tableau instead
    b2:placeOnly(col, card(H, 3))
    b2:place(col, card(S, 2))
    T.eq(Core.runLength(b2.g, col, 1), 2, "run of two on the column")
    T.ok(not Core.canMove(b2.g, col, f, 2), "a foundation never takes two cards")
end

-- Run length ---------------------------------------------------------------
do
    local b = Board.new()
    local col = FT
    b:place(col, card(C, 12), false)
    b:place(col, card(H, 8))
    b:place(col, card(S, 7))
    b:place(col, card(D, 6))
    T.eq(Core.runLength(b.g, col, 1), 0, "face down moves nothing")
    T.eq(Core.runLength(b.g, col, 2), 3, "three-card run")
    T.eq(Core.runLength(b.g, col, 3), 2, "two-card run")
    T.eq(Core.runLength(b.g, col, 4), 1, "top card")
    T.eq(Core.runLength(b.g, col, 5), 0, "past the end")
    b:place(col, card(H, 5))
    T.eq(Core.runLength(b.g, col, 2), 0, "same colour breaks the run")
    T.eq(Core.runLength(b.g, col, 5), 1, "the new top card alone")
    b:place(WASTE, card(H, 4))
    b:place(WASTE, card(S, 3))
    T.eq(Core.runLength(b.g, WASTE, 2), 1, "waste yields its top card")
    T.eq(Core.runLength(b.g, WASTE, 1), 0, "but nothing under it")
end

-- Moving a run -------------------------------------------------------------
do
    local b = Board.new()
    local from, to = FT, FT + 1
    b:place(from, card(H, 8)); b:place(from, card(S, 7)); b:place(from, card(D, 6))
    b:place(to, card(C, 9))
    T.ok(Core.canMove(b.g, from, to, 3), "nine-eight-seven run goes on the ten")
    T.ok(not Core.canMove(b.g, from, to, 2), "the eight alone does not fit the ten")
    T.ok(Core.move(b.g, from, to, 3), "run moves")
    T.eq(#b.g.piles[from], 0, "source emptied")
    T.eq(#b.g.piles[to], 4, "target holds four")
    consistent(b.g, "consistent after run move")
end

-- Flip and undo ------------------------------------------------------------
do
    local b = Board.new()
    local from, to = FT, FT + 1
    b:place(from, card(C, 4), false)
    b:place(from, card(H, 5))
    b:place(to, card(S, 6))
    T.ok(not Deck.isFaceUp(b.g.piles[from][1]), "buried card starts face down")
    T.ok(Core.move(b.g, from, to, 1), "move exposes it")
    T.ok(Deck.isFaceUp(b.g.piles[from][1]), "the move turned it face up")
    T.ok(Core.canUndo(b.g), "can undo")
    T.ok(Core.undo(b.g), "undo works")
    T.ok(not Deck.isFaceUp(b.g.piles[from][1]), "undo hides it again")
    T.eq(#b.g.piles[from], 2, "source restored")
    T.eq(#b.g.piles[to], 1, "target restored")
    T.eq(b.g.moves, 0, "move count restored")
    T.ok(not Core.canUndo(b.g), "nothing left to undo")
    T.ok(not Core.undo(b.g), "undo with nothing returns false")
    consistent(b.g, "consistent after undo")
end

-- Stock --------------------------------------------------------------------
do
    local g = Core.new(4242, false)
    local top = g.piles[STOCK][#g.piles[STOCK]]
    T.ok(Core.drawFromStock(g), "draw one")
    T.eq(#g.piles[STOCK], 23, "stock 23")
    T.eq(#g.piles[WASTE], 1, "waste 1")
    T.eq(Deck.faceDown(g.piles[WASTE][1]), Deck.faceDown(top), "the stock's top card went to the waste")
    T.ok(Deck.isFaceUp(g.piles[WASTE][1]), "waste card is face up")
    consistent(g, "consistent after draw")
    T.ok(Core.undo(g), "undo draw")
    T.eq(#g.piles[STOCK], 24, "stock back to 24")
    T.eq(#g.piles[WASTE], 0, "waste empty again")
    T.ok(not Deck.isFaceUp(g.piles[STOCK][24]), "stock card face down again")

    local g3 = Core.new(99, true)
    T.ok(g3.draw_three, "draw three flag")
    T.ok(Core.drawFromStock(g3), "draw three")
    T.eq(#g3.piles[WASTE], 3, "waste 3")
    T.eq(#g3.piles[STOCK], 21, "stock 21")
    T.ok(Core.undo(g3), "undo draw three")
    T.eq(#g3.piles[WASTE], 0, "waste empty")
    T.eq(#g3.piles[STOCK], 24, "stock 24")
    local all = true
    for _i = 1, 8 do all = all and Core.drawFromStock(g3) end
    T.ok(all, "eight draws of three")
    T.eq(#g3.piles[STOCK], 0, "stock empty after eight")
    T.eq(#g3.piles[WASTE], 24, "waste holds 24")
    consistent(g3, "consistent after dealing the whole stock")
end

-- Recycle ------------------------------------------------------------------
do
    local g = Core.new(31337, false)
    local order = {}
    for i = 1, 24 do
        T.ok(Core.drawFromStock(g), "draw " .. i)
        order[i] = Deck.faceDown(g.piles[WASTE][#g.piles[WASTE]])
    end
    T.eq(#g.piles[STOCK], 0, "stock empty")
    T.ok(Core.drawFromStock(g), "recycle")
    T.eq(#g.piles[STOCK], 24, "stock refilled")
    T.eq(#g.piles[WASTE], 0, "waste emptied")
    consistent(g, "consistent after recycle")
    local same = true
    for i = 1, 24 do
        Core.drawFromStock(g)
        same = same and Deck.faceDown(g.piles[WASTE][#g.piles[WASTE]]) == order[i]
    end
    T.ok(same, "the cards come round again in the same order")

    local other = Core.new(31337, false)
    for _i = 1, 24 do Core.drawFromStock(other) end
    Core.drawFromStock(other)
    T.ok(Core.undo(other), "undo the recycle")
    T.eq(#other.piles[WASTE], 24, "waste restored")
    T.eq(#other.piles[STOCK], 0, "stock empty")
    consistent(other, "consistent after undoing a recycle")

    -- A dead stock (nothing in stock or waste) is false, not an error.
    local b = Board.new()
    local data = Core.save(b.g)
    -- move the stock cards into foundation piles, as a legal-looking dead position
    local p = data.piles
    for _i = 1, #p[STOCK] do
        local c = table.remove(p[STOCK])
        local f = FF + ((_i - 1) % 4)
        p[f][#p[f] + 1] = c
    end
    local dead = Core.restore(data)
    T.ok(dead ~= nil and not Core.drawFromStock(dead), "empty stock and waste: draw returns false")
end

-- Auto finish --------------------------------------------------------------
do
    local piles = {}
    for i = 1, Core.PILE_COUNT do piles[i] = {} end
    for suit = 0, 3 do
        for rank = 12, 0, -1 do
            local col = piles[FT + suit]
            col[#col + 1] = Deck.faceUp(card(suit, rank))
        end
    end
    local g = Core.restore({ seed = 1, moves = 0, draw_three = false, piles = piles })
    T.ok(g ~= nil, "all-face-up board restores")
    T.ok(Core.canAutoFinish(g), "FINISH is offered when nothing is hidden")
    T.ok(not Core.won(g), "not yet won")
    T.eq(Core.autoPlay(g), 52, "auto play sends all 52 cards home")
    T.ok(Core.won(g), "won")
    T.ok(not Core.canAutoFinish(g), "nothing left to finish")
    consistent(g, "consistent after auto play")
    T.ok(not Core.canAutoFinish(Core.new(5, false)), "a fresh deal does not offer FINISH")
end

-- Save and restore ---------------------------------------------------------
do
    local g = Core.new(2024, true)
    for _i = 1, 5 do Core.drawFromStock(g) end
    Core.autoPlay(g)
    local data = Core.save(g)
    local r = Core.restore(data)
    T.ok(r ~= nil, "restores")
    T.eq(r.seed, g.seed, "seed kept")
    T.eq(r.draw_three, g.draw_three, "draw mode kept")
    T.eq(r.moves, g.moves, "move count kept")
    T.ok(samePiles(r, g.piles), "piles identical")
    consistent(r, "restored board consistent")
    T.ok(not Core.canUndo(r), "undo does not survive a save")

    local good = Core.save(Core.new(1, false))
    local function mutate(f)
        local copy = Core.save(Core.new(1, false))
        f(copy)
        return Core.restore(copy)
    end
    T.ok(mutate(function(d) d.piles[FT][1] = d.piles[STOCK][1] end) == nil, "duplicate card rejected")
    T.ok(mutate(function(d) d.piles[STOCK][1] = 14 end) == nil, "bad rank rejected")
    T.ok(mutate(function(d) d.piles[STOCK] = {} end) == nil, "short deck rejected")
    T.ok(mutate(function(d) d.piles[3] = nil end) == nil, "missing pile rejected")
    T.ok(Core.restore("rubbish") == nil, "non-table rejected")
    T.ok(Core.restore(good) ~= nil, "the good save still loads")
end

-- Undo depth ----------------------------------------------------------------
do
    local g = Core.new(8, false)
    for _i = 1, Core.UNDO_DEPTH * 3 do Core.drawFromStock(g) end
    consistent(g, "consistent after 288 stock taps")
    local undone = 0
    while Core.undo(g) do undone = undone + 1 end
    T.eq(undone, Core.UNDO_DEPTH, "undo is limited to 96 steps")
    consistent(g, "consistent after unwinding")
end

-- Soak: random legal play, checking every invariant after every move ---------
do
    local state = 0xC0FFEE
    local function rnd(n)
        state = Deck.nextRandom(state)
        return state % n
    end
    local wins, total_moves, bad = 0, 0, nil
    for deal = 0, 299 do
        local g = Core.new((deal * 2654435761 + 1) % 4294967296, deal % 2 == 0)
        for _step = 1, 220 do
            local options = {}
            for from = WASTE, Core.PILE_COUNT do
                local pile = g.piles[from]
                for idx = 1, #pile do
                    local run = Core.runLength(g, from, idx)
                    if run > 0 then
                        for to = FF, Core.PILE_COUNT do
                            if Core.canMove(g, from, to, run) then options[#options + 1] = { from, to, run } end
                        end
                    end
                end
            end
            local can_draw = #g.piles[STOCK] > 0 or #g.piles[WASTE] > 0
            if #options == 0 and not can_draw then break end
            if #options == 0 or (can_draw and rnd(4) == 0) then
                if not Core.drawFromStock(g) then bad = bad or "draw failed" end
            else
                local o = options[rnd(#options) + 1]
                if not Core.move(g, o[1], o[2], o[3]) then bad = bad or "legal move refused" end
            end
            total_moves = total_moves + 1
            bad = bad or inconsistency(g)
            if bad or Core.won(g) then break end
        end
        if Core.won(g) then wins = wins + 1 end
        while Core.undo(g) do bad = bad or inconsistency(g) end
        if bad then break end
    end
    T.ok(bad == nil, "soak: every board stayed valid" .. (bad and (" (" .. bad .. ")") or ""))
    T.ok(total_moves > 20000, "soak played " .. total_moves .. " moves, " .. wins .. " won by random play")
end

T.done()
