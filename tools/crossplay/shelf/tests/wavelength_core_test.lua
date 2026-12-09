-- Pure-logic tests for Wavelength (port of host-tests/wavelength/test_wavelength.cpp).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/wavelength_core_test.lua
local Core = require("shelf/items/wavelength/core")
local Data = require("shelf/items/wavelength/data")
local T = require("testlib")

local K = Core.SLOTS
local CALLS = { Core.TOP, Core.BOTTOM }

-- Scoring ---------------------------------------------------------------------------------------

T.eq(Core.scoreForGuess(10, 10), Core.POINTS_EXACT, "exact hit scores 5")
T.eq(Core.scoreForGuess(10, 11), Core.POINTS_OFF_BY_ONE, "off by one above scores 3")
T.eq(Core.scoreForGuess(10, 9), Core.POINTS_OFF_BY_ONE, "off by one below scores 3")
T.eq(Core.scoreForGuess(10, 12), Core.POINTS_OFF_BY_TWO, "off by two above scores 1")
T.eq(Core.scoreForGuess(10, 8), Core.POINTS_OFF_BY_TWO, "off by two below scores 1")
T.eq(Core.scoreForGuess(10, 13), 0, "off by three scores nothing")
T.eq(Core.scoreForGuess(1, 20), 0, "opposite ends score nothing")
T.eq(Core.scoreForGuess(0, 5), 0, "a guess off the strip scores nothing")
T.ok(Core.POINTS_EXACT > Core.POINTS_OFF_BY_ONE and Core.POINTS_OFF_BY_ONE > Core.POINTS_OFF_BY_TWO, "the curve descends")
T.ok(Core.POINTS_EXACT >= Core.POINTS_OFF_BY_ONE * 2 - 1, "the curve is steep, not flat")

do
    local ok = true
    for target = 1, K do
        local scoring = 0
        for guess = 1, K do if Core.scoreForGuess(guess, target) > 0 then scoring = scoring + 1 end end
        local lo = math.max(1, target - Core.BAND_RADIUS)
        local hi = math.min(K, target + Core.BAND_RADIUS)
        if scoring ~= hi - lo + 1 then ok = false end
    end
    T.ok(ok, "five slots score around a central target and the band clips at the ends")
end

-- End call --------------------------------------------------------------------------------------

T.ok(Core.endCallCorrect(10, 15, Core.TOP), "target above, called top")
T.ok(not Core.endCallCorrect(10, 15, Core.BOTTOM), "target above, called bottom")
T.ok(Core.endCallCorrect(10, 5, Core.BOTTOM), "target below, called bottom")
T.ok(not Core.endCallCorrect(10, 5, Core.TOP), "target below, called top")
T.ok(not Core.endCallCorrect(10, 10, Core.TOP) and not Core.endCallCorrect(10, 10, Core.BOTTOM), "an exact lock has no side and pays nothing")
T.eq(Core.scoreRound(10, 10, Core.TOP, Core.TEAMS), Core.POINTS_EXACT, "an exact lock pays exactly 5 in teams mode")
T.eq(Core.scoreRound(10, 10, Core.BOTTOM, Core.TEAMS), Core.POINTS_EXACT, "whichever way it was called")
T.eq(Core.scoreRound(1, 20, Core.TOP, Core.TEAMS), Core.POINTS_END_CALL, "a missed round still earns a correct call")
T.eq(Core.scoreRound(1, 20, Core.BOTTOM, Core.TEAMS), 0, "calling it the wrong way pays nothing")

do
    local ok = true
    for _i, mode in ipairs({ Core.COOP, Core.TEAMS }) do
        for target = 1, K do
            for _j, pc in ipairs(CALLS) do
                local perfect = Core.scoreRound(target, target, pc, mode)
                for guess = 1, K do
                    if guess ~= target then
                        for _k, call in ipairs(CALLS) do
                            if not (perfect > Core.scoreRound(guess, target, call, mode)) then ok = false end
                        end
                    end
                end
            end
        end
    end
    T.ok(ok, "a perfect round is unbeatable in both modes (exhaustive)")
end

do
    local ok = true
    for target = 1, K do
        for guess = 1, K do
            local top = Core.scoreRound(guess, target, Core.TOP, Core.COOP)
            local bottom = Core.scoreRound(guess, target, Core.BOTTOM, Core.COOP)
            if top ~= bottom or top ~= Core.scoreForGuess(guess, target) or top > Core.POINTS_EXACT then ok = false end
        end
    end
    T.ok(ok, "co-op scores on distance alone and never consults the call (exhaustive)")
end

do
    local ok = true
    for guess = 1, K do
        local best_somewhere = false
        for target = 1, K do
            local mine = Core.scoreForGuess(guess, target)
            if mine > 0 then
                local strictly = true
                for other = 1, K do
                    if other ~= guess and Core.scoreForGuess(other, target) >= mine then strictly = false end
                end
                if strictly then best_somewhere = true end
            end
        end
        if not best_somewhere then ok = false end
    end
    T.ok(ok, "no slot is dominated: every slot is the uniquely best guess for some target")
end

do
    local rng = Core.Rng.new(12345)
    local hits, ok = {}, true
    for slot = 1, K do hits[slot] = 0 end
    local draws = 200000
    for _i = 1, draws do
        local t = Core.drawTarget(rng)
        if t < 1 or t > K then ok = false else hits[t] = hits[t] + 1 end
    end
    T.ok(ok, "targets are always on the strip")
    local expected, even = draws / K, true
    for slot = 1, K do
        if hits[slot] <= expected / 2 or hits[slot] >= expected * 2 then even = false end
    end
    T.ok(even and hits[1] > 0 and hits[K] > 0, "every slot including both ends comes up, roughly evenly")
end

-- Session ---------------------------------------------------------------------------------------

do
    local s = Core.Session.new()
    T.ok(s:isPractice(), "round one is practice")
    T.eq(s:record(10, 10, Core.TOP, Core.TEAMS), 0, "a perfect practice round scores nothing")
    T.ok(s.total == 0 and s.scored_rounds == 0 and not s:isPractice(), "practice adds nothing and round two is real")
    T.eq(s:record(10, 10, Core.TOP, Core.TEAMS), Core.POINTS_EXACT, "a perfect real round pays EXACT with no call bonus")
    T.ok(s.total == Core.POINTS_EXACT and s.scored_rounds == 1, "the total moved")

    local a = Core.Session.new()
    T.eq(a:averageTenths(), 0, "no average before any scored round")
    a:record(1, 20, Core.TOP, Core.TEAMS)
    a:record(10, 10, Core.TOP, Core.TEAMS)
    T.eq(a:averageTenths(), 50, "one perfect round averages 5.0")
    a:record(1, 20, Core.BOTTOM, Core.TEAMS)
    T.eq(a:averageTenths(), 25, "a scoreless round halves it to 2.5")

    local copy = Core.Session.from(a:data())
    T.ok(copy.round == a.round and copy.total == a.total and copy.scored_rounds == a.scored_rounds, "session round-trips through plain data")
end

do
    local r = Core.Record.new()
    r:add(5, 5, Core.TOP, Core.COOP)
    r:add(5, 6, Core.TOP, Core.COOP)
    r:add(5, 7, Core.TOP, Core.COOP)
    r:add(5, 9, Core.TOP, Core.COOP)
    r:add(1, 20, Core.TOP, Core.COOP)
    T.eq(r.rounds, 5, "record counts rounds")
    T.eq(r.points, 5 + 3 + 1, "record adds points")
    T.eq(table.concat(r.buckets, ","), "1,1,1,1,1", "buckets: exact, 1, 2, 3-5, wider")
    T.eq(r:peak(), 1, "peak is the tallest bucket")
    T.eq(r:averageTenths(), 18, "record average is 1.8 per round")
    local copy = Core.Record.from(r:data())
    T.ok(copy.rounds == 5 and copy.points == 9 and copy.buckets[4] == 1, "record round-trips through plain data")
    T.eq(Core.bucketFor(5, 15), 5, "ten off is the widest bucket")
end

-- Deck ------------------------------------------------------------------------------------------

do
    local pairs_n = 60
    local deck, rng = Core.Deck.new(pairs_n), Core.Rng.new(99)
    local dealt, rounds, ok = {}, 0, true
    while true do
        local n, a, b = deck:dealChoice(rng)
        if n == 0 then break end
        if a < 0 or a >= pairs_n or deck:isSeen(a) then ok = false end
        if n == 2 and (b < 0 or b >= pairs_n or deck:isSeen(b) or a == b) then ok = false end
        if dealt[a] then ok = false end
        dealt[a] = true
        deck:markSeen(a)
        rounds = rounds + 1
        if rounds > pairs_n + 5 then break end
    end
    T.ok(ok, "a spectrum never comes back in one session and choices are distinct")
    T.eq(rounds, pairs_n, "the whole deck gets used exactly once")
    T.eq(deck:unseenCount(), 0, "and then it is empty")
    deck:forgetSeen()
    T.eq(deck:unseenCount(), pairs_n, "forgetting brings the whole deck back")
end

do
    local deck, rng = Core.Deck.new(2), Core.Rng.new(7)
    local n, a = deck:dealChoice(rng)
    T.eq(n, 2, "two pairs left deals a choice of two")
    deck:markSeen(a)
    local n1, c, d = deck:dealChoice(rng)
    T.eq(n1, 1, "one pair left deals one, not a fake choice")
    T.eq(d, -1, "and says so with an empty second slot")
    deck:markSeen(c)
    T.eq((deck:dealChoice(rng)), 0, "an empty deck deals nothing")
end

do
    local pairs_n, rng = 20, Core.Rng.new(4242)
    local first, ok = {}, true
    for i = 0, pairs_n - 1 do first[i] = 0 end
    for _i = 1, 20000 do
        local _n, a = Core.Deck.new(pairs_n):dealChoice(rng)
        first[a] = first[a] + 1
    end
    for i = 0, pairs_n - 1 do if first[i] <= 500 or first[i] >= 2000 then ok = false end end
    T.ok(ok, "dealChoice does not favour the front of the deck")
    local deck = Core.Deck.new(Core.PAIR_COUNT)
    deck:markSeen(3); deck:markSeen(100)
    local copy = Core.Deck.new(Core.PAIR_COUNT)
    copy:setSeenList(deck:seenList())
    T.ok(copy:isSeen(3) and copy:isSeen(100) and copy:unseenCount() == Core.PAIR_COUNT - 2, "seen pairs round-trip through the save list")
end

-- Resuming --------------------------------------------------------------------------------------

do
    local boot = 0xC0FFEE
    local live = { boot_id = boot, session_started = true, screen = "dial", session = { round = 7, total = 23, scored_rounds = 6 } }
    T.eq(Core.resumeFor(live, boot), "carry", "the same boot resumes silently")
    T.eq(Core.resumeFor({ boot_id = 0x1234, screen = "dial", session = { round = 7, total = 23 } }, boot), "ask", "a session from an earlier run is offered, not taken")
    T.eq(Core.resumeFor({ boot_id = 0, screen = "dial", session = { round = 7, total = 23 } }, boot), "ask", "a save that cannot say which run wrote it is offered")
    T.eq(Core.resumeFor({ screen = "dial", session = { round = 2 } }, boot), "ask", "a save with no boot id is offered")
    T.eq(Core.resumeFor({ boot_id = 0, screen = "dial", session = { round = 2 } }, 0), "ask", "no boot id on either side is not a match")
    T.eq(Core.resumeFor({ boot_id = 0x1234, screen = "menu", session = { round = 1, total = 0 } }, boot), "nothing", "a save with no evening asks nothing")
    T.eq(Core.resumeFor({ boot_id = 0x1234, screen = "menu", session = { round = 1, total = 0 }, record = { rounds = 400 } }, boot), "nothing", "the all-time record is not an evening")
    T.eq(Core.resumeFor({ boot_id = 0x1234, screen = "menu", session_started = true, session = { round = 7, total = 23 } }, boot), "ask", "a stale session on the menu is still asked about")
    T.eq(Core.resumeFor({ boot_id = 0x1234, session_started = true, screen = "menu", session = {} }, boot), "ask", "a started session counts on its own")
    T.eq(Core.resumeFor({ boot_id = 0x1234, screen = "dial", session = {} }, boot), "ask", "a round in flight counts on its own")
    T.eq(Core.resumeFor({ boot_id = 0x1234, screen = "menu", session = { total = 5 } }, boot), "ask", "points on the board count on their own")

    local F = Core.CLOCK_FLOOR
    T.eq(Core.minutesSince(0, F + 100000), -1, "a save with no stamp cannot be dated")
    T.eq(Core.minutesSince(F + 100000, 0), -1, "a device with no clock cannot date one")
    T.eq(Core.minutesSince(F + 100000, F + 99999), -1, "a clock that moved backwards says nothing")
    T.eq(Core.minutesSince(F + 600, F + 600), 0, "no time at all is zero minutes, not unknown")
    T.eq(Core.minutesSince(F, F + 3600), 60, "an hour is sixty minutes")
    T.eq(Core.minutesSince(F, F + 6 * 86400), 6 * 24 * 60, "six days is six days of minutes")
    T.eq(Core.resumeFor({ boot_id = boot, saved_at = F, screen = "dial", session = { round = 3 } }, boot), "carry", "an old stamp does not break a same-boot resume")
    T.eq(Core.resumeFor({ boot_id = 0x999, saved_at = F + 100000, screen = "dial", session = { round = 3 } }, boot), "ask", "a fresh stamp does not buy a cross-boot resume")
end

-- The pairs (counts match the C++ header) --------------------------------------------------------

do
    T.eq(Core.PAIR_COUNT, 245, "245 pairs, as in WavelengthPairs.h")
    T.eq(#Core.PAIRS, 245, "pair table holds 245 rows")
    local ok, longest = true, 0
    for _i, p in ipairs(Core.PAIRS) do
        if type(p[1]) ~= "string" or type(p[2]) ~= "string" or #p[1] == 0 or #p[2] == 0 then ok = false end
        if p[1] ~= p[1]:upper() or p[2] ~= p[2]:upper() then ok = false end
        longest = math.max(longest, #p[1], #p[2])
    end
    T.ok(ok, "every pair has two non-empty upper-case ends")
    T.eq(longest, 33, "longest end word is 33 characters (UNDERRATED LETTER OF THE ALPHABET)")
    T.eq(Core.PAIRS[1][1], "GOOD", "first pair starts with GOOD")
    T.ok(Core.PAIR_COUNT <= Core.MAX_PAIRS, "the deck fits the pair limit")

    local f = io.open("/home/ubuntu/projects/crosspoint-reader/src/apps_local/wavelength/WavelengthPairs.h")
    if f then
        local text = f:read("*a")
        f:close()
        local body = text:match("kPairsEn%[%] = {(.-)};")
        local n, same = 0, true
        for top, bottom in body:gmatch('{"([^"]*)",%s*"([^"]*)"}') do
            n = n + 1
            local p = Core.PAIRS[n]
            if not p or p[1] ~= top or p[2] ~= bottom then same = false end
        end
        T.ok(n == 245 and same, "pairs equal the C++ header, pair for pair")
    else
        print("SKIP C++ header not present")
    end
end

T.done()
