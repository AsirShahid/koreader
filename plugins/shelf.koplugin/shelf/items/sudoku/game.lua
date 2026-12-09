--[[--
The Sudoku game the player touches: puzzle, pencil marks, undo, hints and records. Port of CrossPlay's
SudokuGame.h. Pure Lua.

There is ONE way a cell changes by tap, `tapCell`: it writes, overwrites, clears or picks a clue's digit
up, because which of those happens is a fact about the cell, not about a mode. A note is only ever edited
by the player: placing a 5 does not strike 5 from its peers' notes; `visibleNotes` hides digits a cell can
no longer take at draw time, so undo stays one cell wide.

A game is plain data (so it can be saved as is):
  { puzzle = { given, solution, level, hardest, clues, seed }, entry = {81}, note = {81}, undo = {...},
    armed = digit, hint_cell, hint_digit, hint_technique, hints_used, solved, elapsed_ms }
]]

local Core = require("shelf/items/sudoku/core")
local bit = require("bit")

local Game = {}

Game.UNDO_DEPTH = 24
Game.NO_CELL = 0

local PEERS = Core.PEERS
local arePeers = Core.arePeers

function Game.new(puzzle)
    local game = {
        puzzle = puzzle,
        entry = {}, note = {}, undo = {},
        armed = 1,
        hint_cell = 0, hint_digit = 0, hint_technique = 0, hints_used = 0,
        solved = false,
        elapsed_ms = 0,
    }
    for cell = 1, 81 do game.entry[cell] = 0; game.note[cell] = 0 end
    -- The scarcest digit is the one worth starting on.
    local scarcest, fewest = 1, 10
    for digit = 1, 9 do
        local placed = Game.placedCount(game, digit)
        if placed < fewest then fewest, scarcest = placed, digit end
    end
    game.armed = scarcest
    return game
end

--- What a cell shows: its clue if it has one, otherwise the player's digit.
function Game.valueAt(game, cell)
    local g = game.puzzle.given[cell]
    if g ~= 0 then return g end
    return game.entry[cell]
end

function Game.isGiven(game, cell) return game.puzzle.given[cell] ~= 0 end

--- Digits already taken by a cell's peers (mask).
function Game.takenAround(game, cell)
    local taken = 0
    local peers = PEERS[cell]
    for i = 1, 20 do
        local v = Game.valueAt(game, peers[i])
        if v ~= 0 then taken = bit.bor(taken, Core.bitFor(v)) end
    end
    return taken
end

--- Pencilled marks worth drawing: what was pencilled minus what a peer has since taken.
function Game.visibleNotes(game, cell)
    if Game.valueAt(game, cell) ~= 0 then return 0 end
    return bit.band(game.note[cell], bit.bnot(Game.takenAround(game, cell)))
end

--- A digit that clashes with a peer. The whole of the game's mistake feedback: derivable from the board
-- alone, and it never reveals the answer.
function Game.isClashing(game, cell)
    local v = Game.valueAt(game, cell)
    if v == 0 then return false end
    local peers = PEERS[cell]
    for i = 1, 20 do
        if Game.valueAt(game, peers[i]) == v then return true end
    end
    return false
end

function Game.emptyCount(game)
    local n = 0
    for cell = 1, 81 do if Game.valueAt(game, cell) == 0 then n = n + 1 end end
    return n
end

--- How many of one digit are on the board, clues included (nine means the digit is finished).
function Game.placedCount(game, digit)
    local n = 0
    for cell = 1, 81 do if Game.valueAt(game, cell) == digit then n = n + 1 end end
    return n
end

--- First of the player's digits that disagrees with the answer, or 0. Only HINT reads this.
function Game.firstWrong(game)
    for cell = 1, 81 do
        if game.entry[cell] ~= 0 and game.entry[cell] ~= game.puzzle.solution[cell] then return cell end
    end
    return 0
end

function Game.isSolved(game)
    for cell = 1, 81 do
        if Game.valueAt(game, cell) ~= game.puzzle.solution[cell] then return false end
    end
    return true
end

local function pushUndo(game, cell)
    game.undo[#game.undo + 1] = { cell = cell, entry = game.entry[cell], note = game.note[cell] }
    if #game.undo > Game.UNDO_DEPTH then table.remove(game.undo, 1) end
end

function Game.canUndo(game) return #game.undo > 0 end

function Game.undoOnce(game)
    local n = #game.undo
    if n == 0 then return false end
    local change = game.undo[n]
    game.undo[n] = nil
    game.entry[change.cell] = change.entry
    game.note[change.cell] = change.note
    game.solved = false
    return true
end

local function clearHintIfSpent(game)
    if game.hint_cell == 0 then return end
    if Game.valueAt(game, game.hint_cell) ~= 0 then
        game.hint_cell = 0
        game.hint_digit = 0
    end
end

--- A tap on a cell. Every case does something:
--   a clue -> pick that digit up (the pad arms it);  holds the armed digit -> clear it;
--   holds another -> overwrite with the armed digit;  empty -> write the armed digit.
function Game.tapCell(game, cell)
    if Game.isGiven(game, cell) then
        game.armed = game.puzzle.given[cell]
        return
    end
    pushUndo(game, cell)
    if game.entry[cell] == game.armed then
        game.entry[cell] = 0
    else
        game.entry[cell] = game.armed
    end
    game.note[cell] = 0
    clearHintIfSpent(game)
    if Game.isSolved(game) then game.solved = true end
end

--- A hold on a cell pencils the armed digit in, or rubs it out.
function Game.holdCell(game, cell)
    if Game.isGiven(game, cell) then
        game.armed = game.puzzle.given[cell]
        return
    end
    pushUndo(game, cell)
    game.entry[cell] = 0
    game.note[cell] = bit.bxor(game.note[cell], Core.bitFor(game.armed))
    game.solved = false
end

--- HINT: names a cell and the rule, never the digit. A wrong digit is reported first (any deduction made
-- past a wrong digit is a lie). Returns "wrong", "found" or "none" and records it in the game.
function Game.takeHint(game)
    local wrong = Game.firstWrong(game)
    if wrong ~= 0 then
        game.hint_cell = wrong
        game.hint_digit = 0
        game.hints_used = game.hints_used + 1
        return "wrong", wrong
    end
    local board = {}
    for cell = 1, 81 do board[cell] = Game.valueAt(game, cell) end
    local hint = Core.nextHint(board, Core.ceilingFor(Core.EXPERT))
    if not hint then return "none" end
    game.hint_cell = hint.cell
    game.hint_digit = hint.digit
    game.hint_technique = hint.technique
    game.hints_used = game.hints_used + 1
    return "found", hint.cell, hint.technique
end

-- Records -----------------------------------------------------------------------

function Game.newRecord()
    return { solved = { [0] = 0, 0, 0, 0 }, best_ms = { [0] = 0, 0, 0, 0 }, hints_taken = 0 }
end

--- Adds a finished puzzle. A solve leaning on hints does not set a best time. Returns true on a new best.
function Game.recordSolve(record, level, elapsed_ms, hints_used)
    record.solved[level] = record.solved[level] + 1
    local best = false
    if hints_used == 0 and (record.best_ms[level] == 0 or elapsed_ms < record.best_ms[level]) then
        record.best_ms[level] = elapsed_ms
        best = true
    end
    record.hints_taken = record.hints_taken + hints_used
    return best
end

function Game.totalSolved(record)
    local t = 0
    for level = 0, 3 do t = t + record.solved[level] end
    return t
end

--- Compact save: the clues, the player's digits and marks as strings (the answer is re-derived on load).
function Game.serialize(game)
    local given, entry, note = {}, {}, {}
    for cell = 1, 81 do
        given[cell] = tostring(game.puzzle.given[cell])
        entry[cell] = tostring(game.entry[cell])
        note[cell] = string.format("%03X", game.note[cell])
    end
    local undo = {}
    for i, c in ipairs(game.undo) do undo[i] = { c.cell, c.entry, c.note } end
    return {
        given = table.concat(given), entry = table.concat(entry), note = table.concat(note), undo = undo,
        armed = game.armed, hint_cell = game.hint_cell, hint_digit = game.hint_digit,
        hint_technique = game.hint_technique, hints_used = game.hints_used,
        solved = game.solved, elapsed_ms = game.elapsed_ms,
    }
end

--- Rebuilds a game from `serialize` output; nil when the data is corrupt. The answer and the level are
-- re-derived from the clues, so nothing in the file can disagree with the puzzle.
function Game.deserialize(s)
    if type(s) ~= "table" or type(s.given) ~= "string" or #s.given ~= 81 or type(s.entry) ~= "string" or #s.entry ~= 81
        or type(s.note) ~= "string" or #s.note ~= 243 then
        return nil
    end
    local given = {}
    for cell = 1, 81 do
        local d = tonumber(s.given:sub(cell, cell))
        if not d then return nil end
        given[cell] = d
    end
    local puzzle = Core.puzzleFromClues(given)
    if not puzzle then return nil end
    local game = Game.new(puzzle)
    for cell = 1, 81 do
        local e = tonumber(s.entry:sub(cell, cell))
        local n = tonumber(s.note:sub(cell * 3 - 2, cell * 3), 16)
        if not e or not n then return nil end
        game.entry[cell] = given[cell] ~= 0 and 0 or e
        game.note[cell] = bit.band(n, 0x1FF)
    end
    for _i, c in ipairs(type(s.undo) == "table" and s.undo or {}) do
        if type(c) == "table" and c[1] and c[1] >= 1 and c[1] <= 81 then
            game.undo[#game.undo + 1] = { cell = c[1], entry = c[2] or 0, note = c[3] or 0 }
        end
    end
    while #game.undo > Game.UNDO_DEPTH do table.remove(game.undo, 1) end
    game.armed = (type(s.armed) == "number" and s.armed >= 1 and s.armed <= 9) and s.armed or game.armed
    game.hint_cell = (type(s.hint_cell) == "number" and s.hint_cell >= 1 and s.hint_cell <= 81) and s.hint_cell or 0
    game.hint_digit = tonumber(s.hint_digit) or 0
    game.hint_technique = tonumber(s.hint_technique) or 0
    game.hints_used = tonumber(s.hints_used) or 0
    game.elapsed_ms = tonumber(s.elapsed_ms) or 0
    game.solved = s.solved == true and Game.isSolved(game)
    return game
end

return Game
