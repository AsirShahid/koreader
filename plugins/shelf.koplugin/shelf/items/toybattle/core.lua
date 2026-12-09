--[[--
Toy Battle rules. Port of CrossPlay's ToyBattleCore. Pure Lua (LuaJIT `bit` only), no KOReader modules.

Conventions, kept the same as the C++ so the host-test vectors port line by line:
  * seats are 0 and 1; troop kinds 0..7 (Kwak, Skully, Capn, Jumbo, Hook, XB42, Star, Roxy);
  * slots are numbered from 0, bases first, then H.Q.; terrain arrays are 0-based;
  * a Game is plain data. Small seat-indexed arrays are 1-based by seat + 1 (`medals`, `reserveTaken`,
    `frozenKind`); `rack` and `discarded` are flat, index seat * 8 + kind + 1 (use Core.rackCount);
  * the board is the placement log: `placeSlot[i]` / `placeTile[i]` for i = 1..placementCount, tile = seat * 8 + kind.
    The top of a base is the last entry naming it. Every removal pops a visible troop;
  * a Step is { slot, kind, useEffect, target, useBase, baseFrom, baseTo, baseKind } (unset fields are nil);
    a Move is { kind = "draw" } or { kind = "place", steps = { Step, ... } } (Cap'n chains have several).
]]

local bit = require("bit")
local band, bor, bxor, lshift, rshift, tobit = bit.band, bit.bor, bit.bxor, bit.lshift, bit.rshift, bit.tobit

local Core = {}

-- Troops ---------------------------------------------------------------------

Core.KWAK, Core.SKULLY, Core.CAPN, Core.JUMBO, Core.HOOK, Core.XB42, Core.STAR, Core.ROXY = 0, 1, 2, 3, 4, 5, 6, 7
Core.TROOP_KINDS = 8
Core.COPIES_EACH = 3
Core.TROOPS_PER_SEAT = 24
Core.SET_ASIDE = 4
Core.RESERVE_SIZE = 20
Core.RACK_LIMIT = 8
Core.SEATS = 2
Core.MAX_CHAIN = 4
Core.MAX_PLACEMENTS = 48
Core.NOSEAT = 255

Core.TROOP_NAMES = { [0] = "Kwak", "Skully", "Cap'n", "Jumbo", "Hook", "XB-42", "Star", "Roxy" }
-- What the numeral on a card says. Kwak is the joker.
Core.PIPS = { [0] = "*", "1", "2", "3", "4", "5", "6", "7" }

-- Kwak has no printed strength: it is a joker. The 0 is a placeholder `covers` never consults.
local STRENGTH = { [0] = 0, 1, 2, 3, 4, 5, 6, 7 }

function Core.strengthOf(kind) return STRENGTH[kind] end

function Core.covers(attacker, defender)
    return attacker == 0 or defender == 0 or attacker > defender
end
local covers = Core.covers

-- Specials -------------------------------------------------------------------

Core.NONE, Core.RECALL, Core.DRAW, Core.SHOVE, Core.EXHUME, Core.SUPPRESS, Core.GATE, Core.NULLIFY = 0, 1, 2, 3, 4, 5, 6, 7
local RECALL, DRAW, SHOVE, EXHUME, SUPPRESS, GATE, NULLIFY = 1, 2, 3, 4, 5, 6, 7

Core.PLAYING, Core.GAME_OVER = 0, 1
Core.END_NONE, Core.END_HQ, Core.END_MEDALS, Core.END_STUCK = 0, 1, 2, 3

-- Terrains -------------------------------------------------------------------

Core.TERRAIN_COUNT = 10
Core.HIDDEN_TERRAIN = 1           -- PROVING GROUND: for the tests only, never offered to a player
Core.PLAYABLE_TERRAIN_COUNT = 9
Core.CASTLE_FIELD, Core.PROVING_GROUND = 0, 1

local terrain_cache = {}

--- Terrain `index` (0-based, C++ TerrainId order) with `adj` bitmasks filled in from the edges.
function Core.terrainAt(index)
    local t = terrain_cache[index]
    if t then return t end
    local data = require("shelf/items/toybattle/terrains")
    local src = data[index] or data[0]
    t = src
    local slots = t.baseCount + t.hqCount
    t.slotCount = slots
    local adj = {}
    for s = 0, slots - 1 do adj[s] = 0 end
    for e = 0, t.edgeCount - 1 do
        local a, b = t.edges[e][1], t.edges[e][2]
        adj[a] = bor(adj[a], lshift(1, b))
        adj[b] = bor(adj[b], lshift(1, a))
    end
    t.adj = adj
    terrain_cache[index] = t
    return t
end

--- The nth board a player can choose (1-based n), skipping the hidden one. Returns a 0-based terrain index.
function Core.playableTerrainAt(n)
    local i = n - 1
    return i < Core.HIDDEN_TERRAIN and i or i + 1
end

function Core.isBase(t, slot) return slot < t.baseCount end
function Core.isHq(t, slot) return slot >= t.baseCount and slot < t.slotCount end
function Core.hqOwner(t, slot) return t.hqSeat[slot - t.baseCount] end
function Core.specialAt(t, slot) return slot < t.baseCount and t.special[slot] or 0 end

function Core.medalsOnBoard(t)
    local n = 0
    for r = 0, t.regionCount - 1 do n = n + t.regions[r].medals end
    return n
end

local function popcount(v)
    local n = 0
    while v ~= 0 do
        v = band(v, v - 1)
        n = n + 1
    end
    return n
end
Core.popcount = popcount

-- Hashing and shuffling (the same arithmetic as the C++, in 32 bit) -------------

local function mul32(a, b)
    local ah, al = rshift(a, 16), band(a, 0xFFFF)
    local bh, bl = rshift(b, 16), band(b, 0xFFFF)
    return tobit(al * bl + lshift(tobit(ah * bl + al * bh), 16))
end

local function u32(x)
    if x < 0 then return x + 4294967296 end
    return x
end

--- 32 bit mixer, returns an unsigned number.
local function mix32(x)
    x = tobit(x + 0x9E3779B9)
    x = mul32(bxor(x, rshift(x, 16)), 0x85EBCA6B)
    x = mul32(bxor(x, rshift(x, 13)), 0xC2B2AE35)
    return u32(bxor(x, rshift(x, 16)))
end
Core.mix32 = mix32
Core.mul32 = mul32
Core.u32 = u32

local function shuffleBit(seed, seat, i)
    return mix32(bxor(bxor(tobit(seed), mul32(seat, 0x9E3779B9)), mul32(i, 0x85EBCA6B)))
end

local deck_cache, deck_cache_n = {}, 0

-- The shuffled 24 troops (0-based indices 0..23) of a seat: a pure function of the seed, so it is memoised.
local function deckFor(seed, seat)
    local key = seed * 2 + seat
    local deck = deck_cache[key]
    if deck then return deck end
    deck = {}
    for i = 0, 23 do deck[i] = math.floor(i / 3) end
    for i = 23, 1, -1 do
        local j = shuffleBit(seed, seat, i) % (i + 1)
        deck[i], deck[j] = deck[j], deck[i]
    end
    if deck_cache_n >= 16 then deck_cache, deck_cache_n = {}, 0 end
    deck_cache[key] = deck
    deck_cache_n = deck_cache_n + 1
    return deck
end

--- The index-th troop of a seat's shuffled 24. Indices below SET_ASIDE are the four nobody sees.
function Core.reserveAt(g, seat, index)
    return deckFor(g.seed, seat)[index]
end

-- The game -------------------------------------------------------------------

local function zeros(n)
    local t = {}
    for i = 1, n do t[i] = 0 end
    return t
end

function Core.rackCount(g, seat, kind) return g.rack[seat * 8 + kind + 1] end
function Core.setRack(g, seat, kind, n) g.rack[seat * 8 + kind + 1] = n end
function Core.discardCount(g, seat, kind) return g.discarded[seat * 8 + kind + 1] end

function Core.rackSize(g, seat)
    local n, r, base = 0, g.rack, seat * 8
    for k = 1, 8 do n = n + r[base + k] end
    return n
end

function Core.reserveRemaining(g, seat)
    return Core.RESERVE_SIZE - g.reserveTaken[seat + 1]
end

function Core.discardSize(g, seat)
    local n, r, base = 0, g.discarded, seat * 8
    for k = 1, 8 do n = n + r[base + k] end
    return n
end

--- A fresh game. The starter racks 3 and the other seat 4 (the rules' compensation for moving second).
function Core.newGame(seed, terrain, starter, withSpecialBases)
    local g = {
        seed = seed, regionsTaken = 0, terrain = terrain, turn = starter,
        phase = 0, ending = 0, winner = 255,
        reserveTaken = { 0, 0 }, rack = zeros(16), discarded = zeros(16), medals = { 0, 0 },
        specialBases = (withSpecialBases == false) and 0 or 1,
        frozenKind = { 255, 255 }, rngTick = 0,
        placementCount = 0, placeSlot = {}, placeTile = {},
    }
    local opening = { [0] = starter == 0 and 3 or 4, [1] = starter == 0 and 4 or 3 }
    for seat = 0, 1 do
        for _i = 1, opening[seat] do
            local drawn = Core.reserveAt(g, seat, Core.SET_ASIDE + g.reserveTaken[seat + 1])
            g.reserveTaken[seat + 1] = g.reserveTaken[seat + 1] + 1
            local at = seat * 8 + drawn + 1
            g.rack[at] = g.rack[at] + 1
        end
    end
    return g
end

local function copyArray(src, n)
    local dst = {}
    for i = 1, n do dst[i] = src[i] end
    return dst
end

function Core.clone(g)
    local n = g.placementCount
    local rt, m, fk = g.reserveTaken, g.medals, g.frozenKind
    return {
        seed = g.seed, regionsTaken = g.regionsTaken, terrain = g.terrain, turn = g.turn,
        phase = g.phase, ending = g.ending, winner = g.winner,
        reserveTaken = { rt[1], rt[2] }, rack = copyArray(g.rack, 16), discarded = copyArray(g.discarded, 16),
        medals = { m[1], m[2] }, specialBases = g.specialBases,
        frozenKind = { fk[1], fk[2] }, rngTick = g.rngTick,
        placementCount = n, placeSlot = copyArray(g.placeSlot, n), placeTile = copyArray(g.placeTile, n),
    }
end

function Core.board(g) return Core.terrainAt(g.terrain) end
function Core.isPlaying(g) return g.phase == 0 end

-- Reading the board ------------------------------------------------------------

--- The seat holding `base` (only the visible top tile occupies), or NOSEAT.
function Core.occupantSeat(g, base)
    local ps = g.placeSlot
    for i = g.placementCount, 1, -1 do
        if ps[i] == base then return rshift(g.placeTile[i], 3) end
    end
    return 255
end

--- The kind of the visible troop on `base` (Kwak when unoccupied: meaningless then).
function Core.occupantTroop(g, base)
    local ps = g.placeSlot
    for i = g.placementCount, 1, -1 do
        if ps[i] == base then return band(g.placeTile[i], 7) end
    end
    return 0
end

function Core.stackDepth(g, base)
    local n, ps = 0, g.placeSlot
    for i = 1, g.placementCount do
        if ps[i] == base then n = n + 1 end
    end
    return n
end

--- Bitmask over bases occupied (visible top tile) by `seat`.
function Core.occupiedBy(g, seat)
    local top, ps, pt = {}, g.placeSlot, g.placeTile
    for i = 1, g.placementCount do top[ps[i]] = rshift(pt[i], 3) end
    local mask = 0
    for base, s in pairs(top) do
        if s == seat then mask = bor(mask, lshift(1, base)) end
    end
    return mask
end

--- Slots this seat may legally reach: next to one of their H.Q., or next to a base of theirs that is itself
--- connected. The H.Q. is the starting point only, never a step.
function Core.reachable(g, seat)
    local b = Core.terrainAt(g.terrain)
    local mine = Core.occupiedBy(g, seat)
    local adj = b.adj
    local out = 0
    for i = 0, b.hqCount - 1 do
        if b.hqSeat[i] == seat then out = bor(out, adj[b.baseCount + i]) end
    end
    local grew = true
    while grew do
        grew = false
        for base = 0, b.baseCount - 1 do
            local bitv = lshift(1, base)
            if band(out, bitv) ~= 0 and band(mine, bitv) ~= 0 then
                local nxt = band(adj[base], bit.bnot(out))
                if nxt ~= 0 then
                    out = bor(out, nxt)
                    grew = true
                end
            end
        end
    end
    return out
end

-- The same test with reachable(seat) hoisted out, for callers testing many slots against one position.
local function placeableWith(g, seat, slot, kind, hookWaiver, reach)
    local b = Core.terrainAt(g.terrain)
    if slot < 0 or slot >= b.slotCount then return false end
    if g.rack[seat * 8 + kind + 1] == 0 then return false end
    -- A suppressed troop lies facedown on the rack: it still counts against the 8 but cannot be played.
    if g.frozenKind[seat + 1] == kind then return false end

    if g.specialBases == 1 then
        local admits = b.gate[slot]
        if admits ~= 0 and band(admits, lshift(1, kind)) == 0 then return false end
    end

    local connected = band(reach, lshift(1, slot)) ~= 0

    if slot >= b.baseCount then
        -- Never your own, and Hook's waiver does not reach here: the H.Q. is not a base.
        if b.hqSeat[slot - b.baseCount] == seat then return false end
        return connected
    end

    local holder = Core.occupantSeat(g, slot)
    if holder ~= 255 and holder ~= seat and not covers(kind, Core.occupantTroop(g, slot)) then return false end

    if connected then return true end
    -- Hook is not barred from a base that nullifies effects, its waiver just does not work there. That is why
    -- this sits BELOW the connected check: above it, it would be the strict reading that was ruled against.
    if g.specialBases == 1 and b.special[slot] == NULLIFY then return false end
    return hookWaiver and kind == 4
end
Core.placeableWith = placeableWith

function Core.canPlaceHere(g, seat, slot, kind, hookWaiver)
    return placeableWith(g, seat, slot, kind, hookWaiver, Core.reachable(g, seat))
end

function Core.canDraw(g, seat)
    return Core.rackSize(g, seat) < Core.RACK_LIMIT and Core.reserveRemaining(g, seat) > 0
end

--- Single placements only: a list of { slot, kind, useEffect } (useEffect is only true where the placement
--- stands up because of Hook's waiver). Chains and effect choices are the caller's business.
function Core.legalPlacements(g, seat, max)
    local b = Core.terrainAt(g.terrain)
    local reach = Core.reachable(g, seat)
    local out, n = {}, 0
    max = max or 1000
    for k = 0, 7 do
        if g.rack[seat * 8 + k + 1] ~= 0 then
            for slot = 0, b.slotCount - 1 do
                if n >= max then return out end
                if placeableWith(g, seat, slot, k, true, reach) then
                    n = n + 1
                    out[n] = { slot = slot, kind = k, useEffect = not placeableWith(g, seat, slot, k, false, reach) }
                end
            end
        end
    end
    return out
end

function Core.hasAnyLegalMove(g, seat)
    if Core.canDraw(g, seat) then return true end
    return #Core.legalPlacements(g, seat, 1) > 0
end

--- Range checks and conservation against the shuffle the seed describes (used when loading a save).
function Core.isWellFormed(g)
    if type(g) ~= "table" then return false end
    for _i, f in ipairs({ "seed", "regionsTaken", "terrain", "turn", "phase", "ending", "winner", "specialBases",
        "rngTick", "placementCount" }) do
        if type(g[f]) ~= "number" then return false end
    end
    for _i, f in ipairs({ "reserveTaken", "rack", "discarded", "medals", "frozenKind", "placeSlot", "placeTile" }) do
        if type(g[f]) ~= "table" then return false end
    end
    if g.terrain < 0 or g.terrain >= Core.TERRAIN_COUNT or g.terrain ~= math.floor(g.terrain) then return false end
    local b = Core.terrainAt(g.terrain)
    if g.turn ~= 0 and g.turn ~= 1 then return false end
    if g.phase > 1 or g.phase < 0 then return false end
    if g.ending > 3 or g.ending < 0 then return false end
    if g.winner ~= 255 and g.winner ~= 0 and g.winner ~= 1 then return false end
    if g.specialBases ~= 0 and g.specialBases ~= 1 then return false end
    if g.placementCount < 0 or g.placementCount > Core.MAX_PLACEMENTS then return false end
    if #g.rack ~= 16 or #g.discarded ~= 16 then return false end
    for i = 1, g.placementCount do
        local s, t = g.placeSlot[i], g.placeTile[i]
        if type(s) ~= "number" or type(t) ~= "number" or s < 0 or s >= b.slotCount or rshift(t, 3) > 1 then return false end
    end
    if rshift(g.regionsTaken, b.regionCount) ~= 0 then return false end
    local banked = 0
    for r = 0, b.regionCount - 1 do
        if band(g.regionsTaken, lshift(1, r)) ~= 0 then banked = banked + b.regions[r].medals end
    end
    if g.medals[1] + g.medals[2] ~= banked then return false end
    for seat = 0, 1 do
        if g.reserveTaken[seat + 1] > Core.RESERVE_SIZE or g.reserveTaken[seat + 1] < 0 then return false end
        if Core.rackSize(g, seat) > Core.RACK_LIMIT then return false end
        local fz = g.frozenKind[seat + 1]
        if fz ~= 255 and (fz >= 8 or Core.rackCount(g, seat, fz) == 0) then return false end
        local drawn, held = {}, {}
        for k = 0, 7 do drawn[k], held[k] = 0, 0 end
        for i = 0, g.reserveTaken[seat + 1] - 1 do
            local k = Core.reserveAt(g, seat, Core.SET_ASIDE + i)
            drawn[k] = drawn[k] + 1
        end
        for k = 0, 7 do held[k] = Core.rackCount(g, seat, k) + Core.discardCount(g, seat, k) end
        for i = 1, g.placementCount do
            if rshift(g.placeTile[i], 3) == seat then
                local k = band(g.placeTile[i], 7)
                held[k] = held[k] + 1
            end
        end
        for k = 0, 7 do
            if held[k] ~= drawn[k] then return false end
            if Core.rackCount(g, seat, k) + Core.discardCount(g, seat, k) > 3 then return false end
        end
    end
    return true
end

-- Moves ----------------------------------------------------------------------

function Core.newStep(slot, kind, useEffect, target)
    return { slot = slot, kind = kind, useEffect = useEffect or false, target = target, useBase = false }
end

function Core.drawMove() return { kind = "draw", steps = {} } end

function Core.placeMove(slot, kind, useEffect, target)
    return { kind = "place", steps = { Core.newStep(slot, kind, useEffect, target) } }
end

--- Appends a Cap'n's extra placement. Only legal when the previous step is a Cap'n that used its effect.
function Core.chain(move, slot, kind, useEffect, target)
    if #move.steps < Core.MAX_CHAIN then move.steps[#move.steps + 1] = Core.newStep(slot, kind, useEffect, target) end
    return move
end

-- Applying a move --------------------------------------------------------------

local function other(seat) return 1 - seat end

local function hasEffect(kind) return kind ~= 0 and kind ~= 7 end

local function firesAfterPlacement(s) return s ~= 0 and s ~= GATE and s ~= NULLIFY end

local function drawTroops(g, seat, wanted)
    local space = Core.RACK_LIMIT - Core.rackSize(g, seat)
    local n = wanted < space and wanted or space
    local rem = Core.reserveRemaining(g, seat)
    if n > rem then n = rem end
    for _i = 1, n do
        local drawn = Core.reserveAt(g, seat, Core.SET_ASIDE + g.reserveTaken[seat + 1])
        g.reserveTaken[seat + 1] = g.reserveTaken[seat + 1] + 1
        local at = seat * 8 + drawn + 1
        g.rack[at] = g.rack[at] + 1
    end
end

-- Pops the visible troop off a base. Returns seat, kind or nil.
local function popVisible(g, base)
    local ps, pt = g.placeSlot, g.placeTile
    for i = g.placementCount, 1, -1 do
        if ps[i] == base then
            local seat, kind = rshift(pt[i], 3), band(pt[i], 7)
            table.remove(ps, i)
            table.remove(pt, i)
            g.placementCount = g.placementCount - 1
            return seat, kind
        end
    end
    return nil
end

local function endGame(g, winnerSeat, why)
    g.phase = 1
    g.winner = winnerSeat
    g.ending = why
end

-- Regions fall the instant their last base is held, for either seat, after any change to the board.
local function settleRegions(g)
    local b = Core.terrainAt(g.terrain)
    for seat = 0, 1 do
        local mine = Core.occupiedBy(g, seat)
        for r = 0, b.regionCount - 1 do
            local bitv = lshift(1, r)
            if band(g.regionsTaken, bitv) == 0 then
                local need = b.regions[r].bases
                if band(mine, need) == need then
                    g.regionsTaken = bor(g.regionsTaken, bitv)
                    g.medals[seat + 1] = g.medals[seat + 1] + b.regions[r].medals
                    if g.medals[seat + 1] >= b.medalsObjective and g.phase == 0 then
                        endGame(g, seat, Core.END_MEDALS)
                    end
                end
            end
        end
    end
end

-- Picks a troop from a rack at random, the way "point at one without looking" picks one. 8 when empty.
local function blindPick(g, seat, salt)
    local held = Core.rackSize(g, seat)
    if held == 0 then return 8 end
    local pick = mix32(bxor(bxor(tobit(g.seed), salt), lshift(g.rngTick, 16))) % held
    g.rngTick = band(g.rngTick + 1, 255)
    for k = 0, 7 do
        local c = g.rack[seat * 8 + k + 1]
        if pick < c then return k end
        pick = pick - c
    end
    return 8
end

-- The special base under a placement, applied after every troop effect of the turn.
local function applyBaseEffect(g, seat, s, placed)
    local b = Core.terrainAt(g.terrain)
    local what = Core.specialAt(b, placed)
    local foe = other(seat)

    if what == 0 or what == GATE or what == NULLIFY then
        return false
    elseif what == DRAW then
        if Core.rackSize(g, seat) >= Core.RACK_LIMIT then return false end
        if Core.reserveRemaining(g, seat) == 0 then return false end
        drawTroops(g, seat, 1)
        return true
    elseif what == EXHUME then
        if Core.rackSize(g, seat) >= Core.RACK_LIMIT then return false end
        local k = s.baseKind
        if k == nil or k >= 8 then return false end
        if Core.discardCount(g, seat, k) == 0 then return false end
        g.discarded[seat * 8 + k + 1] = g.discarded[seat * 8 + k + 1] - 1
        g.rack[seat * 8 + k + 1] = g.rack[seat * 8 + k + 1] + 1
        return true
    elseif what == RECALL then
        if Core.rackSize(g, seat) >= Core.RACK_LIMIT then return false end
        local from = s.baseFrom
        if from == nil or from >= b.baseCount then return false end
        if from == placed then return false end -- "one of your OTHER troops"
        if Core.occupantSeat(g, from) ~= seat then return false end
        local _who, kind = popVisible(g, from)
        if kind == nil then return false end
        g.rack[seat * 8 + kind + 1] = g.rack[seat * 8 + kind + 1] + 1
        settleRegions(g)
        return true
    elseif what == SHOVE then
        -- An adjacent enemy troop, moved to a base beside where it stood, ignoring the placement rules.
        local from, to = s.baseFrom, s.baseTo
        if from == nil or to == nil or from >= b.baseCount or to >= b.baseCount then return false end
        if band(b.adj[placed], lshift(1, from)) == 0 then return false end
        if band(b.adj[from], lshift(1, to)) == 0 then return false end
        if Core.occupantSeat(g, from) ~= foe then return false end
        local who, kind = popVisible(g, from)
        if kind == nil then return false end
        g.placementCount = g.placementCount + 1
        g.placeSlot[g.placementCount] = to
        g.placeTile[g.placementCount] = who * 8 + kind
        settleRegions(g)
        return true
    elseif what == SUPPRESS then
        local picked = blindPick(g, foe, 0xB1F1E1D0)
        if picked >= 8 then return false end
        g.frozenKind[foe + 1] = picked
        return true
    end
    return false
end

local function applyStep(g, seat, s, chainContinues)
    local b = Core.terrainAt(g.terrain)
    local kind = s.kind
    if kind == nil or kind >= 8 or kind < 0 then return false end
    local slot = s.slot
    if slot == nil then return false end
    local useEffect = s.useEffect or false

    -- Troop effects do not happen on a Station Metal-X base, so claiming one there is not a legal move.
    if g.specialBases == 1 and Core.specialAt(b, slot) == NULLIFY and useEffect then return false end
    -- And the base flag has to name a base that actually has something to fire.
    if s.useBase and not (g.specialBases == 1 and firesAfterPlacement(Core.specialAt(b, slot))) then return false end

    -- A Cap'n's effect *is* the extra placement, so the flag and the presence of a following step must agree.
    if chainContinues and not (kind == 2 and useEffect) then return false end
    if not chainContinues and kind == 2 and useEffect then return false end
    if useEffect and not hasEffect(kind) then return false end

    local waiver = useEffect and kind == 4
    if not Core.canPlaceHere(g, seat, slot, kind, waiver) then return false end

    g.rack[seat * 8 + kind + 1] = g.rack[seat * 8 + kind + 1] - 1
    g.placementCount = g.placementCount + 1
    g.placeSlot[g.placementCount] = slot
    g.placeTile[g.placementCount] = seat * 8 + kind

    if slot >= b.baseCount then -- an H.Q.
        endGame(g, seat, Core.END_HQ)
        return true
    end

    settleRegions(g)
    if g.phase ~= 0 then return true end
    if not useEffect then return true end

    if kind == 1 then
        drawTroops(g, seat, 2)
    elseif kind == 6 then
        drawTroops(g, seat, 1)
    elseif kind == 3 then
        -- One section of path, and only a visible enemy troop.
        local target = s.target
        if target == nil or target >= b.baseCount then return false end
        if band(b.adj[slot], lshift(1, target)) == 0 then return false end
        if Core.occupantSeat(g, target) ~= other(seat) then return false end
        local vseat, vkind = popVisible(g, target)
        if vkind == nil then return false end
        g.discarded[vseat * 8 + vkind + 1] = g.discarded[vseat * 8 + vkind + 1] + 1
        settleRegions(g)
    elseif kind == 5 then
        local foe = other(seat)
        local picked = blindPick(g, foe, 0xB5000000)
        if picked < 8 then
            g.rack[foe * 8 + picked + 1] = g.rack[foe * 8 + picked + 1] - 1
            g.discarded[foe * 8 + picked + 1] = g.discarded[foe * 8 + picked + 1] + 1
            -- A suppressed troop shot off the rack cannot stay suppressed.
            if g.frozenKind[foe + 1] == picked and g.rack[foe * 8 + picked + 1] == 0 then
                g.frozenKind[foe + 1] = 255
            end
        end
    end
    -- Hook (the waiver was spent on the placement), Cap'n (the extra placement is the next step), Kwak and Roxy:
    -- nothing more to apply.
    return true
end

--- Applies `move` to `g` in place. On failure `g` is left in an undefined state: only use it on a scratch copy
--- (Core.apply does that for you).
local function tryApply(g, move)
    if g.phase ~= 0 then return false end
    local seat = g.turn

    if move.kind == "draw" then
        if #move.steps ~= 0 then return false end
        if not Core.canDraw(g, seat) then return false end
        drawTroops(g, seat, 2)
    else
        local steps = move.steps
        local count = #steps
        if count < 1 or count > Core.MAX_CHAIN then return false end
        for i = 1, count do
            if not applyStep(g, seat, steps[i], i < count) then return false end
            -- A win mid-chain ends the game there: the rest of the Cap'n's chain never happens.
            if g.phase ~= 0 then return true end
        end
        -- "First apply all the effects of Troops you just placed, then apply any special base effects."
        for i = 1, count do
            local s = steps[i]
            if s.useBase then
                if not applyBaseEffect(g, seat, s, s.slot) then return false end
                if g.phase ~= 0 then return true end
            end
        end
    end

    -- The suppressed troop goes back on the rack at the end of the turn it sat out.
    g.frozenKind[seat + 1] = 255

    g.turn = other(seat)
    if not Core.hasAnyLegalMove(g, g.turn) then
        local stuck = g.turn
        local foe = other(stuck)
        -- Most medals, and a tie goes against whoever could not act.
        local winnerSeat = g.medals[stuck + 1] > g.medals[foe + 1] and stuck or foe
        endGame(g, winnerSeat, Core.END_STUCK)
    end
    return true
end
Core.tryApply = tryApply

function Core.isLegal(g, move)
    return tryApply(Core.clone(g), move)
end

--- Applies a legal move and passes the turn. Returns false and changes nothing if it is not legal.
function Core.apply(g, move)
    local trial = Core.clone(g)
    if not tryApply(trial, move) then return false end
    for k, v in pairs(trial) do g[k] = v end
    return true
end

return Core
