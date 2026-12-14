--[[--
Train Tracks save format. Port of CrossPlay's TrainTracksSave.h. Pure Lua.

The game is saved as one text value (the same layout as the C++ file, so the checks carry over):

  line 1  version menuLevel hasGame onBoard level seed attempt hash solved hints checks elapsedMs first count cursor
  line 2  the squares, row by row, three characters each: the state digit (0 empty, 1 track, 2 cross), the
          chosen piece in hex (0: automatic) and the shape last drawn in hex
  line 3  64 moves, six hex digits each: cell (2), from, to, fromPin, toPin
  line 4  CHECK's flags, four squares to a hex digit, row by row, the first square in the digit's highest bit

The puzzle itself is not saved. It is regenerated from (level, seed, attempt), and the stored hash has to
match what that produces, so a save written by a generator that has since changed is discarded rather than
laid over a different puzzle. Anything that does not hold together reads as "no game", keeping the remembered
difficulty when it can.
]]

local bit = require("bit")
local Core = require("shelf/items/traintracks/core")
local Game = require("shelf/items/traintracks/game")
local Generator = require("shelf/items/traintracks/generator")

local band = bit.band
local MAX, CELLS = Core.MAX_SIZE, Core.MAX_CELLS
local TRACK, EMPTY, CROSS = Core.TRACK, Core.EMPTY, Core.CROSS
local DEPTH = Core.HISTORY_DEPTH
local rowOf, colOf, cellIndex, inside = Core.rowOf, Core.colOf, Core.cellIndex, Core.inside

-- Bumped when the format changes, and whenever the generator or the rater changes what a (seed, attempt)
-- builds. Version 5 is version 6 without the flags line, and still read.
local Save = { VERSION = 6, OLDEST_VERSION = 5 }

local HEX = "0123456789ABCDEF"
local function hexDigit(v) local k = v % 16 + 1; return HEX:sub(k, k) end
local function hexValue(ch)
    if not ch or ch == "" then return -1 end
    local c = ch:byte()
    if c >= 48 and c <= 57 then return c - 48 end
    if c >= 65 and c <= 70 then return c - 55 end
    return -1
end

--- A piece a square may hold: none (0), or one of the six two-way pieces or undecided, and only on track.
local function validPin(pin, state)
    if pin == 0 then return true end
    if state ~= TRACK then return false end
    if pin == Core.PIN_UNKNOWN then return true end
    return Core.pieceIndex(pin) >= 0
end

--- Whether replaying a history against the board it was saved with holds together: undoing the applied moves,
-- newest first, each finds its square as the move left it, and redoing them all from there each finds it as
-- the move found it.
local function historyFits(board)
    local b = Core.copyBoard(board)
    local h = b.history
    for k = h.cursor, 1, -1 do
        local m = h.moves[k]
        if b.cell[m.cell] ~= m.to or b.pin[m.cell] ~= m.toPin then return false end
        b.cell[m.cell] = m.from
        b.pin[m.cell] = m.fromPin
    end
    for k = 1, #h.moves do
        local m = h.moves[k]
        if b.cell[m.cell] ~= m.from or b.pin[m.cell] ~= m.fromPin then return false end
        b.cell[m.cell] = m.to
        b.pin[m.cell] = m.toPin
    end
    return true
end

--- state = { menuLevel, hasGame, onBoard, game }. Returns the text.
function Save.write(s)
    local g = s.game
    local out = {}
    if not s.hasGame or not g then
        return string.format("%d %d 0 0 0 0 0 0 0 0 0 0 0 0 0\n", Save.VERSION, s.menuLevel or 0)
    end
    local h = g.board.history
    out[#out + 1] = string.format("%d %d %d %d %d %d %d %d %d %d %d %d %d %d %d\n", Save.VERSION, s.menuLevel,
        1, s.onBoard and 1 or 0, g.level, g.seed, g.attempt, Game.puzzleHash(g.puzzle), g.solved and 1 or 0,
        g.hints, g.checks, math.floor(g.elapsed * 1000), 0, #h.moves, h.cursor)
    local n = g.puzzle.size
    local sq = {}
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = cellIndex(r, c)
            local state = g.board.cell[i]
            sq[#sq + 1] = string.char(48 + (state <= CROSS and state or 0))
            sq[#sq + 1] = hexDigit(g.board.pin[i])
            sq[#sq + 1] = hexDigit(state == TRACK and g.board.shape[i] or 0)
        end
    end
    out[#out + 1] = table.concat(sq) .. "\n"
    local hm = {}
    for k = 1, DEPTH do
        local m = h.moves[k]
        if m then
            hm[#hm + 1] = hexDigit(math.floor(m.cell / 16)) .. hexDigit(m.cell) .. hexDigit(m.from) .. hexDigit(m.to)
                .. hexDigit(m.fromPin) .. hexDigit(m.toPin)
        else
            hm[#hm + 1] = "000000"
        end
    end
    out[#out + 1] = table.concat(hm) .. "\n"
    local flags = {}
    for d = 0, math.floor((n * n + 3) / 4) - 1 do
        local digit = 0
        for b = 0, 3 do
            local k = 4 * d + b
            if k < n * n and g.marked[cellIndex(math.floor(k / n), k % n)] ~= 0 then digit = digit + 8 / 2 ^ b end
        end
        flags[#flags + 1] = hexDigit(digit)
    end
    out[#out + 1] = table.concat(flags) .. "\n"
    return table.concat(out)
end

--- Parses a save. Returns state (see Save.write) or nil on anything that does not hold together: a wrong
-- version, a truncated file, a field out of range, or a puzzle that no longer matches. When the header is good
-- but the game is not, returns nil plus the remembered menu level as a second value.
-- `work` is generator scratch (Generator.newWork()).
function Save.read(text, work)
    if type(text) ~= "string" then return nil end
    local header = {}
    local pos = 1
    for i = 1, 15 do
        local s, e = text:find("^ *%d+", pos)
        if not s then return nil end
        header[i] = tonumber(text:sub(s, e))
        pos = e + 1
    end
    local v = header
    if v[1] < Save.OLDEST_VERSION or v[1] > Save.VERSION then return nil end
    if v[2] >= Generator.LEVEL_COUNT then return nil end
    local menuLevel = v[2]
    if v[3] == 0 then return { menuLevel = menuLevel, hasGame = false, onBoard = false } end
    local function bad() return nil, menuLevel end

    if v[5] >= Generator.LEVEL_COUNT or v[6] > 0xFFFFFFFF or v[7] > 0xFFFF or v[8] > 0xFFFFFFFF
        or v[10] > 0xFFFF or v[11] > 0xFFFF or v[12] > 0xFFFFFFFF then
        return bad()
    end
    if v[13] >= DEPTH or v[14] > DEPTH or v[15] > v[14] then return bad() end
    local g = {
        level = v[5], seed = v[6], attempt = v[7], solved = v[9] ~= 0, hints = v[10], checks = v[11],
        elapsed = math.floor(v[12] / 1000), marked = Core.zeros(),
    }
    local made = Generator.generateAttempt(g.level, g.seed, g.attempt, work or Generator.newWork())
    if not made then return bad() end
    if Game.puzzleHash(made.puzzle) ~= v[8] then return bad() end
    g.puzzle = made.puzzle
    g.board = Core.newBoard(g.puzzle)

    local function skipSpace()
        while true do
            local ch = text:sub(pos, pos)
            if ch == " " or ch == "\r" or ch == "\n" then pos = pos + 1 else break end
        end
    end
    local function nextChar()
        local ch = text:sub(pos, pos)
        pos = pos + 1
        return ch
    end
    skipSpace()
    local n = g.puzzle.size
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local ch = nextChar()
            if ch < "0" or ch > "2" or ch == "" then return bad() end
            local state = ch:byte() - 48
            local pin = hexValue(nextChar())
            if pin < 0 or not validPin(pin, state) then return bad() end
            local shape = hexValue(nextChar())
            -- A shape is one of the six pieces, or 0 where nothing is drawn.
            if shape < 0 or (shape ~= 0 and Core.pieceIndex(shape) < 0) then return bad() end
            local i = cellIndex(r, c)
            -- A given is track whatever the file says, and only track has a piece.
            if g.puzzle.given[i] == 0 then
                g.board.cell[i] = state
                g.board.pin[i] = state == TRACK and pin or 0
            end
            g.board.shape[i] = g.board.cell[i] == TRACK and shape or 0
        end
    end

    skipSpace()
    local ring = {}
    for k = 0, DEPTH - 1 do
        local d = {}
        for j = 1, 6 do
            d[j] = hexValue(nextChar())
            if d[j] < 0 then return bad() end
        end
        local cell = d[1] * 16 + d[2]
        if cell >= CELLS or d[3] > CROSS or d[4] > CROSS then return bad() end
        if not validPin(d[5], d[3]) or not validPin(d[6], d[4]) then return bad() end
        ring[k] = { cell = cell, from = d[3], to = d[4], fromPin = d[5], toPin = d[6] }
    end
    local h = g.board.history
    for k = 0, v[14] - 1 do h.moves[k + 1] = ring[(v[13] + k) % DEPTH] end
    h.cursor = v[15]
    -- A history move that names a given or a square off this grid would let undo write over a locked
    -- square, and one that does not replay against these squares would let it write over whatever is there
    -- now, so either way the whole history goes instead.
    for k = 1, #h.moves do
        local m = h.moves[k]
        if not inside(g.puzzle, rowOf(m.cell), colOf(m.cell)) or g.puzzle.given[m.cell] ~= 0 then
            h.moves, h.cursor = {}, 0
            break
        end
    end
    if not historyFits(g.board) then h.moves, h.cursor = {}, 0 end

    if v[1] >= 6 then
        skipSpace()
        for d = 0, math.floor((n * n + 3) / 4) - 1 do
            local digit = hexValue(nextChar())
            if digit < 0 then return bad() end
            for b = 0, 3 do
                local k = 4 * d + b
                if band(digit, 8 / 2 ^ b) ~= 0 then
                    -- Bits past the last square are padding, and a given is never wrong.
                    if k >= n * n or g.puzzle.given[cellIndex(math.floor(k / n), k % n)] ~= 0 then return bad() end
                    g.marked[cellIndex(math.floor(k / n), k % n)] = 1
                end
            end
        end
    end

    -- A game marked solved has to be solved: otherwise a corrupt file would put SOLVED over a board that is not.
    if g.solved and not Game.isSolved(g.puzzle, g.board) then return bad() end
    -- A solved board carries no flags: the solve clears them.
    if g.solved then g.marked = Core.zeros() end
    return { menuLevel = menuLevel, hasGame = true, onBoard = v[4] ~= 0, game = g }
end

return Save
