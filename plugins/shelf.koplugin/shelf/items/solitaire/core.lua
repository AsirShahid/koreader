--[[--
Klondike solitaire rules. Pure Lua: no KOReader modules, so tests run under plain LuaJIT.
Port of CrossPlay src/apps_local/solitaire/SolitaireCore.{h,cpp}.

Piles are 1-based here: STOCK = 1, WASTE = 2, FOUNDATION 3..6, TABLEAU 7..13 (the C++ numbers them from 0).
A pile is an array of cards (see deck.lua); index 1 is the bottom, the last entry is the top.
The deal, shuffle (xorshift32 from the seed) and every rule match the C++ exactly: one seed gives the
same game in both.

    local g = Core.new(seed, draw_three)
    Core.move(g, from, to, count)   -- true if legal and done
    Core.drawFromStock(g)
    Core.undo(g)
    local data = Core.save(g); local g2 = Core.restore(data)
]]

local Deck = require("shelf/items/solitaire/deck")

local Core = {
    STOCK = 1,
    WASTE = 2,
    FIRST_FOUNDATION = 3,
    FOUNDATIONS = 4,
    FIRST_TABLEAU = 7,
    TABLEAUS = 7,
    PILE_COUNT = 13,
    UNDO_DEPTH = 96,
}

local STOCK, WASTE, FF, FT, PILES = Core.STOCK, Core.WASTE, Core.FIRST_FOUNDATION, Core.FIRST_TABLEAU, Core.PILE_COUNT
local isFaceUp, faceUp, faceDown, rankOf, suitOf, isRed = Deck.isFaceUp, Deck.faceUp, Deck.faceDown, Deck.rankOf, Deck.suitOf, Deck.isRed

function Core.isTableau(p) return p >= FT and p < FT + Core.TABLEAUS end
function Core.isFoundation(p) return p >= FF and p < FF + Core.FOUNDATIONS end

--- Deals a new game from `seed` (an unsigned 32-bit number). draw_three: stock taps turn three cards.
function Core.new(seed, draw_three)
    local g = { piles = {}, undo_stack = {}, moves = 0, seed = seed, draw_three = draw_three and true or false }
    for i = 1, PILES do g.piles[i] = {} end
    local deck = Deck.shuffled(seed)
    local nxt = 1
    for column = 0, Core.TABLEAUS - 1 do
        local pile = g.piles[FT + column]
        for row = 0, column do
            local card = deck[nxt]
            nxt = nxt + 1
            -- Only the last card of each column starts face up: 28 down, 24 in the stock.
            pile[#pile + 1] = row == column and faceUp(card) or faceDown(card)
        end
    end
    local stock = g.piles[STOCK]
    while nxt <= 52 do
        stock[#stock + 1] = faceDown(deck[nxt])
        nxt = nxt + 1
    end
    return g
end

function Core.won(g)
    for i = 0, Core.FOUNDATIONS - 1 do
        if #g.piles[FF + i] ~= 13 then return false end
    end
    return true
end

local function acceptsOnFoundation(g, foundation, card)
    local pile = g.piles[foundation]
    if #pile == 0 then return rankOf(card) == 0 end
    local top = pile[#pile]
    return suitOf(top) == suitOf(card) and rankOf(card) == rankOf(top) + 1
end

local function acceptsOnTableau(g, tableau, card)
    local pile = g.piles[tableau]
    -- An empty column takes a king and nothing else.
    if #pile == 0 then return rankOf(card) == 12 end
    local top = pile[#pile]
    if not isFaceUp(top) then return false end
    return isRed(top) ~= isRed(card) and rankOf(card) == rankOf(top) - 1
end

--- How many cards from index `ci` up pile `p` form a legal movable run (0 when nothing there can move).
function Core.runLength(g, p, ci)
    local pile = g.piles[p]
    if not pile or ci < 1 or ci > #pile then return 0 end
    if not isFaceUp(pile[ci]) then return 0 end
    -- Only a tableau lets you take more than the top card, and only for a descending alternating run.
    if not Core.isTableau(p) then return ci == #pile and 1 or 0 end
    for i = ci, #pile - 1 do
        local upper, lower = pile[i], pile[i + 1]
        if not isFaceUp(lower) then return 0 end
        if isRed(upper) == isRed(lower) then return 0 end
        if rankOf(lower) ~= rankOf(upper) - 1 then return 0 end
    end
    return #pile - ci + 1
end

--- Whether `count` cards taken from the top of `from` may land on `to`.
function Core.canMove(g, from, to, count)
    if from < 1 or from > PILES or to < 1 or to > PILES then return false end
    if from == to or count <= 0 then return false end
    if to == STOCK or to == WASTE then return false end
    local source = g.piles[from]
    if count > #source then return false end
    if from == STOCK then return false end      -- the stock is only dealt from, never dragged
    local first = #source - count + 1
    if Core.runLength(g, from, first) ~= count then return false end
    local moving = source[first]
    if Core.isFoundation(to) then
        return count == 1 and acceptsOnFoundation(g, to, moving)   -- one card at a time
    end
    return acceptsOnTableau(g, to, moving)
end

local function pushUndo(g, record)
    local stack = g.undo_stack
    if #stack == Core.UNDO_DEPTH then table.remove(stack, 1) end   -- drop the oldest rather than refuse a move
    stack[#stack + 1] = record
end

--- Performs the move if legal. Exposing a face-down tableau card turns it over (undo turns it back).
function Core.move(g, from, to, count)
    if not Core.canMove(g, from, to, count) then return false end
    local source, target = g.piles[from], g.piles[to]
    local first = #source - count + 1
    for i = 0, count - 1 do target[#target + 1] = source[first + i] end
    for i = #source, first, -1 do source[i] = nil end
    local record = { from = from, to = to, count = count, flipped = false }
    if Core.isTableau(from) and #source > 0 and not isFaceUp(source[#source]) then
        source[#source] = faceUp(source[#source])
        record.flipped = true
    end
    pushUndo(g, record)
    g.moves = g.moves + 1
    return true
end

--- The stock tap: turns one (or three) cards onto the waste, or recycles the waste when the stock is empty.
-- False only when both are empty.
function Core.drawFromStock(g)
    local stock, waste = g.piles[STOCK], g.piles[WASTE]
    if #stock == 0 then
        if #waste == 0 then return false end
        -- Recycling reverses the waste back so the cards come round again in the same rotation.
        for i = #waste, 1, -1 do
            stock[#stock + 1] = faceDown(waste[i])
            waste[i] = nil
        end
        pushUndo(g, { stock = true, count = 0 })
        g.moves = g.moves + 1
        return true
    end
    local wanted = g.draw_three and 3 or 1
    local dealt = 0
    while dealt < wanted and #stock > 0 do
        waste[#waste + 1] = faceUp(stock[#stock])
        stock[#stock] = nil
        dealt = dealt + 1
    end
    pushUndo(g, { stock = true, count = dealt })
    g.moves = g.moves + 1
    return true
end

--- The foundation pile the top card of `from` can go to, or nil.
function Core.foundationFor(g, from)
    if from < 1 or from > PILES then return nil end
    local source = g.piles[from]
    if #source == 0 then return nil end
    if not isFaceUp(source[#source]) then return nil end
    for i = 0, Core.FOUNDATIONS - 1 do
        local foundation = FF + i
        if foundation ~= from and Core.canMove(g, from, foundation, 1) then return foundation end
    end
    return nil
end

--- True when every card is face up and the stock is empty: the game is decided, so FINISH is offered.
function Core.canAutoFinish(g)
    if Core.won(g) then return false end
    if #g.piles[STOCK] > 0 then return false end
    for i = 0, Core.TABLEAUS - 1 do
        for _i, card in ipairs(g.piles[FT + i]) do
            if not isFaceUp(card) then return false end
        end
    end
    return true
end

--- Plays every foundation move available, repeatedly. Returns how many cards it moved.
function Core.autoPlay(g)
    local moved = 0
    local progress = true
    while progress do
        progress = false
        -- The waste first, then the tableau left to right.
        for source = WASTE, PILES do
            if not Core.isFoundation(source) then
                local target = Core.foundationFor(g, source)
                if target and Core.move(g, source, target, 1) then
                    moved = moved + 1
                    progress = true
                end
            end
        end
    end
    return moved
end

function Core.canUndo(g) return #g.undo_stack > 0 end

function Core.undo(g)
    local stack = g.undo_stack
    if #stack == 0 then return false end
    local record = stack[#stack]
    stack[#stack] = nil
    g.moves = g.moves - 1
    if record.stock then
        local stock, waste = g.piles[STOCK], g.piles[WASTE]
        if record.count == 0 then
            for i = #stock, 1, -1 do
                waste[#waste + 1] = faceUp(stock[i])
                stock[i] = nil
            end
        else
            for _i = 1, record.count do
                stock[#stock + 1] = faceDown(waste[#waste])
                waste[#waste] = nil
            end
        end
        return true
    end
    local source, target = g.piles[record.from], g.piles[record.to]
    if record.flipped and #source > 0 then source[#source] = faceDown(source[#source]) end
    local first = #target - record.count + 1
    for i = 0, record.count - 1 do source[#source + 1] = target[first + i] end
    for i = #target, first, -1 do target[i] = nil end
    return true
end

--- Plain-data snapshot for Store. Undo does not survive a save (same as the C++).
function Core.save(g)
    local data = { seed = g.seed, moves = math.max(0, g.moves), draw_three = g.draw_three, piles = {} }
    for i = 1, PILES do
        local copy = {}
        for k, card in ipairs(g.piles[i]) do copy[k] = card end
        data.piles[i] = copy
    end
    return data
end

--- Rebuilds a game from Core.save data, or returns nil when it is not a possible position.
function Core.restore(data)
    if type(data) ~= "table" or type(data.piles) ~= "table" then return nil end
    local seen = {}
    for i = 1, PILES do
        local pile = data.piles[i]
        if type(pile) ~= "table" or #pile > 24 + 13 then return nil end   -- generous cap; a tableau tops out near 19
        for _k, card in ipairs(pile) do
            if type(card) ~= "number" or card ~= math.floor(card) or card < 0 or card > 255 then return nil end
            local plain = faceDown(card)
            if rankOf(plain) >= 13 then return nil end
            local index = Deck.index(plain)
            if seen[index] then return nil end
            seen[index] = true
        end
    end
    for index = 0, 51 do
        if not seen[index] then return nil end
    end
    local g = { piles = {}, undo_stack = {}, moves = tonumber(data.moves) or 0, seed = tonumber(data.seed) or 0,
               draw_three = data.draw_three and true or false }
    for i = 1, PILES do
        g.piles[i] = {}
        for k, card in ipairs(data.piles[i]) do g.piles[i][k] = card end
    end
    return g
end

return Core
