-- Pure-logic tests for Forehead (port of host-tests/forehead/test_forehead.cpp).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/forehead_core_test.lua
local Core = require("shelf/items/forehead/core")
local Data = require("shelf/items/forehead/data")
local T = require("testlib")

-- The content, exhaustively ---------------------------------------------------------------------

T.eq(Core.CATEGORY_COUNT, 17, "17 categories, as in ForeheadWords.h")
T.eq(Core.ENTRY_COUNT, 2474, "2474 entries, as in ForeheadWords.h")
T.eq(#Data.entries, 2474, "entry table holds 2474 strings")
T.eq(#Data.categories, 17, "category table holds 17 rows")

do
    local ok, longest = true, 0
    for _i, e in ipairs(Data.entries) do
        if #e == 0 or #e > Core.MAX_ENTRY_LEN then ok = false end
        if not e:match("^[%u%d%s%p]+$") or e ~= e:upper() then ok = false end
        if e:find("[^\32-\126]") then ok = false end
        if e:match("^ ") or e:match(" $") or e:find("  ", 1, true) then ok = false end
        longest = math.max(longest, #e)
    end
    T.ok(ok, "every entry is printable ASCII, upper case, 1..22 long, no stray spaces")
    T.eq(longest, 22, "longest entry is 22 characters")
end

do
    local pos, ok, big, dupes = 0, true, true, true
    for c, info in ipairs(Data.categories) do
        if info.first ~= pos then ok = false end
        pos = pos + info.count
        if info.count < Core.MAX_CARDS then big = false end
        local seen = {}
        for i = info.first + 1, info.first + info.count do
            local e = Data.entries[i]
            if seen[e] then dupes = false end
            seen[e] = true
        end
    end
    T.ok(ok and pos == Core.ENTRY_COUNT, "category slices tile the entry table with no gap or overlap")
    T.ok(dupes, "no category repeats an entry")
    T.ok(big, "every category has at least 128 entries, more than a round can hold")
    T.eq(Core.category(0).title, "ANIMALS", "first category is ANIMALS")
    T.eq(Core.category(0).count, 191, "ANIMALS has 191 entries")
    T.eq(Core.category(16).title, "TRICKY", "last category is TRICKY")
    T.eq(Core.entry(0), "ALLIGATOR", "first entry is ALLIGATOR")
    T.eq(Core.entry(2473), Data.entries[2474], "last entry reads through")
end

do
    local f = io.open("/home/ubuntu/projects/crosspoint-reader/src/apps_local/forehead/ForeheadWords.h")
    if f then
        local text = f:read("*a")
        f:close()
        local cats = text:match("kCategories%[kCategoryCount%] = {(.-)};")
        local n, same = 0, true
        for title, hint, first, count in cats:gmatch('{"([^"]*)",%s*"([^"]*)",%s*(%d+),%s*(%d+)}') do
            n = n + 1
            local c = Data.categories[n]
            if not c or c.title ~= title or c.hint ~= hint or c.first ~= tonumber(first) or c.count ~= tonumber(count) then same = false end
        end
        local body = text:match("kEntries%[kEntryCount%] = {(.*)};")
        local m, same_entries = 0, true
        for e in body:gmatch('"([^"]*)"') do
            m = m + 1
            if Data.entries[m] ~= e then same_entries = false end
        end
        T.ok(n == 17 and same, "categories equal the C++ header (title, hint, slice)")
        T.ok(m == 2474 and same_entries, "all entries equal the C++ header, word for word")
    else
        print("SKIP C++ header not present")
    end
end

-- The deck ----------------------------------------------------------------------------------------

do
    local ok_all = true
    for category = 0, Core.CATEGORY_COUNT - 1 do
        local info = Core.category(category)
        local deck, rng = Core.Deck.new(), Core.Rng.new(0xC0FFEE + category)
        local drawn = {}
        for _i = 1, info.count do
            local entry = deck:draw(category, rng)
            if entry < info.first or entry >= info.first + info.count or drawn[entry] then ok_all = false break end
            drawn[entry] = true
        end
        if deck:remainingIn(category) ~= 0 or deck:draw(category, rng) ~= -1 then ok_all = false end
    end
    T.ok(ok_all, "every category deals each card once, then reports spent (-1) rather than lapping")
end

do
    local category = 6
    local info = Core.category(category)
    local deck, rng = Core.Deck.new(), Core.Rng.new(31)
    for _i = 1, info.count do deck:draw(category, rng) end
    deck:lapExcept(category, { info.first, info.first + 5, info.first + info.count - 1 })
    T.eq(deck:remainingIn(category), info.count - 3, "a lap keeps the cards the caller is holding")
    T.ok(deck:seen(info.first) and deck:seen(info.first + 5) and deck:seen(info.first + info.count - 1), "held cards stay seen")
    local other = Core.Deck.new()
    other:lapExcept(category, { 0 })
    T.ok(not other:seen(0), "an entry from another category in the keep list is ignored")
end

do
    local deck, rng = Core.Deck.new(), Core.Rng.new(5)
    for c = 0, 16 do for _i = 1, 5 do deck:draw(c, rng) end end
    deck:lapExcept(3, {})
    local good = true
    for c = 0, 16 do
        local want = Core.category(c).count - (c == 3 and 0 or 5)
        if deck:remainingIn(c) ~= want then good = false end
    end
    T.ok(good, "a lap leaves every other category alone")
end

do
    local info = Core.category(0)
    local laps, first_half = 400, 0
    local deck, rng = Core.Deck.new(), Core.Rng.new(0x5EED1234)
    local ok = true
    for _i = 1, laps do
        local entry = deck:draw(0, rng)
        if entry < info.first or entry >= info.first + info.count then ok = false end
        if entry - info.first < math.floor(info.count / 2) then first_half = first_half + 1 end
        for _j = 2, info.count do deck:draw(0, rng) end
        deck:lapExcept(0, {})
    end
    T.ok(ok, "draws stay inside the slice")
    T.ok(first_half > laps * 2 / 5 and first_half < laps * 3 / 5, "first draw of a lap is spread evenly over the slice (" .. first_half .. "/" .. laps .. ")")
end

do
    local deck, rng = Core.Deck.new(), Core.Rng.new(7)
    for _i = 1, 40 do deck:draw(3, rng) end
    local ok = true
    for c = 0, 16 do
        if c ~= 3 and deck:remainingIn(c) ~= Core.category(c).count then ok = false end
    end
    T.ok(ok, "drawing one category leaves the others alone")
end

do
    local info = Core.category(0)
    local ok = true
    for seed = 1, 200 do
        local deck = Core.Deck.new()
        for entry = info.first, info.first + info.count - 2 do deck:markSeen(entry) end
        if deck:remainingIn(0) ~= 1 or deck:draw(0, Core.Rng.new(seed)) ~= info.first + info.count - 1 then ok = false end
    end
    T.ok(ok, "the last card of a lap is found in one draw for 200 seeds")
end

do
    local deck = Core.Deck.new()
    deck:setMask(string.rep("ff", math.ceil(Core.ENTRY_COUNT / 8)))
    local spent = true
    for c = 0, 16 do if deck:remainingIn(c) ~= 0 then spent = false end end
    T.ok(spent, "an all-ones mask marks every category spent")
    local mask = deck:mask()
    local nbytes = math.ceil(Core.ENTRY_COUNT / 8)
    local last = tonumber(mask:sub(nbytes * 2 - 1, nbytes * 2), 16)
    local spare = nbytes * 8 - Core.ENTRY_COUNT
    T.eq(last, 2 ^ (8 - spare) - 1, "padding bits above the last entry are cleared")
    local d2 = Core.Deck.new()
    d2:setMask(mask)
    T.eq(d2:mask(), mask, "mask round-trips")
    T.ok(not Core.Deck.new():anySeen(), "a fresh deck has seen nothing")
    local d3 = Core.Deck.new(); d3:markSeen(5)
    T.ok(d3:anySeen(), "one card anywhere counts as seen")
end

-- A round -------------------------------------------------------------------------------------------

do
    local deck, rng = Core.Deck.new(), Core.Rng.new(11)
    local round = Core.Round.new()
    round:begin(2, 60, deck, rng)
    T.ok(round:live(), "round is live after begin")
    T.eq(round:category(), 2, "round remembers its category")
    T.eq(round:lengthSeconds(), 60, "and its length")
    round:got(deck, rng); round:got(deck, rng); round:missed(deck, rng); round:got(deck, rng)
    T.eq(round:score(), 3, "score counts only what was got")
    T.eq(round:cards(), 4, "four cards recorded")
    T.eq(round:markAt(0), Core.GOT, "mark 0 is got")
    T.eq(round:markAt(2), Core.MISSED, "mark 2 is missed")
    T.eq(round:markAt(3), Core.GOT, "mark 3 is got")
    round:expire()
    T.ok(not round:live(), "expire ends the round")
    T.eq(round:cards(), 5, "the card in hand is recorded")
    T.eq(round:markAt(4), Core.UNANSWERED, "as unanswered")
    T.eq(round:score(), 3, "and scores nothing")
    round:expire(); round:expire()
    T.eq(round:cards(), 5, "expiring again records nothing more")
    round:got(deck, rng); round:missed(deck, rng)
    T.eq(round:cards(), 5, "answering after the end does nothing")
    T.eq(round:cardText(), "", "card text is empty after the end, never nil")
    T.eq(round:textAt(-1), "", "textAt below range is empty")
    T.eq(round:textAt(round:cards()), "", "textAt past the list is empty")
    T.eq(round:entryAt(999), -1, "entryAt out of range is -1")
    T.eq(round:markAt(999), Core.UNANSWERED, "markAt out of range is unanswered")
end

do
    local ok = true
    for seed = 1, 300 do
        local deck, rng = Core.Deck.new(), Core.Rng.new(seed)
        local category = seed % Core.CATEGORY_COUNT
        local warm = Core.Rng.new(seed * 7919 + 13)
        local wear = Core.category(category).count - (seed % 5) - 2
        for _i = 1, wear do deck:draw(category, warm) end
        local round = Core.Round.new()
        round:begin(category, 60, deck, rng)
        local used = {}
        while round:live() and round:cards() < Core.MAX_CARDS - 1 do
            local entry = round:cardEntry()
            if entry < 0 or entry >= Core.ENTRY_COUNT or used[entry] then ok = false break end
            used[entry] = true
            if rng:next() % 4 == 0 then round:missed(deck, rng) else round:got(deck, rng) end
        end
    end
    T.ok(ok, "a round never repeats a card, even when it crosses a lap (300 seeds)")
end

do
    local deck, rng = Core.Deck.new(), Core.Rng.new(17)
    local round = Core.Round.new()
    round:begin(0, 120, deck, rng)
    for _i = 1, Core.MAX_CARDS + 20 do round:got(deck, rng) end
    T.eq(round:cards(), Core.MAX_CARDS, "a round stops at its card cap")
    T.ok(not round:live(), "and ends rather than dropping the tail")
    T.eq(round:score(), Core.MAX_CARDS, "score and list tell the same story")
end

do
    local deck, rng = Core.Deck.new(), Core.Rng.new(77)
    local round = Core.Round.new()
    round:begin(3, 90, deck, rng)
    round:got(deck, rng); round:got(deck, rng); round:missed(deck, rng); round:expire()
    T.eq(round:score(), 2, "first round scored 2")
    T.eq(round:cards(), 4, "first round has 4 cards")
    round:begin(5, 30, deck, rng)
    T.ok(round:score() == 0 and round:cards() == 0 and round:live(), "begin again starts clean")
    T.ok(round:category() == 5 and round:lengthSeconds() == 30, "with the new round's settings")
    local info = Core.category(5)
    T.ok(round:cardEntry() >= info.first and round:cardEntry() < info.first + info.count, "and a card from the new category")
end

do
    local function deal(seed)
        local deck, rng = Core.Deck.new(), Core.Rng.new(seed)
        local round = Core.Round.new()
        round:begin(4, 60, deck, rng)
        local out = {}
        for _i = 1, 10 do out[#out + 1] = round:cardEntry(); round:got(deck, rng) end
        return table.concat(out, ",")
    end
    T.ok(deal(1) ~= deal(2), "two seeds deal different rounds")
    T.eq(deal(42), deal(42), "the same seed replays exactly")
end

-- The record ---------------------------------------------------------------------------------------

do
    local r = Core.Record.new()
    for i = 1, 20 do r:push(0, i) end
    T.ok(r.rounds == 20 and r.best == 20, "record counts 20 rounds, best 20")
    T.eq(r:recentAt(15), 20, "newest is the last cell")
    T.eq(r:recentAt(0), 5, "oldest of the sixteen is round 5")
    T.eq(r:recentPeak(), 20, "peak scales the chart")

    local s = Core.Record.new()
    s:push(0, 4); s:push(0, 9)
    T.ok(s:recentAt(15) == 9 and s:recentAt(14) == 4 and s:recentAt(13) == -1 and s:recentAt(0) == -1, "a short record is right-aligned")

    local z = Core.Record.new()
    T.ok(not z:everPlayed(5), "category never played")
    z:push(5, 0)
    T.ok(z:everPlayed(5) and z:bestIn(5) == 0 and z:recentAt(15) == 0 and z:recentPeak() >= 1, "a zero round is played rather than absent")

    local b = Core.Record.new()
    b:push(1, 12); b:push(2, 3)
    T.ok(b:bestIn(1) == 12 and b:bestIn(2) == 3 and b:bestIn(0) == 0 and not b:everPlayed(0), "per-category bests do not leak")
    b:push(1, 7)
    T.ok(b:bestIn(1) == 12 and b.best == 12 and b.words == 22, "a worse round does not lower a best")

    local o = Core.Record.new()
    o:push(-1, 5); o:push(Core.CATEGORY_COUNT, 5)
    local clean = o.rounds == 2 and next(o.best_in) == nil and next(o.played) == nil
    T.ok(clean, "an out-of-range category cannot corrupt the record")

    local sat = Core.Record.new()
    for _i = 1, 400 do sat:push(0, 255) end
    T.ok(sat.words == 65535 and sat.rounds == 400 and sat.best == 255, "the record saturates rather than wrapping")

    local copy = Core.Record.from(b:data())
    T.ok(copy.rounds == 3 and copy:bestIn(1) == 12 and copy:everPlayed(2) and copy:recentAt(15) == 7, "record round-trips through plain data")
end

-- The clock ----------------------------------------------------------------------------------------

do
    local changes = 0
    for left = 60, 1, -1 do
        if Core.barSegments(left, 60) ~= Core.barSegments(left + 1, 60) then changes = changes + 1 end
    end
    T.ok(changes <= 8 and changes >= 5, "a 60 second round repaints the bar " .. changes .. " times")
    local ok = true
    for _i, length in ipairs(Core.ROUND_LENGTHS) do
        if Core.barSegments(length, length) ~= Core.BAR_SEGMENTS or Core.barSegments(0, length) ~= 0 then ok = false end
        if Core.barSegments(length - 1, length) ~= Core.BAR_SEGMENTS then ok = false end
        local previous = Core.BAR_SEGMENTS + 1
        for left = length, 0, -1 do
            local seg = Core.barSegments(left, length)
            if seg > previous or seg < 0 or seg > Core.BAR_SEGMENTS then ok = false end
            previous = seg
        end
    end
    T.ok(ok, "the bar is full at the start, empty at the end, never rises (30/60/90/120)")
    T.eq(Core.barSegments(30, 0), 0, "a zero-length round has an empty bar")
end

-- Rng, reset flow, paging --------------------------------------------------------------------------

do
    local rng = Core.Rng.new(123)
    local ok = true
    for _i = 1, 10000 do
        local v = rng:below(189)
        if v < 0 or v >= 189 then ok = false end
    end
    T.ok(ok, "Rng stays in range")
    local buckets = {}
    for i = 0, 188 do buckets[i] = 0 end
    for _i = 1, 189 * 400 do local v = rng:below(189); buckets[v] = buckets[v] + 1 end
    local lo, hi = 1e9, 0
    for i = 0, 188 do lo = math.min(lo, buckets[i]); hi = math.max(hi, buckets[i]) end
    T.ok(lo > 400 * 0.6 and hi < 400 * 1.4, "Rng is not visibly biased at a bound that does not divide 2^32")
    T.eq(rng:below(0), 0, "below(0) is 0")
    T.eq(rng:below(1), 0, "below(1) is 0")
    local big = Core.Rng.new(5)
    local v = big:below(3000000000)
    T.ok(v >= 0 and v < 3000000000, "below() does not hang at a huge bound")

    T.eq(Core.resetTap(false, false, false), "ignore", "nothing to clear: reset is ignored")
    T.eq(Core.resetTap(true, false, false), "arm", "first tap arms")
    T.eq(Core.resetTap(true, true, false), "ignore", "a second tap before the armed frame shows is ignored")
    T.eq(Core.resetTap(true, true, true), "confirm", "a second tap after it shows confirms")
    T.eq(Core.pageAfter(1, -1, 5), 5, "paging back off page 1 wraps to the last")
    T.eq(Core.pageAfter(5, 1, 5), 1, "paging forward off the last wraps to page 1")
    T.eq(Core.pageAfter(2, 1, 5), 3, "paging forward")
end

T.done()
