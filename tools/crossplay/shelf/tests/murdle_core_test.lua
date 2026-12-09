-- Pure-logic tests for Murdle. Run with KOReader's LuaJIT (no KOReader modules needed):
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/murdle_core_test.lua
-- Ports host-tests/murdle/test_murdle.cpp (cast tables, grid and marks, sentences, the generator sweep with the
-- exhaustive uniqueness oracle, mutation checks) and adds a cross-check against cases made by the C++ generator.
local Core = require("shelf/items/murdle/core")
local Cast = require("shelf/items/murdle/cast")
local Text = require("shelf/items/murdle/text")
local Rng = require("shelf/items/murdle/rng")
local Golden = require("murdle_golden")
local T = require("testlib")

local bit = require("bit")
local band, lshift = bit.band, bit.lshift
local SUSPECT, WEAPON, LOCATION, MOTIVE = 0, 1, 2, 3
local UNKNOWN, NO, YES = Core.UNKNOWN, Core.NO, Core.YES
local NOBODY, NO_ATTR = Core.NOBODY, Core.NO_ATTR
local TIER_NAMES = { [0] = "elementary", "nosy", "hard boiled", "impossible" }

-- A property checked over many items: one PASS or FAIL line with the first failure shown.
local Check = {}
Check.__index = Check
local function newCheck() return setmetatable({ fails = 0, first = nil, n = 0 }, Check) end
function Check:ok(cond, what)
    self.n = self.n + 1
    if not cond then
        self.fails = self.fails + 1
        self.first = self.first or what or "?"
    end
end
function Check:report(name)
    T.ok(self.fails == 0 and self.n > 0, string.format("%s (%d checks%s)", name, self.n,
        self.fails > 0 and (", " .. self.fails .. " failed, first: " .. tostring(self.first)) or ""))
end

local function makeCase(tier, seed)
    local shape = Core.shapeOf(tier)
    local cast = Cast.drawCast(seed, shape)
    if not cast then return nil end
    return Core.generate(tier, seed, cast, Cast.attrMasksFor(cast, shape))
end

---------------------------------------------------------------------------------------------------
-- Shapes, generator RNG

do
    T.eq(Core.shapeOf(0).cats, 3, "elementary has 3 categories")
    T.eq(Core.shapeOf(0).items, 3, "elementary has 3 items")
    T.eq(Core.shapeOf(1).items, 4, "nosy has 4 items")
    T.eq(Core.shapeOf(1).cats, 3, "nosy has 3 categories")
    T.eq(Core.shapeOf(2).cats, 4, "hard boiled has 4 categories")
    T.eq(Core.shapeOf(3).items, 4, "impossible has 4 items")
    T.eq(Core.candidateCount({ cats = 3, items = 3 }), 6 * 6 * 3, "3x3 has 108 candidates")
    T.eq(Core.candidateCount({ cats = 3, items = 4 }), 2304, "3x4 has 2304 candidates")
    T.eq(Core.candidateCount({ cats = 4, items = 4 }), 24 * 24 * 24 * 4, "4x4 has 55296 candidates")

    -- xorshift32 known values: state 1 gives 270369, then 67634689.
    local r = Rng.new(1)
    T.eq(r:next(), 270369, "xorshift32 first value from seed 1")
    T.eq(r:next(), 67634689, "xorshift32 second value from seed 1")
    T.eq(Rng.mul32(4294967295, 4294967295), 1, "mul32 wraps like uint32")
    T.eq(Rng.mul32(2654435761, 7), (2654435761 * 7) % 4294967296, "mul32 small product")
    T.eq(Rng.new(0):next(), Rng.new(0x9E3779B9):next(), "seed 0 is replaced as in the C++")

    local rng = Rng.new(12345)
    local ck = newCheck()
    for _i, bound in ipairs({ 3, 4, 6, 7 }) do
        local counts = {}
        for v = 0, bound - 1 do counts[v] = 0 end
        local draws = 30000
        for _d = 1, draws do
            local v = rng:below(bound)
            counts[v] = counts[v] + 1
        end
        local expected = draws / bound
        for v = 0, bound - 1 do ck:ok(math.abs(counts[v] - expected) < expected / 20, "bound " .. bound .. " value " .. v) end
    end
    ck:report("Rng:below is unbiased")
end

---------------------------------------------------------------------------------------------------
-- The solver's grid and the player's marks

do
    local shape = Core.shapeOf(2)
    local grid = Core.Grid.new(shape)
    T.eq(grid:get(1, 2, 0, 3), UNKNOWN, "grid starts unknown")
    T.ok(grid:set(1, 2, 0, 3, YES), "grid set works")
    T.eq(grid:get(0, 3, 1, 2), YES, "grid reads the same cell either way round (a)")
    T.eq(grid:get(1, 2, 0, 3), YES, "grid reads the same cell either way round (b)")
    T.ok(grid:set(0, 3, 1, 2, YES), "setting a cell to what it holds is not a contradiction")
    T.ok(not grid:set(0, 3, 1, 2, NO), "setting a decided cell to the other value is refused")
    grid:clear(0, 3, 1, 2)
    T.eq(grid:get(1, 2, 0, 3), UNKNOWN, "clear returns a cell to unknown")
    T.eq(grid:cells(), 96, "4x4 grid has 96 live cells")
    T.eq(Core.Grid.new(Core.shapeOf(0)):cells(), 27, "3x3 grid has 27 live cells")
end

do
    -- Random tapping never breaks the board's honesty (the property the four-times-rewritten Marks class is for).
    local rng = Rng.new(0xC0FFEE)
    local ck = newCheck()
    for _trial = 1, 150 do
        local items = 3 + rng:below(2)
        local cats = 3 + rng:below(2)
        local marks = Core.Marks.new({ cats = cats, items = items })
        for _tap = 1, 60 do
            local a = rng:below(cats)
            local b = rng:below(cats - 1)
            if b >= a then b = b + 1 end
            local ta, tb = rng:below(items), rng:below(items)
            local was = marks:copy()
            marks:tap(a, ta, b, tb)
            -- A tap writes its own cell and no other.
            for x = 0, cats - 1 do
                for y = x + 1, cats - 1 do
                    for p = 0, items - 1 do
                        for q = 0, items - 1 do
                            local tapped = (x == a and y == b and p == ta and q == tb) or (x == b and y == a and p == tb and q == ta)
                            if not tapped then
                                ck:ok(marks:entered(x, p, y, q) == was:entered(x, p, y, q), "tap changed another cell")
                            end
                        end
                    end
                end
            end
            for x = 0, cats - 1 do
                for y = x + 1, cats - 1 do
                    for p = 0, items - 1 do
                        local inRow, inCol = 0, 0
                        for q = 0, items - 1 do
                            if marks:shown(x, p, y, q) == YES then inRow = inRow + 1 end
                            if marks:shown(x, q, y, p) == YES then inCol = inCol + 1 end
                        end
                        ck:ok(inRow <= 1 and inCol <= 1, "two ticks in one row or column")
                    end
                    for p = 0, items - 1 do
                        for q = 0, items - 1 do
                            local implied = false
                            for i = 0, items - 1 do
                                if i ~= q and marks:shown(x, p, y, i) == YES then implied = true end
                                if i ~= p and marks:shown(x, i, y, q) == YES then implied = true end
                            end
                            local here = marks:shown(x, p, y, q)
                            if implied then ck:ok(here == NO, "implied cross not shown") end
                            if here == NO then ck:ok(implied or marks:entered(x, p, y, q) == NO, "cross without a reason") end
                            ck:ok(marks:shown(y, q, x, p) == here, "two views of a cell disagree")
                        end
                    end
                end
            end
        end
    end
    ck:report("random tapping keeps the grid honest")
end

do
    -- A tap never takes away a mark the player made: a finished block, then a false square.
    local shape = Core.shapeOf(0)
    local marks = Core.Marks.new(shape)
    for i = 0, shape.items - 1 do marks:enter(WEAPON, i, LOCATION, i, YES) end
    T.eq(marks:shown(WEAPON, 0, LOCATION, 1), NO, "a tick crosses its row and column")
    T.ok(marks:derived(WEAPON, 0, LOCATION, 1), "the cross is the board's own")
    local r = marks:tap(WEAPON, 0, LOCATION, 1)
    T.ok(not r.changed and r.blocked, "tapping a derived cross is refused")
    T.eq(r.sameRow, 0, "refusal names the tick in the row")
    T.eq(r.sameCol, 1, "refusal names the tick in the column")
    local still = true
    for i = 0, shape.items - 1 do if marks:entered(WEAPON, i, LOCATION, i) ~= YES then still = false end end
    T.ok(still, "all three ticks survive the refused tap")
    T.eq(marks:entered(WEAPON, 0, LOCATION, 1), UNKNOWN, "the refused cell is still blank")
    T.eq(marks:shown(WEAPON, 1, LOCATION, 0), NO, "the neighbour is still crossed")
    T.eq(marks:decided(), 9, "a finished 3x3 block shows 9 settled squares")
    T.eq(Text.BLOCKED_NOTICE, "Already ticked elsewhere", "the refusal notice")

    local one = Core.Marks.new(shape)
    one:enter(WEAPON, 1, LOCATION, 0, YES)
    local r2 = one:tap(WEAPON, 0, LOCATION, 0)
    T.ok(not r2.changed and r2.sameCol == 1 and r2.sameRow == NOBODY, "one blocker is named on its own axis")
    one:enter(WEAPON, 1, LOCATION, 0, UNKNOWN)
    T.ok(one:tap(WEAPON, 0, LOCATION, 0).changed, "with the blocker gone the tap works")
end

do
    -- Ordinary marking: blank, crossed, ticked, blank; a tick crosses its row and column in that block only.
    local shape = Core.shapeOf(2)
    local marks = Core.Marks.new(shape)
    T.ok(marks:tap(SUSPECT, 1, WEAPON, 2).changed, "tap 1 changes")
    T.eq(marks:shown(SUSPECT, 1, WEAPON, 2), NO, "first tap crosses")
    T.ok(not marks:derived(SUSPECT, 1, WEAPON, 2), "a hand cross is not derived")
    marks:tap(SUSPECT, 1, WEAPON, 2)
    T.eq(marks:shown(SUSPECT, 1, WEAPON, 2), YES, "second tap ticks")
    marks:tap(SUSPECT, 1, WEAPON, 2)
    T.eq(marks:shown(SUSPECT, 1, WEAPON, 2), UNKNOWN, "third tap clears")

    local m = Core.Marks.new(shape)
    m:tap(SUSPECT, 0, WEAPON, 0); m:tap(SUSPECT, 0, WEAPON, 0)
    T.eq(m:shown(SUSPECT, 0, WEAPON, 0), YES, "tick placed")
    T.eq(m:shown(SUSPECT, 0, WEAPON, 1), NO, "tick crosses its row")
    T.eq(m:shown(SUSPECT, 1, WEAPON, 0), NO, "tick crosses its column")
    T.eq(m:shown(SUSPECT, 0, LOCATION, 0), UNKNOWN, "a tick never reaches another block")
    m:tap(SUSPECT, 0, WEAPON, 0)
    T.eq(m:shown(SUSPECT, 0, WEAPON, 1), UNKNOWN, "clearing a tick takes its crosses with it")

    local copy = Core.Marks.new(shape)
    copy:unpack(m:pack())
    local same = true
    for i = 1, 96 do if copy.e[i] ~= m.e[i] then same = false end end
    T.ok(same, "marks survive pack and unpack")
    local junk = Core.Marks.new(shape)
    junk:unpack({ 7, -1, 2 })
    T.eq(junk.e[1], 0, "unpack drops a value that is not a mark")
    T.eq(junk.e[3], 2, "unpack keeps a valid mark")
end

---------------------------------------------------------------------------------------------------
-- The cast tables

do
    T.eq(Cast.SUSPECT_COUNT, 24, "24 suspects as in the C++")
    T.eq(Cast.WEAPON_COUNT, 20, "20 weapons as in the C++")
    T.eq(Cast.PLACE_COUNT, 16, "16 places as in the C++")
    T.eq(Cast.MOTIVE_COUNT, 12, "12 motives as in the C++")
    T.eq(Cast.suspects[0].name, "ANNA", "first suspect")
    T.eq(Cast.suspects[23].name, "YARA", "last suspect")
    T.eq(Cast.suspects[1].inches, 73, "BRUNO is 73 inches")
    T.eq(Cast.weapons[6].trait, "a wobbly head", "HAMMER trait")
    T.eq(Cast.places[8].phrase, "in the kitchen", "KITCHEN phrase")
    T.eq(Cast.motives[10].name, "REVENGE", "REVENGE is motive 10")

    local ck = newCheck()
    local function ascii(s)
        for i = 1, #s do
            local b = s:byte(i)
            if b < 32 or b > 126 then return false end
        end
        return true
    end
    for cat = 0, 3 do
        local seen = {}
        for i = 0, Cast.count[cat] - 1 do
            local name = Cast.castName(cat, i)
            ck:ok(ascii(name) and name:match("^%u+$") ~= nil, "name " .. name)
            ck:ok(#name <= 7, "name too long " .. name)
            ck:ok(#name <= Text.LABEL_MAX, "label too long " .. name)
            local initial = name:sub(1, 1)
            ck:ok(not seen[initial], "initial repeated within a table: " .. name)
            seen[initial] = true
        end
    end
    for i = 0, 19 do
        local w = Cast.weapons[i]
        ck:ok(ascii(w.phrase) and ascii(w.trait) and w.trait ~= "", "weapon text " .. w.name)
    end
    for i = 0, 15 do
        local pl = Cast.places[i]
        ck:ok(ascii(pl.phrase) and ascii(pl.trait) and pl.trait ~= "", "place text " .. pl.name)
    end
    for i = 0, 11 do ck:ok(ascii(Cast.motives[i].phrase), "motive phrase") end
    -- Traits are unique, and no two details anywhere share a significant word (first three letters).
    local details = {}
    for i = 0, 19 do details[#details + 1] = Cast.weapons[i].trait end
    for i = 0, 15 do details[#details + 1] = Cast.places[i].trait end
    local structure = { the = true, ["and"] = true, one = true, with = true, its = true, was = true }
    local function words(s)
        local out = {}
        for w in s:gmatch("%S+") do
            if #w >= 3 and not structure[w] then out[#out + 1] = w:sub(1, 3) end
        end
        return out
    end
    for a = 1, #details do
        for b = a + 1, #details do
            ck:ok(details[a] ~= details[b], "duplicate trait " .. details[a])
            local clash = false
            for _i, wa in ipairs(words(details[a])) do
                for _j, wb in ipairs(words(details[b])) do if wa == wb then clash = true end end
            end
            ck:ok(not clash, "detail clash: " .. details[a] .. " / " .. details[b])
        end
    end
    ck:report("cast tables are drawable, short, one word, with unique details")
end

do
    local ck = newCheck()
    for tier = 0, 3 do
        local shape = Core.shapeOf(tier)
        for seed = 1, 1500 do
            local cast = Cast.drawCast((seed * 2654435761 + 11) % 4294967296, shape)
            ck:ok(cast ~= nil, "drawCast ran out of letters")
            if cast then
                local seen, count = {}, 0
                for c = 0, shape.cats - 1 do
                    for i = 0, shape.items - 1 do
                        local entry = cast[c][i]
                        ck:ok(entry >= 0 and entry < Cast.count[c], "entry out of range")
                        for j = i + 1, shape.items - 1 do ck:ok(cast[c][j] ~= entry, "same item twice in a category") end
                        local initial = Cast.castName(c, entry):sub(1, 1)
                        ck:ok(not seen[initial], "two items share an initial")
                        seen[initial] = true
                        count = count + 1
                    end
                end
                ck:ok(count == shape.cats * shape.items, "item count")
            end
        end
    end
    ck:report("every drawn cast has distinct items and distinct initials (6000 draws)")

    local ck2 = newCheck()
    for tier = 0, 3 do
        local shape = Core.shapeOf(tier)
        for seed = 1, 400 do
            local p = { shape = shape, cast = Cast.drawCast((seed * 2654435761 + 5) % 4294967296, shape) }
            for c = 0, shape.cats - 1 do
                local letters = Text.axisLetters(p, c)
                for i = 0, shape.items - 1 do
                    ck2:ok(letters[i] and letters[i]:match("^%u$") ~= nil, "axis letter")
                    for j = i + 1, shape.items - 1 do ck2:ok(letters[i] ~= letters[j], "axis letters repeat") end
                end
            end
        end
    end
    ck2:report("grid axis letters are distinct")

    -- Same seed, same cast.
    local a = Cast.drawCast(777, Core.shapeOf(2))
    local b = Cast.drawCast(777, Core.shapeOf(2))
    local same = true
    for c = 0, 3 do for i = 0, 3 do if a[c][i] ~= b[c][i] then same = false end end end
    T.ok(same, "the cast draw is deterministic in the seed")
end

do
    -- Comparative height masks are exactly the suspects taller or shorter than the reference.
    local ck = newCheck()
    for seed = 1, 300 do
        for tier = 0, 3 do
            local shape = Core.shapeOf(tier)
            local cast = Cast.drawCast((seed * 2654435761 + 31) % 4294967296, shape)
            local attrs = Cast.attrMasksFor(cast, shape)
            for i = 1, attrs.count do
                local tag = attrs.tag[i]
                local taller = tag >= Cast.ATTR_TALLER_THAN and tag < Cast.ATTR_TALLER_THAN + 4
                local shorter = tag >= Cast.ATTR_SHORTER_THAN and tag < Cast.ATTR_SHORTER_THAN + 4
                if taller or shorter then
                    local who = tag - (taller and Cast.ATTR_TALLER_THAN or Cast.ATTR_SHORTER_THAN)
                    ck:ok(who < shape.items, "reference out of range")
                    local ref = Cast.suspects[cast[0][who]].inches
                    local want = 0
                    for j = 0, shape.items - 1 do
                        if j ~= who then
                            local h = Cast.suspects[cast[0][j]].inches
                            if (taller and h > ref) or (shorter and h < ref) then want = bit.bor(want, lshift(1, j)) end
                        end
                    end
                    ck:ok(attrs.mask[i] == want, "height mask mismatch")
                    ck:ok(band(attrs.mask[i], lshift(1, who)) == 0, "reference inside its own comparison")
                end
            end
        end
    end
    ck:report("comparative height masks match the dossier")
end

---------------------------------------------------------------------------------------------------
-- The generator, swept

local function everyClueHolds(p)
    for _i, clue in ipairs(p.clues) do
        if not Core.clueHolds(clue, p) then return false end
    end
    return true
end

local function gridMatchesSolution(p, grid)
    for a = 0, p.shape.cats - 1 do
        for b = a + 1, p.shape.cats - 1 do
            for r = 0, p.shape.items - 1 do
                if grid:get(a, p.assign[a][r], b, p.assign[b][r]) ~= YES then return false end
            end
        end
    end
    return true
end

-- No clue is droppable and still leaves a case a person can solve (murder clue and statements are structural).
local function isMinimal(p)
    for i = 1, #p.clues do
        local clue = p.clues[i]
        if clue.anchor ~= 1 and clue.speaker == NOBODY then
            local probe = Core.copyPuzzle(p)
            table.remove(probe.clues, i)
            if Core.deduce(probe, Core.Grid.new(probe.shape)) >= 0 then return false end
        end
    end
    return true
end

local function samePuzzle(a, b)
    if a.seed ~= b.seed or a.tier ~= b.tier or a.rounds ~= b.rounds or a.murderRow ~= b.murderRow then return false end
    if #a.clues ~= #b.clues then return false end
    for c = 0, a.shape.cats - 1 do
        for i = 0, a.shape.items - 1 do
            if a.assign[c][i] ~= b.assign[c][i] or a.cast[c][i] ~= b.cast[c][i] then return false end
        end
    end
    for i, x in ipairs(a.clues) do
        local y = b.clues[i]
        for _k, f in ipairs({ "anchor", "anchorCat", "anchorItem", "targetCat", "targetMask", "speaker", "voice", "attr" }) do
            if x[f] ~= y[f] then return false end
        end
    end
    return true
end

local SWEEP = { [0] = 250, 150, 40, 40 }
local timing = {}
for tier = 0, 3 do
    local shape = Core.shapeOf(tier)
    local names = { unique = newCheck(), holds = newCheck(), minimal = newCheck(), fair = newCheck(), deterministic = newCheck(),
        shape = newCheck(), scene = newCheck(), sentences = newCheck(), save = newCheck() }
    local clueTotal, clueMin, clueMax, roundMax, attrClues, heightClues = 0, 999, 0, 0, 0, 0
    local cpuTotal, cpuMax, genFailed = 0, 0, 0
    local cases = 0
    for s = 1, SWEEP[tier] do
        local seed = (s * 2654435761 + 101) % 4294967296
        local t0 = os.clock()
        local p = makeCase(tier, seed)
        local dt = os.clock() - t0
        cpuTotal = cpuTotal + dt
        if dt > cpuMax then cpuMax = dt end
        if not p then
            genFailed = genFailed + 1
        else
            cases = cases + 1
            names.shape:ok(p.shape.cats == shape.cats and p.shape.items == shape.items and #p.clues > 0 and #p.clues <= 24, "shape or clue count")
            -- 1. exactly one solution, by exhaustive enumeration (shares no code with the pencil solver)
            names.unique:ok(Core.countSolutions(p, 2) == 1, "seed " .. seed)
            -- 2. every clue is true of the solution
            names.holds:ok(everyClueHolds(p), "seed " .. seed)
            -- 3. minimal
            names.minimal:ok(isMinimal(p), "seed " .. seed)
            -- 4. fair: pencil rules alone reach the answer, cell for cell
            local grid = Core.Grid.new(p.shape)
            local rounds = Core.deduce(p, grid)
            names.fair:ok(rounds >= 0 and grid:complete() and gridMatchesSolution(p, grid), "seed " .. seed)
            -- 5. deterministic, which is what lets a save be a seed
            local again = makeCase(tier, seed)
            names.deterministic:ok(again and samePuzzle(again, p) and Core.fingerprint(again) == Core.fingerprint(p), "seed " .. seed)
            -- the scene clue is last, and every sentence is real text
            names.scene:ok(p.clues[#p.clues].anchor == 1, "scene clue not last")
            for i = 1, #p.clues do
                local line = Text.clueLine(p, i)
                names.sentences:ok(#line > 10 and #line < 159 and line:match("^%u") and (line:match("%.$") or line:match('"$'))
                    and not line:find("%%s") and not line:find("  ", 1, true) and not line:find(" .", 1, true)
                    and not line:find("nil", 1, true) and not line:find("wanted ", 1, true)
                    and not line:find("\226\128\148", 1, true), line)
            end
            -- save and restore the case as plain data
            local restored = Core.unpack(Core.pack(p))
            names.save:ok(restored and samePuzzle(restored, p), "pack/unpack seed " .. seed)

            clueTotal = clueTotal + #p.clues
            clueMin = math.min(clueMin, #p.clues)
            clueMax = math.max(clueMax, #p.clues)
            roundMax = math.max(roundMax, rounds)
            for _i, clue in ipairs(p.clues) do
                local tag = clue.attr
                if tag ~= NO_ATTR then
                    attrClues = attrClues + 1
                    if tag == Cast.ATTR_TALLEST or tag == Cast.ATTR_SHORTEST or (tag >= Cast.ATTR_TALLER_THAN and tag < Cast.ATTR_TALLER_THAN + 4)
                        or (tag >= Cast.ATTR_SHORTER_THAN and tag < Cast.ATTR_SHORTER_THAN + 4) then
                        heightClues = heightClues + 1
                    end
                end
            end
        end
    end
    local label = TIER_NAMES[tier]
    T.ok(genFailed == 0, label .. ": generate() never gave up (" .. cases .. " cases)")
    names.shape:report(label .. ": shape and clue count in range")
    names.unique:report(label .. ": exactly one solution (exhaustive count)")
    names.holds:report(label .. ": every clue is true of the solution")
    names.minimal:report(label .. ": no clue can be dropped")
    names.fair:report(label .. ": pencil rules alone solve it, matching the solution")
    names.deterministic:report(label .. ": same seed gives the same case")
    names.scene:report(label .. ": the crime scene clue comes last")
    names.sentences:report(label .. ": every sentence reads")
    names.save:report(label .. ": a case survives save and restore")
    T.ok(attrClues * 12 >= clueTotal, label .. ": dossier clues are at least 1 in 12 of all clues")
    T.ok(heightClues > 0, label .. ": height clues occur")
    print(string.format("INFO %-12s %3d cases  clues %d-%d (avg %.1f)  rounds <= %d  dossier %d (height %d)  generate CPU avg %.0f ms, max %.0f ms",
        label, cases, clueMin, clueMax, cases > 0 and clueTotal / cases or 0, roundMax, attrClues, heightClues,
        cases > 0 and cpuTotal / cases * 1000 or 0, cpuMax * 1000))
    timing[tier] = { avg = cpuTotal / math.max(cases, 1), max = cpuMax }
end

---------------------------------------------------------------------------------------------------
-- Cross-check against cases made by the C++ generator (tools/crossplay/shelf/gen/murdle/make_golden.py)

do
    local ck = newCheck()
    local byField = newCheck()
    for _i, g in ipairs(Golden) do
        local tier, seed = g[1], g[2]
        local shape = Core.shapeOf(tier)
        local cast = Cast.drawCast(seed, shape)
        local p = cast and Core.generate(tier, seed, cast, Cast.attrMasksFor(cast, shape))
        ck:ok(p ~= nil, "no case for tier " .. tier .. " seed " .. seed)
        if p then
            byField:ok(Core.fingerprint(p) == g[3], "fingerprint tier " .. tier .. " seed " .. seed)
            byField:ok(#p.clues == g[4], "clue count tier " .. tier .. " seed " .. seed)
            byField:ok(p.rounds == g[5], "rounds tier " .. tier .. " seed " .. seed)
            byField:ok(p.murderRow == g[6], "murderer tier " .. tier .. " seed " .. seed)
            for c = 0, shape.cats - 1 do
                local l = {}
                for i = 0, shape.items - 1 do l[#l + 1] = tostring(p.cast[c][i]) end
                byField:ok(g.cast[c + 1] == string.format("c%d=%s", c, table.concat(l, ",")), "cast tier " .. tier .. " seed " .. seed)
            end
            for i = 1, #g.lines do
                byField:ok(Text.clueLine(p, i) == g.lines[i], "sentence " .. i .. " tier " .. tier .. " seed " .. seed .. ": " .. Text.clueLine(p, i))
            end
            byField:ok(#p.clues == #g.lines, "sentence count")
        end
    end
    ck:report("C++ golden cases can all be regenerated (" .. #Golden .. " cases)")
    byField:report("C++ golden cases match field for field and sentence for sentence")
end

---------------------------------------------------------------------------------------------------
-- Impossible tier: statements

do
    local ck = newCheck()
    for s = 1, 80 do
        local p = makeCase(3, (s * 40503 + 7) % 4294967296)
        ck:ok(p ~= nil, "case")
        if p then
            local spoken, liars = 0, 0
            local spoke = {}
            local seenProp = {}
            for _i, clue in ipairs(p.clues) do
                if clue.speaker ~= NOBODY then
                    spoken = spoken + 1
                    ck:ok(clue.speaker < p.shape.items and not spoke[clue.speaker], "one statement per suspect")
                    spoke[clue.speaker] = true
                    local bare = Core.newClue(clue)
                    bare.speaker = NOBODY
                    local claimTrue = Core.clueHolds(bare, p)
                    local isMurderer = Core.rowOf(p, SUSPECT, clue.speaker) == p.murderRow
                    ck:ok(claimTrue ~= isMurderer, "statement honesty")
                    if not claimTrue then liars = liars + 1 end
                    -- the murderer lies about somebody else
                    if clue.speaker == p.murderRow then ck:ok(clue.anchorItem ~= clue.speaker, "murderer lies about themselves") end
                    -- nobody places the murderer at the scene
                    if clue.anchorItem == p.murderRow then
                        local sceneItem = p.assign[clue.targetCat][p.murderRow]
                        ck:ok(band(clue.targetMask, lshift(1, sceneItem)) == 0, "statement places murderer at the scene")
                    end
                    local key = clue.anchorItem .. ":" .. clue.targetCat .. ":" .. clue.targetMask
                    ck:ok(not seenProp[key], "two statements assert the same thing")
                    seenProp[key] = true
                end
            end
            ck:ok(spoken == p.shape.items and liars == 1, "four statements and exactly one lie")
        end
    end
    ck:report("impossible: one statement per suspect, exactly one lies, none gives the case away")
end

do
    -- The dossier bias must be able to give up: this seed once produced no case at all.
    local p = makeCase(3, 1352920181)
    T.ok(p ~= nil, "the seed that starved the dossier bias still makes a case")
    T.eq(p and Core.countSolutions(p, 2), 1, "and that case has exactly one solution")
end

---------------------------------------------------------------------------------------------------
-- Sentences

do
    -- A denial names the ruled-out item, a positive names the item it allows.
    local p = makeCase(2, 4242)
    local place = LOCATION
    p.clues = { Core.newClue{ anchor = 0, anchorCat = SUSPECT, anchorItem = 0, targetCat = place, speaker = NOBODY,
        targetMask = band(0x0F, bit.bnot(lshift(1, 2))) } }
    local line = Text.clueLine(p, 1)
    T.ok(line:find(Text.label(p, SUSPECT, 0), 1, true) ~= nil, "denial starts with the suspect")
    T.ok(line:find("was not ", 1, true) ~= nil, "denial says was not")
    local function phrase(item) return Cast.places[p.cast[LOCATION][item]].phrase end
    T.ok(line:find(phrase(2), 1, true) ~= nil, "denial names the ruled-out place")
    T.ok(line:find(phrase(0), 1, true) == nil and line:find(phrase(1), 1, true) == nil, "denial names none of the open places")
    p.clues[1].targetMask = lshift(1, 1)
    line = Text.clueLine(p, 1)
    T.ok(line:find(phrase(1), 1, true) ~= nil and line:find(" not ", 1, true) == nil, "a positive names its place and not 'not'")
    -- Elementary has three items: a mask missing one item reads as a denial, not an either/or.
    local e = makeCase(0, 99)
    e.clues = { Core.newClue{ anchorCat = SUSPECT, anchorItem = 1, targetCat = WEAPON, targetMask = 0x03 } }
    T.ok(Text.clueLine(e, 1):find("did not carry", 1, true) ~= nil, "3 items: two-bit mask is a denial")
    -- Statements.
    local imp = makeCase(3, 5)
    local seenQuote = false
    for i = 1, #imp.clues do
        local c = imp.clues[i]
        if c.speaker ~= NOBODY then
            local l = Text.clueLine(imp, i)
            seenQuote = l:find(' says: "', 1, true) ~= nil and l:match('%."$') ~= nil
            break
        end
    end
    T.ok(seenQuote, "a statement is a quoted line: NAME says: \"...\"")
    -- How a suspect is described only uses the dossier columns the case asks about.
    local h = makeCase(1, 3)
    for i = 1, #h.clues do h.clues[i].attr = NO_ATTR end
    T.eq(Text.suspectAttributes(h, 0), "", "no attribute clues, no dossier columns")
    h.clues[1].attr = Cast.attrTag(Cast.KIND_EYES, 0)
    local sus = Cast.suspects[h.cast[0][0]]
    T.eq(Text.suspectAttributes(h, 0), (({ [0] = "brown", "blue", "green", "hazel" })[sus.eyes]) .. " eyes", "one live column is printed")
    h.clues[2].attr = Cast.ATTR_TALLER_THAN + 1
    T.ok(Text.suspectAttributes(h, 0):find("%d+'%d+\"") ~= nil, "a height clue prints feet and inches")
    -- Accusation line.
    local hb = makeCase(2, 8)
    local picks = { [0] = 0, 1, 2, 3 }
    local acc = Text.accusationLine(hb, picks)
    T.ok(acc:match("^It was %u+ with the %l+ in the %l+, driven by %l+%.$") or acc:match("^It was %u+ with the %l+ [%l ]+, driven by %l+%.$"), "accusation line: " .. acc)
    local el = makeCase(0, 8)
    T.ok(not Text.accusationLine(el, picks):find("driven", 1, true), "three-category accusation has no motive")
end

---------------------------------------------------------------------------------------------------
-- Accusation, the app's case maker, injected seed, and saving

do
    local p = makeCase(2, 123)
    local right = {}
    for c = 0, 3 do right[c] = p.assign[c][p.murderRow] end
    T.ok(Core.isRightAccusation(p, right), "naming the murderer's row is right")
    for c = 0, 3 do
        local wrong = {}
        for k = 0, 3 do wrong[k] = right[k] end
        wrong[c] = (wrong[c] + 1) % 4
        T.ok(not Core.isRightAccusation(p, wrong), "one wrong pick (category " .. c .. ") is wrong")
    end
    local el = makeCase(0, 123)
    local picks = {}
    for c = 0, 2 do picks[c] = el.assign[c][el.murderRow] end
    T.ok(Core.isRightAccusation(el, picks), "three-category accusation ignores a missing motive pick")

    -- Injected seed: newCase is a pure function of (tier, seed).
    for tier = 0, 3 do
        local a, b = Core.newCase(tier, 2026), Core.newCase(tier, 2026)
        T.ok(a and b and samePuzzle(a, b) and Core.fingerprint(a) == Core.fingerprint(b), "newCase is deterministic: " .. TIER_NAMES[tier])
        local c = Core.newCase(tier, 2027)
        T.ok(c and Core.fingerprint(c) ~= Core.fingerprint(a), "a different seed gives a different case: " .. TIER_NAMES[tier])
        T.eq(Core.countSolutions(a, 2), 1, "newCase result has exactly one solution: " .. TIER_NAMES[tier])
    end

    -- Save fidelity: a tampered save is dropped.
    local saved = Core.pack(p)
    T.ok(Core.unpack(saved) ~= nil, "a saved case restores")
    saved.clues[1][5] = (saved.clues[1][5] + 1) % 16
    T.ok(Core.unpack(saved) == nil, "a changed clue breaks the fingerprint and the save is dropped")
    T.ok(Core.unpack({ tier = 9 }) == nil and Core.unpack("junk") == nil and Core.unpack(nil) == nil, "garbage is dropped")
end

---------------------------------------------------------------------------------------------------
-- Mutation checks: the suite can go red

do
    local p = makeCase(2, 991)
    T.eq(Core.countSolutions(p, 2), 1, "baseline case is unique")
    -- Drop a deduced clue: the case must stop being unique (the pruner leaves nothing redundant).
    local probe = Core.copyPuzzle(p)
    local victim
    for i, c in ipairs(probe.clues) do if c.anchor ~= 1 and c.speaker == NOBODY then victim = i end end
    table.remove(probe.clues, victim)
    T.ok(Core.countSolutions(probe, 2) > 1, "dropping a clue leaves more than one solution")
    T.ok(Core.deduce(probe, Core.Grid.new(probe.shape)) < 0, "and the pencil solver can no longer finish")

    -- Falsify a clue by inverting its mask: it no longer holds against the claimed solution.
    local inv = Core.copyPuzzle(p)
    for _i, c in ipairs(inv.clues) do
        if c.anchor ~= 1 then
            c.targetMask = band(15, bit.bnot(c.targetMask))
            break
        end
    end
    T.ok(not everyClueHolds(inv), "an inverted clue is caught by the holds check")
    T.ok(Core.fingerprint(inv) ~= Core.fingerprint(p), "and changes the fingerprint")

    -- Move the solution out from under the clues.
    local moved = Core.copyPuzzle(p)
    moved.assign[1][0], moved.assign[1][1] = moved.assign[1][1], moved.assign[1][0]
    T.ok(not everyClueHolds(moved), "a different solution breaks some clue")

    -- Remove the murder clue: the murderer can no longer be found, and the case is not fair.
    local nomurder = Core.copyPuzzle(p)
    for i, c in ipairs(nomurder.clues) do if c.anchor == 1 then table.remove(nomurder.clues, i) break end end
    T.ok(Core.countSolutions(nomurder, 100) > 1, "without the murder clue the murderer is not determined")
end

---------------------------------------------------------------------------------------------------
-- Timing (CPU on this machine; the Verta is about 5x slower)

for tier = 0, 3 do
    T.ok(timing[tier].max < 3.0, string.format("%s: slowest case %.0f ms CPU here (limit 3000)", TIER_NAMES[tier], timing[tier].max * 1000))
end

T.done()
