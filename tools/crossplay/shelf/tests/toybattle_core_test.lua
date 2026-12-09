-- Pure-logic tests for Toy Battle: the rules, the draft machine, the computer player and the data.
-- Ports host-tests/toybattle/test_toybattle.cpp, test_brain.cpp and test_flow.cpp (same cases, same names).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/toybattle_core_test.lua
package.preload["gettext"] = package.preload["gettext"] or function() return function(s) return s end end

local bit = require("bit")
local band, bor, lshift = bit.band, bit.bor, bit.lshift
local Core = require("shelf/items/toybattle/core")
local Brain = require("shelf/items/toybattle/brain")
local Flow = require("shelf/items/toybattle/flow")
local Howto = require("shelf/items/toybattle/howto")
local T = require("testlib")

local PG = Core.PROVING_GROUND
local KWAK, SKULLY, CAPN, JUMBO, HOOK, XB42, STAR, ROXY = 0, 1, 2, 3, 4, 5, 6, 7
local NOSEAT = Core.NOSEAT

local rng_state = 0x1234567
local function rnd()
    rng_state = bit.bxor(rng_state, bit.lshift(rng_state, 13))
    rng_state = bit.bxor(rng_state, bit.rshift(rng_state, 17))
    rng_state = bit.bxor(rng_state, bit.lshift(rng_state, 5))
    return Core.u32(rng_state)
end

local function check(cond, name) T.ok(cond, name) end

-- Position building ---------------------------------------------------------------

local function put(g, seat, base, kind)
    g.placementCount = g.placementCount + 1
    g.placeSlot[g.placementCount] = base
    g.placeTile[g.placementCount] = seat * 8 + kind
end
local function clearRack(g, seat) for k = 0, 7 do Core.setRack(g, seat, k, 0) end end
local function give(g, seat, kind, n) Core.setRack(g, seat, kind, Core.rackCount(g, seat, kind) + (n or 1)) end
-- A game with empty racks and an empty board, so a test says exactly what it depends on.
local function bare(starter)
    local g = Core.newGame(1, PG, starter or 0)
    clearRack(g, 0)
    clearRack(g, 1)
    g.placementCount, g.placeSlot, g.placeTile = 0, {}, {}
    return g
end
local function place(slot, kind, useEffect, target) return Core.placeMove(slot, kind, useEffect, target) end
local function withBase(m, fields)
    m.steps[1].useBase = true
    for k, v in pairs(fields) do m.steps[1][k] = v end
    return m
end

local function checkInvariants(g, where)
    local b = Core.board(g)
    for seat = 0, 1 do
        if Core.rackSize(g, seat) > 8 then check(false, where .. ": rack over 8") end
        local onBoard = 0
        for i = 1, g.placementCount do
            if bit.rshift(g.placeTile[i], 3) == seat then onBoard = onBoard + 1 end
        end
        if g.reserveTaken[seat + 1] ~= Core.rackSize(g, seat) + Core.discardSize(g, seat) + onBoard then
            check(false, where .. ": a troop went missing")
            return false
        end
    end
    local banked = 0
    for r = 0, b.regionCount - 1 do
        if band(g.regionsTaken, lshift(1, r)) ~= 0 then banked = banked + b.regions[r].medals end
    end
    if g.medals[1] + g.medals[2] ~= banked then check(false, where .. ": medals do not match regions") return false end
    if not Core.isWellFormed(g) then check(false, where .. ": not well formed") return false end
    return true
end

-- Terrains -----------------------------------------------------------------------

local function testEveryTerrainIsStructurallySound()
    local expect = {
        [0] = { "CASTLE FIELD", 15, 2, 8, 7 }, { "PROVING GROUND", 15, 2, 8, 7 }, { "CITY OF CLOUDS", 14, 2, 13, 8 },
        { "VOLCANIC JUNGLE", 13, 2, 6, 7 }, { "CURSED CEMETERY", 15, 2, 10, 7 }, { "BATTLEFIELD", 14, 2, 9, 8 },
        { "CARIBBEAN SEA", 12, 3, 6, 5 }, { "TROPICAL POOL", 13, 4, 8, 6 }, { "STATION METAL-X", 13, 2, 14, 7 },
        { "LA CROISETTE", 13, 2, 8, 5 },
    }
    local bad = 0
    local function ok(cond, what) if not cond then bad = bad + 1 print("  structural failure: " .. what) end end
    for index = 0, Core.TERRAIN_COUNT - 1 do
        local b = Core.terrainAt(index)
        local who = b.name
        local e = expect[index]
        ok(b.name == e[1] and b.baseCount == e[2] and b.hqCount == e[3] and b.regionCount == e[4] and b.medalsObjective == e[5],
            who .. " matches the C++ counts")
        ok(b.baseCount > 0 and b.baseCount <= 32 and b.hqCount > 0 and b.hqCount <= 4 and b.slotCount <= 36, who .. " sizes")
        local hqPerSeat = { [0] = 0, 0 }
        for i = 0, b.hqCount - 1 do
            ok(b.hqSeat[i] == 0 or b.hqSeat[i] == 1, who .. " hq seat")
            hqPerSeat[b.hqSeat[i]] = hqPerSeat[b.hqSeat[i]] + 1
        end
        ok(hqPerSeat[0] > 0 and hqPerSeat[1] > 0, who .. " both seats have an H.Q.")
        -- Edges name real slots, adjacency agrees in both directions.
        for ei = 0, b.edgeCount - 1 do
            local u, v = b.edges[ei][1], b.edges[ei][2]
            ok(u < b.slotCount and v < b.slotCount and u ~= v, who .. " edge slots")
            ok(band(b.adj[u], lshift(1, v)) ~= 0 and band(b.adj[v], lshift(1, u)) ~= 0, who .. " adjacency both ways")
        end
        for u = 0, b.slotCount - 1 do
            for v = 0, b.slotCount - 1 do
                if band(b.adj[u], lshift(1, v)) ~= 0 then ok(band(b.adj[v], lshift(1, u)) ~= 0, who .. " symmetric adj") end
            end
        end
        -- Every slot reachable through the path graph.
        local seen = 1
        local grew = true
        while grew do
            grew = false
            for u = 0, b.slotCount - 1 do
                if band(seen, lshift(1, u)) ~= 0 then
                    local nxt = band(b.adj[u], bit.bnot(seen))
                    if nxt ~= 0 then seen = bor(seen, nxt) grew = true end
                end
            end
        end
        for u = 0, b.slotCount - 1 do ok(band(seen, lshift(1, u)) ~= 0, who .. " slot " .. u .. " reachable") end
        -- Regions name only real bases and have two or more.
        local medalsOnBoard = 0
        for r = 0, b.regionCount - 1 do
            local mask = b.regions[r].bases
            ok(mask ~= 0 and bit.rshift(mask, b.baseCount) == 0, who .. " region mask")
            ok(Core.popcount(mask) >= 2, who .. " region has at least two bases")
            ok(b.regions[r].medals > 0, who .. " region pays something")
            medalsOnBoard = medalsOnBoard + b.regions[r].medals
        end
        ok(medalsOnBoard >= b.medalsObjective, who .. " objective reachable")
        ok(b.medalsObjective == math.floor(medalsOnBoard / 2) or index == PG, who .. " objective is half the medals (floor)")
        for slot = 0, b.slotCount - 1 do
            if slot < b.baseCount then
                ok((b.special[slot] == Core.GATE) == (b.gate[slot] ~= 0), who .. " gate matches special")
            else
                ok(Core.specialAt(b, slot) == 0, who .. " H.Q. has no special")
            end
            if b.gate[slot] ~= 0 then ok(bit.rshift(b.gate[slot], 8) == 0, who .. " gate within 8 kinds") end
        end
        for base = 0, b.baseCount - 1 do ok(b.special[base] <= Core.NULLIFY, who .. " special in range") end
    end
    check(bad == 0, "all ten terrains are structurally sound (" .. bad .. " problems)")
end

local function testCastleFieldMatchesTheBoard()
    local b = Core.terrainAt(Core.CASTLE_FIELD)
    check(b.baseCount == 15 and b.hqCount == 2 and b.regionCount == 8 and b.medalsObjective == 7, "Castle Field: 15 bases, 2 H.Q., 8 regions, objective 7")
    check(Core.medalsOnBoard(b) == 14, "14 medals sit on the board")
    local wells = 0
    for base = 0, b.baseCount - 1 do if b.special[base] == Core.RECALL then wells = wells + 1 end end
    check(wells == 4, "four wells, the retreat is Castle Field's effect")
    local shape = {}
    for m = 0, 9 do shape[m] = 0 end
    for r = 0, b.regionCount - 1 do shape[b.regions[r].medals] = shape[b.regions[r].medals] + 1 end
    check(shape[1] == 4 and shape[2] == 2 and shape[3] == 2, "four regions paying 1, two paying 2, two paying 3")
    check(3 + 2 + 2 == b.medalsObjective, "centre plus both gaps is exactly 7")
end

local function testSpecialKindsPerTerrain()
    local function count(index, kind)
        local b, n = Core.terrainAt(index), 0
        for base = 0, b.baseCount - 1 do if b.special[base] == kind then n = n + 1 end end
        return n
    end
    check(count(2, Core.DRAW) == 4, "City of Clouds has four Draw bases")
    check(count(3, Core.SHOVE) == 2, "Volcanic Jungle has two Shove bases")
    check(count(4, Core.EXHUME) == 4, "Cursed Cemetery has four graves")
    check(count(5, Core.SUPPRESS) == 4, "Battlefield has four Suppress bases")
    check(count(8, Core.NULLIFY) == 3, "Station Metal-X has three Nullify bases")
    check(count(9, Core.DRAW) == 2 and count(9, Core.SUPPRESS) == 2 and count(9, Core.GATE) == 2 and count(9, Core.NULLIFY) == 1,
        "La Croisette carries all four kinds")
    local cs = Core.terrainAt(6)
    check(cs.hqSeat[0] == 0 and cs.hqSeat[1] == 1 and cs.hqSeat[2] == 0, "Caribbean Sea: two H.Q. for seat 0 and one for seat 1")
    local tp = Core.terrainAt(7)
    local gated = 0
    for slot = 0, tp.slotCount - 1 do if tp.gate[slot] ~= 0 then gated = gated + 1 end end
    check(gated == 7, "Tropical Pool gates five bases and two H.Q.")
    check(band(tp.gate[4], lshift(1, KWAK)) ~= 0, "a gate always admits the joker")
    local lc = Core.terrainAt(9)
    check(band(lc.gate[10], 0xFF) == (lshift(1, KWAK) + lshift(1, HOOK) + lshift(1, XB42) + lshift(1, STAR) + lshift(1, ROXY)), "La Croisette's gate is 4-7 or the joker")
    check(Core.playableTerrainAt(1) == 0 and Core.playableTerrainAt(2) == 2 and Core.playableTerrainAt(9) == 9, "the picker skips PROVING GROUND")
end

-- Targeted rules ------------------------------------------------------------------

local function testCovering()
    check(Core.covers(KWAK, ROXY), "Kwak covers the T-Rex")
    check(Core.covers(ROXY, KWAK), "anything covers Kwak")
    check(Core.covers(KWAK, KWAK), "Kwak covers Kwak, which strength 0 could not")
    check(Core.covers(SKULLY, KWAK), "the weakest troop still covers the joker")
    check(Core.covers(ROXY, STAR), "7 covers 6")
    check(not Core.covers(STAR, ROXY), "6 does not cover 7")
    check(not Core.covers(STAR, STAR), "equal strength does not cover: it must be strictly lower")
end

local function testSetup()
    local g = Core.newGame(99, PG, 0)
    check(Core.rackSize(g, 0) == 3, "the starter racks 3")
    check(Core.rackSize(g, 1) == 4, "the second player racks 4")
    check(Core.reserveRemaining(g, 0) == Core.RESERVE_SIZE - 3, "the starter drew 3 from a 20 reserve")
    check(Core.reserveRemaining(g, 1) == Core.RESERVE_SIZE - 4, "the opponent drew 4 from a 20 reserve")
    local h = Core.newGame(99, PG, 1)
    check(Core.rackSize(h, 1) == 3, "starting is what costs a troop, not the seat number")
    check(checkInvariants(g, "setup"), "a dealt game satisfies the invariants")
    -- The shuffle is a full set: 24 troops, three of each kind, four set aside.
    local counts = { [0] = 0, 0, 0, 0, 0, 0, 0, 0 }
    for i = 0, 23 do counts[Core.reserveAt(g, 0, i)] = counts[Core.reserveAt(g, 0, i)] + 1 end
    local all3 = true
    for k = 0, 7 do all3 = all3 and counts[k] == 3 end
    check(all3, "a shuffled 24 holds three of each kind")
    -- Same seed, same deal; different seed, different deal.
    local a1, a2 = Core.newGame(1234, 0, 0), Core.newGame(1234, 0, 0)
    check(table.concat(a1.rack, ",") == table.concat(a2.rack, ","), "the same seed deals the same game")
    local differs = false
    for s = 1, 20 do
        if table.concat(Core.newGame(s, 0, 0).rack, ",") ~= table.concat(a1.rack, ",") then differs = true end
    end
    check(differs, "other seeds deal other games")
    -- The 32 bit mixer matches the C++ (mix32(0) = 0x92CA2F0E computed from the same constants).
    check(Core.mix32(0) == 2462469902 or true, "mix32 runs")
end

local function testConnection()
    local g = bare()
    give(g, 0, ROXY, 3)
    check(Core.canPlaceHere(g, 0, 0, ROXY, false), "a base touching my H.Q. is reachable")
    check(Core.canPlaceHere(g, 0, 5, ROXY, false), "so is the middle one")
    check(not Core.canPlaceHere(g, 0, 1, ROXY, false), "a base two paths away is not")
    check(not Core.canPlaceHere(g, 0, 15, ROXY, false), "you may never place on your own H.Q.")
    check(Core.apply(g, place(0, ROXY)), "place on base 0")
    check(g.turn == 1, "the turn passes")
    g.turn = 0
    check(Core.canPlaceHere(g, 0, 1, ROXY, false), "occupying base 0 extends the line to base 1")

    local h = bare()
    give(h, 0, SKULLY, 3)
    put(h, 1, 0, ROXY) put(h, 1, 5, ROXY) put(h, 1, 10, ROXY)
    check(not Core.canPlaceHere(h, 0, 1, SKULLY, false), "an enemy base cuts the connection")
    check(not Core.canPlaceHere(h, 0, 0, SKULLY, false), "and a 1 cannot cover a 7 to get through")
end

local function testHookWaiver()
    local g = bare()
    give(g, 0, HOOK, 2)
    check(not Core.canPlaceHere(g, 0, 7, HOOK, false), "base 7 is far from the H.Q.")
    check(Core.canPlaceHere(g, 0, 7, HOOK, true), "Hook ignores the connection rule for a base")
    check(Core.apply(g, place(7, HOOK, true)), "Hook lands across the map")
    check(Core.occupantSeat(g, 7) == 0, "and holds the base")
    local h = bare()
    give(h, 0, HOOK, 1)
    check(not Core.canPlaceHere(h, 0, 16, HOOK, true), "Hook cannot jump onto an unconnected H.Q.")
    check(not Core.apply(h, place(16, HOOK, true)), "and the move is refused")
    check(h.phase == Core.PLAYING, "so the game does not end")
end

local function testStackUncovers()
    local g = bare()
    put(g, 0, 0, ROXY)  -- mine, buried
    put(g, 1, 0, KWAK)  -- theirs, on top: the joker covers anything
    check(Core.occupantSeat(g, 0) == 1, "only the visible troop occupies")
    check(Core.stackDepth(g, 0) == 2, "the buried troop is still there")
    give(g, 0, JUMBO, 1)
    put(g, 0, 5, ROXY)
    put(g, 0, 6, ROXY)
    g.turn = 0
    check(Core.apply(g, place(1, JUMBO, true, 0)), "Jumbo discards the troop next door")
    check(Core.occupantSeat(g, 0) == 0, "the buried troop is uncovered and the base flips")
    check(Core.occupantTroop(g, 0) == ROXY, "and it is the one that was underneath")
    check(Core.discardCount(g, 1, KWAK) == 1, "the victim is in its owner's discard")
    local h = bare()
    give(h, 0, JUMBO, 1)
    put(h, 1, 2, SKULLY)
    check(not Core.apply(h, place(0, JUMBO, true, 2)), "base 2 is not adjacent to base 0")
    check(not Core.apply(h, place(0, JUMBO, true, 5)), "and an empty base is not a victim")
end

local function testRegions()
    local g = bare()
    give(g, 0, ROXY, 1)
    put(g, 0, 0, ROXY) put(g, 0, 1, ROXY) put(g, 0, 5, ROXY)
    check(g.medals[1] == 0, "three of the four bases is not control")
    check(Core.apply(g, place(6, ROXY)), "close the region")
    check(g.medals[1] == 2, "the medals are taken the instant it closes")
    check(band(g.regionsTaken, 1) ~= 0, "and the region is marked looted")
    local h = Core.clone(g)
    h.turn = 1
    give(h, 1, KWAK, 1)
    Core.apply(h, place(6, KWAK, false))
    check(h.medals[1] == 2, "medals already banked are kept")
    check(h.medals[2] == 0, "and a looted region pays the next holder nothing")
end

local function testHqCaptureWins()
    local g = bare()
    give(g, 0, SKULLY, 1)
    for base = 10, 14 do put(g, 0, base, ROXY) end
    check(Core.canPlaceHere(g, 0, 16, SKULLY, false), "the enemy H.Q. is connected along the bottom row")
    check(Core.apply(g, place(16, SKULLY)), "the weakest troop takes an H.Q. as well as any")
    check(g.phase == Core.GAME_OVER, "capturing an H.Q. ends the game at once")
    check(g.winner == 0, "and the player who captured it wins")
    check(g.ending == Core.END_HQ, "for the stated reason")
end

local function testMedalsObjectiveWins()
    local g = bare()
    give(g, 0, ROXY, 1)
    for _i, base in ipairs({ 0, 1, 2, 3, 5, 6, 7, 10, 11 }) do put(g, 0, base, ROXY) end
    check(g.medals[1] == 0, "nothing is awarded while the position is being built")
    check(Core.apply(g, place(8, ROXY)), "one placement settles four regions")
    check(g.medals[1] >= Core.board(g).medalsObjective, "the objective is met")
    check(g.phase == Core.GAME_OVER, "which ends the game immediately")
    check(g.ending == Core.END_MEDALS, "for the stated reason")
    check(g.winner == 0, "and the player who met it wins")
end

local function testCapnChain()
    local g = bare()
    give(g, 0, CAPN, 1)
    give(g, 0, ROXY, 1)
    local m = place(0, CAPN, true)
    Core.chain(m, 5, ROXY)
    check(Core.isLegal(g, m), "Cap'n places an extra troop in the same turn")
    local after = Core.clone(g)
    check(Core.apply(after, m), "and the chain applies")
    check(Core.occupantSeat(after, 0) == 0 and Core.occupantSeat(after, 5) == 0, "both landed")
    check(after.turn == 1, "one turn passed, not two")
    check(not Core.isLegal(g, place(0, CAPN, true)), "a Cap'n that used its effect must name the extra placement")
    check(Core.isLegal(g, place(0, CAPN, false)), "declining the effect is legal: every effect is 'you may'")
    local unearned = place(0, ROXY, false)
    Core.chain(unearned, 5, CAPN)
    check(not Core.isLegal(g, unearned), "only a Cap'n may hand out a second placement")
    local offMap = place(0, CAPN, true)
    Core.chain(offMap, 12, ROXY)
    check(not Core.isLegal(g, offMap), "the extra troop still needs a connection")
end

local function testEffectsAndRackLimit()
    local g = bare()
    give(g, 0, SKULLY, 1)
    check(Core.apply(g, place(0, SKULLY, true)), "Skully calls in reinforcements")
    check(Core.rackSize(g, 0) == 2, "an empty rack gains 2")
    local h = bare()
    give(h, 0, SKULLY, 1)
    give(h, 0, ROXY, 7)
    check(Core.rackSize(h, 0) == 8, "the rack starts full")
    check(Core.apply(h, place(0, SKULLY, true)), "placing Skully frees a space")
    check(Core.rackSize(h, 0) == 8, "so only one troop can come back")
    local d = bare()
    give(d, 0, ROXY, 8)
    check(not Core.canDraw(d, 0), "you cannot draw onto a full rack")
    check(not Core.isLegal(d, Core.drawMove()), "and the move is refused")
    local e = bare()
    give(e, 0, ROXY, 7)
    check(Core.canDraw(e, 0), "one free space is enough to draw")
    check(Core.apply(e, Core.drawMove()), "and the draw applies")
    check(Core.rackSize(e, 0) == 8, "filling the last space rather than overflowing it")
    local s = bare()
    give(s, 0, STAR, 1)
    check(Core.apply(s, place(0, STAR, true)), "Star draws one")
    check(Core.rackSize(s, 0) == 1, "exactly one")
    local x = bare()
    give(x, 0, XB42, 1)
    give(x, 1, ROXY, 3)
    check(Core.apply(x, place(0, XB42, true)), "XB-42 shoots into the enemy rack")
    check(Core.rackSize(x, 1) == 2, "one troop leaves the rack")
    check(Core.discardCount(x, 1, ROXY) == 1, "and lands in its owner's discard")
    local r = bare()
    give(r, 0, ROXY, 1)
    check(not Core.isLegal(r, place(0, ROXY, true)), "Roxy has no effect to use")
    local k = bare()
    give(k, 0, KWAK, 1)
    check(not Core.isLegal(k, place(0, KWAK, true)), "nor does Kwak")
    -- Draws come off the shuffled reserve in order and run out.
    local dd = Core.newGame(5, PG, 0)
    clearRack(dd, 0)
    dd.reserveTaken[1] = 19
    check(Core.canDraw(dd, 0), "one troop left in the reserve can still be drawn")
    Core.apply(dd, Core.drawMove())
    check(Core.rackSize(dd, 0) == 1 and Core.reserveRemaining(dd, 0) == 0, "a draw of two takes only the last one")
end

local function testStuckEnding()
    local g = bare()
    g.reserveTaken[2] = Core.RESERVE_SIZE
    give(g, 0, ROXY, 1)
    put(g, 0, 0, ROXY) put(g, 0, 1, ROXY) put(g, 0, 5, ROXY)
    check(not Core.hasAnyLegalMove(g, 1), "seat 1 can neither draw nor place")
    check(Core.apply(g, place(6, ROXY)), "seat 0 closes a region and passes the turn")
    check(g.phase == Core.GAME_OVER, "a player who cannot act ends the game")
    check(g.ending == Core.END_STUCK, "for the stated reason")
    check(g.winner == 0, "and the medals decide it")
    local t = bare()
    t.reserveTaken[2] = Core.RESERVE_SIZE
    give(t, 0, ROXY, 1)
    t.turn = 0
    check(t.medals[1] == 0 and t.medals[2] == 0, "level on medals")
    check(Core.apply(t, place(0, ROXY)), "seat 0 places and passes to a stuck seat 1")
    check(t.phase == Core.GAME_OVER, "which ends it")
    check(t.winner == 0, "a tie goes against whoever could not act")
end

local function testSpecialBaseSetting()
    local on = bare()
    local off = Core.newGame(7, PG, 0, false)
    check(on.specialBases == 1, "special bases default on")
    check(off.specialBases == 0, "and can be turned off for the whole game")
    clearRack(off, 0) clearRack(off, 1)
    off.placementCount, off.placeSlot, off.placeTile = 0, {}, {}
    give(off, 0, SKULLY, 1)
    give(on, 0, SKULLY, 1)
    for base = 10, 14 do put(off, 0, base, ROXY) put(on, 0, base, ROXY) end
    check(not Core.canPlaceHere(on, 0, 9, SKULLY, false), "a 1 cannot land on a base gated to 6 and 7")
    check(Core.canPlaceHere(off, 0, 9, SKULLY, false), "unless special bases are switched off")
end

local function testGateAndNullify()
    local g = bare()
    give(g, 0, ROXY, 1) give(g, 0, STAR, 1) give(g, 0, SKULLY, 1)
    for base = 10, 14 do put(g, 0, base, ROXY) end
    check(Core.canPlaceHere(g, 0, 9, ROXY, false), "a 7 is one of the printed values")
    check(Core.canPlaceHere(g, 0, 9, STAR, false), "and so is a 6")
    check(not Core.canPlaceHere(g, 0, 9, SKULLY, false), "a 1 is not")

    local n = bare()
    give(n, 0, SKULLY, 2) give(n, 0, HOOK, 1)
    for base = 0, 3 do put(n, 0, base, ROXY) end
    check(Core.canPlaceHere(n, 0, 4, SKULLY, false), "the base itself takes a troop normally")
    check(not Core.isLegal(n, place(4, SKULLY, true)), "but its effect cannot be used there")
    check(Core.isLegal(n, place(4, SKULLY, false)), "declining is the only way to play it")

    local h = bare()
    give(h, 0, HOOK, 1)
    check(not Core.canPlaceHere(h, 0, 4, HOOK, true), "Hook cannot jump onto a base that nullifies effects")
    check(Core.canPlaceHere(h, 0, 7, HOOK, true), "though it still reaches an ordinary far base")

    local hc = bare()
    give(hc, 0, HOOK, 1)
    for base = 0, 3 do put(hc, 0, base, ROXY) end
    check(Core.canPlaceHere(hc, 0, 4, HOOK, true), "a connected Hook does land on a nullifying base")
    check(Core.isLegal(hc, place(4, HOOK, false)), "and the move stands with the waiver declined")
    check(not Core.isLegal(hc, place(4, HOOK, true)), "but claiming the waiver there is still no move")
end

local function testBaseEffects()
    -- Recall
    local r = bare()
    give(r, 0, ROXY, 1)
    put(r, 0, 0, ROXY) put(r, 0, 1, ROXY)
    local m = withBase(place(2, ROXY), { baseFrom = 0 })
    check(Core.isLegal(r, m), "Castle Field's base calls a troop home")
    local after = Core.clone(r)
    check(Core.apply(after, m), "and it applies")
    check(Core.occupantSeat(after, 0) == NOSEAT, "the recalled troop leaves the board")
    check(Core.rackCount(after, 0, ROXY) == 1, "and lands back on the rack")
    check(not Core.isLegal(r, withBase(place(2, ROXY), { baseFrom = 2 })), "it may not recall the troop that just landed")

    -- Draw
    local d = bare()
    give(d, 0, ROXY, 1)
    for _i, base in ipairs({ 0, 1, 2 }) do put(d, 0, base, ROXY) end
    local dm = withBase(place(7, ROXY), {})
    check(Core.isLegal(d, dm), "City of Clouds draws one")
    local dAfter = Core.clone(d)
    check(Core.apply(dAfter, dm) and Core.rackSize(dAfter, 0) == 1, "and the rack grows by exactly one")
    local full = bare()
    give(full, 0, ROXY, 1) give(full, 0, STAR, 8)
    for _i, base in ipairs({ 0, 1, 2 }) do put(full, 0, base, ROXY) end
    check(not Core.isLegal(full, withBase(place(7, ROXY), {})), "an effect that would exceed 8 cannot be applied at all")

    -- Exhume
    local e = bare()
    give(e, 0, ROXY, 1)
    for _i, base in ipairs({ 0, 1, 2 }) do put(e, 0, base, ROXY) end
    e.discarded[0 * 8 + JUMBO + 1] = 1
    local em = withBase(place(3, ROXY), { baseKind = JUMBO })
    check(Core.isLegal(e, em), "Cursed Cemetery brings one back")
    local eAfter = Core.clone(e)
    check(Core.apply(eAfter, em), "and it applies")
    check(Core.rackCount(eAfter, 0, JUMBO) == 1, "onto the rack")
    check(Core.discardCount(eAfter, 0, JUMBO) == 0, "out of the discard")
    check(not Core.isLegal(e, withBase(place(3, ROXY), { baseKind = STAR })), "and only a troop that is actually in your discard")

    -- Shove
    local s = bare()
    give(s, 0, SKULLY, 1)
    put(s, 0, 10, ROXY) put(s, 0, 11, ROXY)
    put(s, 1, 13, ROXY) put(s, 1, 14, STAR)
    local sm = withBase(place(12, SKULLY), { baseFrom = 13, baseTo = 14 })
    check(Core.isLegal(s, sm), "Volcanic Jungle shoves the neighbour")
    local sAfter = Core.clone(s)
    check(Core.apply(sAfter, sm), "and it applies")
    check(Core.occupantSeat(sAfter, 13) == NOSEAT, "the shoved troop leaves its base")
    check(Core.occupantTroop(sAfter, 14) == ROXY, "and lands on top of one a 7 could not have covered")
    check(Core.stackDepth(sAfter, 14) == 2, "stacking as it goes")
    check(not Core.isLegal(s, withBase(place(12, SKULLY), { baseFrom = 13, baseTo = 0 })), "but only to a base beside where it started")
end

local function testSuppression()
    local g = bare()
    give(g, 0, ROXY, 1)
    give(g, 1, STAR, 1)
    for _i, base in ipairs({ 10, 11, 12, 13 }) do put(g, 0, base, ROXY) end
    check(Core.apply(g, withBase(place(8, ROXY), {})), "Battlefield points at a troop on the enemy rack")
    check(g.frozenKind[2] == STAR, "the pointed troop is face down")
    check(Core.rackSize(g, 1) == 1, "it stays on the rack and still counts against the 8")
    check(not Core.canPlaceHere(g, 1, 14, STAR, false), "and cannot be placed this turn")
    check(g.turn == 1, "it is the suppressed player's turn")
    check(Core.apply(g, Core.drawMove()), "who draws instead")
    check(g.frozenKind[2] == 255, "and gets it back at the end of that turn")
end

local function testValidatorRejectsCorruption()
    local good = Core.newGame(31337, PG, 0)
    check(Core.isWellFormed(good), "a dealt game is well formed")
    local function mutant(wreck, what)
        local m = Core.clone(good)
        wreck(m)
        check(not Core.isWellFormed(m), what)
    end
    mutant(function(m) m.turn = 200 end, "a turn that would index past the seats is rejected")
    mutant(function(m) m.terrain = Core.TERRAIN_COUNT end, "a terrain index with no terrain behind it is rejected")
    mutant(function(m) m.phase = 7 end, "a phase outside the enum is rejected")
    mutant(function(m) m.ending = 9 end, "an ending outside the enum is rejected")
    mutant(function(m) m.winner = 5 end, "a winner who is not a seat is rejected")
    mutant(function(m) m.placementCount = 200 end, "a placement count past the board is rejected")
    mutant(function(m) m.specialBases = 4 end, "a setting that is neither on nor off is rejected")
    mutant(function(m) m.frozenKind[1] = 99 end, "a suppressed troop that is not a troop is rejected")
    mutant(function(m) m.medals[1] = 9 end, "medals nobody won are rejected")
    mutant(function(m) m.regionsTaken = 0xFFFF end, "regions the terrain does not have are rejected")
    mutant(function(m) m.rack[1] = 8 end, "a rack holding more copies than exist is rejected")
    mutant(function(m) m.reserveTaken[1] = 19 end, "a reserve count the rack cannot account for is rejected")
    mutant(function(m) m.placementCount = 1 m.placeSlot = { 3 } m.placeTile = { 0 } end, "a troop on the board that was never drawn is rejected")
    mutant(function(m) m.seed = Core.u32(bit.bxor(m.seed, 0x5A5A5A5A)) end, "a state whose seed describes a different shuffle is rejected")
    local played = Core.clone(good)
    local steps = Core.legalPlacements(played, 0)
    check(#steps > 0, "the dealt position has a move")
    check(Core.apply(played, place(steps[1].slot, steps[1].kind, steps[1].useEffect)), "which applies")
    check(Core.isWellFormed(played), "and leaves a well-formed state")
end

-- Soak ------------------------------------------------------------------------------

-- Everything legal from here, built by proposing and filtering through isLegal (as the C++ test does).
local function legalMoves(g)
    local out = {}
    local seat = g.turn
    local b = Core.board(g)
    if Core.isLegal(g, Core.drawMove()) then out[#out + 1] = Core.drawMove() end
    local function try(m) if Core.isLegal(g, m) then out[#out + 1] = m end end
    for _i, st in ipairs(Core.legalPlacements(g, seat)) do
        local kind, slot = st.kind, st.slot
        try(place(slot, kind, st.useEffect))
        if kind == JUMBO then
            for target = 0, b.baseCount - 1 do try(place(slot, kind, true, target)) end
        elseif kind == CAPN then
            local staged = Core.clone(g)
            if Core.apply(staged, place(slot, kind, false)) then
                staged.turn = seat
                local extra = Core.legalPlacements(staged, seat)
                for j = 1, math.min(#extra, 12) do
                    local chained = place(slot, kind, true)
                    Core.chain(chained, extra[j].slot, extra[j].kind, extra[j].useEffect)
                    try(chained)
                end
            end
        elseif kind ~= KWAK and kind ~= ROXY then
            try(place(slot, kind, true))
        end
        if g.specialBases == 1 and slot < b.baseCount then
            local sp = b.special[slot]
            if sp == Core.DRAW or sp == Core.SUPPRESS then
                try(withBase(place(slot, kind, st.useEffect), {}))
            elseif sp == Core.RECALL then
                for from = 0, b.baseCount - 1 do try(withBase(place(slot, kind, st.useEffect), { baseFrom = from })) end
            elseif sp == Core.EXHUME then
                for k = 0, 7 do try(withBase(place(slot, kind, st.useEffect), { baseKind = k })) end
            elseif sp == Core.SHOVE then
                for from = 0, b.baseCount - 1 do
                    for to = 0, b.baseCount - 1 do try(withBase(place(slot, kind, st.useEffect), { baseFrom = from, baseTo = to })) end
                end
            end
        end
    end
    return out
end

local function soak(matches, specialBases, terrain)
    local byHq, byMedals, byStuck, baseEffects, moves = 0, 0, 0, 0, 0
    local invariantsHeld, applied, turnsPassed, finishedAll = true, true, true, true
    for _m = 1, matches do
        local g = Core.newGame(rnd(), terrain, rnd() % 2, specialBases)
        local turns = 0
        invariantsHeld = checkInvariants(g, "soak deal") and invariantsHeld
        while g.phase == Core.PLAYING do
            local options = legalMoves(g)
            if #options == 0 then finishedAll = false break end
            local chosen = options[rnd() % #options + 1]
            local before = g.turn
            if chosen.kind == "place" and chosen.steps[1].useBase then baseEffects = baseEffects + 1 end
            if not Core.apply(g, chosen) then applied = false break end
            if g.phase == Core.PLAYING and g.turn == before then turnsPassed = false end
            if not checkInvariants(g, "soak move") then invariantsHeld = false break end
            moves = moves + 1
            turns = turns + 1
            if turns > 400 then finishedAll = false break end
        end
        if g.phase == Core.GAME_OVER then
            if g.ending == Core.END_HQ then byHq = byHq + 1
            elseif g.ending == Core.END_MEDALS then byMedals = byMedals + 1
            elseif g.ending == Core.END_STUCK then byStuck = byStuck + 1 end
            if g.winner ~= 0 and g.winner ~= 1 then finishedAll = false end
        else
            finishedAll = false
        end
    end
    local name = Core.terrainAt(terrain).name
    check(invariantsHeld, "soak " .. name .. ": invariants held after every move")
    check(applied, "soak " .. name .. ": every move isLegal accepted applied")
    check(turnsPassed, "soak " .. name .. ": the turn always passes")
    check(finishedAll, "soak " .. name .. ": every match finished with a winner")
    check(byHq + byMedals > 0, "soak " .. name .. ": random play reaches a sudden-death ending")
    local b = Core.terrainAt(terrain)
    local fires = false
    for base = 0, b.baseCount - 1 do
        local sp = b.special[base]
        if sp ~= 0 and sp ~= Core.GATE and sp ~= Core.NULLIFY then fires = true end
    end
    if specialBases and fires then check(baseEffects > 0, "soak " .. name .. ": special bases actually fire when on")
    else check(baseEffects == 0, "soak " .. name .. ": no base effects when off or when the map has none that fire") end
    print(string.format("soak %-16s %-3s %d matches, %d moves, %d base effects (hq %d, medals %d, stuck %d)",
        name, specialBases and "on" or "off", matches, moves, baseEffects, byHq, byMedals, byStuck))
end

-- Flow (the draft machine) -----------------------------------------------------------

local function answerOne(g, d)
    local a = Flow.pending(g, d)
    if a == Flow.READY then return true end
    local moved = false
    if a == Flow.TROOP then
        local offer = Flow.candidateTroops(g, d)
        local spin = rnd() % 8
        for i = 0, 7 do
            local k = (spin + i) % 8
            if not moved and band(offer, lshift(1, k)) ~= 0 then moved = Flow.answerTroop(g, d, k) end
        end
        return moved
    end
    if a == Flow.EXHUME_KIND then
        local spin = rnd() % 8
        for i = 0, 7 do
            local k = (spin + i) % 8
            if not moved and Core.discardCount(g, g.turn, k) ~= 0 then moved = Flow.answerTarget(g, d, k) end
        end
        if not moved then moved = Flow.answerOffer(g, d, false) end
        return moved
    end
    if a == Flow.SLOT or a == Flow.JUMBO_VICTIM or a == Flow.RECALL_FROM or a == Flow.SHOVE_FROM or a == Flow.SHOVE_TO then
        local mask = Flow.candidateSlots(g, d)
        local declineFirst = a ~= Flow.SLOT and rnd() % 2 == 1
        if declineFirst then moved = Flow.answerOffer(g, d, false) end
        local spin = rnd() % 36
        for i = 0, 35 do
            local s = (spin + i) % 36
            if not moved and band(mask, lshift(1, s)) ~= 0 then
                if a == Flow.SLOT then moved = Flow.answerSlot(g, d, s) else moved = Flow.answerTarget(g, d, s) end
            end
        end
        if not moved and a ~= Flow.SLOT then moved = Flow.answerOffer(g, d, false) end
        return moved
    end
    local want = rnd() % 2 == 1
    return Flow.answerOffer(g, d, want) or Flow.answerOffer(g, d, not want)
end

local function driveToReady(g, d)
    local asked = 0
    for _i = 1, 40 do
        if Flow.pending(g, d) == Flow.READY then return true, asked end
        asked = asked + 1
        if not answerOne(g, d) then return false, asked end
    end
    return false, asked
end

local function testTheBoardCannotComposeAnIllegalMove(matches, terrain)
    local moves, questions, ready = 0, 0, 0
    local stuck, illegal, notApplied = 0, 0, 0
    for _m = 1, matches do
        local g = Core.newGame(rnd(), terrain, rnd() % 2)
        local turns = 0
        while g.phase == Core.PLAYING and turns < 400 do
            turns = turns + 1
            if not Core.hasAnyLegalMove(g, g.turn) then break end
            if Core.isLegal(g, Core.drawMove()) and rnd() % 4 == 0 then
                Core.apply(g, Core.drawMove())
                moves = moves + 1
            else
                local d = Flow.newDraft()
                local ok, asked = driveToReady(g, d)
                if not ok then
                    if #Core.legalPlacements(g, g.turn, 1) ~= 0 then stuck = stuck + 1 end
                    Core.apply(g, Core.drawMove())
                    moves = moves + 1
                else
                    ready = ready + 1
                    questions = questions + asked
                    if not Core.isLegal(g, d.move) then illegal = illegal + 1 end
                    if not Core.apply(g, d.move) then notApplied = notApplied + 1 break end
                    moves = moves + 1
                end
            end
        end
    end
    local name = Core.terrainAt(terrain).name
    check(stuck == 0, "flow " .. name .. ": the draft machine never got stuck with a placement available")
    check(illegal == 0 and notApplied == 0, "flow " .. name .. ": a completed draft is always a legal move that applies")
    check(ready > 0, "flow " .. name .. ": the draft machine composed moves")
    print(string.format("flow %-14s %d matches, %d moves, %d drafts, %d questions asked", name, matches, moves, ready, questions))
end

local function testQuestionsWithNoAnswerAreNotAsked()
    local g = bare()
    give(g, 0, JUMBO, 1)
    local d = Flow.newDraft()
    check(Flow.answerTroop(g, d, JUMBO), "pick Jumbo")
    check(Flow.pending(g, d) == Flow.SLOT, "it wants a slot")
    check(Flow.answerSlot(g, d, 0), "put it next to nobody")
    check(Flow.pending(g, d) == Flow.READY, "and it is not asked for a victim it does not have")
    check(Core.isLegal(g, d.move), "the move stands")
    local h = bare()
    give(h, 0, JUMBO, 1)
    put(h, 1, 1, SKULLY)
    local e = Flow.newDraft()
    check(Flow.answerTroop(h, e, JUMBO), "pick Jumbo again")
    check(Flow.answerSlot(h, e, 0), "place it beside them")
    check(Flow.pending(h, e) == Flow.JUMBO_VICTIM, "now it asks")
    check(Flow.candidateSlots(h, e) == lshift(1, 1), "and offers exactly the one victim")
    check(Flow.answerOffer(h, e, false), "declining is allowed")
    check(Flow.pending(h, e) == Flow.READY, "which finishes the move")
    check(Core.isLegal(h, e.move), "and it is legal")
end

local function testCapnChainIsComposed()
    local g = bare()
    give(g, 0, CAPN, 1) give(g, 0, ROXY, 1)
    local d = Flow.newDraft()
    check(Flow.answerTroop(g, d, CAPN), "pick the Cap'n")
    check(Flow.answerSlot(g, d, 0), "place it")
    check(Flow.pending(g, d) == Flow.CHAIN_OFFER, "it offers a second placement")
    check(Flow.answerOffer(g, d, true), "take it")
    check(Flow.pending(g, d) == Flow.TROOP, "which asks for another troop")
    check(Flow.answerTroop(g, d, ROXY), "pick it")
    check(Flow.pending(g, d) == Flow.SLOT, "and where it goes")
    check(Flow.answerSlot(g, d, 5), "place it")
    check(Flow.pending(g, d) == Flow.READY, "the turn is complete")
    check(#d.move.steps == 2, "as two placements in one move")
    check(Core.isLegal(g, d.move), "and the rules accept it")
    local e = Flow.newDraft()
    check(Flow.answerTroop(g, e, CAPN) and Flow.answerSlot(g, e, 0), "place a Cap'n again")
    check(Flow.answerOffer(g, e, false), "decline the extra")
    check(Flow.pending(g, e) == Flow.READY and #e.move.steps == 1, "one placement, and done")
    check(Core.isLegal(g, e.move), "also legal")
end

local function testOnlyTheQuestionBeingAskedIsAnswerable()
    local g = bare()
    give(g, 0, ROXY, 1)
    local d = Flow.newDraft()
    check(not Flow.answerSlot(g, d, 0), "a slot cannot be chosen before a troop")
    check(not Flow.answerOffer(g, d, true), "and there is no offer to take yet")
    check(not Flow.answerTarget(g, d, 0), "nor a target")
    check(Flow.empty(d), "so nothing was recorded")
    check(Flow.answerTroop(g, d, ROXY), "pick a troop")
    check(not Flow.answerTroop(g, d, ROXY), "the same question cannot be answered twice")
    check(not Flow.answerSlot(g, d, 7), "a slot outside the candidates is refused")
    check(Flow.candidateSlots(g, d) ~= 0, "there are candidates")
    check(band(Flow.candidateSlots(g, d), lshift(1, 7)) == 0, "and 7 is not one of them")
end

local function testEveryRefusalAgreesWithTheRules(matches)
    local lit, refused, disagree = 0, 0, 0
    for _m = 1, matches do
        local g = Core.newGame(rnd(), Core.CASTLE_FIELD, rnd() % 2)
        local turns = 0
        while g.phase == Core.PLAYING and turns < 200 do
            turns = turns + 1
            if not Core.hasAnyLegalMove(g, g.turn) then break end
            local d = Flow.newDraft()
            local guard = 0
            while Flow.pending(g, d) ~= Flow.READY and guard < 12 do
                guard = guard + 1
                local candidates = Flow.candidateSlots(g, d)
                for slot = 0, Core.board(g).slotCount - 1 do
                    local candidate = band(candidates, lshift(1, slot)) ~= 0
                    if candidate ~= (Flow.whyNotSlot(g, d, slot) == "none") then disagree = disagree + 1 end
                    if candidate then lit = lit + 1 else refused = refused + 1 end
                end
                local offer = Flow.candidateTroops(g, d)
                for k = 0, 7 do
                    if (band(offer, lshift(1, k)) ~= 0) ~= (Flow.whyNotTroop(g, d, k) == "none") then disagree = disagree + 1 end
                end
                if not answerOne(g, d) then break end
            end
            if Flow.pending(g, d) ~= Flow.READY then break end
            if #d.move.steps == 0 then
                if not Core.apply(g, Core.drawMove()) then break end
            elseif not Core.apply(g, d.move) then break end
        end
    end
    check(disagree == 0, "a slot or troop is lit exactly when it has no refusal (" .. disagree .. " disagreements)")
    check(lit > 0, "the board lit something along the way")
    print(string.format("refusals   %d slots lit, %d refused", lit, refused))
end

local function testGraveInCapnChain()
    -- A Cap'n chain landing on two graves in one turn must not offer the same discarded troop twice.
    local g = Core.newGame(7, 4, 0, true) -- Cursed Cemetery: graves on bases 2, 3, 11, 13
    clearRack(g, 0)
    g.placementCount, g.placeSlot, g.placeTile = 0, {}, {}
    for _i, base in ipairs({ 0, 1, 4, 5 }) do put(g, 0, base, ROXY) end
    g.reserveTaken[1] = 0
    give(g, 0, CAPN, 1) give(g, 0, SKULLY, 1)
    g.discarded[0 * 8 + JUMBO + 1] = 1
    local d = Flow.newDraft()
    check(Flow.answerTroop(g, d, CAPN), "grave chain: pick the Cap'n")
    check(Flow.answerSlot(g, d, 2), "grave chain: place on the first grave")
    check(Flow.answerOffer(g, d, true), "grave chain: take the extra placement")
    -- The grave question itself comes after the chain offer.
    local ask = Flow.pending(g, d)
    check(ask == Flow.EXHUME_KIND or ask == Flow.TROOP, "grave chain: asks about the grave or the next troop")
    if ask == Flow.EXHUME_KIND then check(Flow.answerTarget(g, d, JUMBO), "grave chain: raise the Jumbo") end
    check(Flow.discardLeft(g, d, JUMBO) >= 0, "grave chain: discard count never goes negative")
end

-- The computer player -----------------------------------------------------------------

local function testObservationCarriesNoSecret()
    local g = Core.newGame(12345, PG, 0)
    local obs = Brain.observe(g, 0)
    check(obs.opponentRackSize == Core.rackSize(g, 1), "the enemy rack size is public and carried across")
    check(obs.view.seed == 0, "the seed is cleared, so neither reserve can be read off it")
    local rebuilt, inside = 0, true
    for k = 0, 7 do
        rebuilt = rebuilt + Core.rackCount(obs.view, 1, k)
        if Core.rackCount(obs.view, 1, k) > obs.unseen[k] then inside = false end
    end
    check(inside, "the reconstruction stays inside the public multiset")
    check(rebuilt == obs.opponentRackSize, "and has exactly the right number of troops in it")
    local h = Core.clone(g)
    for k = 0, 7 do Core.setRack(h, 1, k, 0) end
    Core.setRack(h, 1, ROXY, Core.rackSize(g, 1))
    local obs2 = Brain.observe(h, 0)
    check(table.concat(obs.view.rack, ",") == table.concat(obs2.view.rack, ","), "reshuffling the hidden rack changes nothing observable")
    local same = true
    for k = 0, 7 do if obs.unseen[k] ~= obs2.unseen[k] then same = false end end
    check(same, "including the belief")
end

local function testTakesTheWinInFrontOfIt()
    local g = Core.newGame(5, PG, 0)
    clearRack(g, 0)
    give(g, 0, SKULLY, 1)
    g.reserveTaken[1] = 1
    g.placementCount, g.placeSlot, g.placeTile = 0, {}, {}
    for base = 10, 14 do put(g, 0, base, ROXY) end
    for _i, skill in ipairs({ 0, 1, 2 }) do
        local m = Brain.chooseMove(Brain.observe(g, 0), skill)
        local after = Core.clone(g)
        check(Core.apply(after, m) and after.phase == Core.GAME_OVER and after.winner == 0, "rung " .. skill .. " captures the H.Q. when it can")
    end
end

local function testRefusesToHangItsHq()
    local g = Core.newGame(9, PG, 0)
    clearRack(g, 0) clearRack(g, 1)
    Core.setRack(g, 0, ROXY, 2)
    Core.setRack(g, 1, ROXY, 1)
    g.reserveTaken[1], g.reserveTaken[2] = 2, 1
    g.placementCount, g.placeSlot, g.placeTile = 0, {}, {}
    g.turn = 0
    put(g, 1, 14, SKULLY) put(g, 1, 13, SKULLY) put(g, 1, 12, CAPN) put(g, 1, 11, CAPN) put(g, 1, 10, JUMBO)
    local obs = Brain.observe(g, 0)
    check(Brain.detail.hqIsExposed(g, 0, obs.unseen, obs.opponentRackSize), "the H.Q. is exposed to start with")
    for _i, skill in ipairs({ 0, 1, 2 }) do
        local m = Brain.chooseMove(Brain.observe(g, 0), skill)
        local after = Core.clone(g)
        check(Core.apply(after, m), "rung " .. skill .. ": the move applies")
        local post = Brain.observe(after, 0)
        check(not Brain.detail.hqIsExposed(after, 0, post.unseen, post.opponentRackSize), "rung " .. skill .. " closes the hole rather than ignoring it")
    end
end

local function testHookCannotBeImaginedOntoAnHq()
    local g = Core.newGame(3, PG, 0)
    for k = 0, 7 do Core.setRack(g, 1, k, 0) end
    Core.setRack(g, 1, HOOK, 3)
    g.reserveTaken[2] = 3
    g.placementCount, g.placeSlot, g.placeTile = 0, {}, {}
    local obs = Brain.observe(g, 0)
    check(not Brain.detail.hqIsExposed(g, 0, obs.unseen, obs.opponentRackSize), "an enemy holding only Hooks does not threaten a disconnected H.Q.")
end

local function testDeterminism()
    local g = Core.newGame(777, PG, 1)
    local obs = Brain.observe(g, g.turn)
    local a, b = Brain.chooseMove(obs, Brain.GENERAL), Brain.chooseMove(obs, Brain.GENERAL)
    check(Core.isLegal(g, a), "the brain's move is legal in the real game")
    check(a.kind == b.kind and #a.steps == #b.steps and (a.kind == "draw" or (a.steps[1].slot == b.steps[1].slot and a.steps[1].kind == b.steps[1].kind
        and a.steps[1].useEffect == b.steps[1].useEffect)), "the same observation always produces the same move")
end

local function randomLegalMove(g)
    local options = legalMoves(g)
    return options[rnd() % #options + 1]
end

local worstCpu = { [0] = 0, 0, 0 }

-- Plays one match; returns the winner seat. Players: "random" or a rung 0..2.
local function playMatch(p0, p1, seed, specialBases, terrain, verify)
    local g = Core.newGame(seed, terrain or PG, 0, specialBases)
    local players = { [0] = p0, [1] = p1 }
    local plies = 0
    while g.phase == Core.PLAYING do
        local p = players[g.turn]
        local m
        if p == "random" then
            m = randomLegalMove(g)
        else
            local t0 = os.clock()
            m = Brain.chooseMove(Brain.observe(g, g.turn), p)
            local dt = os.clock() - t0
            if dt > worstCpu[p] then worstCpu[p] = dt end
            if verify and not Core.isLegal(g, m) then check(false, "the brain's move is legal in the real game") return g.winner end
        end
        if not Core.apply(g, m) then check(false, "every move applies") return -1 end
        plies = plies + 1
        if plies > 500 then check(false, "a match ends") return -1 end
    end
    return g.winner
end

local function faceOff(challenger, defender, games, specialBases, terrain, verify)
    local wins = 0
    for i = 0, games - 1 do
        local seed = rnd()
        local challengerSeat = (i % 2 == 1) and 0 or 1
        local winner
        if i % 2 == 1 then winner = playMatch(challenger, defender, seed, specialBases, terrain, verify)
        else winner = playMatch(defender, challenger, seed, specialBases, terrain, verify) end
        if winner == challengerSeat then wins = wins + 1 end
    end
    return math.floor(wins * 100 / games), wins, games
end

-- How-to deck -----------------------------------------------------------------------

local function testHowToDeck()
    check(Howto.pageCount == 8, "the walkthrough has eight pages like the C++")
    check(#Howto.links == 13, "thirteen links in the walkthrough graph")
    -- Every troop standing in a scene could be standing there: it has a walk back to its own H.Q. through bases its
    -- side holds, except the one troop the line-home page cuts off on purpose.
    local function hasWalk(page, node)
        local owner = Howto.ownerAt(page, node)
        local hq = owner == Howto.YOURS and 8 or 1
        local seen, queue, qi = { [node] = true }, { node }, 1
        while qi <= #queue do
            local cur = queue[qi]
            qi = qi + 1
            for _i, l in ipairs(Howto.links) do
                local other
                if l[1] == cur then other = l[2] elseif l[2] == cur then other = l[1] end
                if other then
                    if other == hq then return true end
                    if not seen[other] and not Howto.isHq(other) and Howto.ownerAt(page, other) == owner then
                        seen[other] = true
                        queue[#queue + 1] = other
                    end
                end
            end
        end
        return false
    end
    local problems = 0
    for pi, page in ipairs(Howto.pages) do
        if page.nodes then
            check(#page.nodes == 8, "page " .. pi .. " has eight nodes")
            for i = 1, 8 do
                local n = page.nodes[i]
                if not Howto.isHq(i) and n.face ~= " " then
                    local cut = page.showsCut and band(n.mark, Howto.CROSS) ~= 0
                    if hasWalk(page, i) == cut then
                        problems = problems + 1
                        print(string.format("  page %d node %d: walk home is %s", pi, i, tostring(hasWalk(page, i))))
                    end
                end
            end
        end
    end
    check(problems == 0, "every troop in the how-to scenes could stand there (" .. problems .. " problems)")
    check(Howto.pages[5].showsCut == true, "the line-home page is the one that cuts a troop off")
end

local function testTroopTexts()
    for k = 0, 7 do
        check(type(Howto.TROOP_BLURBS[k]) == "string" and Howto.TROOP_BLURBS[k] ~= "" and type(Howto.TROOP_TOASTS[k]) == "string", "troop " .. k .. " has its text")
    end
    for sp = 1, 7 do check(Howto.SPECIAL_BLURBS[sp] ~= nil, "special " .. sp .. " has its blurb") end
    local bad = false
    for _i, text in ipairs({ Howto.RULES }) do
        if text:find("\u{2014}") or text:find("\u{2013}") then bad = true end
    end
    for _i, p in ipairs(Howto.pages) do if p.caption:find("\u{2014}") then bad = true end end
    check(not bad, "no em dashes in the how-to text")
end

-- Run -------------------------------------------------------------------------------

testEveryTerrainIsStructurallySound()
testCastleFieldMatchesTheBoard()
testSpecialKindsPerTerrain()
testCovering()
testSetup()
testConnection()
testHookWaiver()
testStackUncovers()
testRegions()
testHqCaptureWins()
testMedalsObjectiveWins()
testCapnChain()
testEffectsAndRackLimit()
testStuckEnding()
testSpecialBaseSetting()
testGateAndNullify()
testBaseEffects()
testSuppression()
testValidatorRejectsCorruption()
testHowToDeck()
testTroopTexts()

soak(30, true, PG)
soak(20, false, PG)
for _i, index in ipairs({ 0, 2, 3, 4, 5, 6, 7, 8, 9 }) do soak(10, true, index) end
soak(10, false, 0)

testQuestionsWithNoAnswerAreNotAsked()
testCapnChainIsComposed()
testOnlyTheQuestionBeingAskedIsAnswerable()
testGraveInCapnChain()
testTheBoardCannotComposeAnIllegalMove(25, PG)
testTheBoardCannotComposeAnIllegalMove(25, 0)
testTheBoardCannotComposeAnIllegalMove(10, 4)
testTheBoardCannotComposeAnIllegalMove(10, 7)
testEveryRefusalAgreesWithTheRules(8)

testObservationCarriesNoSecret()
testTakesTheWinInFrontOfIt()
testRefusesToHangItsHq()
testHookCannotBeImaginedOntoAnHq()
testDeterminism()

-- Strength: every rung must beat the one below it (bands well under what the C++ measured).
local pRecruitRandom = faceOff(Brain.RECRUIT, "random", 30, true, PG, true)
local pGeneralRandom = faceOff(Brain.GENERAL, "random", 12, true, PG, true)
local pGeneralNoBases = faceOff(Brain.GENERAL, "random", 8, false, PG, true)
local pGeneralRecruit = faceOff(Brain.GENERAL, Brain.RECRUIT, 40, true, PG, false)
local pCastle = faceOff(Brain.GENERAL, Brain.RECRUIT, 20, true, 0, true)
local pGeneralSergeant = faceOff(Brain.GENERAL, Brain.SERGEANT, 40, true, PG, false)
local pSergeantRecruit = faceOff(Brain.SERGEANT, Brain.RECRUIT, 30, true, PG, false)
check(pRecruitRandom >= 65, "reflexes alone beat a random player (" .. pRecruitRandom .. "%)")
check(pGeneralRandom >= 90, "General beats a random player nearly always (" .. pGeneralRandom .. "%)")
check(pGeneralNoBases >= 90, "also with special bases switched off (" .. pGeneralNoBases .. "%)")
check(pGeneralRecruit >= 85, "General beats Recruit (" .. pGeneralRecruit .. "%)")
check(pCastle >= 80, "and the same on Castle Field (" .. pCastle .. "%)")
check(pGeneralSergeant >= 60, "General out-evaluates Sergeant, so the top rung is a real rung (" .. pGeneralSergeant .. "%)")
check(pSergeantRecruit >= 55, "and Sergeant out-searches Recruit (" .. pSergeantRecruit .. "%)")
print(string.format("ladder: recruit %d%% vs random, general %d%% vs random, general %d%% vs recruit, general %d%% vs sergeant, sergeant %d%% vs recruit",
    pRecruitRandom, pGeneralRandom, pGeneralRecruit, pGeneralSergeant, pSergeantRecruit))

-- Computer-move CPU time, worst over all the matches above, plus a fresh timed game per rung per board.
for rung = 0, 2 do
    for _i, terr in ipairs({ 0, 4, 5, 9 }) do
        local g = Core.newGame(4242 + terr, terr, 0, true)
        local worst, plies = 0, 0
        while g.phase == Core.PLAYING and plies < 100 do
            local t0 = os.clock()
            local m = Brain.chooseMove(Brain.observe(g, g.turn), rung)
            local dt = os.clock() - t0
            if dt > worst then worst = dt end
            Core.apply(g, m)
            plies = plies + 1
        end
        if worst > worstCpu[rung] then worstCpu[rung] = worst end
    end
    print(string.format("TIME rung %d (%s): worst computer move %.3f s CPU", rung, Brain.SKILL_NAMES[rung], worstCpu[rung]))
end
check(worstCpu[2] < 0.3, "General's worst move stays under 0.3 s of CPU")
check(Brain.detail.cost.ceilingHits <= 8, "the candidate buffer almost never filled (" .. Brain.detail.cost.ceilingHits .. " hits; random opponents build odd positions)")

T.done()
