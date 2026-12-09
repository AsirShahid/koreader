--[[--
Murdle: the puzzle and nothing else (port of MurdleCore.cpp). Pure Lua, no KOReader modules.

THE GAME. Every suspect has a weapon and a place (and, on the top tiers, a motive), one each, nobody
shares. One suspect is the murderer. You solve the whole assignment from a list of clues; the last clue
names the crime scene, which pins the murderer.

THE ONE PREDICATE. Every clue is: "the row selected by the anchor has, in category targetCat, a value
drawn from targetMask". A single set bit is a positive, a single clear bit a negative, an attribute clue
is the set of suspects with that attribute. The murder clue anchors on "whichever row the murderer is in".

All category, item and row indices are 0-based exactly as in the C++, and the random generator is the same
xorshift32, so the same seed builds the same case here and on the X4 (checked against the C++ in the tests).

Clue = { anchor = 0 (Item) | 1 (Murderer), anchorCat, anchorItem, targetCat, targetMask,
         speaker (suspect item or 255), voice, attr (tag or 255) }
Puzzle = { shape = { cats, items }, seed, tier, assign[cat][row], cast[cat][item], murderRow, clues = {...} (1-based),
           rounds }
]]

local bit = require("bit")
local Cast = require("shelf/items/murdle/cast")
local Rng = require("shelf/items/murdle/rng")

local band, bor, bnot, lshift = bit.band, bit.bor, bit.bnot, bit.lshift
local TWO32 = 4294967296

local Core = {
    Rng = Rng,
    Cast = Cast,
    SUSPECT = 0, WEAPON = 1, LOCATION = 2, MOTIVE = 3,
    ELEMENTARY = 0, NOSY = 1, HARD_BOILED = 2, IMPOSSIBLE = 3,
    TIER_COUNT = 4,
    MAX_CLUES = 24,
    ANCHOR_ITEM = 0, ANCHOR_MURDERER = 1,
    NOBODY = 255, NO_ATTR = 255,
    UNKNOWN = 0, NO = 1, YES = 2,
    UNFAIR = -1, CONTRADICTION = -2,
    NO_BLOCKER = 255,
}

local SUSPECT, WEAPON, LOCATION, MOTIVE = 0, 1, 2, 3
local NOBODY, NO_ATTR = 255, 255
local UNKNOWN, NO, YES = 0, 1, 2
local UNFAIR, CONTRADICTION = -1, -2
local MAX_CLUES, MAX_POOL, ATTEMPTS, MAX_ROUNDS = 24, 768, 64, 128

local BIT = {}
for i = 0, 7 do BIT[i] = lshift(1, i) end

local function popcount(mask)
    local n = 0
    for i = 0, 7 do
        if band(mask, BIT[i]) ~= 0 then n = n + 1 end
    end
    return n
end
Core.popcount = popcount

local function fullMask(items) return lshift(1, items) - 1 end

---------------------------------------------------------------------------------------------------
-- Tiers and shapes

local SHAPES = {
    [0] = { cats = 3, items = 3 },
    [1] = { cats = 3, items = 4 },
    [2] = { cats = 4, items = 4 },
    [3] = { cats = 4, items = 4 },
}

--- { cats, items } for a tier (a fresh table).
function Core.shapeOf(tier)
    local s = SHAPES[tier] or SHAPES[0]
    return { cats = s.cats, items = s.items }
end

local function factorial(n)
    local f = 1
    for i = 2, n do f = f * i end
    return f
end

--- Assignments times murderer choices for a shape.
function Core.candidateCount(shape)
    local n = shape.items
    local perms = factorial(shape.items)
    for _c = 1, shape.cats - 1 do n = n * perms end
    return n
end

---------------------------------------------------------------------------------------------------
-- The predicate

local function rowIn(assign, cat, item, items)
    local a = assign[cat]
    for r = 0, items - 1 do
        if a[r] == item then return r end
    end
    return 0
end

local function holds(clue, assign, items, murderRow)
    local row = clue.anchor == 1 and murderRow or rowIn(assign, clue.anchorCat, clue.anchorItem, items)
    local satisfied = band(clue.targetMask, BIT[assign[clue.targetCat][row]]) ~= 0
    if clue.speaker == NOBODY then return satisfied end
    -- Spoken: true from everyone but the murderer, false from the murderer.
    local truthful = rowIn(assign, SUSPECT, clue.speaker, items) ~= murderRow
    return satisfied == truthful
end

--- True when the clue holds against this puzzle's solution and murderer.
function Core.clueHolds(clue, puzzle)
    return holds(clue, puzzle.assign, puzzle.shape.items, puzzle.murderRow)
end

--- The row (suspect) that holds item `item` of category `cat`.
function Core.rowOf(puzzle, cat, item)
    return rowIn(puzzle.assign, cat, item, puzzle.shape.items)
end

function Core.newClue(fields)
    local c = { anchor = 0, anchorCat = 0, anchorItem = 0, targetCat = 0, targetMask = 0,
        speaker = NOBODY, voice = 0, attr = NO_ATTR }
    for k, v in pairs(fields or {}) do c[k] = v end
    return c
end

local function copyClue(c)
    return { anchor = c.anchor, anchorCat = c.anchorCat, anchorItem = c.anchorItem, targetCat = c.targetCat,
        targetMask = c.targetMask, speaker = c.speaker, voice = c.voice, attr = c.attr }
end

local function copyTable2(t, cats, items)
    local out = {}
    for c = 0, 3 do
        out[c] = {}
        for i = 0, 3 do out[c][i] = (t[c] and t[c][i]) or 0 end
    end
    return out
end

function Core.copyPuzzle(p)
    local out = {
        shape = { cats = p.shape.cats, items = p.shape.items }, seed = p.seed, tier = p.tier,
        assign = copyTable2(p.assign), cast = copyTable2(p.cast), murderRow = p.murderRow,
        rounds = p.rounds, clues = {},
    }
    for i, c in ipairs(p.clues) do out.clues[i] = copyClue(c) end
    return out
end

--- FNV-1a over everything a player could see; detects a changed generator behind a saved case.
function Core.fingerprint(p)
    local h = 2166136261
    local function feed(b) h = Rng.mul32(bit.bxor(h, b) % TWO32, 16777619) end
    feed(p.tier)
    feed(p.shape.cats)
    feed(p.shape.items)
    feed(p.murderRow)
    feed(#p.clues)
    for c = 0, p.shape.cats - 1 do
        for i = 0, p.shape.items - 1 do
            feed(p.assign[c][i])
            feed(p.cast[c][i])
        end
    end
    for _i, clue in ipairs(p.clues) do
        feed(clue.anchor)
        feed(clue.anchorCat)
        feed(clue.anchorItem)
        feed(clue.targetCat)
        feed(clue.targetMask)
        feed(clue.speaker)
        feed(clue.voice)
        feed(clue.attr)
    end
    return h
end

---------------------------------------------------------------------------------------------------
-- The solver's grid: flat cells, [block][item of lower category][item of higher category].

local BLK = {}
do
    local n = 0
    for a = 0, 2 do
        for b = a + 1, 3 do
            BLK[a * 4 + b] = n * 16
            n = n + 1
        end
    end
end
Core.MAX_BLOCKS = 6

-- IDX[((a * 4 + ia) * 4 + b) * 4 + ib]: the flat cell of (a, ia) x (b, ib) in either order (a ~= b).
local IDX = {}
for a = 0, 3 do
    for b = 0, 3 do
        if a ~= b then
            for ia = 0, 3 do
                for ib = 0, 3 do
                    IDX[((a * 4 + ia) * 4 + b) * 4 + ib] = a < b and (BLK[a * 4 + b] + ia * 4 + ib + 1)
                        or (BLK[b * 4 + a] + ib * 4 + ia + 1)
                end
            end
        end
    end
end

local function cellIndex(a, ia, b, ib)
    return IDX[((a * 4 + ia) * 4 + b) * 4 + ib]
end

local Grid = {}
Grid.__index = Grid
Core.Grid = Grid

function Grid.new(shape)
    local g = setmetatable({ shape = shape, c = {} }, Grid)
    for i = 1, 96 do g.c[i] = 0 end
    return g
end

function Grid:reset(shape)
    self.shape = shape
    local c = self.c
    for i = 1, 96 do c[i] = 0 end
end

function Grid:copy()
    local g = setmetatable({ shape = self.shape, c = {} }, Grid)
    local c, s = g.c, self.c
    for i = 1, 96 do c[i] = s[i] end
    return g
end

function Grid:assign(other)
    self.shape = other.shape
    local c, s = self.c, other.c
    for i = 1, 96 do c[i] = s[i] end
end

function Grid:get(a, ia, b, ib) return self.c[cellIndex(a, ia, b, ib)] end

-- -1 contradiction, 0 already held, 1 changed.
local function put(g, a, ia, b, ib, mark)
    local c = g.c
    local idx = cellIndex(a, ia, b, ib)
    local cell = c[idx]
    if cell == mark then return 0 end
    if cell ~= UNKNOWN then return -1 end
    c[idx] = mark
    return 1
end

function Grid:set(a, ia, b, ib, mark) return put(self, a, ia, b, ib, mark) >= 0 end
function Grid:clear(a, ia, b, ib) self.c[cellIndex(a, ia, b, ib)] = UNKNOWN end

function Grid:cells()
    local s = self.shape
    return s.cats * (s.cats - 1) / 2 * s.items * s.items
end

function Grid:complete()
    local s = self.shape
    for a = 0, s.cats - 1 do
        for b = a + 1, s.cats - 1 do
            for ia = 0, s.items - 1 do
                for ib = 0, s.items - 1 do
                    if self.c[cellIndex(a, ia, b, ib)] == UNKNOWN then return false end
                end
            end
        end
    end
    return true
end

function Grid:decided()
    local s = self.shape
    local n = 0
    for a = 0, s.cats - 1 do
        for b = a + 1, s.cats - 1 do
            for ia = 0, s.items - 1 do
                for ib = 0, s.items - 1 do
                    if self.c[cellIndex(a, ia, b, ib)] ~= UNKNOWN then n = n + 1 end
                end
            end
        end
    end
    return n
end

---------------------------------------------------------------------------------------------------
-- The player's marks: what they entered, and nothing else. Consequences are derived on the way to the
-- screen (shown / derived), so there is no second copy that can fall out of step.

local Marks = {}
Marks.__index = Marks
Core.Marks = Marks

function Marks.new(shape)
    local m = setmetatable({ shape = shape, e = {} }, Marks)
    for i = 1, 96 do m.e[i] = 0 end
    return m
end

function Marks:reset(shape)
    self.shape = shape
    for i = 1, 96 do self.e[i] = 0 end
end

function Marks:copy()
    local m = Marks.new(self.shape)
    for i = 1, 96 do m.e[i] = self.e[i] end
    return m
end

--- What the player entered here (0 blank, 1 crossed, 2 ticked), ignoring anything implied.
function Marks:entered(a, ia, b, ib) return self.e[cellIndex(a, ia, b, ib)] end

--- Writes an assertion directly (restoring a save). No cycling.
function Marks:enter(a, ia, b, ib, mark) self.e[cellIndex(a, ia, b, ib)] = mark end

--- What the board shows: their own mark, or the cross implied by one of their ticks, or blank.
function Marks:shown(a, ia, b, ib)
    local mine = self:entered(a, ia, b, ib)
    if mine ~= UNKNOWN then return mine end
    for i = 0, self.shape.items - 1 do
        if i ~= ib and self:entered(a, ia, b, i) == YES then return NO end
        if i ~= ia and self:entered(a, i, b, ib) == YES then return NO end
    end
    return UNKNOWN
end

--- True when the shown mark was worked out from the player's ticks rather than entered by them.
function Marks:derived(a, ia, b, ib)
    return self:entered(a, ia, b, ib) == UNKNOWN and self:shown(a, ia, b, ib) ~= UNKNOWN
end

--- The only move the player has. Cycles what they SEE: blank, crossed, ticked, blank. It writes the tapped
-- cell and no other. A tick is refused while another tick stands in its row or column of the block.
-- Returns { changed, sameRow, sameCol, blocked } (sameRow / sameCol are 0-based items or 255).
function Marks:tap(a, ia, b, ib)
    local out = { changed = false, sameRow = NOBODY, sameCol = NOBODY, blocked = false }
    local shown = self:shown(a, ia, b, ib)
    if shown == UNKNOWN then
        self:enter(a, ia, b, ib, NO)
        out.changed = true
    elseif shown == NO then
        for i = 0, self.shape.items - 1 do
            if i ~= ib and self:entered(a, ia, b, i) == YES then out.sameRow = i end
            if i ~= ia and self:entered(a, i, b, ib) == YES then out.sameCol = i end
        end
        if out.sameRow ~= NOBODY or out.sameCol ~= NOBODY then
            out.blocked = true
            return out
        end
        self:enter(a, ia, b, ib, YES)
        out.changed = true
    else
        -- Back to blank, or back to crossed if another tick still rules this cell out.
        self:enter(a, ia, b, ib, UNKNOWN)
        out.changed = true
    end
    return out
end

function Marks:cells()
    local s = self.shape
    return s.cats * (s.cats - 1) / 2 * s.items * s.items
end

function Marks:decided()
    local s = self.shape
    local n = 0
    for a = 0, s.cats - 1 do
        for b = a + 1, s.cats - 1 do
            for ia = 0, s.items - 1 do
                for ib = 0, s.items - 1 do
                    if self:shown(a, ia, b, ib) ~= UNKNOWN then n = n + 1 end
                end
            end
        end
    end
    return n
end

function Marks:complete()
    return self:decided() == self:cells()
end

--- Flat list of entered marks (1-based, one per cell in block order) and the inverse, for saving.
function Marks:pack()
    local out = {}
    for i = 1, 96 do out[i] = self.e[i] end
    return out
end

function Marks:unpack(list)
    for i = 1, 96 do
        local v = list and list[i] or 0
        self.e[i] = (v == 1 or v == 2) and v or 0
    end
end

---------------------------------------------------------------------------------------------------
-- Propagation: apply constraints, block uniqueness and cross-block transitivity to a fixpoint.

-- watch = { item, cat, round } records the round in which place (watch.cat, watch.item) got an owner.
local function propagate(grid, cons, conCount, shape, watch)
    local items, cats = shape.items, shape.cats
    local g = grid.c
    local rounds = 0
    local changed = true
    while changed do
        changed = false
        rounds = rounds + 1
        if rounds > MAX_ROUNDS then return CONTRADICTION end

        -- 1. The clues, as eliminations.
        for k = 1, conCount do
            local con = cons[k]
            local mask, ca, ci, tc = con.mask, con.cat, con.item, con.targetCat
            for t = 0, items - 1 do
                if band(mask, BIT[t]) == 0 then
                    if g[cellIndex(ca, ci, tc, t)] ~= NO then
                        if put(grid, ca, ci, tc, t, NO) < 0 then return CONTRADICTION end
                        changed = true
                    end
                end
            end
        end

        -- 2. Within each block: a lone survivor in a row or column is a Yes; a Yes crosses out the rest.
        for a = 0, cats - 1 do
            for b = a + 1, cats - 1 do
                for ia = 0, items - 1 do
                    local open, lastOpen, yes = 0, -1, -1
                    for ib = 0, items - 1 do
                        local m = g[cellIndex(a, ia, b, ib)]
                        if m == YES then yes = ib end
                        if m ~= NO then
                            open = open + 1
                            lastOpen = ib
                        end
                    end
                    if open == 0 then return CONTRADICTION end
                    local settled = yes >= 0 and yes or (open == 1 and lastOpen or -1)
                    if settled >= 0 then
                        for ib = 0, items - 1 do
                            local want = ib == settled and YES or NO
                            if g[cellIndex(a, ia, b, ib)] ~= want then
                                if put(grid, a, ia, b, ib, want) < 0 then return CONTRADICTION end
                                changed = true
                            end
                        end
                    end
                end
                for ib = 0, items - 1 do
                    local open, lastOpen, yes = 0, -1, -1
                    for ia = 0, items - 1 do
                        local m = g[cellIndex(a, ia, b, ib)]
                        if m == YES then yes = ia end
                        if m ~= NO then
                            open = open + 1
                            lastOpen = ia
                        end
                    end
                    if open == 0 then return CONTRADICTION end
                    local settled = yes >= 0 and yes or (open == 1 and lastOpen or -1)
                    if settled >= 0 then
                        for ia = 0, items - 1 do
                            local want = ia == settled and YES or NO
                            if g[cellIndex(a, ia, b, ib)] ~= want then
                                if put(grid, a, ia, b, ib, want) < 0 then return CONTRADICTION end
                                changed = true
                            end
                        end
                    end
                end
            end
        end

        -- 3. Across blocks: two items known to be the same person agree about everybody else.
        for a = 0, cats - 1 do
            for b = 0, cats - 1 do
                if a ~= b then
                    for ia = 0, items - 1 do
                        for ib = 0, items - 1 do
                            if g[cellIndex(a, ia, b, ib)] == YES then
                                for c = 0, cats - 1 do
                                    if c ~= a and c ~= b then
                                        for ic = 0, items - 1 do
                                            local ma = g[cellIndex(a, ia, c, ic)]
                                            local mb = g[cellIndex(b, ib, c, ic)]
                                            if ma ~= mb then
                                                if ma ~= UNKNOWN and mb ~= UNKNOWN then return CONTRADICTION end
                                                if ma == UNKNOWN then
                                                    if put(grid, a, ia, c, ic, mb) < 0 then return CONTRADICTION end
                                                else
                                                    if put(grid, b, ib, c, ic, ma) < 0 then return CONTRADICTION end
                                                end
                                                changed = true
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end

        if watch and watch.item >= 0 and watch.round < 0 then
            for su = 0, items - 1 do
                if g[cellIndex(watch.cat, watch.item, SUSPECT, su)] == YES then watch.round = rounds end
            end
        end
    end
    return rounds
end

local function resolve(clue, items, hypothesis, negate)
    local con = {}
    if clue.anchor == 1 then
        con.cat = SUSPECT
        con.item = hypothesis
    else
        con.cat = clue.anchorCat
        con.item = clue.anchorItem
    end
    con.targetCat = clue.targetCat
    con.mask = negate and band(fullMask(items), bnot(clue.targetMask)) or clue.targetMask
    return con
end

-- Does this filled grid say what the puzzle's own solution says, cell for cell?
local function solves(p, grid)
    local cats, items = p.shape.cats, p.shape.items
    for a = 0, cats - 1 do
        for b = a + 1, cats - 1 do
            for r = 0, items - 1 do
                local ia, ib = p.assign[a][r], p.assign[b][r]
                if grid:get(a, ia, b, ib) ~= YES then return false end
                for other = 0, items - 1 do
                    if other ~= ib and grid:get(a, ia, b, other) ~= NO then return false end
                end
            end
        end
    end
    return true
end

--[[--
The reference solver and fairness gate: only what a person can do with a pencil (clues as eliminations, lone
survivors become ticks, transitivity across blocks, and for statements one level of "suppose it was him").
`grid` is reset and filled in place. Returns rounds (>= 0), UNFAIR (-1) or CONTRADICTION (-2), and the round
in which the crime scene got an owner (or -1) when `wantReveal` is set.
]]
function Core.deduce(p, grid, wantReveal)
    local shape = p.shape
    local items = shape.items
    grid:reset(shape)

    local scene, sceneCat = -1, LOCATION
    for _i, clue in ipairs(p.clues) do
        if clue.anchor == 1 then
            sceneCat = clue.targetCat
            for b = 0, items - 1 do
                if band(clue.targetMask, BIT[b]) ~= 0 then scene = b end
            end
        end
    end

    local anySpoken = false
    for _i, clue in ipairs(p.clues) do
        if clue.speaker ~= NOBODY then anySpoken = true end
    end

    local cons, conCount = {}, 0
    for _i, clue in ipairs(p.clues) do
        if clue.anchor ~= 1 and clue.speaker == NOBODY then
            conCount = conCount + 1
            cons[conCount] = resolve(clue, items, 0, false)
        end
    end

    local watch = wantReveal and { item = scene, cat = sceneCat, round = -1 } or nil
    local rounds = propagate(grid, cons, conCount, shape, watch)
    local reveal = watch and watch.round or -1
    if rounds == CONTRADICTION then return CONTRADICTION, reveal end

    if not anySpoken then
        if grid:complete() and solves(p, grid) then return rounds, reveal end
        return UNFAIR, reveal
    end

    -- Phase two: one level of case split on who the murderer is. Bounded, never nested.
    local keeper
    local aliveCount, aliveRounds = 0, 0
    for m = 0, items - 1 do
        local trial = grid:copy()
        cons, conCount = {}, 0
        for _i, clue in ipairs(p.clues) do
            if clue.speaker ~= NOBODY then
                conCount = conCount + 1
                cons[conCount] = resolve(clue, items, m, clue.speaker == m)
            elseif clue.anchor == 1 then
                conCount = conCount + 1
                cons[conCount] = resolve(clue, items, m, false)
            end
        end
        local r = propagate(trial, cons, conCount, shape, nil)
        if r ~= CONTRADICTION then
            if not trial:complete() then return UNFAIR, reveal end
            if m == p.murderRow and not solves(p, trial) then return UNFAIR, reveal end
            aliveCount = aliveCount + 1
            if aliveCount > 1 then return UNFAIR, reveal end
            aliveRounds = rounds + r
            keeper = trial
        end
    end
    if aliveCount ~= 1 then return UNFAIR, reveal end
    grid:assign(keeper)
    return aliveRounds + 1, reveal
end

---------------------------------------------------------------------------------------------------
-- Counting (the oracle the tests use: it shares no code with the generator's pencil solver)

local function allPerms(items)
    local perms = {}
    local cur = {}
    local used = {}
    local function rec(k)
        if k == items then
            local p = {}
            for i = 0, items - 1 do p[i] = cur[i] end
            perms[#perms + 1] = p
            return
        end
        for v = 0, items - 1 do
            if not used[v] then
                used[v] = true
                cur[k] = v
                rec(k + 1)
                used[v] = nil
            end
        end
    end
    rec(0)
    return perms
end

--- Counts assignments consistent with the clues (exhaustive), stopping at `limit`.
function Core.countSolutions(p, limit)
    local cats, items = p.shape.cats, p.shape.items
    local perms = allPerms(items)
    local invs = {}
    for k, perm in ipairs(perms) do
        local inv = {}
        for r = 0, items - 1 do inv[perm[r]] = r end
        invs[k] = inv
    end
    local ident = {}
    for r = 0, items - 1 do ident[r] = r end

    local clues = p.clues
    local nClues = #clues
    local assign, inv = { [0] = ident }, { [0] = ident }
    local digit = {}
    for d = 0, cats - 2 do digit[d] = 1 end
    local found = 0
    local permCount = #perms

    while true do
        for d = 0, cats - 2 do
            assign[d + 1] = perms[digit[d]]
            inv[d + 1] = invs[digit[d]]
        end
        for m = 0, items - 1 do
            local ok = true
            for i = 1, nClues do
                local clue = clues[i]
                local row = clue.anchor == 1 and m or inv[clue.anchorCat][clue.anchorItem]
                local satisfied = band(clue.targetMask, BIT[assign[clue.targetCat][row]]) ~= 0
                if clue.speaker ~= NOBODY then
                    satisfied = satisfied == (inv[SUSPECT][clue.speaker] ~= m)
                end
                if not satisfied then ok = false break end
            end
            if ok then
                found = found + 1
                if found >= limit then return found end
            end
        end
        local d = 0
        while d + 1 < cats do
            digit[d] = digit[d] + 1
            if digit[d] <= permCount then break end
            digit[d] = 1
            d = d + 1
        end
        if d + 1 >= cats then break end
    end
    return found
end

---------------------------------------------------------------------------------------------------
-- Generation

-- Every clue true under the solution and permitted by the tier. (sceneCat, sceneItem) name the crime scene:
-- nothing may narrow who stood there to fewer than items - 1 candidates.
local function buildPool(p, attrs, tier, sceneCat, sceneItem)
    local cats, items = p.shape.cats, p.shape.items
    local full = fullMask(items)
    local sceneFloor = items - 1
    local allowBarePositive = tier == Core.ELEMENTARY
    local allowPair = tier == Core.HARD_BOILED or tier == Core.IMPOSSIBLE
    local allowAttribute = true
    local sceneBit = BIT[sceneItem]

    local pool = {}
    local function add(clue)
        if #pool >= MAX_POOL then return end
        pool[#pool + 1] = copyClue(clue)
    end

    for a = 0, cats - 1 do
        for x = 0, items - 1 do
            local row = Core.rowOf(p, a, x)
            for t = 0, cats - 1 do
                if t ~= a then
                    local trueItem = p.assign[t][row]
                    local clue = Core.newClue{ anchor = 0, anchorCat = a, anchorItem = x, targetCat = t,
                        speaker = NOBODY, attr = NO_ATTR }
                    local fromScene = a == sceneCat and x == sceneItem and t == SUSPECT
                    local atScene = a == SUSPECT and t == sceneCat
                    local function narrows(mask, held)
                        if fromScene then return held < sceneFloor end
                        if atScene and band(mask, sceneBit) ~= 0 then return held < sceneFloor end
                        return false
                    end

                    local bridge = a ~= SUSPECT and t ~= SUSPECT
                    if allowBarePositive or bridge then
                        local mask = BIT[trueItem]
                        if not narrows(mask, 1) then
                            clue.targetMask = mask
                            add(clue)
                        end
                    end
                    for y = 0, items - 1 do
                        if y ~= trueItem then
                            clue.targetMask = band(full, bnot(BIT[y]))
                            add(clue)
                        end
                    end
                    if allowPair then
                        for y = 0, items - 1 do
                            if y ~= trueItem then
                                local mask = bor(BIT[trueItem], BIT[y])
                                if not narrows(mask, 2) then
                                    clue.targetMask = mask
                                    add(clue)
                                end
                            end
                        end
                    end
                    if allowAttribute and t == SUSPECT and a ~= SUSPECT then
                        for i = 1, attrs.count do
                            local mask = band(attrs.mask[i], full)
                            if mask ~= 0 and mask ~= full and band(mask, BIT[trueItem]) ~= 0 then
                                local held = popcount(mask)
                                if (allowBarePositive or held >= 2) and not narrows(mask, held) then
                                    clue.targetMask = mask
                                    clue.attr = attrs.tag[i]
                                    add(clue)
                                end
                            end
                        end
                        clue.attr = NO_ATTR
                    end
                end
            end
        end
    end
    return pool
end

local function shufflePool(pool, rng)
    for i = #pool - 1, 1, -1 do
        local j = rng:below(i + 1)
        pool[i + 1], pool[j + 1] = pool[j + 1], pool[i + 1]
    end
end

-- Move a few attribute clues to the head of the pool, at most one per distinct attribute.
local function promoteAttributes(pool, want)
    local seen = {}
    local front = 0
    local n = #pool
    local i = 0
    while i < n and front < want do
        local attr = pool[i + 1].attr
        if attr ~= NO_ATTR and not seen[attr] then
            seen[attr] = true
            local promoted = pool[i + 1]
            for j = i, front + 1, -1 do pool[j + 1] = pool[j] end
            pool[front + 1] = promoted
            front = front + 1
        end
        i = i + 1
    end
end

-- One statement per suspect: everyone but the murderer says something true, the murderer something false.
local function addStatements(p, rng)
    local items = p.shape.items
    for s = 0, items - 1 do
        local clue = Core.newClue{ anchor = 0, speaker = s, attr = NO_ATTR }
        clue.voice = rng:next() % 256

        local subject = s
        local mustPointElsewhere = s == p.murderRow
        if items > 1 and (mustPointElsewhere or rng:below(3) ~= 0) then
            subject = rng:below(items - 1)
            if subject >= s then subject = subject + 1 end
        end

        local t = 1 + ((s + rng:below(2)) % 2)
        local trueItem = p.assign[t][subject]
        clue.anchorCat = SUSPECT
        clue.anchorItem = subject
        clue.targetCat = t

        if s == p.murderRow then
            local wrong = rng:below(items - 1)
            if wrong >= trueItem then wrong = wrong + 1 end
            clue.targetMask = BIT[wrong]
        else
            clue.targetMask = BIT[trueItem]
        end

        for _i, other in ipairs(p.clues) do
            if other.speaker ~= NOBODY then
                if other.anchorItem == clue.anchorItem and other.targetCat == clue.targetCat
                    and other.targetMask == clue.targetMask then
                    return false
                end
            end
        end
        if band(clue.targetMask, BIT[p.assign[clue.targetCat][p.murderRow]]) ~= 0 and clue.anchorItem == p.murderRow then
            return false
        end
        if #p.clues >= MAX_CLUES then return false end
        p.clues[#p.clues + 1] = clue
    end
    return true
end

-- One attempt at a case. Returns "fail", or "near", puzzle, reveal, rounds, or "ok", puzzle.
local function attempt(tier, seed, cast, attrs, shape, n)
    local cats, items = shape.cats, shape.items
    local rng = Rng.new(bit.bxor(bit.tobit(seed), bit.tobit(Rng.mul32(0x9E3779B9, n + 1))) % TWO32)

    local p = { shape = { cats = cats, items = items }, seed = seed, tier = tier, clues = {}, rounds = 0,
        murderRow = 0, assign = {}, cast = {} }
    for c = 0, 3 do
        p.cast[c] = {}
        p.assign[c] = {}
        for i = 0, 3 do
            p.cast[c][i] = cast[c][i]
            p.assign[c][i] = 0
        end
    end
    for r = 0, items - 1 do p.assign[SUSPECT][r] = r end
    for c = 1, cats - 1 do
        for r = 0, items - 1 do p.assign[c][r] = r end
        for r = items - 1, 1, -1 do
            local j = rng:below(r + 1)
            p.assign[c][r], p.assign[c][j] = p.assign[c][j], p.assign[c][r]
        end
    end
    p.murderRow = rng:below(items)

    -- The murder clue, first and never pruned: half the time the scene is named by the weapon instead of the room.
    local sceneCat = rng:below(2) == 0 and LOCATION or WEAPON
    local murder = Core.newClue{ anchor = 1, targetCat = sceneCat, targetMask = BIT[p.assign[sceneCat][p.murderRow]],
        speaker = NOBODY, attr = NO_ATTR }
    murder.voice = rng:next() % 256
    p.clues[1] = murder

    if tier == Core.IMPOSSIBLE and not addStatements(p, rng) then return "fail" end
    local fixedClues = #p.clues

    local probe = Grid.new(shape)
    local solvable = false
    local pool = buildPool(p, attrs, tier, sceneCat, p.assign[sceneCat][p.murderRow])
    shufflePool(pool, rng)
    promoteAttributes(pool, 3)

    -- PHASE A. Add clues until the pencil solver can finish the grid. Two passes: the first refuses repeats.
    local spokenOf, saidAbout, shapeUsed, attrUsed, ruledOut, axisUsed = {}, {}, {}, {}, {}, {}
    local MAX_PER_ANCHOR, MAX_PER_SHAPE, MAX_PER_ATTR, MAX_RULED_OUT, MAX_PER_AXIS = 2, 3, 2, 2, 1
    local axisOfTag = {}
    for i = 1, attrs.count do
        if axisOfTag[attrs.tag[i]] == nil then axisOfTag[attrs.tag[i]] = attrs.axis[i] end
    end
    local function axisOf(tag)
        if tag == NO_ATTR then return -1 end
        return axisOfTag[tag] or -1
    end

    local reached = -1
    local poolCount = #pool
    local pass = 0
    while pass < 2 and not solvable do
        local taken = 0
        while not solvable do
            if taken >= poolCount or #p.clues >= MAX_CLUES then break end
            taken = taken + 1
            local clue = copyClue(pool[taken])

            local names = -1
            if clue.attr == NO_ATTR and clue.targetCat == SUSPECT then
                local set, only, missing = 0, 0, 0
                for b = 0, items - 1 do
                    if band(clue.targetMask, BIT[b]) ~= 0 then
                        set = set + 1
                        only = b
                    else
                        missing = b
                    end
                end
                if set == 1 then names = only end
                if set == items - 1 then names = missing end
            end

            local denied = -1
            if clue.attr == NO_ATTR then
                local missing, clear = 0, 0
                for b = 0, items - 1 do
                    if band(clue.targetMask, BIT[b]) == 0 then
                        clear = clear + 1
                        missing = b
                    end
                end
                if clear == 1 then denied = missing end
            end

            local axis = axisOf(clue.attr)
            local skip = false
            local spokenKey = (clue.anchorCat * 4 + clue.anchorItem) * 4 + clue.targetCat
            local shapeKey = clue.anchorCat * 4 + clue.targetCat
            if pass == 0 then
                if (spokenOf[spokenKey] or 0) >= MAX_PER_ANCHOR then skip = true
                elseif names >= 0 and saidAbout[names * 4 + clue.anchorCat] then skip = true
                elseif (shapeUsed[shapeKey] or 0) >= MAX_PER_SHAPE then skip = true
                elseif clue.attr ~= NO_ATTR and (attrUsed[clue.attr] or 0) >= MAX_PER_ATTR then skip = true
                elseif axis >= 0 and (axisUsed[axis] or 0) >= MAX_PER_AXIS then skip = true
                elseif denied >= 0 and (ruledOut[clue.targetCat * 4 + denied] or 0) >= MAX_RULED_OUT then skip = true
                end
            end
            if not skip then
                clue.voice = rng:next() % 256
                p.clues[#p.clues + 1] = clue

                local r = Core.deduce(p, probe)
                if r >= 0 then
                    solvable = true
                    break
                end
                local now = probe:decided()
                if now <= reached then
                    p.clues[#p.clues] = nil
                else
                    reached = now
                    if clue.attr ~= NO_ATTR then attrUsed[clue.attr] = (attrUsed[clue.attr] or 0) + 1 end
                    if axis >= 0 then axisUsed[axis] = (axisUsed[axis] or 0) + 1 end
                    if denied >= 0 then
                        local k = clue.targetCat * 4 + denied
                        ruledOut[k] = (ruledOut[k] or 0) + 1
                    end
                    spokenOf[spokenKey] = (spokenOf[spokenKey] or 0) + 1
                    if names >= 0 then saidAbout[names * 4 + clue.anchorCat] = true end
                    shapeUsed[shapeKey] = (shapeUsed[shapeKey] or 0) + 1
                end
            end
        end
        pass = pass + 1
    end
    if not solvable then return "fail" end

    -- PHASE B. Remove any clue the pencil solver can finish without (back to front; never the murder clue or a statement).
    for i = #p.clues, fixedClues + 1, -1 do
        local saved = table.remove(p.clues, i)
        if Core.deduce(p, probe) < 0 then
            table.insert(p.clues, i, saved)
        end
    end

    -- At least one clue has to join two non-suspect categories, or the case is two puzzles in one grid.
    if cats >= 3 then
        local bridged = false
        for _i, clue in ipairs(p.clues) do
            if clue.anchor == 0 and clue.speaker == NOBODY and clue.attr == NO_ATTR
                and clue.anchorCat ~= SUSPECT and clue.targetCat ~= SUSPECT then
                bridged = true
                break
            end
        end
        if not bridged then return "fail" end
    end

    -- The crime-scene clue goes last.
    for i = 1, #p.clues - 1 do
        if p.clues[i].anchor == 1 then
            local scene = table.remove(p.clues, i)
            p.clues[#p.clues + 1] = scene
            break
        end
    end

    local grid = Grid.new(shape)
    local rounds, reveal = Core.deduce(p, grid, true)
    if rounds < 0 then return "fail" end

    -- Prefer cases where the murderer's row closes in the final round; keep the best near-miss.
    p.rounds = math.min(rounds, 255)
    if reveal > 0 and reveal < rounds then return "near", p, reveal end
    return "ok", p
end

--[[--
Builds one case. Deterministic in (tier, seed, cast, attrs). Returns the puzzle, or nil when no fair puzzle was found
in 64 attempts (never happens in the tests). `cast` and `attrs` come from Cast.drawCast and Cast.attrMasksFor.
]]
function Core.generate(tier, seed, cast, attrs)
    local shape = Core.shapeOf(tier)
    local best, bestReveal = nil, -1
    for n = 0, ATTEMPTS - 1 do
        local kind, p, reveal = attempt(tier, seed, cast, attrs, shape, n)
        if kind == "ok" then return p end
        if kind == "near" and reveal > bestReveal then
            bestReveal = reveal
            best = p
        end
    end
    return best
end

--[[--
The app's way to make a case from a seed: draw the cast, read the attribute masks, generate, and try a
derived seed (up to 8 times) if a seed cannot support a fair case. Returns the puzzle (puzzle.seed is the
seed that worked) or nil.
]]
function Core.newCase(tier, seed)
    local shape = Core.shapeOf(tier)
    seed = seed % TWO32
    for n = 0, 7 do
        if n > 0 then seed = (Rng.mul32(seed, 1664525) + 1013904223) % TWO32 end
        local cast = Cast.drawCast(seed, shape)
        if cast then
            local p = Core.generate(tier, seed, cast, Cast.attrMasksFor(cast, shape))
            if p then return p end
        end
    end
    return nil
end

--- True when picks[cat] names the murderer, weapon, place (and motive) for every live category.
function Core.isRightAccusation(p, picks)
    for c = 0, p.shape.cats - 1 do
        if picks[c] ~= p.assign[c][p.murderRow] then return false end
    end
    return true
end

---------------------------------------------------------------------------------------------------
-- Saving a case as plain 1-based data

function Core.pack(p)
    local t = { tier = p.tier, seed = p.seed, murderRow = p.murderRow, rounds = p.rounds, cats = p.shape.cats,
        items = p.shape.items, assign = {}, cast = {}, clues = {}, fingerprint = Core.fingerprint(p) }
    for c = 0, 3 do
        t.assign[c + 1], t.cast[c + 1] = {}, {}
        for i = 0, 3 do
            t.assign[c + 1][i + 1] = p.assign[c][i]
            t.cast[c + 1][i + 1] = p.cast[c][i]
        end
    end
    for i, c in ipairs(p.clues) do
        t.clues[i] = { c.anchor, c.anchorCat, c.anchorItem, c.targetCat, c.targetMask, c.speaker, c.voice, c.attr }
    end
    return t
end

--- The inverse of pack; nil when the data is malformed or its fingerprint no longer matches.
function Core.unpack(t)
    if type(t) ~= "table" or type(t.assign) ~= "table" or type(t.cast) ~= "table" or type(t.clues) ~= "table" then return nil end
    if type(t.tier) ~= "number" or t.tier < 0 or t.tier >= Core.TIER_COUNT then return nil end
    local shape = Core.shapeOf(t.tier)
    local p = { shape = shape, seed = t.seed or 0, tier = t.tier, murderRow = t.murderRow or 0, rounds = t.rounds or 0,
        assign = {}, cast = {}, clues = {} }
    if p.murderRow < 0 or p.murderRow >= shape.items then return nil end
    for c = 0, 3 do
        p.assign[c], p.cast[c] = {}, {}
        for i = 0, 3 do
            p.assign[c][i] = t.assign[c + 1] and t.assign[c + 1][i + 1] or 0
            p.cast[c][i] = t.cast[c + 1] and t.cast[c + 1][i + 1] or 0
        end
    end
    if #t.clues < 1 or #t.clues > MAX_CLUES then return nil end
    for i, r in ipairs(t.clues) do
        if type(r) ~= "table" then return nil end
        p.clues[i] = { anchor = r[1], anchorCat = r[2], anchorItem = r[3], targetCat = r[4], targetMask = r[5],
            speaker = r[6], voice = r[7], attr = r[8] }
        for _k, v in ipairs(r) do
            if type(v) ~= "number" then return nil end
        end
    end
    if Core.fingerprint(p) ~= t.fingerprint then return nil end
    return p
end

return Core
