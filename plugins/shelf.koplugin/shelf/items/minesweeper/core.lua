--[[--
Minesweeper rules. Pure Lua: no KOReader modules. Port of CrossPlay src/apps_local/minesweeper/MinesweeperCore.h.

A game is { cols, rows, mines, cell = { [col] = { [row] = flags } }, rng = { state = uint32 }, status }.
Columns and rows are 0-based, as in the C++. A cell's flags are bits: MINE 1, REVEALED 2, FLAGGED 4.
status: "fresh" (nothing tapped yet: no mines exist), "playing", "won", "lost".

Two properties are built in, not checked for afterwards:
  * The first tap is always safe and always floods: mines are laid AFTER it, excluding that cell and its
    eight neighbours.
  * A revealed zero opens its neighbours (iteratively; a cell is marked when it is queued, not when it is
    taken off the queue, which is the whole correctness of the flood). A flag stops the flood and is never
    torn off by it.
Chording: tap a revealed number that already carries its flags and every remaining neighbour opens, by
calling reveal() on each in turn. A wrong flag can therefore lose, exactly like tapping the cells yourself.

Boards beyond CrossPlay's single 8 x 10 / 10 mines (Core.SIZES) were added for the Verta's bigger screen.
]]

local bit = require("bit")

local Core = {
    MINE = 1,
    REVEALED = 2,
    FLAGGED = 4,
    --- Board sizes. "classic" is CrossPlay's own board.
    SIZES = {
        { id = "small", name = "Small", cols = 6, rows = 8, mines = 6 },
        { id = "classic", name = "Classic", cols = 8, rows = 10, mines = 10 },
        { id = "medium", name = "Medium", cols = 10, rows = 13, mines = 20 },
        { id = "large", name = "Large", cols = 12, rows = 16, mines = 30 },
    },
}
local MINE, REVEALED, FLAGGED = Core.MINE, Core.REVEALED, Core.FLAGGED

function Core.sizeById(id)
    for _i, s in ipairs(Core.SIZES) do if s.id == id then return s end end
    return Core.SIZES[2]
end

--- Next value of CrossPlay's 32-bit xorshift, 0..2^32-1. `rng` is { state = n }.
function Core.nextRandom(rng)
    local s = rng.state
    if s == 0 then s = bit.tobit(0x9E3779B9) end
    s = bit.bxor(s, bit.lshift(s, 13))
    s = bit.bxor(s, bit.rshift(s, 17))
    s = bit.bxor(s, bit.lshift(s, 5))
    rng.state = s
    return s % 4294967296
end

function Core.inside(g, col, row) return col >= 0 and col < g.cols and row >= 0 and row < g.rows end

function Core.has(g, col, row, flag)
    return Core.inside(g, col, row) and bit.band(g.cell[col][row], flag) ~= 0
end

--- A fresh board: no mines yet (they are laid by the first reveal).
function Core.new(cols, rows, mines, seed)
    local g = { cols = cols, rows = rows, mines = mines, cell = {}, rng = { state = 0 }, status = "fresh" }
    Core.start(g, seed or 1)
    return g
end

function Core.start(g, seed)
    for c = 0, g.cols - 1 do
        g.cell[c] = {}
        for r = 0, g.rows - 1 do g.cell[c][r] = 0 end
    end
    seed = (seed or 1) % 4294967296
    g.rng = { state = bit.tobit(seed) }
    g.status = "fresh"
end

function Core.neighbouringMines(g, col, row)
    local n = 0
    for dc = -1, 1 do
        for dr = -1, 1 do
            if not (dc == 0 and dr == 0) and Core.has(g, col + dc, row + dr, MINE) then n = n + 1 end
        end
    end
    return n
end

function Core.neighbouringFlags(g, col, row)
    local n = 0
    for dc = -1, 1 do
        for dr = -1, 1 do
            if not (dc == 0 and dr == 0) and Core.has(g, col + dc, row + dr, FLAGGED) then n = n + 1 end
        end
    end
    return n
end

-- Lays the mines, avoiding the tapped cell and everything touching it.
local function layMines(g, safeCol, safeRow)
    local cells = g.cols * g.rows
    local placed = 0
    while placed < g.mines do
        local roll = Core.nextRandom(g.rng) % cells
        local col = roll % g.cols
        local row = math.floor(roll / g.cols)
        local cell = g.cell[col][row]
        if bit.band(cell, MINE) == 0 then
            local dc, dr = col - safeCol, row - safeRow
            if not (dc >= -1 and dc <= 1 and dr >= -1 and dr <= 1) then
                g.cell[col][row] = bit.bor(cell, MINE)
                placed = placed + 1
            end
        end
    end
end
Core.layMines = layMines

function Core.flagCount(g)
    local n = 0
    for c = 0, g.cols - 1 do
        for r = 0, g.rows - 1 do
            if bit.band(g.cell[c][r], FLAGGED) ~= 0 then n = n + 1 end
        end
    end
    return n
end

function Core.revealedCount(g)
    local n = 0
    for c = 0, g.cols - 1 do
        for r = 0, g.rows - 1 do
            if bit.band(g.cell[c][r], REVEALED) ~= 0 then n = n + 1 end
        end
    end
    return n
end

-- Every cell that is not a mine has been revealed (derived, never counted as we go).
local function allSafeCellsRevealed(g)
    for c = 0, g.cols - 1 do
        for r = 0, g.rows - 1 do
            local cell = g.cell[c][r]
            if bit.band(cell, MINE) == 0 and bit.band(cell, REVEALED) == 0 then return false end
        end
    end
    return true
end
Core.allSafeCellsRevealed = allSafeCellsRevealed

-- Reveals a cell and floods outward through every zero. A flag stops the flood.
local function floodFrom(g, startCol, startRow)
    local blocked = bit.bor(REVEALED, FLAGGED)
    if bit.band(g.cell[startCol][startRow], blocked) ~= 0 then return end
    g.cell[startCol][startRow] = bit.bor(g.cell[startCol][startRow], REVEALED)
    local qc, qr = { startCol }, { startRow }
    local head, tail = 1, 1
    while head <= tail do
        local col, row = qc[head], qr[head]
        head = head + 1
        if Core.neighbouringMines(g, col, row) == 0 then
            for dc = -1, 1 do
                for dr = -1, 1 do
                    if not (dc == 0 and dr == 0) then
                        local nc, nr = col + dc, row + dr
                        if Core.inside(g, nc, nr) and bit.band(g.cell[nc][nr], blocked) == 0 then
                            g.cell[nc][nr] = bit.bor(g.cell[nc][nr], REVEALED)
                            tail = tail + 1
                            qc[tail], qr[tail] = nc, nr
                        end
                    end
                end
            end
        end
    end
end

function Core.over(g) return g.status == "won" or g.status == "lost" end

--- Whether a tap on this cell would reveal anything.
function Core.canReveal(g, col, row)
    if not Core.inside(g, col, row) then return false end
    if Core.over(g) then return false end
    return bit.band(g.cell[col][row], bit.bor(REVEALED, FLAGGED)) == 0
end

--- Reveals a cell and settles the outcome. Returns false and changes nothing when the tap is not legal.
function Core.reveal(g, col, row)
    if not Core.canReveal(g, col, row) then return false end
    if g.status == "fresh" then
        layMines(g, col, row)
        g.status = "playing"
    end
    if bit.band(g.cell[col][row], MINE) ~= 0 then
        g.cell[col][row] = bit.bor(g.cell[col][row], REVEALED)
        g.status = "lost"
        g.struck = { col, row }
        return true
    end
    floodFrom(g, col, row)
    if allSafeCellsRevealed(g) then g.status = "won" end
    return true
end

--- Chording: a revealed number whose flag count equals it opens every remaining neighbour.
-- A count that does not match does nothing (returns false). Wrong flags can lose.
function Core.chord(g, col, row)
    if not Core.inside(g, col, row) then return false end
    if g.status ~= "playing" then return false end
    if bit.band(g.cell[col][row], REVEALED) == 0 then return false end
    if Core.neighbouringFlags(g, col, row) ~= Core.neighbouringMines(g, col, row) then return false end
    local changed = false
    for dc = -1, 1 do
        for dr = -1, 1 do
            if not (dc == 0 and dr == 0) and Core.reveal(g, col + dc, row + dr) then changed = true end
        end
    end
    return changed
end

--- Plants or lifts a flag. Never on a revealed cell, never once the game is settled.
function Core.toggleFlag(g, col, row)
    if not Core.inside(g, col, row) then return false end
    if Core.over(g) then return false end
    if bit.band(g.cell[col][row], REVEALED) ~= 0 then return false end
    g.cell[col][row] = bit.bxor(g.cell[col][row], FLAGGED)
    return true
end

--- Mines minus flags planted (negative when over-flagged).
function Core.minesRemaining(g) return g.mines - Core.flagCount(g) end

--- One tap of the dig tool: a covered cell opens, a revealed number that carries its flags chords.
function Core.dig(g, col, row)
    if Core.reveal(g, col, row) then return true end
    return Core.chord(g, col, row)
end

--- Flat list of cell bytes (column-major) for saving.
function Core.pack(g)
    local out = {}
    for c = 0, g.cols - 1 do
        for r = 0, g.rows - 1 do out[#out + 1] = g.cell[c][r] end
    end
    return { cols = g.cols, rows = g.rows, mines = g.mines, cells = out, rng = g.rng.state, status = g.status, struck = g.struck }
end

--- Rebuilds a game from Core.pack data, or nil when it is not consistent.
function Core.unpack(data)
    if type(data) ~= "table" or type(data.cells) ~= "table" then return nil end
    local cols, rows, mines = data.cols, data.rows, data.mines
    if type(cols) ~= "number" or type(rows) ~= "number" or type(mines) ~= "number" then return nil end
    if cols < 2 or rows < 2 or cols * rows ~= #data.cells or mines < 1 or mines > cols * rows - 9 then return nil end
    local g = Core.new(cols, rows, mines, 1)
    local i = 0
    local mine_count = 0
    for c = 0, cols - 1 do
        for r = 0, rows - 1 do
            i = i + 1
            local v = data.cells[i]
            if type(v) ~= "number" or v < 0 or v > 7 then return nil end
            g.cell[c][r] = v
            if bit.band(v, MINE) ~= 0 then mine_count = mine_count + 1 end
        end
    end
    if data.status ~= "fresh" and data.status ~= "playing" and data.status ~= "won" and data.status ~= "lost" then return nil end
    if data.status ~= "fresh" and mine_count ~= mines then return nil end
    if data.status == "fresh" and mine_count ~= 0 then return nil end
    g.status = data.status
    g.rng = { state = bit.tobit(data.rng or 1) }
    g.struck = data.struck
    return g
end

return Core
