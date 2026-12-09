-- Pure-logic tests for Battleship. Ports CrossPlay host-tests/battleship/test_battleship.cpp and checks
-- the port against golden vectors made by the real C++ (tools/crossplay/shelf/gen/battleship).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/battleship_core_test.lua
local Core = require("shelf/items/battleship/core")
local T = require("testlib")

local here = debug.getinfo(1, "S").source:match("@(.*/)")
local golden = dofile(here .. "../gen/battleship/golden.lua")

local SIZE, CELLS = Core.SIZE, Core.CELLS
local LENGTH = Core.LENGTH
local cellOf, rowOf, colOf = Core.cellOf, Core.rowOf, Core.colOf

local function fleetFrom(list)
    local f = Core.newFleet()
    for i, s in ipairs(list) do f.ships[i] = { bow = s[1], horizontal = s[2] == 1 } end
    return f
end

local function sameFleet(a, b)
    for i = 1, 5 do
        if a.ships[i].bow ~= b.ships[i].bow or a.ships[i].horizontal ~= b.ships[i].horizontal then return false end
    end
    return true
end

-- Geometry ----------------------------------------------------------------
T.eq(cellOf(0, 0), 0, "A1 is cell 0")
T.eq(cellOf(9, 9), 99, "J10 is cell 99")
T.eq(rowOf(34), 3, "row of 34")
T.eq(colOf(34), 4, "column of 34")
T.eq(Core.shipCell({ bow = cellOf(2, 3), horizontal = true }, 2), cellOf(2, 5), "across ship cell")
T.eq(Core.shipCell({ bow = cellOf(2, 3), horizontal = false }, 2), cellOf(4, 3), "down ship cell")
T.eq(Core.cellName(cellOf(0, 0)), "A1", "A1")
T.eq(Core.cellName(cellOf(9, 9)), "J10", "J10")
T.eq(Core.cellName(cellOf(3, 2)), "C4", "C4")
T.eq(Core.cellName(-1), "", "no name off the board")
T.eq(#LENGTH, 5, "five ships")
T.eq(LENGTH[1] + LENGTH[2] + LENGTH[3] + LENGTH[4] + LENGTH[5], Core.FLEET_CELLS, "seventeen fleet cells")
T.eq(Core.shipName(1), "Carrier", "carrier first")
T.eq(Core.shipName(5), "Destroyer", "destroyer last")

-- Golden vectors from the C++ -----------------------------------------------
for _i, g in ipairs(golden.stream) do
    local rng = Core.newRng(g.seed)
    local ok = true
    for _j, v in ipairs(g.values) do if Core.nextRandom(rng) ~= v then ok = false end end
    T.ok(ok, "xorshift stream for seed " .. g.seed .. " matches CrossPlay")
end
for _i, g in ipairs(golden.fleets) do
    local fleet = Core.newFleet()
    Core.randomFleet(fleet, Core.newRng(g.seed))
    T.ok(sameFleet(fleet, fleetFrom(g.fleet)), "random fleet for seed " .. g.seed .. " matches CrossPlay")
end
for _i, g in ipairs(golden.gunner) do
    local rng = Core.newRng(g.seed)
    local side = Core.newSide()
    Core.randomFleet(side.fleet, rng)
    side.placed = true
    T.ok(sameFleet(side.fleet, fleetFrom(g.fleet)), "gunner test fleet for seed " .. g.seed .. " matches")
    local same, at = true, nil
    for n, want in ipairs(g.shots) do
        local cell = Core.chooseShot(side, rng)
        if cell ~= want then same = false at = n break end
        Core.markShot(side, cell)
    end
    T.ok(same and Core.defeated(side), "gunner plays CrossPlay's exact " .. #g.shots .. " shots for seed " .. g.seed .. (at and (" (differs at shot " .. at .. ")") or ""))
end
for _i, g in ipairs(golden.duel) do
    local rng = Core.newRng(g.seed)
    local game = Core.new()
    local zero, one = Core.newFleet(), Core.newFleet()
    Core.randomFleet(zero, rng)
    Core.randomFleet(one, rng)
    Core.place(game, 0, zero)
    Core.place(game, 1, one)
    local same = true
    local n = 0
    while not Core.over(game) and n < 200 do
        local shooter = game.turn
        local cell = Core.chooseShot(game.side[1 - shooter], rng)
        n = n + 1
        if cell ~= g.shots[n] then same = false break end
        Core.fire(game, cell)
    end
    T.ok(same and n == #g.shots, "duel for seed " .. g.seed .. " plays the same " .. #g.shots .. " shots")
    T.eq(Core.winner(game), g.winner, "duel for seed " .. g.seed .. " has the same winner")
end

-- Every legal placement of every ship ------------------------------------------
local function spell(ship, length)
    local cells = {}
    for i = 0, length - 1 do
        local row = ship.horizontal and rowOf(ship.bow) or rowOf(ship.bow) + i
        local col = ship.horizontal and colOf(ship.bow) + i or colOf(ship.bow)
        cells[#cells + 1] = row * SIZE + col
    end
    return cells
end

local function onBoard(cells)
    for _i, c in ipairs(cells) do if c < 0 or c >= CELLS then return false end end
    local r, c0 = rowOf(cells[1]), colOf(cells[1])
    local same_row, same_col = true, true
    for _i, c in ipairs(cells) do
        if rowOf(c) ~= r then same_row = false end
        if colOf(c) ~= c0 then same_col = false end
    end
    return same_row or same_col
end

local function lonelyFleet(index, ship)
    local fleet = Core.newFleet()
    local row = SIZE - 1
    for i = 1, 5 do
        if i == index then
            fleet.ships[i] = ship
        else
            fleet.ships[i] = { bow = cellOf(row, 0), horizontal = true }
            row = row - 1
        end
    end
    return fleet
end

do
    local mismatches = 0
    for index = 1, 5 do
        local length = LENGTH[index]
        local legal = 0
        for bow = 0, CELLS - 1 do
            for _h, horizontal in ipairs({ false, true }) do
                local ship = { bow = bow, horizontal = horizontal }
                local fleet = lonelyFleet(index, ship)
                local allowed = Core.canPlace(fleet, index, ship)
                local cells = spell(ship, length)
                local clear = onBoard(cells)
                if clear then
                    for other = 1, 5 do
                        if other ~= index then
                            for _j, c in ipairs(spell(fleet.ships[other], LENGTH[other])) do
                                for _k, mine in ipairs(cells) do if mine == c then clear = false end end
                            end
                        end
                    end
                end
                if allowed ~= clear then mismatches = mismatches + 1 end
                if allowed then legal = legal + 1 end
            end
        end
        -- With nothing else on the board a ship of length L has 2 * 10 * (10 - L + 1) placements.
        local free = 0
        for bow = 0, CELLS - 1 do
            for _h, horizontal in ipairs({ false, true }) do
                if onBoard(spell({ bow = bow, horizontal = horizontal }, length)) then free = free + 1 end
            end
        end
        T.eq(free, 2 * SIZE * (SIZE - length + 1), "ship " .. index .. " has 2 * 10 * (11 - L) legal placements on an empty board")
    end
    T.eq(mismatches, 0, "canPlace agrees with an independent check for every ship, cell and direction")
end

-- Every ordered pair of carrier and destroyer placements.
do
    local pairs_checked, bad = 0, 0
    for bowA = 0, CELLS - 1 do
        for _a, hA in ipairs({ false, true }) do
            local shipA = { bow = bowA, horizontal = hA }
            local cellsA = spell(shipA, LENGTH[1])
            if onBoard(cellsA) then
                local fleet = Core.newFleet()
                for i = 1, 4 do fleet.ships[i] = shipA end
                for bowB = 0, CELLS - 1 do
                    for _b, hB in ipairs({ false, true }) do
                        local shipB = { bow = bowB, horizontal = hB }
                        local cellsB = spell(shipB, LENGTH[5])
                        local overlap = false
                        for _i, cb in ipairs(cellsB) do
                            for _j, ca in ipairs(cellsA) do if ca == cb then overlap = true end end
                        end
                        fleet.ships[5] = shipB
                        if Core.canPlace(fleet, 5, shipB) ~= (onBoard(cellsB) and not overlap) then bad = bad + 1 end
                        pairs_checked = pairs_checked + 1
                    end
                end
            end
        end
    end
    T.eq(bad, 0, "canPlace agrees on all " .. pairs_checked .. " ordered pairs of placements")
    T.ok(pairs_checked > 15000, "more than 15000 pairs were checked")
end

do
    local fleet = Core.newFleet()
    for i = 1, 5 do fleet.ships[i] = { bow = cellOf(i - 1, 0), horizontal = true } end
    T.ok(not Core.canPlace(fleet, 1, { bow = cellOf(1, 2), horizontal = false }), "overlap with another ship is refused")
    T.ok(Core.canPlace(fleet, 1, { bow = cellOf(5, 5), horizontal = false }), "a clear spot is allowed")
    T.ok(Core.canPlace(fleet, 3, fleet.ships[3]), "a ship may stay where it is")
    T.ok(not Core.canPlace(fleet, 0, { bow = 0, horizontal = true }), "slot 0 does not exist")
    T.ok(not Core.canPlace(fleet, 6, { bow = 0, horizontal = true }), "slot 6 does not exist")
    T.ok(not Core.canPlace(fleet, 1, { bow = cellOf(0, 7), horizontal = true }), "a ship cannot run off the right edge")
    T.ok(not Core.canPlace(fleet, 1, { bow = cellOf(7, 0), horizontal = false }), "a ship cannot run off the bottom")
end

-- Random fleets -----------------------------------------------------------------
do
    local rng = Core.newRng(12345)
    local covered_ever = {}
    local bad = 0
    for _trial = 1, 3000 do
        local fleet = Core.newFleet()
        Core.randomFleet(fleet, rng)
        local used, covered = {}, 0
        for i = 1, 5 do
            if not Core.canPlace(fleet, i, fleet.ships[i]) then bad = bad + 1 end
            for j = 0, LENGTH[i] - 1 do
                local cell = Core.shipCell(fleet.ships[i], j)
                if cell < 0 or cell >= CELLS or used[cell] then bad = bad + 1 else used[cell] = true end
                covered_ever[cell] = true
                covered = covered + 1
            end
        end
        if covered ~= Core.FLEET_CELLS then bad = bad + 1 end
    end
    T.eq(bad, 0, "3000 random fleets are all legal and use 17 cells")
    local reached = 0
    for cell = 0, CELLS - 1 do if covered_ever[cell] then reached = reached + 1 end end
    T.eq(reached, CELLS, "every cell is reachable by a random fleet")
    local a, b, c = Core.newFleet(), Core.newFleet(), Core.newFleet()
    Core.randomFleet(a, Core.newRng(777)); Core.randomFleet(b, Core.newRng(777)); Core.randomFleet(c, Core.newRng(778))
    T.ok(sameFleet(a, b), "the same seed gives the same fleet")
    T.ok(not sameFleet(a, c), "a different seed gives a different fleet")
end

-- The game ------------------------------------------------------------------------
local function readyGame(seed)
    local rng = Core.newRng(seed)
    local g = Core.new()
    local zero, one = Core.newFleet(), Core.newFleet()
    Core.randomFleet(zero, rng)
    Core.randomFleet(one, rng)
    T.ok(Core.place(g, 0, zero) and Core.place(g, 1, one), "both fleets placed")
    return g
end

local function rowFleet(first_row)
    local f = Core.newFleet()
    for i = 1, 5 do f.ships[i] = { bow = cellOf(first_row + (i - 1) * 2, 0), horizontal = true } end
    return f
end

do
    local g = Core.new()
    local fleet = Core.newFleet()
    Core.randomFleet(fleet, Core.newRng(99))
    T.eq(g.turn, 0, "side 0 starts")
    T.ok(not Core.place(g, 1, fleet), "placing out of turn is refused")
    T.ok(not Core.fire(g, 0), "no firing before both are placed")
    T.ok(Core.place(g, 0, fleet), "side 0 places")
    T.eq(g.turn, 1, "placing passes the turn")
    T.ok(not Core.place(g, 0, fleet), "nobody places twice")
    local other = Core.newFleet()
    Core.randomFleet(other, Core.newRng(5))
    T.ok(Core.place(g, 1, other), "side 1 places")
    T.eq(g.turn, 0, "the turn comes back to the first player")
    T.ok(Core.bothPlaced(g), "both placed")
    T.ok(Core.fire(g, 0), "and the first player fires")
    local fresh = Core.new()
    local bad = Core.copyFleet(fleet)
    bad.ships[1] = bad.ships[2]
    T.ok(not Core.place(fresh, 0, bad), "an illegal fleet is refused")
    T.ok(not fresh.side[0].placed, "and not stored")
end

do
    local g = readyGame(4242)
    local ok = true
    local expected = 0
    for shot = 0, 39 do
        if g.turn ~= expected then ok = false end
        if not Core.fire(g, shot) then ok = false end
        expected = 1 - expected
        if g.turn ~= expected then ok = false end
        if shot >= 1 and Core.fire(g, shot - 1) then ok = false end
    end
    T.ok(ok, "firing alternates strictly and a repeat shot is refused")
    T.ok(not Core.fire(g, -1) and not Core.fire(g, CELLS), "shots off the board are refused")
end

do
    local g = Core.new()
    Core.place(g, 0, rowFleet(0))
    Core.place(g, 1, rowFleet(1))
    T.ok(Core.fire(g, cellOf(0, 9)), "side 0 fires and misses")
    T.ok(not Core.lastShotHit(g), "a miss is not a hit")
    T.ok(Core.lastShotSank(g) == nil, "and sinks nothing")
    T.ok(Core.fire(g, cellOf(8, 0)), "side 1 hits the destroyer")
    T.ok(Core.lastShotHit(g), "a hit")
    T.ok(Core.lastShotSank(g) == nil, "that does not sink it yet")
    T.ok(not Core.sunk(g.side[0], 5), "destroyer afloat")
    Core.fire(g, cellOf(1, 9))
    Core.fire(g, cellOf(8, 1))
    T.ok(Core.lastShotHit(g), "second hit")
    T.eq(Core.lastShotSank(g), 5, "it sinks the destroyer")
    T.ok(Core.sunk(g.side[0], 5), "destroyer sunk")
    T.eq(Core.sunkCount(g.side[0]), 1, "one ship sunk")
    T.ok(not Core.defeated(g.side[0]), "not defeated")
    T.eq(Core.hitsTaken(g.side[0]), 2, "two hits taken")
    T.eq(Core.shotsTaken(g.side[0]), 2, "two shots taken by side 0")
    T.eq(Core.shotsTaken(g.side[1]), 2, "two shots taken by side 1")
    T.eq(Core.hitsTaken(g.side[1]), 0, "no hits on side 1")
end

do
    local g = Core.new()
    local fleet = rowFleet(0)
    Core.place(g, 0, fleet)
    Core.place(g, 1, rowFleet(1))
    local filler = cellOf(0, 9)
    for i = 1, 5 do
        for j = 0, LENGTH[i] - 1 do
            Core.fire(g, filler)
            filler = filler + SIZE
            if filler >= CELLS then filler = cellOf(0, 8) end
            Core.fire(g, Core.shipCell(fleet.ships[i], j))
        end
        T.ok(Core.sunk(g.side[0], i), "ship " .. i .. " sunk")
    end
    T.ok(Core.defeated(g.side[0]) and Core.over(g), "side 0 is defeated and the game is over")
    T.eq(Core.winner(g), 1, "side 1 wins")
    T.ok(not Core.fire(g, cellOf(5, 5)), "nothing moves after the end")
end

-- The gunner -------------------------------------------------------------------------
do
    local rng = Core.newRng(20240804)
    local total, worst, bad = 0, 0, 0
    local trials = 1500
    for _trial = 1, trials do
        local side = Core.newSide()
        Core.randomFleet(side.fleet, rng)
        side.placed = true
        local shots = 0
        while not Core.defeated(side) do
            local cell = Core.chooseShot(side, rng)
            if cell == nil or cell < 0 or cell >= CELLS or side.shots[cell] then bad = bad + 1 break end
            Core.markShot(side, cell)
            shots = shots + 1
            if shots > CELLS then bad = bad + 1 break end
        end
        total = total + shots
        if shots > worst then worst = shots end
    end
    local avg = total / trials
    print(string.format("gunner: %.1f shots on average, %d at worst, over %d fleets", avg, worst, trials))
    T.eq(bad, 0, "gunner never repeats a shot, never runs dry, always finishes")
    T.ok(avg < 56, "gunner averages under 56 shots (hunt and target with parity)")
    T.ok(worst <= CELLS, "never more than 100 shots")
end

do
    local rng = Core.newRng(31337)
    local bad = 0
    for _trial = 1, 200 do
        local g = readyGame(rng.state)
        local moves = 0
        while not Core.over(g) and moves < 2 * CELLS do
            local shooter = g.turn
            local cell = Core.chooseShot(g.side[1 - shooter], rng)
            if not cell or not Core.fire(g, cell) then bad = bad + 1 break end
            moves = moves + 1
            if g.turn ~= 1 - shooter then bad = bad + 1 end
        end
        local w = Core.winner(g)
        if not Core.over(g) or w == nil then bad = bad + 1
        elseif not Core.defeated(g.side[1 - w]) or Core.defeated(g.side[w]) or Core.hitsTaken(g.side[1 - w]) ~= Core.FLEET_CELLS then bad = bad + 1 end
    end
    T.eq(bad, 0, "200 gunner against gunner games end with a clear winner")
end

do
    local function side_with(ships, hits)
        local side = Core.newSide()
        side.placed = true
        for i, s in ipairs(ships) do side.fleet.ships[i] = { bow = s[1], horizontal = s[2] == 1 } end
        for _i, c in ipairs(hits) do Core.markShot(side, c) end
        return side
    end
    local base = { { cellOf(4, 2), 1 }, { cellOf(0, 0), 1 }, { cellOf(2, 0), 1 }, { cellOf(6, 0), 1 }, { cellOf(8, 0), 1 } }
    local rng = Core.newRng(8)
    -- One hit in the middle of the carrier: every next shot touches it.
    local side = side_with(base, { cellOf(4, 4) })
    local ok = true
    for _t = 1, 200 do
        local cell = Core.chooseShot(side, rng)
        if not (cell == cellOf(3, 4) or cell == cellOf(5, 4) or cell == cellOf(4, 3) or cell == cellOf(4, 5)) then ok = false end
    end
    T.ok(ok, "after one hit the gunner shoots a neighbour")
    -- Two in a row: along the line.
    side = side_with(base, { cellOf(4, 4), cellOf(4, 5) })
    ok = true
    for _t = 1, 200 do
        local cell = Core.chooseShot(side, rng)
        if not (cell == cellOf(4, 3) or cell == cellOf(4, 6)) then ok = false end
    end
    T.ok(ok, "after two in a row the gunner shoots along the line")
    -- A run at the edge has one end.
    local edge = side_with({ { cellOf(0, 0), 1 }, { cellOf(2, 0), 1 }, { cellOf(4, 0), 1 }, { cellOf(6, 0), 1 }, { cellOf(8, 0), 1 } },
        { cellOf(0, 0), cellOf(0, 1) })
    ok = true
    for _t = 1, 100 do if Core.chooseShot(edge, rng) ~= cellOf(0, 2) then ok = false end end
    T.ok(ok, "a run that reaches the edge has one end left")
    -- A sunk ship is finished business: back to hunting, on a coarser lattice.
    local done = side_with({ { cellOf(0, 0), 1 }, { cellOf(2, 0), 1 }, { cellOf(4, 0), 1 }, { cellOf(6, 0), 1 }, { cellOf(8, 0), 1 } },
        { cellOf(8, 0), cellOf(8, 1) })
    T.ok(Core.sunk(done, 5), "the destroyer is sunk")
    ok = true
    for _t = 1, 100 do
        local cell = Core.chooseShot(done, rng)
        if (rowOf(cell) + colOf(cell)) % 3 ~= 0 or done.shots[cell] then ok = false end
    end
    T.ok(ok, "with the destroyer sunk the gunner hunts on a lattice of three")
end

T.done()
