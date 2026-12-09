--[[--
Sea Salt & Paper: the rules. Port of CrossPlay's SeaSaltCore (src/apps_local/seasalt).

Pure Lua, no KOReader requires. Everything is numbered as in the C++ so the two can be compared
card for card: cards 0..57, kinds 0..13, colours 0..10, seats 0 and 1.

    local Core = require("shelf/items/seasalt/core")
    local g = Core.new()               -- a Game (metatable methods below)
    g:newGame(seed, starter)
    g:takeFromDeck(); g:keepDrawn(0); g:discardTo(1); g:playDuo(a, b); g:endTurn(); g:endRound(true)

Every action is legal in exactly one Step and returns false (changing nothing) otherwise.
The state is plain data (`Core.serialize` / `Core.restore`) so a game can be saved and resumed.
]]

local bit = require("bit")

local Core = {}

-- The fourteen card faces (0-based, as in the C++) ---------------------------------------------
local K = {
    CRAB = 0, BOAT = 1, FISH = 2, SWIMMER = 3, SHARK = 4, SHELL = 5, OCTOPUS = 6, PENGUIN = 7,
    SAILOR = 8, MERMAID = 9, LIGHTHOUSE = 10, SHOAL = 11, COLONY = 12, CAPTAIN = 13,
}
Core.K = K
Core.KIND_COUNT = 14
Core.KIND_SUPPLY = { [0] = 9, 8, 7, 5, 5, 6, 5, 3, 2, 4, 1, 1, 1, 1 }
Core.CARDS = 58

-- Names as shown on this device. The C++ shows TURTLE, GULL and NEST because its icon set has no
-- octopus or penguin; the rulebook names are in `RULEBOOK_NAME`.
Core.KIND_NAME = {
    [0] = "Crab", "Boat", "Fish", "Swimmer", "Shark", "Shell", "Turtle", "Gull", "Sailor", "Mermaid",
    "Lighthouse", "Shoal", "Nest", "Captain",
}
Core.KIND_NAME_PLURAL = {
    [0] = "Crabs", "Boats", "Fish", "Swimmers", "Sharks", "Shells", "Turtles", "Gulls", "Sailors", "Mermaids",
    "Lighthouse", "Shoal", "Nest", "Captain",
}
Core.RULEBOOK_NAME = { [6] = "octopus", [7] = "penguin", [12] = "penguin colony" }

function Core.isDuo(k) return k <= K.SHARK end
function Core.isCollector(k) return k >= K.SHELL and k <= K.SAILOR end
function Core.isMultiplier(k) return k >= K.LIGHTHOUSE end

-- Collector payouts indexed by how many you hold (index 0 = none).
local SHELL = { [0] = 0, 0, 2, 4, 6, 8, 10 }
local OCTOPUS = { [0] = 0, 0, 3, 6, 9, 12 }
local PENGUIN = { [0] = 0, 1, 3, 5 }
local SAILOR = { [0] = 0, 0, 5 }
Core.SHELL_SCORE, Core.OCTOPUS_SCORE, Core.PENGUIN_SCORE, Core.SAILOR_SCORE = SHELL, OCTOPUS, PENGUIN, SAILOR

Core.TARGET_SCORE = 40
Core.MIN_TO_END_ROUND = 7
Core.SEATS = 2
Core.PILES = 2
Core.MERMAIDS_TO_WIN = 4
Core.NO_CARD = 255
Core.NO_SEAT = 255
local NO_CARD, NO_SEAT = Core.NO_CARD, Core.NO_SEAT
local function half(n) return math.floor(n / 2) end

-- Where a card is.
local P = { DECK = 0, HAND0 = 1, HAND1 = 2, TABLE0 = 3, TABLE1 = 4, PILEA = 5, PILEB = 6, DRAWN = 7 }
Core.P = P
Core.PLACE_COUNT = 8
local function handOf(seat) return P.HAND0 + seat end
local function tableOf(seat) return P.TABLE0 + seat end
local function pileAt(pile) return P.PILEA + pile end
Core.handOf, Core.tableOf, Core.pileAt = handOf, tableOf, pileAt

Core.PHASE = { PLAYING = 0, LAST_CHANCE = 1, ROUND_OVER = 2, GAME_OVER = 3 }
Core.STEP = { TAKE = 0, CHOOSE_KEEP = 1, CHOOSE_PILE = 2, PLAY = 3, CRAB_PILE = 4, CRAB_PICK = 5 }
local PHASE, STEP = Core.PHASE, Core.STEP

-- The 58 printed cards: face and colour (cards are grouped by face, in kind order) -------------
local CARD_KIND = {}
do
    local at = 0
    for k = 0, 13 do
        for _i = 1, Core.KIND_SUPPLY[k] do CARD_KIND[at] = k; at = at + 1 end
    end
end
-- Eleven colours, in descending order of how many cards carry them (official box names).
Core.COLOUR_COUNT = 11
Core.COLOUR_NAME = {
    [0] = "Dark blue", "Light blue", "Black", "Yellow", "Light green", "White", "Purple", "Light grey",
    "Light orange", "Light pink", "Orange",
}
Core.COLOUR_SUPPLY = { [0] = 9, 9, 8, 8, 6, 4, 4, 4, 3, 2, 1 }
local CARD_COLOUR = {
    [0] = 0, 0, 1, 1, 2, 3, 3, 4, 7,  -- crab
    0, 0, 1, 1, 2, 2, 3, 3,           -- boat
    0, 0, 1, 2, 2, 3, 4,              -- fish
    0, 1, 2, 3, 8,                    -- swimmer
    0, 1, 2, 4, 6,                    -- shark
    0, 1, 2, 3, 4, 7,                 -- shell
    1, 3, 4, 6, 7,                    -- octopus
    6, 8, 9,                          -- penguin
    9, 10,                            -- sailor
    5, 5, 5, 5,                       -- mermaid
    6, 7, 4, 8,                       -- lighthouse, shoal, colony, captain
}
Core.CARD_KIND, Core.CARD_COLOUR = CARD_KIND, CARD_COLOUR

function Core.kindOf(card) return CARD_KIND[card] end
function Core.colourOf(card) return CARD_COLOUR[card] end

function Core.firstCardOf(kind)
    local at = 0
    for k = 0, kind - 1 do at = at + Core.KIND_SUPPLY[k] end
    return at
end

-- Random numbers: xorshift32, exactly as the C++ (so a seed deals the same deck) ----------------
local TWO32 = 4294967296

local function mul32(a, b)
    local ah, al = math.floor(a / 65536), a % 65536
    return (al * b + ((ah * b) % 65536) * 65536) % TWO32
end

local function nextRandom(state)
    state = bit.bxor(state, bit.lshift(state, 13)) % TWO32
    state = bit.bxor(state, bit.rshift(state, 17)) % TWO32
    state = bit.bxor(state, bit.lshift(state, 5)) % TWO32
    return state
end
Core.nextRandom = nextRandom

local function streamFor(seed, stream)
    local s = bit.bxor(seed, mul32(0x9E3779B9, (stream + 1) % TWO32)) % TWO32
    if s == 0 then return 0x1234567 end
    return s
end

local function stealStream(g)
    local s = streamFor(g.seed, 64 + g.seqNext)
    s = bit.bxor(s, mul32(0x85EBCA6B, g.deckNext + 1)) % TWO32
    s = bit.bxor(s, mul32(0xC2B2AE35, g.turn + 1)) % TWO32
    s = nextRandom(s)
    if s == 0 then return 0x9E3779B9 end
    return s
end

local function shuffled(seed)
    local order = {}
    for i = 0, 57 do order[i] = i end
    local state = streamFor(seed, 0)
    for i = 57, 1, -1 do
        state = nextRandom(state)
        local j = state % (i + 1)
        order[i], order[j] = order[j], order[i]
    end
    return order
end
Core.shuffled = shuffled

-- The game ----------------------------------------------------------------------------------------
local Game = {}
Game.__index = Game
Core.Game = Game

function Core.new()
    local g = setmetatable({
        seed = 0, place = {}, seq = {}, seqNext = 1, deckNext = 0, score = { 0, 0 },
        turn = 0, roundStarter = 0, phase = PHASE.PLAYING, step = STEP.TAKE, round = 1,
        ender = NO_SEAT, betWasLastChance = 0, owedFinalTurns = { 0, 0 },
        drawn = { NO_CARD, NO_CARD }, pendingDiscard = NO_CARD, crabPile = 0,
        revealed = { 0, 0 }, extraTurns = 0, order = shuffled(1),
    }, Game)
    for c = 0, 57 do g.place[c] = P.DECK; g.seq[c] = 0 end
    return g
end

function Game:copy()
    local n = setmetatable({}, Game)
    for k, v in pairs(self) do
        if type(v) == "table" then
            local t = {}
            for k2, v2 in pairs(v) do t[k2] = v2 end
            n[k] = t
        else
            n[k] = v
        end
    end
    return n
end

function Game:cardAt(index) return self.order[index] end

-- Shuffles all 58, deals nothing to hands, turns the first two cards up as the two discard piles.
function Game:deal(roundSeed, starter)
    self.seed = roundSeed
    self.order = shuffled(roundSeed)
    for c = 0, 57 do self.place[c] = P.DECK; self.seq[c] = 0 end
    self.seqNext = 1
    self.deckNext = 0
    for p = 0, 1 do
        local card = self.order[self.deckNext]
        self.deckNext = self.deckNext + 1
        self.place[card] = pileAt(p)
        self.seq[card] = self.seqNext
        self.seqNext = self.seqNext + 1
    end
    self.turn = starter
    self.roundStarter = starter
    self.phase = PHASE.PLAYING
    self.step = STEP.TAKE
    self.ender = NO_SEAT
    self.betWasLastChance = 0
    self.owedFinalTurns = { 0, 0 }
    self.drawn = { NO_CARD, NO_CARD }
    self.pendingDiscard = NO_CARD
    self.crabPile = 0
    self.revealed = { 0, 0 }
    self.extraTurns = 0
end

function Game:newGame(roundSeed, starter)
    self.score = { 0, 0 }
    self.round = 1
    self:deal(roundSeed, starter)
end

--- Starts the next round after RoundOver: the player after the one who ended starts it.
function Game:nextRound(roundSeed)
    local starter
    if self.ender ~= NO_SEAT then starter = 1 - self.ender else starter = 1 - self.roundStarter end
    local s0, s1, round = self.score[1], self.score[2], self.round
    self:deal(roundSeed, starter)
    self.score = { s0, s1 }
    self.round = round + 1
end

-- Counting ----------------------------------------------------------------------------------------

function Game:countIn(where, kind)
    local n = 0
    for c = 0, 57 do
        if self.place[c] == where and CARD_KIND[c] == kind then n = n + 1 end
    end
    return n
end

function Game:countHeld(seat, kind)
    return self:countIn(handOf(seat), kind) + self:countIn(tableOf(seat), kind)
end

function Game:countHeldColour(seat, colour)
    local hand, table_ = handOf(seat), tableOf(seat)
    local n = 0
    for c = 0, 57 do
        local p = self.place[c]
        if (p == hand or p == table_) and CARD_COLOUR[c] == colour then n = n + 1 end
    end
    return n
end

local function countPlace(g, where)
    local n = 0
    for c = 0, 57 do if g.place[c] == where then n = n + 1 end end
    return n
end

function Game:handSize(seat) return countPlace(self, handOf(seat)) end
function Game:tableSize(seat) return countPlace(self, tableOf(seat)) end
function Game:pileSize(pile) return countPlace(self, pileAt(pile)) end
function Game:deckRemaining() return 58 - self.deckNext end

--- Top card of a pile (highest sequence number), or NO_CARD when empty.
function Game:pileTop(pile)
    local w = pileAt(pile)
    local best, bestSeq = NO_CARD, 0
    for c = 0, 57 do
        if self.place[c] == w and self.seq[c] >= bestSeq then bestSeq = self.seq[c]; best = c end
    end
    return best
end

--- Cards in a pile, bottom to top.
function Game:pileCards(pile)
    local w = pileAt(pile)
    local list = {}
    for c = 0, 57 do if self.place[c] == w then list[#list + 1] = c end end
    table.sort(list, function(a, b) return self.seq[a] < self.seq[b] end)
    return list
end

--- Card ids at a place, in id order.
function Game:cardsAt(where)
    local list = {}
    for c = 0, 57 do if self.place[c] == where then list[#list + 1] = c end end
    return list
end

-- Scoring ------------------------------------------------------------------------------------------

--- Per-group breakdown of a seat's card points, hand plus table. Returns an array of
--- { kind = first kind of the group, count = cards held, points = n, what = "pairs" | ... }
--- whose points add up to cardPoints.
function Game:parts(seat)
    local rows = {}
    local function add(kind, count, points, what)
        if count > 0 then rows[#rows + 1] = { kind = kind, count = count, points = points, what = what } end
    end
    local crab, boat, fish = self:countHeld(seat, K.CRAB), self:countHeld(seat, K.BOAT), self:countHeld(seat, K.FISH)
    local sw, sh = self:countHeld(seat, K.SWIMMER), self:countHeld(seat, K.SHARK)
    add(K.CRAB, crab, half(crab), "pair")
    add(K.BOAT, boat, half(boat), "pair")
    add(K.FISH, fish, half(fish), "pair")
    if sw > 0 or sh > 0 then
        rows[#rows + 1] = { kind = K.SWIMMER, count = sw, count2 = sh, points = sw < sh and sw or sh, what = "combo" }
    end
    local shells = self:countHeld(seat, K.SHELL)
    local octo = self:countHeld(seat, K.OCTOPUS)
    local peng = self:countHeld(seat, K.PENGUIN)
    local sail = self:countHeld(seat, K.SAILOR)
    add(K.SHELL, shells, SHELL[shells], "set")
    add(K.OCTOPUS, octo, OCTOPUS[octo], "set")
    add(K.PENGUIN, peng, PENGUIN[peng], "set")
    add(K.SAILOR, sail, SAILOR[sail], "set")
    -- Mermaids: each takes a different colour, the n largest groups.
    local mermaids = self:countHeld(seat, K.MERMAID)
    if mermaids > 0 then
        local perColour = {}
        for i = 0, 10 do perColour[i] = self:countHeldColour(seat, i) end
        local pts = 0
        for _i = 1, mermaids do
            local best, bestAt = 0, -1
            for i = 0, 10 do
                if perColour[i] > best then best = perColour[i]; bestAt = i end
            end
            if bestAt < 0 then break end
            pts = pts + best
            perColour[bestAt] = 0
        end
        add(K.MERMAID, mermaids, pts, "colours")
    end
    if self:countHeld(seat, K.LIGHTHOUSE) > 0 then add(K.LIGHTHOUSE, 1, boat, "per boat") end
    if self:countHeld(seat, K.SHOAL) > 0 then add(K.SHOAL, 1, fish, "per fish") end
    if self:countHeld(seat, K.COLONY) > 0 then add(K.COLONY, 1, 2 * peng, "per gull") end
    if self:countHeld(seat, K.CAPTAIN) > 0 then add(K.CAPTAIN, 1, 3 * sail, "per sailor") end
    return rows
end

--- What a seat's cards are worth right now, hand plus table. No colour bonus.
function Game:cardPoints(seat)
    local total = 0
    for _i, row in ipairs(self:parts(seat)) do total = total + row.points end
    return total
end

--- 1 point per card of the colour held most. Paid only in a LAST CHANCE round.
function Game:colourBonus(seat)
    local best = 0
    for i = 0, 10 do
        local n = self:countHeldColour(seat, i)
        if n > best then best = n end
    end
    return best
end

--- The colour held most (ties: the earlier, more common colour) and how many; nil, 0 when none.
function Game:bestColour(seat)
    local best, at = 0, nil
    for i = 0, 10 do
        local n = self:countHeldColour(seat, i)
        if n > best then best = n; at = i end
    end
    return at, best
end

function Game:betWon()
    if self.ender == NO_SEAT then return false end
    return self:cardPoints(self.ender) >= self:cardPoints(1 - self.ender)  -- a tie is the ender's
end

--- What the seat banks, given how the round ended. Valid once the phase is RoundOver or GameOver.
function Game:roundScore(seat)
    if self.ender == NO_SEAT then return 0 end  -- the deck ran out: nobody scores
    if self.betWasLastChance == 0 then return self:cardPoints(seat) end
    local won = self:betWon()
    if seat == self.ender then
        return won and (self:cardPoints(seat) + self:colourBonus(seat)) or self:colourBonus(seat)
    end
    return won and self:colourBonus(seat) or self:cardPoints(seat)
end

--- How a finished round pays one seat: { cards, bonus, paidCards, paidBonus, banked }. `cards` and `bonus`
--- are what the seat holds; `paidCards`/`paidBonus` say which of them the round's ending actually pays.
function Game:roundDetail(seat)
    local d = { cards = self:cardPoints(seat), bonus = self:colourBonus(seat), paidCards = false, paidBonus = false }
    if self.ender ~= NO_SEAT then
        if self.betWasLastChance == 0 then
            d.paidCards = true
        else
            local won = self:betWon()
            if seat == self.ender then
                d.paidCards, d.paidBonus = won, true
            else
                d.paidCards, d.paidBonus = not won, won
            end
        end
    end
    d.banked = (d.paidCards and d.cards or 0) + (d.paidBonus and d.bonus or 0)
    return d
end

function Game:mayEndRound(seat) return self:cardPoints(seat) >= Core.MIN_TO_END_ROUND end

function Game:mermaidsHeld(seat) return self:countIn(handOf(seat), K.MERMAID) end

--- -1 until somebody has won. Holding all four mermaids wins at once.
function Game:matchWinner()
    for s = 0, 1 do
        if self:mermaidsHeld(s) == Core.MERMAIDS_TO_WIN then return s end
    end
    if self.phase ~= PHASE.GAME_OVER then return -1 end
    if self.score[1] == self.score[2] then return 1 - self.roundStarter end  -- tie: who played last
    return self.score[1] > self.score[2] and 0 or 1
end

--- Playable pairs per duo kind (swimmer and shark share one count).
function Game:playablePairs(seat, kind)
    local hand = handOf(seat)
    if kind == K.CRAB or kind == K.BOAT or kind == K.FISH then return half(self:countIn(hand, kind)) end
    if kind == K.SWIMMER or kind == K.SHARK then
        local sw, sh = self:countIn(hand, K.SWIMMER), self:countIn(hand, K.SHARK)
        return sw < sh and sw or sh
    end
    return 0
end

--- Does this pair of cards make a duo? (crab+crab, boat+boat, fish+fish, swimmer+shark)
function Core.isPair(a, b)
    if a == b then return false end
    local ka, kb = CARD_KIND[a], CARD_KIND[b]
    if ka == kb then return ka == K.CRAB or ka == K.BOAT or ka == K.FISH end
    return (ka == K.SWIMMER and kb == K.SHARK) or (ka == K.SHARK and kb == K.SWIMMER)
end

--- What the corner number on a card shows: the points its group is worth to `seat` (as C++ groupPoints).
function Game:groupPoints(card, seat)
    local kind = CARD_KIND[card]
    local held = self:countHeld(seat, kind)
    if kind == K.CRAB or kind == K.BOAT or kind == K.FISH then return half(held) end
    if kind == K.SWIMMER or kind == K.SHARK then
        local sw, sh = self:countHeld(seat, K.SWIMMER), self:countHeld(seat, K.SHARK)
        return sw < sh and sw or sh
    end
    if kind == K.SHELL then return SHELL[held] end
    if kind == K.OCTOPUS then return OCTOPUS[held] end
    if kind == K.PENGUIN then return PENGUIN[held] end
    if kind == K.SAILOR then return SAILOR[held] end
    if kind == K.LIGHTHOUSE then return self:countHeld(seat, K.BOAT) end
    if kind == K.SHOAL then return self:countHeld(seat, K.FISH) end
    if kind == K.COLONY then return 2 * self:countHeld(seat, K.PENGUIN) end
    if kind == K.CAPTAIN then return 3 * self:countHeld(seat, K.SAILOR) end
    if kind == K.MERMAID then
        for _i, row in ipairs(self:parts(seat)) do
            if row.kind == K.MERMAID then return row.points end
        end
    end
    return 0
end

-- Playing --------------------------------------------------------------------------------------------

local function moveToHand(g, card, seat)
    g.place[card] = handOf(seat)
    g.seq[card] = 0
end

-- Somebody just took a card. If it was the fourth mermaid the game is over right now.
local function checkMermaidWin(g, seat)
    if g:mermaidsHeld(seat) < Core.MERMAIDS_TO_WIN then return false end
    g.phase = PHASE.GAME_OVER
    return true
end

local function bankRound(g)
    for s = 0, 1 do g.score[s + 1] = g.score[s + 1] + g:roundScore(s) end
    local reached = g.score[1] >= Core.TARGET_SCORE or g.score[2] >= Core.TARGET_SCORE
    g.phase = reached and PHASE.GAME_OVER or PHASE.ROUND_OVER
end

function Game:takeFromDeck()
    if self.step ~= STEP.TAKE or self:deckRemaining() < 1 then return false end
    self.drawn[1] = self.order[self.deckNext]
    self.deckNext = self.deckNext + 1
    self.place[self.drawn[1]] = P.DRAWN
    -- With one card left there is nothing to reject: it goes straight to hand.
    if self:deckRemaining() >= 1 then
        self.drawn[2] = self.order[self.deckNext]
        self.deckNext = self.deckNext + 1
        self.place[self.drawn[2]] = P.DRAWN
        self.step = STEP.CHOOSE_KEEP
        return true
    end
    self.drawn[2] = NO_CARD
    moveToHand(self, self.drawn[1], self.turn)
    self.drawn[1] = NO_CARD
    if not checkMermaidWin(self, self.turn) then self.step = STEP.PLAY end
    return true
end

function Game:takeFromPile(pile)
    if self.step ~= STEP.TAKE then return false end
    if pile < 0 or pile > 1 then return false end
    local card = self:pileTop(pile)
    if card == NO_CARD then return false end
    moveToHand(self, card, self.turn)
    if not checkMermaidWin(self, self.turn) then self.step = STEP.PLAY end
    return true
end

--- `which` is 0 or 1: the index of the drawn card to keep.
function Game:keepDrawn(which)
    if self.step ~= STEP.CHOOSE_KEEP then return false end
    if which < 0 or which > 1 then return false end
    if self.drawn[which + 1] == NO_CARD then return false end
    local keep, reject = self.drawn[which + 1], self.drawn[(1 - which) + 1]
    self.drawn = { NO_CARD, NO_CARD }
    moveToHand(self, keep, self.turn)
    self.pendingDiscard = reject
    if checkMermaidWin(self, self.turn) then return true end
    -- An empty pile takes the discard: the rulebook gives no choice there.
    for p = 0, 1 do
        if self:pileTop(p) == NO_CARD then return self:discardTo(p) end
    end
    self.step = STEP.CHOOSE_PILE
    return true
end

function Game:discardTo(pile)
    if self.pendingDiscard == NO_CARD then return false end
    if self.step ~= STEP.CHOOSE_KEEP and self.step ~= STEP.CHOOSE_PILE then return false end
    if pile < 0 or pile > 1 then return false end
    self.place[self.pendingDiscard] = pileAt(pile)
    self.seq[self.pendingDiscard] = self.seqNext
    self.seqNext = self.seqNext + 1
    self.pendingDiscard = NO_CARD
    self.step = STEP.PLAY
    return true
end

--- Lays a duo pair from the mover's hand and fires its effect. Returns false when not legal; on
--- success returns true plus a table describing what happened ({ kind = , stolen = card or nil, drew = card or nil }).
function Game:playDuo(a, b)
    if self.step ~= STEP.PLAY then return false end
    if a == b or a < 0 or b < 0 or a > 57 or b > 57 then return false end
    local mine = handOf(self.turn)
    if self.place[a] ~= mine or self.place[b] ~= mine then return false end
    local ka, kb = CARD_KIND[a], CARD_KIND[b]
    local matched = (ka == kb and (ka == K.CRAB or ka == K.BOAT or ka == K.FISH))
        or (ka == K.SWIMMER and kb == K.SHARK) or (ka == K.SHARK and kb == K.SWIMMER)
    if not matched then return false end

    local tbl = tableOf(self.turn)
    self.place[a], self.place[b] = tbl, tbl
    self.seq[a], self.seq[b] = 0, 0
    local info = { kind = (ka == K.SHARK) and kb or ka }

    if info.kind == K.CRAB then
        -- Only worth a screen if there is something to dig through.
        if self:pileSize(0) > 0 or self:pileSize(1) > 0 then self.step = STEP.CRAB_PILE end
    elseif info.kind == K.BOAT then
        self.extraTurns = self.extraTurns + 1
    elseif info.kind == K.FISH then
        if self:deckRemaining() > 0 then
            local card = self.order[self.deckNext]
            self.deckNext = self.deckNext + 1
            moveToHand(self, card, self.turn)
            info.drew = card
            checkMermaidWin(self, self.turn)
        end
    else -- swimmer + shark: steal a random card from the other hand
        local victim = 1 - self.turn
        if self.revealed[victim + 1] == 0 then  -- a revealed hand is out of reach
            local held = self:handSize(victim)
            if held > 0 then
                local state = stealStream(self)
                state = nextRandom(state)
                local wanted = state % held
                local theirs = handOf(victim)
                for c = 0, 57 do
                    if self.place[c] == theirs then
                        if wanted > 0 then
                            wanted = wanted - 1
                        else
                            moveToHand(self, c, self.turn)
                            info.stolen = c
                            checkMermaidWin(self, self.turn)
                            break
                        end
                    end
                end
            end
        end
    end
    return true, info
end

function Game:chooseCrabPile(pile)
    if self.step ~= STEP.CRAB_PILE then return false end
    if pile < 0 or pile > 1 or self:pileSize(pile) == 0 then return false end
    self.crabPile = pile
    self.step = STEP.CRAB_PICK
    return true
end

function Game:takeCrabCard(card)
    if self.step ~= STEP.CRAB_PICK or card < 0 or card > 57 then return false end
    if self.place[card] ~= pileAt(self.crabPile) then return false end
    moveToHand(self, card, self.turn)
    if not checkMermaidWin(self, self.turn) then self.step = STEP.PLAY end
    return true
end

--- Is there anything to take (deck or a pile)?
function Game:canTake()
    if self:deckRemaining() > 0 then return true end
    for p = 0, 1 do
        if self:pileTop(p) ~= NO_CARD then return true end
    end
    return false
end

--- Ends the turn (also passes a turn with nothing to take).
function Game:endTurn()
    if self.step == STEP.TAKE and not self:canTake() then self.step = STEP.PLAY end
    if self.step ~= STEP.PLAY then return false end

    -- A boat pair buys another whole turn.
    if self.extraTurns > 0 then
        self.extraTurns = self.extraTurns - 1
        self.step = STEP.TAKE
        return true
    end

    -- A bet on the table outranks the empty deck: the final turns are owed, then the bet resolves.
    if self.phase == PHASE.LAST_CHANCE then
        self.owedFinalTurns[self.turn + 1] = 0
        self.revealed[self.turn + 1] = 1
        if self.owedFinalTurns[1] == 0 and self.owedFinalTurns[2] == 0 then
            bankRound(self)
            return true
        end
        self.turn = 1 - self.turn
        self.step = STEP.TAKE
        return true
    end

    -- "If the deck is empty at the end of a player's turn, the round ends immediately without scoring."
    if self:deckRemaining() == 0 then
        self.phase = PHASE.ROUND_OVER
        return true
    end

    self.turn = 1 - self.turn
    self.step = STEP.TAKE
    return true
end

--- Ends the round (needs 7 or more card points): STOP (false) or LAST CHANCE (true).
function Game:endRound(lastChance)
    if self.step ~= STEP.PLAY or self.phase ~= PHASE.PLAYING then return false end
    if not self:mayEndRound(self.turn) then return false end
    self.ender = self.turn
    self.betWasLastChance = lastChance and 1 or 0
    self.revealed[self.turn + 1] = 1
    if not lastChance then
        bankRound(self)
        return true
    end
    self.phase = PHASE.LAST_CHANCE
    self.owedFinalTurns = { 0, 0 }
    self.owedFinalTurns[(1 - self.ender) + 1] = 1
    self.turn = 1 - self.turn
    self.step = STEP.TAKE
    return true
end

-- Observation: what one seat may know ------------------------------------------------------------------
-- The game with every hidden place collapsed to UNKNOWN. The deck and the opponent's unrevealed
-- hand are the same fog; discard piles are public (the AI remembers what it saw).
local V = { UNKNOWN = 0, MY_HAND = 1, MY_TABLE = 2, THEIR_HAND = 3, THEIR_TABLE = 4, PILE_A = 5, PILE_B = 6, MY_DRAWN = 7 }
Core.V = V

local Obs = {}
Obs.__index = Obs
Core.Obs = Obs

function Core.observe(game, seat)
    local obs = setmetatable({
        seat = seat, phase = game.phase, step = game.step, view = {}, seq = {},
        drawn = { NO_CARD, NO_CARD }, pendingDiscard = NO_CARD,
        theirHandSize = game:handSize(1 - seat), deckRemaining = game:deckRemaining(),
        score = { game.score[1], game.score[2] }, extraTurns = game.extraTurns,
        theirRevealed = game.revealed[(1 - seat) + 1], crabPile = game.crabPile,
    }, Obs)
    local myTurn = game.turn == seat
    if myTurn then
        obs.drawn = { game.drawn[1], game.drawn[2] }
        obs.pendingDiscard = game.pendingDiscard
    end
    local myHand, myTable = handOf(seat), tableOf(seat)
    local theirHand, theirTable = handOf(1 - seat), tableOf(1 - seat)
    for c = 0, 57 do
        local p = game.place[c]
        local v = V.UNKNOWN
        obs.seq[c] = 0
        if p == myHand then v = V.MY_HAND
        elseif p == myTable then v = V.MY_TABLE
        elseif p == theirHand then v = (obs.theirRevealed == 1) and V.THEIR_HAND or V.UNKNOWN
        elseif p == theirTable then v = V.THEIR_TABLE
        elseif p == P.PILEA then v = V.PILE_A; obs.seq[c] = game.seq[c]
        elseif p == P.PILEB then v = V.PILE_B; obs.seq[c] = game.seq[c]
        elseif p == P.DRAWN and myTurn then v = V.MY_DRAWN end
        obs.view[c] = v
    end
    return obs
end

function Obs:countView(where, kind)
    local n = 0
    for c = 0, 57 do
        if self.view[c] == where and CARD_KIND[c] == kind then n = n + 1 end
    end
    return n
end

function Obs:countMine(kind)
    return self:countView(V.MY_HAND, kind) + self:countView(V.MY_TABLE, kind)
end

function Obs:countMineColour(colour)
    local n = 0
    for c = 0, 57 do
        local v = self.view[c]
        if (v == V.MY_HAND or v == V.MY_TABLE) and CARD_COLOUR[c] == colour then n = n + 1 end
    end
    return n
end

--- My cards' worth, computed only from what I can see (equals Game:cardPoints for the observer).
function Obs:myPoints()
    local points = 0
    points = points + half(self:countMine(K.CRAB)) + half(self:countMine(K.BOAT)) + half(self:countMine(K.FISH))
    local sw, sh = self:countMine(K.SWIMMER), self:countMine(K.SHARK)
    points = points + (sw < sh and sw or sh)
    local peng, sail = self:countMine(K.PENGUIN), self:countMine(K.SAILOR)
    points = points + SHELL[self:countMine(K.SHELL)] + OCTOPUS[self:countMine(K.OCTOPUS)] + PENGUIN[peng] + SAILOR[sail]
    if self:countMine(K.LIGHTHOUSE) > 0 then points = points + self:countMine(K.BOAT) end
    if self:countMine(K.SHOAL) > 0 then points = points + self:countMine(K.FISH) end
    if self:countMine(K.COLONY) > 0 then points = points + 2 * peng end
    if self:countMine(K.CAPTAIN) > 0 then points = points + 3 * sail end
    local mermaids = self:countMine(K.MERMAID)
    if mermaids > 0 then
        local per = {}
        for i = 0, 10 do per[i] = self:countMineColour(i) end
        for _i = 1, mermaids do
            local best, at = 0, -1
            for i = 0, 10 do
                if per[i] > best then best = per[i]; at = i end
            end
            if at < 0 then break end
            points = points + best
            per[at] = 0
        end
    end
    return points
end

-- Save and resume -------------------------------------------------------------------------------------------

--- Plain-data copy of a game for the settings file (1-based arrays; the shuffle is rebuilt from the seed).
function Core.serialize(g)
    local t = {
        seed = g.seed, seqNext = g.seqNext, deckNext = g.deckNext, turn = g.turn, roundStarter = g.roundStarter,
        phase = g.phase, step = g.step, round = g.round, ender = g.ender, betWasLastChance = g.betWasLastChance,
        pendingDiscard = g.pendingDiscard, crabPile = g.crabPile, extraTurns = g.extraTurns,
        score = { g.score[1], g.score[2] }, owed = { g.owedFinalTurns[1], g.owedFinalTurns[2] },
        revealed = { g.revealed[1], g.revealed[2] }, drawn = { g.drawn[1], g.drawn[2] },
        place = {}, seq = {},
    }
    for c = 0, 57 do t.place[c + 1] = g.place[c]; t.seq[c + 1] = g.seq[c] end
    return t
end

--- Rebuilds a game from `serialize` output; returns nil when the data cannot be a real position.
function Core.restore(t)
    if type(t) ~= "table" or type(t.place) ~= "table" or type(t.seed) ~= "number" then return nil end
    local g = Core.new()
    for _i, key in ipairs({ "seed", "seqNext", "deckNext", "turn", "roundStarter", "phase", "step", "round",
        "ender", "betWasLastChance", "pendingDiscard", "crabPile", "extraTurns" }) do
        if type(t[key]) ~= "number" then return nil end
        g[key] = t[key]
    end
    if type(t.score) ~= "table" or type(t.owed) ~= "table" or type(t.revealed) ~= "table" or type(t.drawn) ~= "table" then
        return nil
    end
    g.score = { t.score[1] or 0, t.score[2] or 0 }
    g.owedFinalTurns = { t.owed[1] or 0, t.owed[2] or 0 }
    g.revealed = { t.revealed[1] or 0, t.revealed[2] or 0 }
    g.drawn = { t.drawn[1] or NO_CARD, t.drawn[2] or NO_CARD }
    g.order = shuffled(g.seed)
    local inDeck = 0
    for c = 0, 57 do
        local p = t.place[c + 1]
        if type(p) ~= "number" or p < 0 or p >= Core.PLACE_COUNT then return nil end
        g.place[c] = p
        g.seq[c] = t.seq and t.seq[c + 1] or 0
        if p == P.DECK then inDeck = inDeck + 1 end
    end
    if inDeck ~= 58 - g.deckNext or g.phase > PHASE.GAME_OVER or g.step > STEP.CRAB_PICK then return nil end
    -- Every card past the deal cursor must still be in the deck (else a draw would deal a card twice).
    for i = g.deckNext, 57 do
        if g.place[g.order[i]] ~= P.DECK then return nil end
    end
    return g
end

return Core
