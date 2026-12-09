-- Pure-logic tests for Insider (port of host-tests/insider/test_insider.cpp).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/insider_core_test.lua
local Core = require("shelf/items/insider/core")
local T = require("testlib")

-- The deal ------------------------------------------------------------------------------

local function counts(round)
    local m, i, c = 0, 0, 0
    for seat = 0, round:players() - 1 do
        local r = round:roleOf(seat)
        if r == Core.MASTER then m = m + 1 elseif r == Core.INSIDER then i = i + 1 else c = c + 1 end
    end
    return m, i, c
end

do
    local ok = true
    for players = Core.MIN_PLAYERS, Core.MAX_PLAYERS do
        for seed = 1, 500 do
            local rng = Core.Rng.new(seed * 2654435761 + players)
            local round = Core.Round.new():deal(players, 0, rng)
            local m, i, c = counts(round)
            if m ~= 1 or i > 1 or m + i + c ~= players then ok = false end
            if round:roleOf(round:masterSeat()) ~= Core.MASTER then ok = false end
            if i == 1 and round:roleOf(round:insiderSeat()) ~= Core.INSIDER then ok = false end
            if i == 0 and round:insiderSeat() ~= Core.NO_INSIDER then ok = false end
        end
    end
    T.ok(ok, "deal shape: one Master, at most one Insider, rest Citizens, for 4..8 players")
end

do
    local rounds = 100000
    for players = Core.MIN_PLAYERS, Core.MAX_PLAYERS do
        local rng = Core.Rng.new(0xC0FFEE + players)
        local without = 0
        for _i = 1, rounds do
            if not Core.Round.new():deal(players, 0, rng):hasInsider() then without = without + 1 end
        end
        local expected, actual = 1 / players, without / rounds
        T.ok(actual > expected - 0.006 and actual < expected + 0.006,
            string.format("no-Insider frequency for %d players is 1 in n (%.4f vs %.4f)", players, actual, expected))
    end
end

do
    local rounds = 200000
    for players = Core.MIN_PLAYERS, Core.MAX_PLAYERS do
        local rng = Core.Rng.new(0x5EED * players + 7)
        local insider_at, master_at = {}, {}
        for s = 0, players - 1 do insider_at[s], master_at[s] = 0, 0 end
        for _i = 1, rounds do
            local round = Core.Round.new():deal(players, 0, rng)
            if round:hasInsider() then insider_at[round:insiderSeat()] = insider_at[round:insiderSeat()] + 1 end
            master_at[round:masterSeat()] = master_at[round:masterSeat()] + 1
        end
        local master_expected = rounds / players
        local insider_expected = rounds * (players - 1) / players / players
        local flat = true
        for s = 0, players - 1 do
            local mo = (master_at[s] - master_expected) / master_expected
            local io = (insider_at[s] - insider_expected) / insider_expected
            if mo < -0.05 or mo > 0.05 or io < -0.05 or io > 0.05 then flat = false end
        end
        T.ok(flat, "every seat is equally likely to be Master and Insider (" .. players .. " players)")
    end
end

-- Judging -------------------------------------------------------------------------------

do
    local rng = Core.Rng.new(12345)
    local with, without
    for _i = 1, 1000 do
        if with and without then break end
        local round = Core.Round.new():deal(5, 3, rng)
        if round:hasInsider() and not with then with = round end
        if not round:hasInsider() and not without then without = round end
    end
    T.ok(with ~= nil and without ~= nil, "found one deal with an Insider and one without")
    T.eq(with:judge(with:insiderSeat()), Core.WON, "naming the Insider wins")
    local others_lose = true
    for seat = 0, with:players() - 1 do
        if seat ~= with:insiderSeat() and with:judge(seat) ~= Core.LOST then others_lose = false end
    end
    T.ok(others_lose, "naming anybody else (including the Master) loses")
    T.eq(with:judge(Core.NO_INSIDER), Core.LOST, "saying nobody when somebody was there loses")
    T.eq(without:judge(Core.NO_INSIDER), Core.WON, "saying nobody when nobody was there wins")
    local all_lose = true
    for seat = 0, without:players() - 1 do
        if without:judge(seat) ~= Core.LOST then all_lose = false end
    end
    T.ok(all_lose, "naming a seat when there was no Insider loses")
    T.eq(with:secretWord(), Core.WORDS[4], "secretWord reads the dealt index")
end

-- The deck ------------------------------------------------------------------------------

do
    local deck, rng = Core.Deck.new(), Core.Rng.new(99)
    local drawn, ok = {}, true
    for i = 0, Core.WORD_COUNT - 1 do
        local index = deck:draw(rng)
        if index < 0 or index >= Core.WORD_COUNT or drawn[index] then ok = false break end
        drawn[index] = true
        if deck:remaining() ~= Core.WORD_COUNT - i - 1 then ok = false break end
    end
    T.ok(ok, "560 draws give 560 distinct words")
    T.eq(deck:remaining(), 0, "deck is spent after a lap")
    local wrapped = deck:draw(rng)
    T.ok(wrapped >= 0 and wrapped < Core.WORD_COUNT, "the 561st draw wraps silently")
    T.eq(deck:remaining(), Core.WORD_COUNT - 1, "and starts a fresh lap")
end

do
    local deck, rng = Core.Deck.new(), Core.Rng.new(4242)
    for _i = 1, 37 do deck:draw(rng) end
    local restored = Core.Deck.new()
    restored:setMask(deck:mask())
    T.eq(restored:remaining(), Core.WORD_COUNT - 37, "mask round-trips through the save format")
    local same = true
    for i = 0, Core.WORD_COUNT - 1 do if restored:seen(i) ~= deck:seen(i) then same = false end end
    T.ok(same, "restored deck has the same words seen")
    local nbytes = math.ceil(Core.WORD_COUNT / 8)
    local all = Core.Deck.new()
    all:setMask(string.rep("ff", nbytes))
    T.eq(all:remaining(), 0, "an all-ones mask is a spent deck")
    -- Only the padding bits above the last real word set: nothing is seen.
    local bytes = {}
    for b = 1, nbytes do bytes[b] = "00" end
    local spare = nbytes * 8 - Core.WORD_COUNT
    bytes[nbytes] = string.format("%02x", (0xFF * 2 ^ (8 - spare)) % 256)
    local padded = Core.Deck.new()
    padded:setMask(table.concat(bytes))
    T.eq(padded:remaining(), Core.WORD_COUNT, "bits past the end of the deck are ignored")
    T.eq(#deck:mask(), nbytes * 2, "mask is two hex digits per byte")
end

-- The record ----------------------------------------------------------------------------

do
    local r = Core.Record.new()
    T.eq(r.rounds, 0, "fresh record has no rounds")
    local blank = true
    for i = 0, 15 do if r:at(i) ~= Core.UNPLAYED then blank = false end end
    T.ok(blank, "all sixteen marks start unplayed")
    r:push(Core.WON); r:push(Core.LOST); r:push(Core.OUT_OF_TIME)
    T.eq(r.rounds, 3, "three rounds")
    T.eq(r.won + r.lost * 10 + r.out_of_time * 100, 111, "one of each outcome")
    T.eq(r:at(15), Core.OUT_OF_TIME, "newest sits at the far end")
    T.eq(r:at(14), Core.LOST, "then the one before")
    T.eq(r:at(13), Core.WON, "and the one before that")
    T.eq(r:at(12), Core.UNPLAYED, "older marks are empty")
    local rolling = Core.Record.new()
    for _i = 1, 16 do rolling:push(Core.WON) end
    rolling:push(Core.LOST)
    T.eq(rolling:at(15), Core.LOST, "seventeenth round is the newest")
    local old_ok = true
    for i = 0, 14 do if rolling:at(i) ~= Core.WON then old_ok = false end end
    T.ok(old_ok, "the first round fell off the end")
    T.eq(rolling.rounds, 17, "rounds keeps counting")
    local copy = Core.Record.from(rolling:data())
    T.eq(copy:at(15), Core.LOST, "record round-trips through plain data")
    T.eq(copy.rounds, 17, "and keeps its counters")
end

-- The clock -----------------------------------------------------------------------------

do
    T.eq(Core.clockTick(Core.QUESTION_SECONDS), 0, "tick is 0 at the start")
    local previous, monotonic = 0, true
    for s = Core.QUESTION_SECONDS, 0, -1 do
        local tick = Core.clockTick(s)
        if tick < previous then monotonic = false end
        previous = tick
    end
    T.ok(monotonic, "tick never goes backwards over the round")
    local repaints, last = 0, Core.clockTick(Core.QUESTION_SECONDS)
    for s = Core.QUESTION_SECONDS - 1, 0, -1 do
        local tick = Core.clockTick(s)
        if tick ~= last then repaints = repaints + 1 end
        last = tick
    end
    T.ok(repaints > 10 and repaints <= 40, "a whole round costs about two dozen repaints (" .. repaints .. ")")
    T.ok(Core.clockTick(61) ~= Core.clockTick(46), "coarse steps before the last minute")
    T.ok(Core.clockTick(60) ~= Core.clockTick(55), "fine steps in the last minute")
    T.ok(Core.clockTick(20) ~= Core.clockTick(15), "five-second boundary at 15")
    T.eq(Core.clockTick(20), Core.clockTick(19), "no change inside a five-second step")
    T.eq(Core.formatClock(300), "5:00", "clock text at the start")
    T.eq(Core.formatClock(65), "1:05", "clock text pads seconds")
    T.eq(Core.formatClock(-3), "0:00", "clock text clamps at zero")
end

-- The words (counts match the C++ header) -----------------------------------------------

do
    T.eq(Core.WORD_COUNT, 560, "560 words, as in InsiderWords.h")
    T.eq(#Core.WORDS, 560, "word table holds 560 entries")
    local seen, ok, longest, longest_word = {}, true, 0, ""
    for _i, w in ipairs(Core.WORDS) do
        if not w:match("^[A-Z]+$") then ok = false end
        if seen[w] then ok = false end
        seen[w] = true
        if #w > longest then longest, longest_word = #w, w end
    end
    T.ok(ok, "every word is plain uppercase A-Z with no duplicates")
    T.eq(longest, 13, "longest word is 13 characters")
    T.eq(longest_word, "CONSTELLATION", "and it is CONSTELLATION")

    local f = io.open("/home/ubuntu/projects/crosspoint-reader/src/apps_local/insider/InsiderWords.h")
    if f then
        local text = f:read("*a")
        f:close()
        local body = text:match("kWords%[kWordCount%] = {(.-)};")
        local same, n = true, 0
        for w in body:gmatch('"([^"]+)"') do
            n = n + 1
            if Core.WORDS[n] ~= w then same = false end
        end
        T.ok(same and n == 560, "word list equals the C++ header, word for word")
    else
        print("SKIP C++ header not present")
    end
end

T.done()
