--[[--
A standard 52-card deck as one small integer per card. Pure Lua (no KOReader modules).
Port of CrossPlay src/apps_local/cards/Cards.h, shared by Solitaire and Hearts.

    bits 0-3   rank, 0 = ace .. 12 = king      (ACE-LOW: not a trick-taking order, see Hearts)
    bits 4-5   suit: 0 clubs, 1 diamonds, 2 spades, 3 hearts
    bit 7      face up (128)

NO_CARD is 255, which cannot collide because rank 15 does not exist.
]]

local bit = require("bit")

local Deck = {
    NO_CARD = 255,
    RANKS = 13,
    SUITS = 4,
    SIZE = 52,
    ACE = 0, TWO = 1, JACK = 10, QUEEN = 11, KING = 12,
    CLUBS = 0, DIAMONDS = 1, SPADES = 2, HEARTS = 3,
    LETTER = { [0] = "C", "D", "S", "H" },
    NAME = { [0] = "Clubs", "Diamonds", "Spades", "Hearts" },
    LABELS = { [0] = "A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K" },
}

function Deck.make(suit, rank) return suit * 16 + rank end
function Deck.rankOf(card) return bit.band(card, 15) end
function Deck.suitOf(card) return bit.band(bit.rshift(card, 4), 3) end
function Deck.isFaceUp(card) return card >= 128 and card ~= 255 end
function Deck.faceUp(card) return bit.bor(card, 128) end
function Deck.faceDown(card) return bit.band(card, 127) end
--- Diamonds and hearts are the red suits (drawn as outlines on this grayscale screen).
function Deck.isRed(card)
    local s = Deck.suitOf(card)
    return s == Deck.DIAMONDS or s == Deck.HEARTS
end
function Deck.rankLabel(rank) return Deck.LABELS[rank] or "?" end
--- Index 0..51 for a face-down-normalised card (suit * 13 + rank).
function Deck.index(card)
    return Deck.suitOf(card) * Deck.RANKS + Deck.rankOf(card)
end

--- xorshift32 step: takes and returns an unsigned state (0 is nudged, never stuck).
function Deck.nextRandom(state)
    if state == 0 then state = 0x9E3779B9 end
    local x = bit.tobit(state)
    x = bit.bxor(x, bit.lshift(x, 13))
    x = bit.bxor(x, bit.rshift(x, 17))
    x = bit.bxor(x, bit.lshift(x, 5))
    return x % 4294967296
end

--- A fresh seed from the clock and a counter (the C++ used millis()).
local counter = 0
function Deck.freshSeed()
    counter = counter + 1
    local t = os.time() % 1000003
    local c = math.floor(os.clock() * 1000000) % 1000003
    local seed = (t * 2654435 + c * 40503 + counter * 7919 + 12345) % 4294967296
    -- Run it through the generator a few times so nearby clocks give unrelated decks.
    for _i = 1, 4 do seed = Deck.nextRandom(seed) end
    return seed
end

--- The Klondike shuffle: deck 1..52 in suit order, Fisher-Yates downward driven by xorshift32.
-- Returns the 52 cards (face down) and the advanced state.
function Deck.shuffled(seed)
    local out = {}
    for suit = 0, 3 do
        for rank = 0, 12 do out[suit * 13 + rank + 1] = Deck.make(suit, rank) end
    end
    local state = seed == 0 and 0x9E3779B9 or seed
    for i = 52, 2, -1 do          -- C++: i = 51 .. 1, j = rand % (i + 1)
        state = Deck.nextRandom(state)
        local j = state % i       -- 0-based j in 0..i-1 (C++ i0 = i - 1, so i0 + 1 = i)
        out[i], out[j + 1] = out[j + 1], out[i]
    end
    return out, state
end

return Deck
