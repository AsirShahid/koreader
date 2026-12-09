-- Pure-logic tests for Trivia: pack format, state, chooser, options, manifest. Run with:
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/trivia_core_test.lua
-- Vectors are ported from host-tests/trivia (test_trivia.cpp, test_realpack.cpp, test_report.cpp).
-- The pack under test is built here byte by byte (the format itself is pinned), and, when the real
-- pack was downloaded by the porting run, it is also read and cross-checked against an independent
-- Python parser (tools/crossplay/shelf/gen/trivia/sample_records.py).
local Core = require("shelf/items/trivia/core")
local T = require("testlib")

-- A pack builder, the layout tools_local/trivia/pack_format.py writes ------------------------------------

local function put16(n) return string.char(n % 256, math.floor(n / 256) % 256) end
local function put32(n) return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256) end

local function record(it)
    local diff = it.difficulty + (it.us and 128 or 0)
    local r = { string.char(diff), put16(it.year), string.char(#(it.alts or {})), string.char(#(it.wrong or {})) }
    local fields = { it.clue, it.answer }
    for _i, a in ipairs(it.alts or {}) do fields[#fields + 1] = a end
    for _i, w in ipairs(it.wrong or {}) do fields[#fields + 1] = w end
    for _i, f in ipairs(fields) do r[#r + 1] = put16(#f) r[#r + 1] = f end
    return table.concat(r)
end

local function buildPack(items)
    local recs = {}
    for i, it in ipairs(items) do recs[i] = record(it) end
    local out = { "XTRIVIA\0", put16(1), "\0\0", put32(#recs) }
    local off = 0
    for _i, r in ipairs(recs) do out[#out + 1] = put32(off) off = off + #r end
    out[#out + 1] = put32(off) -- sentinel
    for _i, r in ipairs(recs) do out[#out + 1] = r end
    return table.concat(out)
end

local function sampleItems(n)
    local items = {}
    for i = 0, n - 1 do
        local it = { clue = "Clue number " .. i .. " about this thing", answer = "Answer" .. i,
            difficulty = 1 + (i % 5), year = 1990 + (i % 30), alts = {}, wrong = {} }
        if i % 3 == 0 then it.alts = { "The Answer" .. i } end
        if i % 2 == 0 then for w = 0, 5 do it.wrong[#it.wrong + 1] = "Wrong" .. i .. "_" .. w end end
        items[#items + 1] = it
    end
    return items
end

local function openPack(items)
    local pack, err = Core.openPack(Core.memorySource(buildPack(items)))
    return pack, err
end

local function zeros(n) return Core.memorySource(string.rep("\0", n)) end

-- Format ---------------------------------------------------------------------------------------------------
do
    local items = sampleItems(40)
    local pack = openPack(items)
    T.ok(pack ~= nil, "a built pack opens")
    T.eq(pack:count(), 40, "count")
    local ok = true
    for i = 0, 39 do
        local q = pack:read(i)
        local it = items[i + 1]
        if not (q and q.clue == it.clue and q.answer == it.answer and q.difficulty == it.difficulty and q.year == it.year
            and #q.alts == #it.alts and #q.wrong == #it.wrong) then ok = false end
        for a = 1, #it.alts do if q.alts[a] ~= it.alts[a] then ok = false end end
        for w = 1, #it.wrong do if q.wrong[w] ~= it.wrong[w] then ok = false end end
    end
    T.ok(ok, "every field of every record reads back")
    T.eq(pack:read(40), nil, "past the end")
    T.eq(pack:read(9999), nil, "far past the end")
    T.eq(pack:read(-1), nil, "negative index")
end

-- Bad files ---------------------------------------------------------------------------------------------------
do
    local good = buildPack(sampleItems(4))
    local function opens(bytes) return Core.openPack(Core.memorySource(bytes)) ~= nil end
    T.ok(not opens("Y" .. good:sub(2)), "wrong magic refused")
    T.ok(not opens(good:sub(1, 8) .. string.char(99) .. good:sub(10)), "unsupported version refused")
    T.ok(not opens(good:sub(1, 20)), "truncated before the index ends refused")
    local whole = buildPack(sampleItems(30))
    for _i, cut in ipairs({ 4, 64, 400 }) do
        T.ok(not opens(whole:sub(1, #whole - cut)), "a pack torn mid-write is refused (" .. cut .. " bytes short)")
    end
    T.ok(opens(whole), "the untorn pack still opens")
    local huge = sampleItems(2)
    huge[1].clue = string.rep("x", Core.MAX_RECORD_BYTES + 50)
    local pack = openPack(huge)
    T.ok(pack ~= nil, "a pack with an oversized record opens")
    T.eq(pack:read(0), nil, "an oversized record is rejected, never truncated")
    T.ok(pack:read(1) ~= nil, "the neighbour still reads")
    T.ok(not opens(""), "empty file refused")
    T.ok(not opens("XTRIVIA\0" .. put16(1) .. "\0\0" .. put32(0)), "zero questions refused")
end

-- State --------------------------------------------------------------------------------------------------------------
do
    local src = zeros(50)
    local state = Core.openState(src, 50)
    T.ok(state ~= nil, "state opens over a source of the right length")
    T.eq(state:flags(3), 0, "fresh flags are 0")
    T.ok(not state:isSeen(3), "not seen")
    T.ok(state:setFlag(3, Core.SEEN), "set seen")
    T.ok(state:isSeen(3) and not state:isFlagged(3), "seen, not flagged")
    T.ok(state:setFlag(3, Core.FLAGGED), "set flagged")
    T.ok(state:isSeen(3) and state:isFlagged(3), "seen and flagged")
    T.eq(state:flags(4), 0, "neighbours untouched")
    local before = src.writes
    T.ok(state:setFlag(3, Core.SEEN), "setting a set bit succeeds")
    T.eq(src.writes, before, "and writes nothing")
    T.ok(state:clearFlag(3, Core.FLAGGED), "clear flagged")
    T.ok(state:isSeen(3) and not state:isFlagged(3), "clearing one bit keeps the other")
    T.eq(state:flaggedCount(), 0, "flagged count after clear")
    T.eq(state:seenCount(), 1, "seen count")
    T.eq(src:read(3, 1):byte(), 1, "the file holds the byte")
    T.eq(Core.openState(zeros(10), 50), nil, "a shorter state file means the pack was replaced")
    T.eq(Core.openState(zeros(90), 50), nil, "and so does a longer one")
    T.eq(Core.openState(zeros(0), 0), nil, "zero count refused")
    T.eq(state:flags(500), 0, "flags out of range are 0")
    T.ok(not state:setFlag(500, Core.SEEN), "setting out of range fails")
end

-- Counts survive a reopen ------------------------------------------------------------------------------------------------
do
    local src = zeros(64)
    do
        local state = Core.openState(src, 64)
        T.eq(state:seenCount(), 0, "fresh seen count")
        state:setFlag(3, Core.SEEN) state:setFlag(4, Core.SEEN) state:setFlag(4, Core.SEEN)
        state:setFlag(9, Core.FLAGGED)
        T.eq(state:seenCount(), 2, "seen counts once per question")
        T.eq(state:flaggedCount(), 1, "flagged count")
    end
    local reopened = Core.openState(src, 64)
    T.eq(reopened:seenCount(), 2, "seen count survives a reopen")
    T.eq(reopened:flaggedCount(), 1, "flagged count survives a reopen")
    T.eq(reopened:count(), 64, "count")
end

-- Chooser ---------------------------------------------------------------------------------------------------------------------
local function choose(pack, state, rng, opts) return (Core.chooseQuestion(pack, state, rng, opts)) end
do
    local count = 200
    local pack = openPack(sampleItems(count))
    local state = Core.openState(zeros(count), count)
    local rng = Core.newRng(11)
    local previous, adjacent = nil, 0
    for i = 1, 40 do
        local idx = choose(pack, state, rng, { us = true })
        if previous and idx == (previous + 1) % count then adjacent = adjacent + 1 end
        previous = idx
        state:setFlag(idx, Core.SEEN)
    end
    T.ok(adjacent <= 3, "consecutive draws are not adjacent records (" .. adjacent .. ")")
end
do
    local pack = openPack(sampleItems(60))
    local state = Core.openState(zeros(60), 60)
    local rng = Core.newRng(7)
    local drawn, distinct = {}, 0
    for _i = 1, 60 do
        local idx = choose(pack, state, rng, { us = true })
        if not drawn[idx] then drawn[idx] = true distinct = distinct + 1 end
        state:setFlag(idx, Core.SEEN)
    end
    T.eq(distinct, 60, "unseen preferred: 60 draws are 60 distinct questions")
    T.ok(choose(pack, state, rng, { us = true }) ~= nil, "exhausted, it keeps dealing")

    local s2 = Core.openState(zeros(60), 60)
    for i = 0, 58 do s2:setFlag(i, Core.FLAGGED) end
    local r2, all59 = Core.newRng(3), true
    for _i = 1, 20 do if choose(pack, s2, r2, { us = true }) ~= 59 then all59 = false end end
    T.ok(all59, "flagged questions are never served")

    local s3 = Core.openState(zeros(60), 60)
    for i = 0, 59 do s3:setFlag(i, Core.FLAGGED) end
    T.eq(choose(pack, s3, Core.newRng(3), { us = true }), nil, "everything flagged: no question, no endless loop")

    local s4, r4 = Core.openState(zeros(60), 60), Core.newRng(11)
    local solo_ok = true
    for _i = 1, 40 do
        local idx = choose(pack, s4, r4, { choice = true, us = true })
        if not idx or not Core.playableAsChoice(pack:read(idx)) then solo_ok = false end
        if idx then s4:setFlag(idx, Core.SEEN) end
    end
    T.ok(solo_ok, "solo is only handed questions with distractors")

    local s5, r5 = Core.openState(zeros(60), 60), Core.newRng(5)
    local level_ok = true
    for _i = 1, 10 do
        local idx = choose(pack, s5, r5, { difficulty = 4, us = true })
        if not idx or pack:read(idx).difficulty ~= 4 then level_ok = false end
        if idx then s5:setFlag(idx, Core.SEEN) end
    end
    T.ok(level_ok, "a requested difficulty is honoured")
    T.eq(choose(pack, Core.openState(zeros(60), 60), Core.newRng(5), { difficulty = 5, choice = true, us = true }) ~= nil, true, "level 5 with choices exists in the sample")
end

-- US-centric switch ---------------------------------------------------------------------------------------------------------------
do
    local items = {}
    for i = 0, 24 do
        local it = { clue = "Intl clue " .. i, answer = "Intl" .. i, difficulty = 1 + (i % 5), year = 2000, wrong = {} }
        for w = 0, 2 do it.wrong[#it.wrong + 1] = "W" .. i .. "_" .. w end
        items[#items + 1] = it
    end
    for i = 0, 14 do
        local it = { clue = "US clue " .. i, answer = "US" .. i, difficulty = 5, us = true, year = 2000, wrong = {} }
        for w = 0, 2 do it.wrong[#it.wrong + 1] = "UW" .. i .. "_" .. w end
        items[#items + 1] = it
    end
    local pack = openPack(items)
    T.eq(pack:count(), 40, "forty questions")
    local flag_ok = true
    for i = 0, 39 do
        local q = pack:read(i)
        if q.us ~= (items[i + 1].us == true) or q.difficulty ~= items[i + 1].difficulty then flag_ok = false end
    end
    T.ok(flag_ok, "the US flag survives and the difficulty is unmasked to 1..5")

    local function run(draws, opts, seed)
        local state, rng = Core.openState(zeros(40), 40), Core.newRng(seed)
        local seen, us_dealt, never_us = {}, 0, true
        local distinct = 0
        for _i = 1, draws do
            local idx = choose(pack, state, rng, opts)
            if not idx then break end
            local q = pack:read(idx)
            if q.us then us_dealt = us_dealt + 1 never_us = false end
            if not seen[idx] then seen[idx] = true distinct = distinct + 1 end
            state:setFlag(idx, Core.SEEN)
        end
        return distinct, us_dealt, never_us
    end
    local distinct, _us, never = run(200, { us = false }, 9)
    T.ok(never, "toggle off: no US question is ever dealt")
    T.eq(distinct, 25, "toggle off: every international question is reachable")
    local d5, _us5, never5 = run(30, { us = false, difficulty = 5 }, 4)
    T.ok(never5 and d5 == 5, "level 5 with the toggle off still has its international half")
    local _d, us_all = run(40, { us = true }, 2)
    T.eq(us_all, 15, "toggle on: all 15 US questions can be dealt")
    local _d6, us5 = run(20, { us = true, difficulty = 5 }, 6)
    T.eq(us5, 15, "toggle on: level 5 reaches the US half")
end

-- Options -----------------------------------------------------------------------------------------------------------------------------
do
    local pack = openPack(sampleItems(20))
    local q = pack:read(0)
    T.ok(Core.playableAsChoice(q), "an even index carries distractors")
    local rng = Core.newRng(42)
    local position = { 0, 0, 0, 0 }
    local all_ok = true
    for _t = 1, 4000 do
        local c = Core.buildChoices(q, rng)
        if not c or c.option[c.correct] ~= q.answer then all_ok = false break end
        for i = 1, 4 do
            if not c.option[i] or c.option[i] == "" then all_ok = false end
            for j = i + 1, 4 do if c.option[i] == c.option[j] then all_ok = false end end
        end
        position[c.correct] = position[c.correct] + 1
    end
    T.ok(all_ok, "4000 deals: four distinct options, the answer present and pointed at")
    for i = 1, 4 do T.ok(position[i] > 800 and position[i] < 1200, "answer position " .. i .. " is not biased (" .. position[i] .. ")") end
    local quizmaster_only = pack:read(1)
    T.ok(not Core.playableAsChoice(quizmaster_only), "an odd index has no distractors")
    T.eq(Core.buildChoices(quizmaster_only, rng), nil, "no options for a quizmaster-only question")
end

-- Options at the builder's boundary shape (exactly three distractors) ---------------------------------------------------------------
do
    local items = {
        { clue = "Clue about the thing with exactly three wrong answers", answer = "Correct", difficulty = 3, year = 2001, wrong = { "WrongOne", "WrongTwo", "WrongThree" } },
        { clue = "Clue the builder could not find three sound options for", answer = "Unopposed", difficulty = 3, year = 2002, wrong = {} },
        { clue = "Clue carrying the six distractors the shipped pack has", answer = "Sixfold", difficulty = 3, year = 2003, wrong = { "Six0", "Six1", "Six2", "Six3", "Six4", "Six5" } },
    }
    local pack = openPack(items)
    local three = pack:read(0)
    T.eq(#three.wrong, 3, "three distractors stored")
    T.ok(Core.playableAsChoice(three), "three is the boundary and is playable")
    local rng = Core.newRng(7)
    local position, ok = { 0, 0, 0, 0 }, true
    for _t = 1, 4000 do
        local c = Core.buildChoices(three, rng)
        local answers = 0
        for i = 1, 4 do
            if not c.option[i] or c.option[i] == "" then ok = false end
            if c.option[i] == three.answer then answers = answers + 1 end
        end
        if answers ~= 1 or c.option[c.correct] ~= three.answer then ok = false end
        for d = 1, 3 do
            local seen = 0
            for i = 1, 4 do if c.option[i] == three.wrong[d] then seen = seen + 1 end end
            if seen ~= 1 then ok = false end
        end
        position[c.correct] = position[c.correct] + 1
    end
    T.ok(ok, "at exactly three, every stored distractor is used exactly once")
    for i = 1, 4 do T.ok(position[i] > 800 and position[i] < 1200, "three-distractor answer position " .. i .. " (" .. position[i] .. ")") end
    local absent = pack:read(1)
    T.ok(#absent.wrong == 0 and not Core.playableAsChoice(absent), "the no-distractor shape is excluded")
    T.eq(Core.buildChoices(absent, rng), nil, "and refused outright")
    local state, crng = Core.openState(zeros(3), 3), Core.newRng(19)
    local never_one = true
    for _i = 1, 200 do
        local idx = choose(pack, state, crng, { choice = true, us = true })
        if idx == 1 or idx == nil then never_one = false end
    end
    T.ok(never_one, "solo never gets the read-aloud record")
    local six = pack:read(2)
    local c = Core.buildChoices(six, rng)
    T.ok(#six.wrong == 6 and c and c.option[1] and c.option[4], "the legacy six still works")
end

-- Answer matching ----------------------------------------------------------------------------------------------------------------------
do
    local pack = openPack({ { clue = "This is a clue about this thing", answer = "Netherlands", difficulty = 1, year = 2000, alts = { "the Netherlands", "Holland" }, wrong = {} } })
    local q = pack:read(0)
    T.ok(Core.answerMatches(q, "Netherlands"), "exact")
    T.ok(Core.answerMatches(q, "netherlands"), "case is not the player's problem")
    T.ok(Core.answerMatches(q, "the Netherlands"), "alternate")
    T.ok(Core.answerMatches(q, "HOLLAND"), "alternate in capitals")
    T.ok(not Core.answerMatches(q, "Belgium"), "wrong")
    T.ok(not Core.answerMatches(q, "Nether"), "a prefix is not an answer")
    T.ok(not Core.answerMatches(q, ""), "empty")
end

-- Rng -------------------------------------------------------------------------------------------------------------------------------------
do
    local a, b = Core.newRng(12345), Core.newRng(12345)
    local same = true
    for _i = 1, 100 do if a:next() ~= b:next() then same = false end end
    T.ok(same, "same seed, same sequence")
    local c = Core.newRng(1)
    T.eq(c:next(), 270369, "xorshift32 from seed 1: first value (matches the C++)")
    T.eq(c:next(), 67634689, "xorshift32 from seed 1: second value")
    local first, moved = Core.newRng(1):next(), false
    local d = Core.newRng(1)
    d:next()
    for _i = 1, 50 do if d:next() ~= first then moved = true end end
    T.ok(moved, "the sequence moves")
    local e, bounded = Core.newRng(9), true
    for _i = 1, 500 do if e:below(7) >= 7 then bounded = false end end
    T.ok(bounded, "below(7) stays below 7")
    T.ok(Core.newRng(0):next() ~= 0, "a zero seed must not lock the generator")
    T.eq(Core.newRng(5):below(0), 0, "below(0) is 0")
end

-- Room, score, reasons ----------------------------------------------------------------------------------------------------------------------
do
    local floor = Core.PACK_FREE_FLOOR_BYTES
    T.eq(Core.roomFor(true, floor, floor), "ok", "exactly the floor is enough")
    T.eq(Core.roomFor(true, floor - 1, floor), "toosmall", "one byte short")
    T.eq(Core.roomFor(false, 0, floor), "unknown", "a failed query is unknown, not full")
    T.eq(Core.roomFor(false, 10 * floor, floor), "unknown", "a failed query ignores the number")
    T.ok(floor >= 6700000, "the floor clears the current pack with room to spare")
    local s = Core.newScore()
    Core.record(s, true) Core.record(s, false) Core.record(s, true)
    T.ok(s.asked == 3 and s.right == 2, "score tally")
    T.eq(#Core.reasonRows(true, true), 10, "solo with US questions off shows all ten reasons")
    T.eq(#Core.reasonRows(false, true), 9, "quizmaster hides the options reason")
    T.eq(#Core.reasonRows(true, false), 9, "US questions on hides the US reason")
    T.eq(#Core.reasonRows(false, false), 8, "both conditional rows hidden")
    T.ok(#Core.reasonRows(true, true) <= 11, "the list fits the 11 rows the screen can draw")
    local values = {}
    for _i, r in ipairs(Core.REASONS) do values[r.value] = r.name end
    T.ok(values[1] == "wrong" and values[3] == "giveaway" and values[8] == "us" and values[10] == "easy", "reason wire values match the C++")
end

-- Manifest ----------------------------------------------------------------------------------------------------------------------------------
do
    local man = Core.parseManifest('{"built": null, "bytes": 6624675, "count": 49958, "id": "a17435136122", "manifest": 1}')
    T.ok(man.valid and man.id == "a17435136122" and man.count == 49958 and man.bytes == 6624675, "the published manifest parses")
    T.ok(Core.parseManifest('{ "id" : "abc123def456" , "count" : 7 , "bytes" : 1200 }').valid, "spaces around colons")
    T.ok(Core.parseManifest('{"id":"abc","count":7,"bytes":12,"extra":"x"}').valid, "extra fields are ignored")
    T.ok(not Core.parseManifest('{"id":"zz9","count":7}').valid, "half a manifest is not a manifest")
    T.ok(not Core.parseManifest('{"count":7,"bytes":12}').valid, "no id")
    T.ok(not Core.parseManifest("").valid, "empty")
    T.ok(not Core.parseManifest("not json at all").valid, "not json")
    T.ok(not Core.parseManifest('{"id":"z","count":0,"bytes":12}').valid, "an empty pack is not actionable")
    T.ok(not Core.parseManifest('{"id":"a b","count":1,"bytes":12}').valid, "an unsafe id is refused")
    T.ok(not Core.parseManifest(nil).valid, "nil")
    local held = { id = "aaa", count = 7, bytes = 12 }
    local same = Core.parseManifest('{"id":"aaa","count":7,"bytes":12}')
    local other = Core.parseManifest('{"id":"bbb","count":8,"bytes":13}')
    T.eq(Core.compare(held, same), "current", "same build")
    T.eq(Core.compare(held, other), "newer", "a different build is published")
    T.eq(Core.compare(nil, other), "unknown", "we hold a pack but not which build")
    T.eq(Core.compare(held, { valid = false }), "nomanifest", "could not read what is published")
    T.eq(Core.compare(nil, { valid = false }), "nomanifest", "no manifest and no meta")
    T.ok(Core.metaValid(held, 7, 12), "a meta that matches the pack is believed")
    T.ok(not Core.metaValid(held, 8, 12), "a different count discards it")
    T.ok(not Core.metaValid(held, 7, 13), "a different size discards it")
    T.ok(not Core.metaValid(nil, 7, 12), "no meta")
end

-- The real pack (optional: only when downloaded by the porting run) -----------------------------------------------------------------------------
do
    local path = os.getenv("TRIVIA_PACK") or "/home/ubuntu/scratch/2026-12-09-verta-games/netdata/pack.dat"
    local source = Core.fileSource(path, false)
    if source then
        local pack, err = Core.openPack(source)
        T.ok(pack ~= nil, "the real pack opens (" .. tostring(err) .. ")")
        local t0 = os.clock()
        local n, playable, us, biggest = pack:count(), 0, 0, 0
        local levels, unreadable = { 0, 0, 0, 0, 0 }, 0
        for i = 0, n - 1 do
            local q = pack:read(i)
            if not q then unreadable = unreadable + 1
            else
                levels[q.difficulty] = (levels[q.difficulty] or 0) + 1
                if Core.playableAsChoice(q) then playable = playable + 1 end
                if q.us then us = us + 1 end
            end
        end
        print(string.format("REAL trivia: %d questions, %d with options, %d US, levels %s, read all in %.2fs",
            n, playable, us, table.concat(levels, "/"), os.clock() - t0))
        T.eq(unreadable, 0, "every real record reads")
        T.ok(n >= 40000, "the real pack holds tens of thousands of questions")
        T.ok(playable > n * 0.6, "most real questions carry options")
        T.ok(levels[1] > 0 and levels[5] > 0, "all five levels are present")
        -- Cross-check against the independent Python reader.
        local script = "tools/crossplay/shelf/gen/trivia/sample_records.py"
        local root = os.getenv("CROSSPLAY_ROOT") or package.path:match("([^;]*)/plugins/shelf%.koplugin/%?%.lua")
        local p = io.popen("python3 " .. root .. "/" .. script .. " '" .. path .. "' 997 2>/dev/null")
        local lines = {}
        if p then for line in p:lines() do lines[#lines + 1] = line end p:close() end
        if #lines > 10 then
            local head = {}
            for field in (lines[1] .. "\t"):gmatch("([^\t]*)\t") do head[#head + 1] = tonumber(field) end
            T.eq(head[1], n, "python and lua agree on the count")
            T.eq(head[2], source:size(), "python and lua agree on the file size")
            T.eq(head[3], playable, "python and lua agree on how many carry options")
            T.eq(head[4], us, "python and lua agree on the US-centric count")
            for lv = 1, 5 do T.eq(head[5 + lv], levels[lv], "python and lua agree on level " .. lv) end
            local bad = 0
            for li = 2, #lines do
                local f = {}
                for field in (lines[li] .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = field end
                local q = pack:read(tonumber(f[1]))
                local function clean(s) return (s:gsub("[\t\n]", " ")) end
                if not (q and q.difficulty == tonumber(f[2]) and q.us == (f[3] == "1") and q.year == tonumber(f[4])
                    and #q.alts == tonumber(f[5]) and #q.wrong == tonumber(f[6]) and clean(q.clue) == f[7] and clean(q.answer) == f[8]
                    and (#q.wrong == 0 or clean(q.wrong[1]) == f[9])) then
                    bad = bad + 1
                end
            end
            T.eq(bad, 0, "every sampled record matches the independent Python reader (" .. (#lines - 1) .. " records)")
        else
            print("SKIP python cross-check (python3 or script not available)")
        end
        -- Deal from the real pack: every level, solo and quizmaster, US on and off, and time the worst case.
        local state = Core.openState(zeros(n), n)
        local rng = Core.newRng(2026)
        local worst = 0
        local deal_ok = true
        for _i = 1, 300 do
            local opts = { choice = _i % 2 == 0, difficulty = _i % 6, us = _i % 3 == 0 }
            local t = os.clock()
            local idx, q = Core.chooseQuestion(pack, state, rng, opts)
            worst = math.max(worst, os.clock() - t)
            if not idx then deal_ok = false break end
            if opts.choice then
                local c = Core.buildChoices(q, rng)
                if not c or c.option[c.correct] ~= q.answer then deal_ok = false end
            end
            if opts.difficulty ~= 0 and q.difficulty ~= opts.difficulty then deal_ok = false end
            if q.us and not opts.us then deal_ok = false end
            state:setFlag(idx, Core.SEEN)
        end
        T.ok(deal_ok, "300 mixed deals from the real pack are all valid")
        print(string.format("REAL trivia: slowest of 300 deals %.3fs CPU", worst))
        T.ok(worst < 0.3, "no deal takes 0.3 s of CPU here")
        -- Worst case: nothing left unseen at this filter, so the scan wraps and runs the second pass.
        local full = Core.openState(zeros(n), n)
        for i = 0, n - 1 do full:setFlag(i, Core.SEEN) end
        local t = os.clock()
        local idx = Core.chooseQuestion(pack, full, Core.newRng(5), { choice = true, difficulty = 5, us = false })
        local exhausted = os.clock() - t
        print(string.format("REAL trivia: a deal with everything already seen (second pass) %.3fs CPU", exhausted))
        T.ok(idx ~= nil, "everything seen: it still deals")
        T.ok(exhausted < 0.3, "the exhausted case stays under 0.3 s of CPU")
    else
        print("SKIP real pack checks (no " .. path .. ")")
    end
end

T.done()
