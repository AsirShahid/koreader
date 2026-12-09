--[[--
Go rules. Pure Lua: no KOReader modules, so tests run under plain LuaJIT.
Port of CrossPlay src/apps_local/go/GoCore.{h,cpp} and the rule helpers in GoFlow.h.

Boards: 9x9, 13x13 or 19x19. Area (Chinese) scoring, situational superko, komi 7.5 in half points.

Points are numbered 1..size*size, row by row from the top-left: point = row * size + col + 1 with row and
col counted from 0. `Core.PASS` (0) is the pass move; a "no point" value is nil or 0.

Colours: Core.BLACK = 1, Core.WHITE = 2, Core.EMPTY = 0. Black moves first (with a handicap White does).

A game is a plain table (safe to copy by hand, never holds functions):
  size, points, cell[1..points], toMove, ko (0 = none), lastMove (nil, PASS or a point), passes, stage
  ("playing" | "scoring" | "over"), komiHalves, handicap, moveNumber, captured[1..2], recent (ring of the
  last eight position keys), dead[point] = true (stones agreed dead while scoring), moves (every move
  played, 0 for a pass), start = { size, handicap, komiHalves } (to replay the game from the beginning).
]]

local bit = require("bit")
local bxor = bit.bxor
local floor = math.floor

local Core = {
    EMPTY = 0,
    BLACK = 1,
    WHITE = 2,
    PASS = 0,
    SIZES = { 9, 13, 19 },
    DEFAULT_KOMI_HALVES = 15,
    MAX_HANDICAP = 5,
    HISTORY = 8,
}

function Core.other(colour) return 3 - colour end

function Core.isBoardSize(size) return size == 9 or size == 13 or size == 19 end

--- The size the board setting steps to next: 9, 13, 19, 9...
function Core.nextBoardSize(size)
    if size == 9 then return 13 elseif size == 13 then return 19 end
    return 9
end

--- The line the corner star points sit on, counted from the edge from zero (3-3 on nine, 4-4 otherwise).
function Core.starLine(size) return size == 9 and 2 or 3 end

--- Komi in half points for a handicap: half a point with stones, seven and a half otherwise.
function Core.komiForHandicap(handicap) return handicap > 0 and 1 or Core.DEFAULT_KOMI_HALVES end

--- Whether a komi can never tie (an odd number of half points).
function Core.settlesEveryGame(komiHalves) return komiHalves % 2 ~= 0 end

--- Longest a game may run before it is counted, whether or not anybody passed (a house rule).
function Core.moveLimit(size) return size * size * 5 end

function Core.row(size, p) return floor((p - 1) / size) end
function Core.col(size, p) return (p - 1) % size end
function Core.pointAt(size, row, col) return row * size + col + 1 end
function Core.onBoard(size, row, col) return row >= 0 and row < size and col >= 0 and col < size end

-- Neighbour lists, built once per board size. ---------------------------------------------------

local NB = {}
local ZOB = {}

local function tables(size)
    local nb = NB[size]
    if nb then return nb, ZOB[size] end
    nb = {}
    for p = 1, size * size do
        local r, c = floor((p - 1) / size), (p - 1) % size
        local list = {}
        if r > 0 then list[#list + 1] = p - size end
        if r < size - 1 then list[#list + 1] = p + size end
        if c > 0 then list[#list + 1] = p - 1 end
        if c < size - 1 then list[#list + 1] = p + 1 end
        nb[p] = list
    end
    -- Zobrist numbers: two independent 32-bit words per (colour, point) and per side to move, from a fixed
    -- generator so that a game replays to the same keys on every run.
    local seed = 0x2545F491 + size
    local function nextWord()
        seed = (seed * 1664525 + 1013904223) % 4294967296
        local w = seed
        seed = (seed * 1664525 + 1013904223) % 4294967296
        return bit.tobit(bxor(bit.lshift(w, 16), bit.rshift(seed, 16)))
    end
    local z = { a = { {}, {} }, b = { {}, {} }, turn_a = nextWord(), turn_b = nextWord() }
    for colour = 1, 2 do
        for p = 1, size * size do
            z.a[colour][p] = nextWord()
            z.b[colour][p] = nextWord()
        end
    end
    NB[size], ZOB[size] = nb, z
    return nb, z
end

--- The orthogonal neighbours of a point (a shared list: do not modify it).
function Core.neighbours(size, p)
    local nb = tables(size)
    return nb[p]
end

-- Game -----------------------------------------------------------------------------------------

--- Where the handicap stones go, in the order they are added.
function Core.handicapPoints(size, handicap)
    if handicap < 2 then return {} end
    local wanted = math.min(handicap, Core.MAX_HANDICAP)
    local near = Core.starLine(size)
    local far = size - 1 - near
    local middle = floor(size / 2)
    local order = {
        Core.pointAt(size, far, near), Core.pointAt(size, near, far),
        Core.pointAt(size, near, near), Core.pointAt(size, far, far),
        Core.pointAt(size, middle, middle),
    }
    local out = {}
    for i = 1, wanted do out[i] = order[i] end
    return out
end

local function positionHash(g)
    local _nb, z = tables(g.size)
    local a, b = 0, 0
    for p = 1, g.points do
        local c = g.cell[p]
        if c ~= 0 then
            a = bxor(a, z.a[c][p])
            b = bxor(b, z.b[c][p])
        end
    end
    g.ha, g.hb = a, b
end

--- Recomputes the position hash after the cells were edited by hand (tests, tools).
function Core.rehash(g) positionHash(g) end

--- A fresh game. With a handicap Black's stones are placed and White moves first.
function Core.new(size, handicap, komiHalves)
    size = Core.isBoardSize(size) and size or 9
    handicap = (handicap and handicap >= 2) and math.min(handicap, Core.MAX_HANDICAP) or 0
    komiHalves = komiHalves or Core.komiForHandicap(handicap)
    tables(size)
    local g = {
        size = size, points = size * size, cell = {}, toMove = Core.BLACK, ko = 0, lastMove = nil,
        passes = 0, stage = "playing", komiHalves = komiHalves, handicap = 0, moveNumber = 0,
        captured = { 0, 0 }, recent = {}, dead = {}, moves = {},
        start = { size = size, handicap = handicap, komiHalves = komiHalves },
        ha = 0, hb = 0,
    }
    for p = 1, g.points do g.cell[p] = 0 end
    local stones = Core.handicapPoints(size, handicap)
    for _i, p in ipairs(stones) do g.cell[p] = Core.BLACK end
    if #stones > 0 then
        g.handicap = #stones
        g.toMove = Core.WHITE
    end
    positionHash(g)
    return g
end

--- Puts a game that reached the scoring stage back into play ("Play on"): stones may go down again, the
-- dead-stone marks are dropped. The step is recorded in the move list (as -1) so a replay repeats it.
function Core.resume(g)
    g.stage = "playing"
    g.passes = 0
    g.dead = {}
    g.moves[#g.moves + 1] = -1
end

--- Replays a move list from the start described by `start` ({ size, handicap, komiHalves }).
-- A -1 entry is a "Play on" (see Core.resume).
function Core.replay(start, moves)
    local g = Core.new(start.size, start.handicap, start.komiHalves)
    for _i, m in ipairs(moves or {}) do
        if m == -1 then
            Core.resume(g)
        elseif not Core.play(g, m) then
            break
        end
    end
    return g
end

local function keyOf(g, ha, hb, toMove)
    local _nb, z = tables(g.size)
    if toMove == Core.WHITE then return ha, hb, z.turn_a, z.turn_b end
    return ha, hb, 0, 0
end

local function keyEq(k, a, b)
    return k[1] == a and k[2] == b
end

-- Flood fill: the stones of the group at p and its liberty count. `stones` is optional.
local stamp, mark = 0, {}

local function flood(g, p)
    local nb = tables(g.size)
    local cell = g.cell
    local colour = cell[p]
    stamp = stamp + 1
    local stones, n = { p }, 1
    mark[p] = stamp
    local libs, seenLib = 0, {}
    local i = 1
    while i <= n do
        local q = stones[i]
        i = i + 1
        local list = nb[q]
        for k = 1, #list do
            local r = list[k]
            local v = cell[r]
            if v == 0 then
                if not seenLib[r] then
                    seenLib[r] = true
                    libs = libs + 1
                end
            elseif v == colour and mark[r] ~= stamp then
                mark[r] = stamp
                n = n + 1
                stones[n] = r
            end
        end
    end
    return stones, libs
end

--- The group at p: array of its points, and its liberty count. Empty point: {}, 0.
function Core.group(g, p)
    if g.cell[p] == 0 then return {}, 0 end
    return flood(g, p)
end

-- Whether the group at p has at least one liberty (stops at the first one found).
local function hasLiberty(g, p)
    local nb = tables(g.size)
    local cell = g.cell
    local colour = cell[p]
    stamp = stamp + 1
    local stack, n = { p }, 1
    mark[p] = stamp
    local i = 1
    while i <= n do
        local list = nb[stack[i]]
        i = i + 1
        for k = 1, #list do
            local r = list[k]
            local v = cell[r]
            if v == 0 then return true end
            if v == colour and mark[r] ~= stamp then
                mark[r] = stamp
                n = n + 1
                stack[n] = r
            end
        end
    end
    return false
end

--- Puts `colour` on the empty point p and lifts what it captures. Returns the captured points (a list,
-- maybe empty), or nil when the move is suicide (the board is then unchanged).
local function place(g, p, colour)
    local nb, z = tables(g.size)
    local cell = g.cell
    local opp = 3 - colour
    cell[p] = colour
    local captured
    local list = nb[p]
    for k = 1, #list do
        local r = list[k]
        if cell[r] == opp and not hasLiberty(g, r) then
            -- The whole group at r has no liberty: lift it.
            local stones = flood(g, r)
            captured = captured or {}
            for i = 1, #stones do
                local s = stones[i]
                cell[s] = 0
                captured[#captured + 1] = s
            end
        end
    end
    if not captured and not hasLiberty(g, p) then
        cell[p] = 0
        return nil
    end
    return captured or {}
end

local function unplace(g, p, colour, captured)
    local cell = g.cell
    cell[p] = 0
    local opp = 3 - colour
    for i = 1, #captured do cell[captured[i]] = opp end
end

local function hashAfter(g, p, colour, captured)
    local _nb, z = tables(g.size)
    local a = bxor(g.ha, z.a[colour][p])
    local b = bxor(g.hb, z.b[colour][p])
    local opp = 3 - colour
    for i = 1, #captured do
        local s = captured[i]
        a = bxor(a, z.a[opp][s])
        b = bxor(b, z.b[opp][s])
    end
    return a, b
end

local function repeats(g, a, b, toMove)
    local ka, kb, ta, tb = keyOf(g, a, b, toMove)
    local xa, xb = bxor(ka, ta), bxor(kb, tb)
    for i = 1, #g.recent do
        if keyEq(g.recent[i], xa, xb) then return true end
    end
    return false
end

local function remember(g)
    local ka, kb, ta, tb = keyOf(g, g.ha, g.hb, g.toMove)
    local ring = g.recent
    ring[#ring + 1] = { bxor(ka, ta), bxor(kb, tb) }
    if #ring > Core.HISTORY then table.remove(ring, 1) end
end

--- Whether `colour` may play at point p now (a pass is always legal).
function Core.legal(g, p, colour)
    if p == Core.PASS then return true end
    if p == nil or p < 1 or p > g.points then return false end
    if g.cell[p] ~= 0 then return false end
    if p == g.ko then return false end
    local captured = place(g, p, colour)
    if not captured then return false end -- suicide
    local a, b = hashAfter(g, p, colour, captured)
    local again = repeats(g, a, b, 3 - colour)
    unplace(g, p, colour, captured)
    return not again
end

--- Plays p (or Core.PASS) for the side to move. Returns false and changes nothing when illegal.
function Core.play(g, p)
    if g.stage ~= "playing" then return false end
    if p == Core.PASS then
        remember(g)
        g.toMove = 3 - g.toMove
        g.ko = 0
        g.lastMove = Core.PASS
        g.moveNumber = g.moveNumber + 1
        g.passes = g.passes + 1
        g.moves[#g.moves + 1] = 0
        if g.passes >= 2 or g.moveNumber >= Core.moveLimit(g.size) then g.stage = "scoring" end
        return true
    end
    local colour = g.toMove
    if not Core.legal(g, p, colour) then return false end
    remember(g)
    local captured = place(g, p, colour)
    positionHash(g)
    g.captured[colour] = g.captured[colour] + #captured
    -- Simple ko arms only on the shape that can repeat: one stone taken by a stone now alone with one liberty.
    g.ko = 0
    if #captured == 1 then
        local stones, libs = flood(g, p)
        if #stones == 1 and libs == 1 then
            for _i, q in ipairs(Core.neighbours(g.size, p)) do
                if g.cell[q] == 0 then g.ko = q break end
            end
        end
    end
    g.toMove = 3 - colour
    g.passes = 0
    g.lastMove = p
    g.moveNumber = g.moveNumber + 1
    g.moves[#g.moves + 1] = p
    if g.moveNumber >= Core.moveLimit(g.size) then g.stage = "scoring" end
    return true
end

--- Whether p is an eye for `colour`: empty, orthogonally surrounded by `colour`, and with enough of its
-- diagonals held that filling it would be self-destruction (an edge eye tolerates no hostile diagonal, a
-- centre eye tolerates one).
function Core.isEye(g, p, colour)
    if p < 1 or p > g.points or g.cell[p] ~= 0 then return false end
    for _i, q in ipairs(Core.neighbours(g.size, p)) do
        if g.cell[q] ~= colour then return false end
    end
    local size = g.size
    local row, col = floor((p - 1) / size), (p - 1) % size
    local diagonals, hostile = 0, 0
    for dr = -1, 1, 2 do
        for dc = -1, 1, 2 do
            if Core.onBoard(size, row + dr, col + dc) then
                diagonals = diagonals + 1
                if g.cell[(row + dr) * size + col + dc + 1] == 3 - colour then hostile = hostile + 1 end
            end
        end
    end
    return hostile <= (diagonals < 4 and 0 or 1)
end

--- How many liberties `colour`'s group would have after playing at p, captures included. 0 means suicide,
-- 1 self-atari. -1 when the point is not empty.
function Core.libertiesAfter(g, p, colour)
    if p < 1 or p > g.points or g.cell[p] ~= 0 then return -1 end
    local captured = place(g, p, colour)
    if not captured then return 0 end
    local _stones, libs = flood(g, p)
    unplace(g, p, colour, captured)
    return libs
end

-- Scoring --------------------------------------------------------------------------------------

--- Who each point counts for once the dead stones are lifted: 0 neutral, 1 Black, 2 White. A dead stone
-- reads as territory for its captor.
function Core.territory(g)
    local nb = tables(g.size)
    local points = g.points
    local board, owner = {}, {}
    for p = 1, points do
        board[p] = g.dead[p] and 0 or g.cell[p]
        owner[p] = board[p]
    end
    local seen = {}
    for start = 1, points do
        if board[start] == 0 and not seen[start] then
            local region, n = { start }, 1
            seen[start] = true
            local black, white = false, false
            local i = 1
            while i <= n do
                local list = nb[region[i]]
                i = i + 1
                for k = 1, #list do
                    local q = list[k]
                    local v = board[q]
                    if v == 1 then black = true
                    elseif v == 2 then white = true
                    elseif not seen[q] then
                        seen[q] = true
                        n = n + 1
                        region[n] = q
                    end
                end
            end
            local who = (black and not white) and 1 or ((white and not black) and 2 or 0)
            if who ~= 0 then
                for j = 1, n do owner[region[j]] = who end
            end
        end
    end
    return owner
end

--- The count in half points: blackHalves, whiteHalves (komi already added to White).
function Core.score(g)
    local owner = Core.territory(g)
    local black, white = 0, 0
    for p = 1, g.points do
        if owner[p] == 1 then black = black + 2 elseif owner[p] == 2 then white = white + 2 end
    end
    return black, white + g.komiHalves
end

--- Who won once the game is over: Core.BLACK or Core.WHITE (nil while it is still being played).
function Core.winner(g)
    if g.stage ~= "over" then return nil end
    local b, w = Core.score(g)
    return b > w and Core.BLACK or Core.WHITE
end

--- The margin in half points (always positive).
function Core.marginHalves(g)
    local b, w = Core.score(g)
    return math.abs(b - w)
end

--- "45", "36.5" from half points.
function Core.halvesText(halves)
    if halves % 2 == 0 then return tostring(floor(halves / 2)) end
    return string.format("%d.5", floor(halves / 2))
end

-- Flow helpers (GoFlow.h) ------------------------------------------------------------------------

--- Whether a move is worth warning about before it is committed: "eye" (fills your own eye), "atari"
-- (the stone would be in atari) or nil.
function Core.cautionFor(g, p, colour)
    if p == nil or p < 1 or p > g.points then return nil end
    if Core.isEye(g, p, colour) then return "eye" end
    if Core.libertiesAfter(g, p, colour) == 1 then return "atari" end
    return nil
end

--- Whether `colour` has any legal move that is not filling one of its own eyes.
function Core.hasUsefulMove(g, colour)
    for p = 1, g.points do
        if g.cell[p] == 0 and not Core.isEye(g, p, colour) and Core.legal(g, p, colour) then return true end
    end
    return false
end

--- How many empty points still belong to nobody and can be played by `colour`.
function Core.freePoints(g, colour)
    local owner = Core.territory(g)
    local free = 0
    for p = 1, g.points do
        if g.cell[p] == 0 and owner[p] == 0 and Core.legal(g, p, colour) then free = free + 1 end
    end
    return free
end

--- Whether passing right now would win for `colour`, counted with every stone alive.
function Core.passingWins(g, colour)
    local saved = g.dead
    g.dead = {}
    local b, w = Core.score(g)
    g.dead = saved
    if colour == Core.BLACK then return b > w end
    return w > b
end

--- Whether the board's one spoken line should explain a pass that was played through (your pass was answered
-- with a stone while points remain): only when nothing more urgent needs the line.
function Core.explainsPlayedOn(itPlayedOn, freePoints, disagreed, thinking, caution)
    return itPlayedOn and freePoints > 0 and not disagreed and not thinking and caution == nil
end

--- Whether tapping Accept ends the game: always against a person, only if the machine agrees otherwise.
function Core.acceptEndsTheGame(opponentIsComputer, machineAgrees)
    return (not opponentIsComputer) or machineAgrees
end

--- Whether two dead-stone sets mark exactly the same points.
function Core.sameDead(a, b)
    for p in pairs(a) do if not b[p] then return false end end
    for p in pairs(b) do if not a[p] then return false end end
    return true
end

return Core
