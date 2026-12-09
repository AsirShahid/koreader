-- Pure-logic tests for Minesweeper. Ports CrossPlay host-tests/minesweeper/test_minesweeper.cpp (run on every
-- board size) and checks the port against golden vectors made by the real C++ (tools/crossplay/shelf/gen/minesweeper).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/minesweeper_core_test.lua
local bit = require("bit")
local Core = require("shelf/items/minesweeper/core")
local T = require("testlib")

local here = debug.getinfo(1, "S").source:match("@(.*/)")
local golden = dofile(here .. "../gen/minesweeper/golden.lua")

local MINE, REVEALED, FLAGGED = Core.MINE, Core.REVEALED, Core.FLAGGED
local band = bit.band
local CLASSIC = Core.sizeById("classic")

local function lcg(seed) return (seed * 1664525 + 1013904223) % 4294967296 end

local function newGame(size, seed) return Core.new(size.cols, size.rows, size.mines, seed or 1) end

local function mineCount(g)
    local n = 0
    for c = 0, g.cols - 1 do for r = 0, g.rows - 1 do if band(g.cell[c][r], MINE) ~= 0 then n = n + 1 end end end
    return n
end

local function copy(g)
    local n = Core.new(g.cols, g.rows, g.mines, 1)
    for c = 0, g.cols - 1 do for r = 0, g.rows - 1 do n.cell[c][r] = g.cell[c][r] end end
    n.status = g.status
    n.rng = { state = g.rng.state }
    return n
end

local function same(a, b)
    if a.status ~= b.status then return false end
    for c = 0, a.cols - 1 do for r = 0, a.rows - 1 do if a.cell[c][r] ~= b.cell[c][r] then return false end end end
    return true
end

-- Golden vectors from the C++ -----------------------------------------------------
for _i, want in ipairs(golden.layouts) do
    local g = newGame(CLASSIC, want.seed)
    T.eq(g.status, "fresh", "seed " .. want.seed .. ": fresh board has no mines yet")
    T.eq(mineCount(g), 0, "seed " .. want.seed .. ": no mines before the first tap")
    Core.reveal(g, want.tap[1], want.tap[2])
    local mines_ok = mineCount(g) == #want.mines
    for _j, m in ipairs(want.mines) do if band(g.cell[m[1]][m[2]], MINE) == 0 then mines_ok = false end end
    T.ok(mines_ok, "seed " .. want.seed .. ": the same ten mines as CrossPlay")
    local rev_ok = Core.revealedCount(g) == want.opened and #want.revealed == want.opened
    for _j, m in ipairs(want.revealed) do if band(g.cell[m[1]][m[2]], REVEALED) == 0 then rev_ok = false end end
    T.ok(rev_ok, "seed " .. want.seed .. ": the first tap opens the same " .. want.opened .. " cells")
    T.eq(g.status, want.status, "seed " .. want.seed .. ": status after the first tap")
    T.eq(g.rng.state % 4294967296, want.rng, "seed " .. want.seed .. ": generator state after laying mines")
end

local function driveWon(seed, tapc, tapr)
    local g = newGame(CLASSIC, seed)
    Core.reveal(g, tapc, tapr)
    for c = 0, g.cols - 1 do for r = 0, g.rows - 1 do if band(g.cell[c][r], MINE) ~= 0 then Core.toggleFlag(g, c, r) end end end
    local chords, digs, guard = 0, 0, 0
    while not Core.over(g) and guard < g.cols * g.rows * 3 do
        guard = guard + 1
        local played = false
        for c = 0, g.cols - 1 do
            for r = 0, g.rows - 1 do
                if not played then
                    local t = copy(g)
                    if Core.chord(t, c, r) then g = t; chords = chords + 1; played = true end
                end
            end
        end
        if not played then
            local dug = false
            for c = 0, g.cols - 1 do
                for r = 0, g.rows - 1 do
                    if not dug and band(g.cell[c][r], bit.bor(MINE, REVEALED, FLAGGED)) == 0 then
                        Core.reveal(g, c, r)
                        digs = digs + 1
                        dug = true
                    end
                end
            end
            if not dug then break end
        end
    end
    return g, chords, digs
end

for _i, want in ipairs(golden.perfect) do
    local g, chords, digs = driveWon(want.seed, want.tap[1], want.tap[2])
    T.ok(chords == want.chords and digs == want.digs and g.status == want.status and Core.revealedCount(g) == want.revealed,
        string.format("perfect play seed %d matches CrossPlay (%d chords, %d digs, %s)", want.seed, want.chords, want.digs, want.status))
end

do
    local s3 = 24680
    for _i, want in ipairs(golden.random) do
        s3 = lcg(s3)
        local g = newGame(CLASSIC, s3)
        local pick = { state = bit.tobit(s3) }
        local guard = 0
        while not Core.over(g) and guard < g.cols * g.rows * 8 do
            guard = guard + 1
            local roll = Core.nextRandom(pick)
            local col = math.floor(roll / 256) % g.cols
            local row = math.floor(roll / 65536) % g.rows
            if roll % 8 == 0 then Core.toggleFlag(g, col, row) else Core.reveal(g, col, row) end
        end
        T.ok(want.seed == s3 and guard == want.taps and g.status == want.status and Core.revealedCount(g) == want.revealed and Core.flagCount(g) == want.flags,
            string.format("random game %d matches CrossPlay (%d taps, %s)", _i, want.taps, want.status))
    end
end

-- Every board size --------------------------------------------------------------
for _k, size in ipairs(Core.SIZES) do
    local tag = size.name .. " " .. size.cols .. "x" .. size.rows .. ": "
    -- The first tap is always safe and always floods.
    local bad = 0
    local seed = 12345
    for _t = 1, 1500 do
        seed = lcg(seed)
        local col = math.floor(seed / 256) % size.cols
        local row = math.floor(seed / 65536) % size.rows
        local g = newGame(size, seed)
        if not Core.reveal(g, col, row) then bad = bad + 1 end
        if g.status == "lost" or mineCount(g) ~= size.mines or band(g.cell[col][row], MINE) ~= 0
            or Core.neighbouringMines(g, col, row) ~= 0 or Core.revealedCount(g) <= 1 then bad = bad + 1 end
    end
    T.eq(bad, 0, tag .. "the first tap is always safe and floods (1500 boards)")

    -- Mines reach every cell outside the safe 3 x 3 in a corner.
    local seen = {}
    seed = 909
    for _t = 1, 1500 do
        seed = lcg(seed)
        local g = newGame(size, seed)
        Core.reveal(g, 0, 0)
        for c = 0, g.cols - 1 do for r = 0, g.rows - 1 do if band(g.cell[c][r], MINE) ~= 0 then seen[c * 100 + r] = true end end end
    end
    local wrong = 0
    for c = 0, size.cols - 1 do
        for r = 0, size.rows - 1 do
            local excluded = c <= 1 and r <= 1
            if (seen[c * 100 + r] == true) == excluded then wrong = wrong + 1 end
        end
    end
    T.eq(wrong, 0, tag .. "mines reach every cell except the safe corner")

    -- An empty board opens completely from any cell.
    local empty_bad = 0
    for c = 0, size.cols - 1 do
        for r = 0, size.rows - 1 do
            local g = newGame(size, 1)
            g.status = "playing"
            if not Core.reveal(g, c, r) or Core.revealedCount(g) ~= size.cols * size.rows or g.status ~= "won" then empty_bad = empty_bad + 1 end
        end
    end
    T.eq(empty_bad, 0, tag .. "an empty board opens completely (and wins) from any cell")

    -- No revealed zero ever touches a covered cell.
    local zero_bad = 0
    seed = 555
    for _t = 1, 600 do
        seed = lcg(seed)
        local g = newGame(size, seed)
        Core.reveal(g, math.floor(seed / 256) % size.cols, math.floor(seed / 65536) % size.rows)
        for c = 0, g.cols - 1 do
            for r = 0, g.rows - 1 do
                if band(g.cell[c][r], REVEALED) ~= 0 and Core.neighbouringMines(g, c, r) == 0 then
                    for dc = -1, 1 do
                        for dr = -1, 1 do
                            if Core.inside(g, c + dc, r + dr) and band(g.cell[c + dc][r + dr], bit.bor(REVEALED, FLAGGED)) == 0 then zero_bad = zero_bad + 1 end
                        end
                    end
                end
            end
        end
    end
    T.eq(zero_bad, 0, tag .. "no revealed zero sits beside a covered cell")

    -- Random legal play: invariants after every tap.
    local inv_bad, wins, losses = 0, 0, 0
    seed = 24680
    for _m = 1, 300 do
        seed = lcg(seed)
        local g = newGame(size, seed)
        local pick = { state = bit.tobit(seed) }
        local guard = 0
        while not Core.over(g) and guard < size.cols * size.rows * 8 do
            guard = guard + 1
            local roll = Core.nextRandom(pick)
            local col, row = math.floor(roll / 256) % size.cols, math.floor(roll / 65536) % size.rows
            if roll % 8 == 0 then Core.toggleFlag(g, col, row) else Core.reveal(g, col, row) end
            if not Core.over(g) then
                for c = 0, g.cols - 1 do
                    for r = 0, g.rows - 1 do
                        local v = g.cell[c][r]
                        if band(v, MINE) ~= 0 and band(v, REVEALED) ~= 0 then inv_bad = inv_bad + 1 end
                        if band(v, REVEALED) ~= 0 and band(v, FLAGGED) ~= 0 then inv_bad = inv_bad + 1 end
                    end
                end
            end
        end
        if not Core.over(g) then inv_bad = inv_bad + 1 end
        if mineCount(g) ~= size.mines then inv_bad = inv_bad + 1 end
        if g.status == "won" then wins = wins + 1 elseif g.status == "lost" then losses = losses + 1 end
    end
    T.eq(inv_bad, 0, tag .. "random play holds every invariant (300 games)")
    T.ok(losses > wins, tag .. "random tapping mostly loses (" .. wins .. " won, " .. losses .. " lost)")
end

-- Hand-built positions (classic board) ------------------------------------------------
local function playing(seed)
    local g = newGame(CLASSIC, seed or 7)
    g.status = "playing"
    return g
end
local function addMine(g, c, r) g.cell[c][r] = bit.bor(g.cell[c][r], MINE) end
local function open(g, c, r) g.cell[c][r] = bit.bor(g.cell[c][r], REVEALED) end

do
    local g = playing()
    addMine(g, 3, 3)
    T.ok(Core.reveal(g, 0, 0), "a zero reveals")
    T.ok(band(g.cell[0][0], REVEALED) ~= 0, "(0,0) is open")
    T.ok(Core.revealedCount(g) > 10, "a zero floods")
    T.ok(band(g.cell[3][3], REVEALED) == 0, "a flood never reveals the mine")
    local n = playing()
    addMine(n, 0, 0)
    T.ok(Core.reveal(n, 1, 1), "a number reveals")
    T.eq(Core.revealedCount(n), 1, "a number opens only itself")
end

do
    local g = playing(11)
    T.ok(Core.toggleFlag(g, 4, 4), "flag planted")
    T.ok(Core.reveal(g, 0, 0), "flood on an empty board")
    T.ok(band(g.cell[4][4], REVEALED) == 0 and band(g.cell[4][4], FLAGGED) ~= 0, "the flood stops at a flag and cannot tear it off")
    T.ok(not Core.canReveal(g, 4, 4), "a flagged cell cannot be dug")
    T.ok(Core.toggleFlag(g, 4, 4), "flag lifted")
    T.ok(Core.reveal(g, 4, 4), "now it opens")
    T.eq(g.status, "won", "empty board with everything open is won")
end

do
    local g = playing(3)
    T.eq(Core.minesRemaining(g), 10, "ten mines to find")
    Core.toggleFlag(g, 0, 0)
    T.eq(Core.minesRemaining(g), 9, "a flag lowers the counter")
    T.eq(Core.flagCount(g), 1, "one flag")
    Core.toggleFlag(g, 0, 0)
    T.eq(Core.minesRemaining(g), 10, "lifting restores it")
    for i = 0, 11 do Core.toggleFlag(g, i % 8, math.floor(i / 8)) end
    T.ok(Core.minesRemaining(g) < 0, "over-flagging goes negative")
    local other = playing(5)
    Core.reveal(other, 0, 0)
    T.ok(not Core.toggleFlag(other, 0, 0), "no flag on a revealed cell")
end

do
    local g = playing(99)
    addMine(g, 2, 2)
    T.ok(Core.reveal(g, 2, 2), "digging a mine")
    T.eq(g.status, "lost", "loses")
    T.ok(Core.over(g), "over")
    T.ok(not Core.canReveal(g, 5, 5) and not Core.reveal(g, 5, 5) and not Core.toggleFlag(g, 5, 5), "a lost board accepts nothing")
    T.eq(g.struck[1] * 100 + g.struck[2], 202, "the struck mine is remembered")
end

do
    local g = playing(4242)
    addMine(g, 0, 0)
    for c = 0, g.cols - 1 do
        for r = 0, g.rows - 1 do
            if not (c == 0 and r == 0) and g.status ~= "won" then Core.reveal(g, c, r) end
        end
    end
    T.eq(g.status, "won", "clearing every safe cell wins")
    T.ok(band(g.cell[0][0], REVEALED) == 0, "and the mine stays hidden")
end

do
    local g = Core.new(8, 10, 10, 3)
    g.status = "playing"
    addMine(g, 2, 2)
    Core.reveal(g, 2, 2)
    Core.start(g, 4)
    T.eq(g.status, "fresh", "start() clears a finished board")
    T.eq(Core.revealedCount(g), 0, "nothing revealed")
    T.eq(mineCount(g), 0, "no mines")
    T.eq(Core.flagCount(g), 0, "no flags")
    T.ok(Core.canReveal(g, 0, 0), "and it is playable again")
end

do
    local g = playing(8)
    addMine(g, 0, 0)
    T.ok(Core.toggleFlag(g, 7, 9), "flag a safe cell")
    for c = 0, g.cols - 1 do for r = 0, g.rows - 1 do if not (c == 0 and r == 0) then Core.reveal(g, c, r) end end end
    T.ok(g.status ~= "won", "a flagged safe cell is not cleared")
    T.ok(Core.toggleFlag(g, 7, 9), "lift it")
    T.ok(Core.reveal(g, 7, 9), "open it")
    T.eq(g.status, "won", "now it is won")
end

-- Chording ----------------------------------------------------------------------------------
local function satisfiedOne()
    local g = playing(21)
    addMine(g, 3, 0)
    open(g, 2, 1)
    return g
end

do
    local g = playing(21)
    addMine(g, 3, 0); addMine(g, 0, 0); addMine(g, 1, 3); addMine(g, 4, 3)
    open(g, 2, 1)
    T.eq(Core.neighbouringMines(g, 2, 1), 1, "(2,1) shows 1")
    T.ok(Core.toggleFlag(g, 3, 0), "flag the mine")
    T.eq(Core.neighbouringFlags(g, 2, 1), 1, "it carries one flag")
    local expected = {}
    for dc = -1, 1 do
        for dr = -1, 1 do
            local c, r = 2 + dc, 1 + dr
            if not (dc == 0 and dr == 0) and Core.inside(g, c, r) and band(g.cell[c][r], bit.bor(REVEALED, FLAGGED)) == 0 then
                expected[#expected + 1] = { c, r }
            end
        end
    end
    T.eq(#expected, 7, "seven neighbours to open")
    local before = Core.revealedCount(g)
    T.ok(Core.chord(g, 2, 1), "the chord opens")
    T.eq(g.status, "playing", "still playing")
    local all_open = true
    for _i, e in ipairs(expected) do if band(g.cell[e[1]][e[2]], REVEALED) == 0 then all_open = false end end
    T.ok(all_open, "all seven neighbours are open")
    T.eq(Core.revealedCount(g) - before, 7, "and nothing beyond them")
    T.ok(band(g.cell[3][0], REVEALED) == 0 and band(g.cell[3][0], FLAGGED) ~= 0, "the flagged mine is untouched")
    T.ok(band(g.cell[0][0], REVEALED) == 0 and band(g.cell[1][3], REVEALED) == 0 and band(g.cell[4][3], REVEALED) == 0, "other mines stay buried")
end

do
    local g = satisfiedOne()
    local before = copy(g)
    T.eq(Core.neighbouringFlags(g, 2, 1), 0, "no flags yet")
    T.ok(not Core.chord(g, 2, 1) and same(before, g), "too few flags: nothing happens")
    Core.toggleFlag(g, 3, 0); Core.toggleFlag(g, 2, 0)
    before = copy(g)
    T.ok(not Core.chord(g, 2, 1) and same(before, g), "too many flags: nothing happens")
end

do
    local g = satisfiedOne()
    Core.toggleFlag(g, 3, 0)
    T.ok(not Core.chord(g, 1, 1), "a covered cell cannot chord")
    T.ok(not Core.chord(g, 3, 0), "a flagged cell cannot chord")
    T.ok(not Core.chord(g, -1, 0) and not Core.chord(g, 8, 10), "off the board cannot chord")
    local settled = satisfiedOne()
    Core.toggleFlag(settled, 3, 0)
    settled.status = "lost"
    local before = copy(settled)
    T.ok(not Core.chord(settled, 2, 1) and same(before, settled), "a settled game accepts no chord")
end

do
    local g = playing(77)
    addMine(g, 3, 0)
    open(g, 2, 1)
    Core.toggleFlag(g, 2, 0)
    T.eq(Core.neighbouringFlags(g, 2, 1), 1, "wrong flag, right count")
    T.ok(Core.chord(g, 2, 1), "the chord runs")
    T.eq(g.status, "lost", "a chord on a wrong flag detonates")
    T.ok(band(g.cell[3][0], REVEALED) ~= 0 and band(g.cell[3][0], MINE) ~= 0, "the struck mine is bared")
    T.ok(not Core.reveal(g, 7, 9) and not Core.toggleFlag(g, 7, 9) and not Core.chord(g, 2, 1), "and the board is frozen")
end

-- An independent model of the rules (recursion where the core uses a queue) --------------------
local function modelMines(g, c, r)
    local n = 0
    for cc = c - 1, c + 1 do for rr = r - 1, r + 1 do
        if not (cc == c and rr == r) and cc >= 0 and cc < g.cols and rr >= 0 and rr < g.rows and band(g.cell[cc][rr], MINE) ~= 0 then n = n + 1 end
    end end
    return n
end
local function modelFlags(g, c, r)
    local n = 0
    for cc = c - 1, c + 1 do for rr = r - 1, r + 1 do
        if not (cc == c and rr == r) and cc >= 0 and cc < g.cols and rr >= 0 and rr < g.rows and band(g.cell[cc][rr], FLAGGED) ~= 0 then n = n + 1 end
    end end
    return n
end
local function modelWon(g)
    for c = 0, g.cols - 1 do for r = 0, g.rows - 1 do
        if band(g.cell[c][r], MINE) == 0 and band(g.cell[c][r], REVEALED) == 0 then return false end
    end end
    return true
end
local function modelOpen(g, c, r)
    if c < 0 or c >= g.cols or r < 0 or r >= g.rows then return end
    if band(g.cell[c][r], bit.bor(REVEALED, FLAGGED)) ~= 0 then return end
    g.cell[c][r] = bit.bor(g.cell[c][r], REVEALED)
    if modelMines(g, c, r) ~= 0 then return end
    for cc = c - 1, c + 1 do for rr = r - 1, r + 1 do
        if not (cc == c and rr == r) then modelOpen(g, cc, rr) end
    end end
end
local function modelDig(g, c, r)
    if g.status ~= "playing" then return end
    if c < 0 or c >= g.cols or r < 0 or r >= g.rows then return end
    if band(g.cell[c][r], bit.bor(REVEALED, FLAGGED)) ~= 0 then return end
    if band(g.cell[c][r], MINE) ~= 0 then
        g.cell[c][r] = bit.bor(g.cell[c][r], REVEALED)
        g.status = "lost"
        return
    end
    modelOpen(g, c, r)
    if modelWon(g) then g.status = "won" end
end
local function modelChord(g, c, r)
    if g.status ~= "playing" then return false end
    if c < 0 or c >= g.cols or r < 0 or r >= g.rows then return false end
    if band(g.cell[c][r], REVEALED) == 0 then return false end
    if modelFlags(g, c, r) ~= modelMines(g, c, r) then return false end
    for cc = c - 1, c + 1 do for rr = r - 1, r + 1 do
        if not (cc == c and rr == r) then modelDig(g, cc, rr) end
    end end
    return true
end

do
    local g = playing(31)
    addMine(g, 0, 0)
    open(g, 1, 1)
    Core.toggleFlag(g, 0, 0)
    local model = copy(g)
    T.ok(Core.chord(g, 1, 1) and modelChord(model, 1, 1) and same(g, model), "a chord cascades exactly like the model")
    T.eq(Core.revealedCount(g), g.cols * g.rows - 1, "everything but the flagged mine is open")
    T.eq(g.status, "won", "and that is a win")
end

do
    local seed, chords, losses, cascades = 13579, 0, 0, 0
    local mismatch = 0
    local classic_and_large = { CLASSIC, Core.sizeById("large") }
    for _s, size in ipairs(classic_and_large) do
        for _m = 1, 150 do
            seed = lcg(seed)
            local g = newGame(size, seed)
            local pick = { state = bit.tobit(seed) }
            Core.reveal(g, math.floor(seed / 256) % size.cols, math.floor(seed / 65536) % size.rows)
            local guard = 0
            while not Core.over(g) and guard < size.cols * size.rows * 3 do
                guard = guard + 1
                local played = false
                for c = 0, size.cols - 1 do
                    for r = 0, size.rows - 1 do
                        if not played then
                            local viaChord = copy(g)
                            if Core.chord(viaChord, c, r) then
                                local viaModel = copy(g)
                                if not (modelChord(viaModel, c, r) and same(viaChord, viaModel)) then mismatch = mismatch + 1 end
                                chords = chords + 1
                                if viaChord.status == "lost" then losses = losses + 1 end
                                if Core.revealedCount(viaChord) - Core.revealedCount(g) > 8 then cascades = cascades + 1 end
                                g = viaChord
                                played = true
                            end
                        end
                    end
                end
                if not played then
                    local roll = Core.nextRandom(pick)
                    local col, row = math.floor(roll / 256) % size.cols, math.floor(roll / 65536) % size.rows
                    if roll % 4 == 0 then
                        local honest = roll % 8 >= 4
                        local planted = false
                        for i = 0, size.cols * size.rows - 1 do
                            if not planted then
                                local c, r = (col + i) % size.cols, (row + math.floor(i / size.cols)) % size.rows
                                local v = g.cell[c][r]
                                if band(v, bit.bor(REVEALED, FLAGGED)) == 0 and (band(v, MINE) ~= 0) == honest then
                                    Core.toggleFlag(g, c, r)
                                    planted = true
                                end
                            end
                        end
                        if not planted then Core.dig(g, col, row) end
                    else
                        Core.dig(g, col, row)
                    end
                end
            end
        end
    end
    T.eq(mismatch, 0, "every chord on dealt boards equals the independent model (" .. chords .. " chords)")
    T.ok(chords > 200 and losses > 0 and cascades > 0, "the sweep saw chords, detonations and cascades")
end

do
    local wins, chord_wins = 0, 0
    local seed = 8642
    for _m = 1, 100 do
        seed = lcg(seed)
        local g = newGame(CLASSIC, seed)
        Core.reveal(g, math.floor(seed / 256) % g.cols, math.floor(seed / 65536) % g.rows)
        for c = 0, g.cols - 1 do for r = 0, g.rows - 1 do if band(g.cell[c][r], MINE) ~= 0 then Core.toggleFlag(g, c, r) end end end
        local guard = 0
        while not Core.over(g) and guard < 300 do
            guard = guard + 1
            local played = false
            for c = 0, g.cols - 1 do for r = 0, g.rows - 1 do
                if not played then
                    local t = copy(g)
                    local m = copy(g)
                    if Core.chord(t, c, r) then
                        T.ok(modelChord(m, c, r) and same(t, m), "winning-path chord equals the model")
                        if t.status == "won" then chord_wins = chord_wins + 1 end
                        g = t
                        played = true
                    end
                end
            end end
            if not played then
                local dug = false
                for c = 0, g.cols - 1 do for r = 0, g.rows - 1 do
                    if not dug and band(g.cell[c][r], bit.bor(MINE, REVEALED, FLAGGED)) == 0 then Core.reveal(g, c, r); dug = true end
                end end
                if not dug then break end
            end
        end
        if g.status == "won" then wins = wins + 1 end
    end
    T.eq(wins, 100, "with every mine flagged, all 100 games are won")
    T.ok(chord_wins > 0, "a chord can be the winning move (" .. chord_wins .. ")")
end

do
    local g = satisfiedOne()
    T.ok(Core.dig(g, 0, 5) and band(g.cell[0][5], REVEALED) ~= 0, "dig on a covered cell digs")
    local ready = satisfiedOne()
    Core.toggleFlag(ready, 3, 0)
    T.ok(Core.dig(ready, 2, 1) and band(ready.cell[1][1], REVEALED) ~= 0, "dig on a satisfied number chords")
    local idle = satisfiedOne()
    local before = copy(idle)
    T.ok(not Core.dig(idle, 2, 1) and same(before, idle), "dig on an unsatisfied number does nothing")
    local guarded = satisfiedOne()
    Core.toggleFlag(guarded, 3, 0)
    T.ok(not Core.dig(guarded, 3, 0) and band(guarded.cell[3][0], REVEALED) == 0, "dig never opens a flagged cell")
end

-- Sizes and saving ----------------------------------------------------------------------------
do
    T.eq(#Core.SIZES, 4, "four board sizes")
    T.ok(CLASSIC.cols == 8 and CLASSIC.rows == 10, "classic is CrossPlay's 8 x 10")
    T.eq(CLASSIC.mines, 10, "classic has ten mines")
    local ok = true
    for _i, s in ipairs(Core.SIZES) do
        if s.mines > s.cols * s.rows - 9 then ok = false end
        if s.cols > 12 or s.rows > 16 then ok = false end
    end
    T.ok(ok, "every size leaves room for the safe opening and fits the screen")
    local g = newGame(Core.sizeById("medium"), 77)
    Core.reveal(g, 4, 6)
    Core.toggleFlag(g, 0, 12)
    local round = Core.unpack(Core.pack(g))
    T.ok(round and same(g, round) and round.cols == 10 and round.rows == 13 and round.mines == 20, "pack and unpack round-trip a game")
    T.eq(round.rng.state, g.rng.state, "and the generator state")
    local fresh = Core.unpack(Core.pack(newGame(CLASSIC, 5)))
    T.ok(fresh and fresh.status == "fresh", "a fresh board round-trips")
    T.ok(Core.unpack({}) == nil and Core.unpack(nil) == nil, "bad data is refused")
    local bad = Core.pack(g)
    bad.cells[1] = 99
    T.ok(Core.unpack(bad) == nil, "a corrupt cell is refused")
    local wrong_mines = Core.pack(g)
    wrong_mines.mines = 3
    T.ok(Core.unpack(wrong_mines) == nil, "a mine count that does not match is refused")
end

T.done()
