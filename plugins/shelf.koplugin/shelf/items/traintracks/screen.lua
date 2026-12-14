--[[--
Train Tracks screen. Port of CrossPlay's TrainTracksActivity and TrainTracksScreens (one device).

Lay one railway between the two stations; the numbers say how many squares of track each row and column holds.

Views (as upstream):
  menu    the front door while a puzzle is unfinished: the puzzle at a glance, Continue and New puzzle
  new     pick a difficulty, see the puzzle it dealt (laid in the background), play it; with no unfinished puzzle
          this is the front door
  howto   four pages, each a sentence over a 4x4 board drawn by the same code as the real one
  board   the puzzle: column clues, the grid with row clues on its left, CHECK, HINT, UNDO, REDO

Input on the board: a tap lays track (automatic piece), the next tap leaves the piece undecided (question mark),
each tap after that gives the next of the six pieces; a hold takes a square back a step (track or cross to empty,
empty to a cross). Page buttons: back is undo, forward is redo (in how to play they turn the page).
The puzzle in progress is saved on every move; reopening the game puts you back on the board.
]]

local Core = require("shelf/items/traintracks/core")
local Draw = require("shelf/lib/draw")
local Game = require("shelf/items/traintracks/game")
local GameScreen = require("shelf/lib/screen")
local Generator = require("shelf/items/traintracks/generator")
local Save = require("shelf/items/traintracks/save")
local Solver = require("shelf/items/traintracks/solver")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local bit = require("bit")
local band = bit.band
local BIT, DROW, DCOL = Core.BIT, Core.DROW, Core.DCOL
local TRACK, EMPTY, CROSS = Core.TRACK, Core.EMPTY, Core.CROSS
local PIN_UNKNOWN = Core.PIN_UNKNOWN
local MAX, CELLS = Core.MAX_SIZE, Core.MAX_CELLS
local cellIndex, rowOf, colOf = Core.cellIndex, Core.rowOf, Core.colOf

local TrainTracks = GameScreen:extend{
    item_id = "traintracks",
    title = _("Train Tracks"),
    rules = _([[Lay one unbroken track between the two stations. The number beside each row and above each column says how many squares of that line hold track.

The track is one path: it never branches, crosses or loops, and it passes through each square at most once. Grey squares are given: their piece is fixed.

Tap an empty square to lay track. Tap again to leave the piece undecided (a question mark), and again to try each of the six pieces. Hold a square to take it back a step: track or a cross goes to empty, and an empty square becomes a cross (a note that there is no track there).

A number with a box round it means that line is met. A filled number means it has too many.

Check marks every square that is wrong. Hint lays one correct square. A puzzle counts as a clean win with no hints and no checks.

The puzzle in progress is saved when you leave. Page buttons: back is undo, forward is redo.]]),
}

local LEVEL_NAMES = { [0] = _("Easy"), _("Medium"), _("Hard") }
local LEVEL_SIZES = { [0] = "6 x 6", "8 x 8", "10 x 10" }
local HOW_PAGES = 4
local DEAL_BUDGET = 0.15      -- seconds of CPU a deal may spend before a bundled puzzle is used (see generator.lua)
local MAX_ELAPSED_STEP = 300  -- seconds of idle time one tick may add to the clock

-- State ---------------------------------------------------------------------------------------------------------

function TrainTracks:setup()
    self.work = Generator.newWork()
    self.scratch = Solver.new()
    self.menu_level = 0
    self.game = nil
    self.preview = nil
    self.hint_cell = nil
    self.notice = nil
    self.how_page = 1
    self.deal = nil
    self.last_tick = os.time()
    local saved = Store.load(self.item_id)
    local state = saved and Save.read(saved.text, self.work)
    if saved and not state and type(saved.menu_level) == "number" and saved.menu_level >= 0 and saved.menu_level <= 2 then
        self.menu_level = saved.menu_level   -- a bad game keeps the remembered difficulty
    end
    local on_board = false
    if state then
        self.menu_level = state.menuLevel
        if state.hasGame then
            self.game = state.game
            on_board = state.onBoard and not self.game.solved
        end
    end
    if on_board then
        self.view = Game.BOARD
    else
        self.view = Game.frontDoor(self:unfinished())
        if self.view == Game.NEWGAME then self:startPreview(self.menu_level) end
    end
    self.status = self:statusText()
end

function TrainTracks:unfinished()
    return self.game ~= nil and not self.game.solved
end

function TrainTracks:statusText()
    if self.view == Game.BOARD and self.game then
        if self.game.solved then return string.format(_("Solved, %s"), LEVEL_NAMES[self.game.level]) end
        return string.format(_("%s, %s"), LEVEL_NAMES[self.game.level], LEVEL_SIZES[self.game.level])
    elseif self.view == Game.MENU then
        return _("In progress")
    elseif self.view == Game.HOWTO then
        return string.format(_("How to play, %d of %d"), self.how_page, HOW_PAGES)
    end
    return _("New puzzle")
end

--- Adds the time since the last tick to the running puzzle's clock (idle gaps are capped).
function TrainTracks:tick()
    local now = os.time()
    local g = self.game
    if self.view == Game.BOARD and g and not g.solved then
        g.elapsed = g.elapsed + math.max(0, math.min(now - self.last_tick, MAX_ELAPSED_STEP))
    end
    self.last_tick = now
end

function TrainTracks:save()
    self:tick()
    local g = self.game
    Store.save(self.item_id, {
        menu_level = self.menu_level,
        text = Save.write{
            menuLevel = self.menu_level, hasGame = g ~= nil, onBoard = self.view == Game.BOARD and g ~= nil and not g.solved,
            game = g,
        },
    })
end

-- Navigation ----------------------------------------------------------------------------------------------------

--- Switches view, rebuilds the footer for it and repaints in full (every screen change is a full refresh).
function TrainTracks:go(view)
    if view ~= Game.NEWGAME and view ~= Game.HOWTO then self:cancelDeal() end
    if view == Game.NEWGAME and self.view == Game.HOWTO then self:resumeDeal() end
    self.view = view
    self.notice = nil
    self.last_tick = os.time()
    self.status = self:statusText()
    self:rebuild()
    self:setStatus(self.status)
    self:refresh("full")
end

function TrainTracks:goToFrontDoor()
    if self:unfinished() then
        self:go(Game.MENU)
    else
        self:enterNewGame(self.menu_level)
    end
end

function TrainTracks:enterNewGame(level)
    self:startPreview(level, nil, true)
    self:go(Game.NEWGAME)
end

--- The Back key walks toward the front door and leaves from it.
function TrainTracks:onShelfClose()
    if self.setup_error or Game.leavesApp(self.view, self:unfinished()) then
        self:close()
        return true
    end
    local from = self.view
    local to = Game.back(from, self:unfinished())
    if to == Game.NEWGAME and from ~= Game.HOWTO then
        self:enterNewGame(from == Game.BOARD and self.game and self.game.level or self.menu_level)
    else
        self:go(to)
    end
    self:save()
    return true
end

-- Dealing -------------------------------------------------------------------------------------------------------

local function randomSeed()
    local t = os.time() * 1000 + math.floor((os.clock() * 1e6) % 1000)
    return (Core.mul32(t % 4294967296, 2654435761) + 1) % 4294967296
end

--- Starts laying a puzzle at `level` (optionally from a given seed) one attempt per tick, so the screen stays
-- responsive; until it lands Play puzzle reads "Laying track" and is off.
function TrainTracks:startPreview(level, seed, quiet)
    self:cancelDeal()
    self.menu_level = level
    self.preview = nil
    self.deal = Generator.newDeal(level, seed or randomSeed(), self.work, DEAL_BUDGET)
    self.deal_timer = self:later(0.05, function() self:stepDeal() end)
    if self.title_bar and not quiet then
        self:rebuild()
        self:refresh("full")
    end
end

function TrainTracks:cancelDeal()
    if self.deal_timer then self:cancel(self.deal_timer) end
    self.deal_timer = nil
end

function TrainTracks:resumeDeal()
    if self.deal and not self.deal.done and not self.deal_timer then
        self.deal_timer = self:later(0.05, function() self:stepDeal() end)
    end
end

function TrainTracks:stepDeal()
    self.deal_timer = nil
    local deal = self.deal
    if not deal or deal.done or self.view ~= Game.NEWGAME then return end
    local made = Generator.stepDeal(deal)
    if not deal.done then
        self.deal_timer = self:later(0.02, function() self:stepDeal() end)
        return
    end
    if made then self.preview = Game.new(made) end
    self:rebuild()
    self:refresh("full")
end

--- PLAY PUZZLE: the one place the saved puzzle is replaced.
function TrainTracks:playPreview()
    if not self.preview then return end
    self.game = self.preview
    self.preview = nil
    self.hint_cell = nil
    self:go(Game.BOARD)
    self:save()
end

-- Moves ---------------------------------------------------------------------------------------------------------

--- Every change to the board: the hint mark and the notice answer only the move they were about, so they go;
-- CHECK's flags stay until the next CHECK or the solve. Then, did that change finish the puzzle?
-- Returns true when it did.
function TrainTracks:afterMove()
    self:tick()
    local g = self.game
    self.hint_cell = nil
    self.notice = nil
    Core.settle(g.board, g.puzzle)
    if Game.isSolved(g.puzzle, g.board, self.scratch) then
        Game.tidySolved(g.board, g.puzzle)
        g.solved = true
        g.marked = Core.zeros()
        return true
    end
    return false
end

--- Repaint after a move: a fast body refresh, or a full one (with the footer swapped) on the solve.
function TrainTracks:afterChange(solved)
    self:save()
    if solved then
        self:rebuild()
        self:setStatus(self:statusText())
        self:refresh("full")
    else
        self:refreshBody("fast")
    end
end

function TrainTracks:tapSquare(row, col)
    local g = self.game
    if not g or g.solved or not Core.tapCell(g.board, g.puzzle, row, col) then return false end
    self:afterChange(self:afterMove())
    return true
end

function TrainTracks:holdSquare(row, col)
    local g = self.game
    if not g or g.solved or not Core.holdCell(g.board, g.puzzle, row, col) then return false end
    self:afterChange(self:afterMove())
    return true
end

function TrainTracks:undo()
    local g = self.game
    if self.view ~= Game.BOARD or not g or g.solved then return false end
    if Core.undo(g.board) < 0 then return false end
    self:afterChange(self:afterMove())
    return true
end

function TrainTracks:redo()
    local g = self.game
    if self.view ~= Game.BOARD or not g or g.solved then return false end
    if Core.redo(g.board) < 0 then return false end
    self:afterChange(self:afterMove())
    return true
end

function TrainTracks:check()
    local g = self.game
    if self.view ~= Game.BOARD or not g or g.solved then return end
    self:tick()
    if g.checks < 65535 then g.checks = g.checks + 1 end
    self.hint_cell = nil
    local count, wrong = Game.checkBoard(g.puzzle, g.board)
    g.marked = wrong
    self.notice = count == 0 and _("Nothing wrong so far") or string.format(_("%d wrong"), count)
    self:save()
    self:refreshBody("fast")
end

function TrainTracks:hint()
    local g = self.game
    if self.view ~= Game.BOARD or not g or g.solved then return end
    local found = Game.findHint(g.puzzle, g.board, self.scratch)
    if Game.hintSolves(g, found, self.scratch) then
        -- The last move is the player's. Not counted: no help was given, and nothing on the board changed.
        self.hint_cell = nil
        self.notice = _("The last move is yours")
        self:refreshBody("fast")
        return
    end
    if not Game.applyHint(g, found) then return end
    if g.hints < 65535 then g.hints = g.hints + 1 end
    g.marked[found.cell] = 0   -- the hinted square is right now, so its CHECK flag has nothing left to say
    local solved = self:afterMove()
    if not solved then
        self.hint_cell = found.cell
        self.notice = string.format(_("Hint %d"), g.hints)
    end
    self:afterChange(solved)
end

-- Geometry ------------------------------------------------------------------------------------------------------

-- The board's pieces, in body-local pixels. clues: leave room for the clue numbers left of and above the grid.
local function frameWidth() return math.max(3, Draw.S(2.5)) end
local function stationBand() return Draw.S(8) end
local function clueWidth() return Draw.S(40) end
local function clueHeight() return Draw.S(32) end
local function maxCell() return Draw.S(80) end
local function statusHeight() return Draw.S(50) end

--- The play board: as wide as the body allows once the row clues, the two stations and the frame have their
-- room, and no taller than the body leaves after the status band. Returns the geometry table.
function TrainTracks:boardGeometry(w, h, n)
    local side = Draw.S(4)
    local frame, tab = frameWidth(), stationBand()
    local cw, ch = clueWidth(), clueHeight()
    local by_w = math.floor((w - 2 * side - cw - 2 * tab - 2 * frame) / n)
    local by_h = math.floor((h - Draw.S(6) - ch - 2 * tab - 2 * frame - statusHeight() - Draw.S(8)) / n)
    local cell = math.max(10, math.min(by_w, by_h, maxCell()))
    local block_w = cw + 2 * tab + 2 * frame + n * cell
    local block_h = ch + 2 * tab + 2 * frame + n * cell + Draw.S(8) + statusHeight()
    local rx = math.floor((w - block_w) / 2)
    local ry = math.max(Draw.S(3), math.floor((h - block_h) / 2))
    local g = { n = n, cell = cell, frame = frame, tab = tab, clue_w = cw, clue_h = ch, clues = true }
    g.row_clue_x = rx
    g.col_clue_y = ry
    g.grid_x = rx + cw + tab + frame
    g.grid_y = ry + ch + tab + frame
    g.status_y = g.grid_y + n * cell + frame + tab + Draw.S(8)
    g.status_h = statusHeight()
    return g
end

--- A board of n squares centred in a room, with or without clue gutters (for the pictures on the front door,
-- the new puzzle screen and the how to play pages).
function TrainTracks:fitGeometry(rx, ry, rw, rh, n, clues, max_cell)
    local frame, tab = frameWidth(), stationBand()
    local left, top = clues and clueWidth() or 0, clues and clueHeight() or 0
    local pad = tab + frame
    local across, down = rw - left - 2 * pad, rh - top - 2 * pad
    local cell = math.max(8, math.min(math.floor(math.min(across, down) / n), max_cell or maxCell()))
    local side = n * cell
    local g = { n = n, cell = cell, frame = frame, tab = tab, clue_w = clueWidth(), clue_h = clueHeight(), clues = clues }
    g.row_clue_x = rx + math.floor((rw - (left + 2 * pad + side)) / 2)
    g.grid_x = g.row_clue_x + left + pad
    g.col_clue_y = ry + math.floor((rh - (top + 2 * pad + side)) / 2)
    g.grid_y = g.col_clue_y + top + pad
    return g
end

local function cellAt(g, lx, ly)
    if lx < g.grid_x or ly < g.grid_y then return nil end
    local c = math.floor((lx - g.grid_x) / g.cell)
    local r = math.floor((ly - g.grid_y) / g.cell)
    if c >= g.n or r >= g.n then return nil end
    return r, c
end

-- Drawing -------------------------------------------------------------------------------------------------------

local COS = { [0] = 1, 0.966, 0.866, 0.707, 0.5, 0.259, 0 }

local function toward(x, y, dir, dist) return x + DCOL[dir] * dist, y + DROW[dir] * dist end

--- The rail through a square from its connection mask: a double rail with sleepers across it. A straight runs
-- edge to edge; a curve is a quarter circle (radius half a square, centred on the corner the two connections
-- share) drawn as two arcs. Two sleepers a square, a quarter of the way in from each end (on a curve, a third
-- and two thirds of the way round, along the radius).
local function drawRail(bb, x, y, cell, mask)
    local cx, cy = x + cell / 2, y + cell / 2
    local half = cell / 2
    local t = math.max(3, math.floor(cell * 0.05))      -- rail and sleeper thickness
    local off = cell * 0.10                              -- each rail's distance from the centre line
    local reach = off + cell * 0.05                      -- a sleeper reaches a little past the rails
    if Core.popcount4(mask) ~= 2 then
        if mask == 0 then Draw.rect(bb, cx - cell / 8, cy - cell / 8, cell / 4, cell / 4, Draw.BLACK) end
        return
    end
    local dirs = {}
    for d = 0, 3 do
        if band(mask, BIT[d]) ~= 0 then dirs[#dirs + 1] = d end
    end
    local d0, d1 = dirs[1], dirs[2]
    if d1 == Core.opposite(d0) then
        -- A straight: along d0's axis; the rails sit either side of the centre line.
        local px, py = DCOL[(d0 + 1) % 4], DROW[(d0 + 1) % 4]   -- a step across the track
        local ax, ay = toward(cx, cy, d0, half)
        local bx, by = toward(cx, cy, d1, half)
        for _k, sgn in ipairs({ -1, 1 }) do
            Draw.line(bb, ax + px * off * sgn, ay + py * off * sgn, bx + px * off * sgn, by + py * off * sgn, t, Draw.BLACK)
        end
        for _k, d in ipairs({ d0, d1 }) do
            local tx, ty = toward(cx, cy, d, half / 2)
            Draw.line(bb, tx - px * reach, ty - py * reach, tx + px * reach, ty + py * reach, t, Draw.BLACK)
        end
        return
    end
    local mx, my = toward(cx, cy, d0, half)
    local kx, ky = toward(mx, my, d1, half)   -- the corner both connections share
    local function arc(step, radius)
        local along1, along0 = radius * COS[step], radius * COS[6 - step]
        return kx - DCOL[d1] * along1 - DCOL[d0] * along0, ky - DROW[d1] * along1 - DROW[d0] * along0
    end
    for _k, radius in ipairs({ half - off, half + off }) do
        for step = 0, 5 do
            local ax, ay = arc(step, radius)
            local bx, by = arc(step + 1, radius)
            Draw.line(bb, ax, ay, bx, by, t, Draw.BLACK)
        end
    end
    for _k, step in ipairs({ 2, 4 }) do
        local ax, ay = arc(step, half - reach)
        local bx, by = arc(step, half + reach)
        Draw.line(bb, ax, ay, bx, by, t, Draw.BLACK)
    end
end

local function drawCross(bb, x, y, cell)
    local c = x + cell / 2
    local m = y + cell / 2
    local arm = cell * 0.16
    local t = math.max(4, math.floor(cell * 0.055))
    Draw.line(bb, c - arm, m - arm, c + arm, m + arm, t, Draw.BLACK)
    Draw.line(bb, c - arm, m + arm, c + arm, m - arm, t, Draw.BLACK)
end

-- Track whose piece is undecided: a question mark.
local function drawUnknown(bb, x, y, cell)
    Draw.text(bb, "?", x + cell / 2, y + cell / 2, { size = Draw.px2size(cell * 0.62), bold = true, align = "center", valign = "middle" })
end

-- CHECK's mark: a solid notch in the top-right corner, a quarter of the square on a side.
local function drawWrong(bb, x, y, cell)
    local k = math.floor(cell / 4)
    local right, top = x + cell - 1, y + 1
    for i = 0, k - 1 do
        Draw.rect(bb, right - k + i + 1, top + i, k - i, 1, Draw.BLACK)
    end
end

-- HINT's mark: corner brackets on the square's own grid lines (a fifth of the square to an arm).
local function drawHintMark(bb, x, y, cell)
    local arm = math.floor(cell / 4)
    local t = math.max(5, Draw.S(2.6))
    local half = math.floor(t / 2)
    for _k, cx in ipairs({ x, x + cell }) do
        for _j, cy in ipairs({ y, y + cell }) do
            local sx = cx == x and 1 or -1
            local sy = cy == y and 1 or -1
            Draw.rect(bb, sx > 0 and cx - half or cx - arm, cy - half, arm + half, t, Draw.BLACK)
            Draw.rect(bb, cx - half, sy > 0 and cy - half or cy - arm, t, arm + half, Draw.BLACK)
        end
    end
end

-- The opening in the frame, and the station: a ringed dot on it, as a subway map marks a stop.
local function drawGate(bb, ox, oy, g, gate)
    local x = ox + g.grid_x + gate.col * g.cell
    local y = oy + g.grid_y + gate.row * g.cell
    local s = gate.side
    local cx, cy = x + g.cell / 2, y + g.cell / 2
    local mx, my = toward(cx, cy, s, g.cell / 2)       -- middle of the edge the gate is on
    local gap = g.cell / 2
    local fw = g.frame
    if s == Core.NORTH or s == Core.SOUTH then
        Draw.rect(bb, mx - gap / 2, s == Core.NORTH and my - fw or my, gap, fw, Draw.WHITE)
    else
        Draw.rect(bb, s == Core.WEST and mx - fw or mx, my - gap / 2, fw, gap, Draw.WHITE)
    end
    local rad = g.tab + fw / 2
    local sx, sy = toward(mx, my, s, fw / 2)
    Draw.disc(bb, sx, sy, rad, Draw.BLACK)
    Draw.disc(bb, sx, sy, rad - math.max(3, Draw.S(1.5)) - 1, Draw.WHITE)
end

local function drawClue(bb, slot_x, slot_y, slot_w, slot_h, value, state, size)
    local str = tostring(value)
    local tw, th = Draw.textSize(str, { size = size, bold = true })
    local cx, cy = slot_x + slot_w / 2, slot_y + slot_h / 2
    local cw = math.min(slot_w, tw + Draw.S(10))
    local ch = math.min(slot_h, th + Draw.S(4))
    local fg = Draw.BLACK
    if state == Core.OVER then
        Draw.rect(bb, cx - cw / 2, cy - ch / 2, cw, ch, Draw.BLACK)
        fg = Draw.WHITE
    elseif state == Core.MET then
        Draw.frame(bb, cx - cw / 2, cy - ch / 2, cw, ch, math.max(2, Draw.S(1.2)), Draw.BLACK)
    end
    Draw.text(bb, str, cx, cy, { size = size, bold = true, align = "center", valign = "middle", color = fg })
end

--- One board: frame, squares with their pieces, hairlines, stations and (when g.clues) the clue numbers.
-- marks: { wrong = table, hint_cell = int, solved = bool } (all optional).
local function drawSurface(bb, ox, oy, g, p, b, marks)
    marks = marks or {}
    local n, cell, fw = g.n, g.cell, g.frame
    local gx, gy = ox + g.grid_x, oy + g.grid_y
    local side = n * cell
    -- Frame knocked out: fill solid and paint the playing surface back over it.
    Draw.rect(bb, gx - fw, gy - fw, side + 2 * fw, side + 2 * fw, Draw.BLACK)
    Draw.rect(bb, gx, gy, side, side, Draw.WHITE)
    local shapes
    if marks.solved then
        shapes = p.solution
    else
        shapes = Core.inferShapes(b, p)
    end
    for r = 0, n - 1 do
        for c = 0, n - 1 do
            local i = cellIndex(r, c)
            local x, y = gx + c * cell, gy + r * cell
            -- A given is the board's own material: a grey ground with its real shape drawn on it.
            if p.given[i] ~= 0 then Draw.rect(bb, x, y, cell, cell, Draw.LIGHT) end
            if b.cell[i] == TRACK and b.pin[i] == PIN_UNKNOWN and not marks.solved then
                drawUnknown(bb, x, y, cell)
            elseif b.cell[i] == TRACK then
                drawRail(bb, x, y, cell, shapes[i])
            elseif b.cell[i] == CROSS then
                drawCross(bb, x, y, cell)
            end
            if marks.wrong and marks.wrong[i] ~= 0 then drawWrong(bb, x, y, cell) end
        end
    end
    -- Hairlines after the squares, so no square can overdraw a line.
    local hair = math.max(1, Draw.S(0.8))
    for k = 1, n - 1 do
        Draw.rect(bb, gx + k * cell - math.floor(hair / 2), gy, hair, side, Draw.BLACK)
        Draw.rect(bb, gx, gy + k * cell - math.floor(hair / 2), side, hair, Draw.BLACK)
    end
    -- HINT's brackets go over the hairlines, so they read as heavy corners on the square's own lines.
    if marks.hint_cell then
        drawHintMark(bb, gx + colOf(marks.hint_cell) * cell, gy + rowOf(marks.hint_cell) * cell, cell)
    end
    drawGate(bb, ox, oy, g, p.start)
    drawGate(bb, ox, oy, g, p.finish)
    if not g.clues then return end
    local size = Draw.fitSize("10", g.clue_w - 2, g.clue_h - 2, { bold = true, max = Draw.px2size(g.clue_h * 0.9) })
    for k = 0, n - 1 do
        drawClue(bb, ox + g.row_clue_x, gy + k * cell, g.clue_w, cell, p.rowClue[k],
            Core.clueState(Core.rowCount(b, p, k), p.rowClue[k]), size)
        drawClue(bb, gx + k * cell, oy + g.col_clue_y, cell, g.clue_h, p.colClue[k],
            Core.clueState(Core.colCount(b, p, k), p.colClue[k]), size)
    end
end

--- Corner brackets round a picture, as the chess board is bracketed: the app's own material carrying the
-- player's own data.
local function drawBrackets(bb, x, y, w, h)
    local arm, t = Draw.S(14), math.max(3, Draw.S(1.8))
    Draw.rect(bb, x, y, arm, t, Draw.BLACK); Draw.rect(bb, x, y, t, arm, Draw.BLACK)
    Draw.rect(bb, x + w - arm, y, arm, t, Draw.BLACK); Draw.rect(bb, x + w - t, y, t, arm, Draw.BLACK)
    Draw.rect(bb, x, y + h - t, arm, t, Draw.BLACK); Draw.rect(bb, x, y + h - arm, t, arm, Draw.BLACK)
    Draw.rect(bb, x + w - arm, y + h - t, arm, t, Draw.BLACK); Draw.rect(bb, x + w - t, y + h - arm, t, arm, Draw.BLACK)
end

local function formatClock(seconds)
    seconds = math.floor(seconds)
    local hours = math.floor(seconds / 3600)
    if hours > 0 then
        return string.format("%d:%02d:%02d", hours, math.floor(seconds / 60) % 60, seconds % 60)
    end
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end
TrainTracks.formatClock = formatClock

local function plural(n, one, many) return string.format(n == 1 and one or many, n) end

--- "Clean win", "2 hints", "1 check", "2 hints, 1 check".
function TrainTracks.helpText(hints, checks)
    if hints == 0 and checks == 0 then return _("Clean win") end
    local parts = {}
    if hints > 0 then parts[#parts + 1] = plural(hints, _("%d hint"), _("%d hints")) end
    if checks > 0 then parts[#parts + 1] = plural(checks, _("%d check"), _("%d checks")) end
    return table.concat(parts, ", ")
end

-- A centred line of text that never runs off the body: it steps down in size to fit.
local function fitLine(bb, str, cx, cy, w, px, opts)
    opts = opts or {}
    local size = Draw.fitSize(str, w, math.ceil(px * 1.3), { bold = opts.bold, max = Draw.px2size(px) })
    Draw.text(bb, str, cx, cy, { size = size, bold = opts.bold, align = "center", valign = "middle" })
end

-- Board view -------------------------------------------------------------------------------------------------------

function TrainTracks:paintBoard(bb, x, y, w, h)
    local g = self.game
    local geo = self:boardGeometry(w, h, g.puzzle.size)
    local marks = { solved = g.solved }
    -- A finished board wears no marks: it is the picture of what you did.
    if not g.solved then
        marks.wrong = g.marked
        marks.hint_cell = self.hint_cell
    end
    drawSurface(bb, x, y, geo, g.puzzle, g.board, marks)
    local band_x, band_w = x + Draw.S(6), w - Draw.S(12)
    if g.solved then
        local top = y + geo.status_y
        local time_px = Draw.S(30)
        fitLine(bb, formatClock(g.elapsed), x + w / 2, top + time_px * 0.7, band_w, time_px, { bold = true })
        fitLine(bb, TrainTracks.helpText(g.hints, g.checks), x + w / 2, top + time_px * 1.55 + Draw.S(10), band_w, Draw.S(24))
    elseif self.notice then
        fitLine(bb, self.notice, x + w / 2, y + geo.status_y + geo.status_h / 2, band_w, Draw.S(24), { bold = true })
    end
end

--- The square under a body-local point on the board, or nil.
function TrainTracks:squareAt(lx, ly, w, h)
    if self.view ~= Game.BOARD or not self.game then return nil end
    local geo = self:boardGeometry(w, h, self.game.puzzle.size)
    return cellAt(geo, lx, ly)
end

-- Front door and new puzzle ------------------------------------------------------------------------------------------

function TrainTracks:paintPicture(bb, x, y, w, h, game, brackets)
    local n = game and game.puzzle.size or Generator.spec(self.menu_level).size
    local reach = brackets and Draw.S(10) or Draw.S(6)
    local geo = self:fitGeometry(x + reach, y + reach, w - 2 * reach, h - 2 * reach, n, false)
    if game then
        drawSurface(bb, 0, 0, geo, game.puzzle, game.board, { solved = game.solved })
    else
        -- An empty board while the puzzle is still being laid.
        local side = n * geo.cell
        Draw.rect(bb, geo.grid_x - geo.frame, geo.grid_y - geo.frame, side + 2 * geo.frame, side + 2 * geo.frame, Draw.BLACK)
        Draw.rect(bb, geo.grid_x, geo.grid_y, side, side, Draw.WHITE)
        local hair = math.max(1, Draw.S(0.8))
        for k = 1, n - 1 do
            Draw.rect(bb, geo.grid_x + k * geo.cell - math.floor(hair / 2), geo.grid_y, hair, side, Draw.BLACK)
            Draw.rect(bb, geo.grid_x, geo.grid_y + k * geo.cell - math.floor(hair / 2), side, hair, Draw.BLACK)
        end
    end
    if brackets then
        local pad = geo.tab + geo.frame + reach
        local side = n * geo.cell
        drawBrackets(bb, geo.grid_x - pad, geo.grid_y - pad, side + 2 * pad, side + 2 * pad)
    end
    return geo
end

function TrainTracks:paintMenu(bb, x, y, w, h)
    local g = self.game
    local line_h = Draw.S(34)
    local text = string.format(_("%s puzzle in progress, %s"), LEVEL_NAMES[g.level], formatClock(g.elapsed))
    fitLine(bb, text, x + w / 2, y + line_h, w - Draw.S(16), Draw.S(22), { bold = true })
    Draw.rect(bb, x + Draw.S(8), y + line_h * 1.9, w - Draw.S(16), math.max(2, Draw.S(1)), Draw.BLACK)
    self:paintPicture(bb, x, y + line_h * 2.2, w, h - line_h * 2.2, g, true)
end

function TrainTracks:levelRowLayout(w, h)
    local gap = Draw.S(6)
    local bh = Draw.S(50)
    local margin = Draw.S(8)
    local bw = math.floor((w - 2 * margin - 2 * gap) / 3)
    return { x = margin, y = h - margin - bh, w = bw, h = bh, gap = gap }
end

function TrainTracks:paintNew(bb, x, y, w, h)
    local L = self:levelRowLayout(w, h)
    for level = 0, 2 do
        local bx = x + L.x + level * (L.w + L.gap)
        local on = level == self.menu_level
        Draw.box(bb, bx, y + L.y, L.w, L.h, { fill = on and Draw.BLACK or Draw.WHITE, border = Draw.S(1.5), r = Draw.S(6) })
        Draw.text(bb, LEVEL_NAMES[level], bx + L.w / 2, y + L.y + L.h / 2, {
            size = Draw.px2size(L.h * 0.42), bold = true, align = "center", valign = "middle",
            color = on and Draw.WHITE or Draw.BLACK })
    end
    local room_h = L.y - Draw.S(10)
    self:paintPicture(bb, x, y, w, room_h, self.preview, false)
    if not self.preview then
        Draw.text(bb, _("Laying track\u{2026}"), x + w / 2, y + room_h / 2, { size = Draw.px2size(Draw.S(26)), bold = true, align = "center", valign = "middle" })
    end
end

-- How to play ----------------------------------------------------------------------------------------------------------

-- Faces are 16 characters, row by row: '.' empty, 'T' track, 'x' cross, '?' track with its piece undecided,
-- 'G' a given. Every page has the same given, so the shaded square is there from the first page.
local LESSONS = {
    { above = { _("Connect the stations"), _("with a continuous set"), _("of train tracks") },
      under = { _("Numbers show how many squares"), _("of track in each column or row") },
      face = ".TT." .. "TGT." .. "..TT" .. "...." },
    { above = { _("Tap to lay track,"), _("tap again to change it") },
      under = { _("Hold to clear") },
      face = ".TT." .. "TG.." .. "...." .. "...." },
    { above = { _("Hold an empty box"), _("to cross it out") },
      under = { _("Tap again to mark ?"), _("as possible track") },
      face = "x?T." .. "TG?." .. "x..." .. "xxxx" },
    { above = { _("An outlined number"), _("means met") },
      under = { _("A filled number"), _("means too many") },
      face = ".TT." .. "TGT." .. "...." .. ".T.." },
}
TrainTracks.LESSONS = LESSONS

--- The example puzzle (in from the west at row 1, out to the east at row 2) with a lesson's marks on it.
local function lessonBoard(face)
    local p = Core.newPuzzle()
    local arr = {}
    for k, rc in ipairs({ { 1, 0 }, { 1, 1 }, { 0, 1 }, { 0, 2 }, { 1, 2 }, { 2, 2 }, { 2, 3 } }) do arr[k - 1] = cellIndex(rc[1], rc[2]) end
    Core.buildFromPath(p, 4, arr, 7, Core.WEST, Core.EAST)
    local b = Core.newBoard(p)
    for k = 0, 15 do
        local i = cellIndex(math.floor(k / 4), k % 4)
        local ch = face:sub(k + 1, k + 1)
        if ch == "G" then
            p.given[i] = p.solution[i]
            b.cell[i] = TRACK
        elseif ch == "T" then
            b.cell[i] = TRACK
        elseif ch == "x" then
            b.cell[i] = CROSS
        elseif ch == "?" then
            b.cell[i] = TRACK
            b.pin[i] = PIN_UNKNOWN
        end
    end
    return p, b
end

function TrainTracks:paintHowTo(bb, x, y, w, h)
    local lesson = LESSONS[self.how_page]
    -- One size for every sentence of every page, so the pages read as one set, and every page reserves the
    -- same room above and below its board so the board stands still while the pages turn.
    local longest = ""
    local above_n, under_n = 0, 0
    for _i, l in ipairs(LESSONS) do
        for _j, s in ipairs(l.above) do if #s > #longest then longest = s end end
        for _j, s in ipairs(l.under) do if #s > #longest then longest = s end end
        above_n = math.max(above_n, #l.above)
        under_n = math.max(under_n, #l.under)
    end
    local line_px = Draw.S(30)
    local size = Draw.fitSize(longest, w - Draw.S(24), line_px, { bold = true, max = Draw.px2size(line_px) })
    local _tw, th = Draw.textSize(longest, { size = size, bold = true })
    local line_h = math.floor(th * 1.15)
    local gap = Draw.S(10)
    local top_h, under_h = above_n * line_h, under_n * line_h
    local py = y + gap
    for k, s in ipairs(lesson.above) do
        Draw.text(bb, s, x + w / 2, py + (k - 1) * line_h + line_h / 2, { size = size, bold = true, align = "center", valign = "middle" })
    end
    local uy = y + h - gap - under_h
    for k, s in ipairs(lesson.under) do
        Draw.text(bb, s, x + w / 2, uy + (k - 1) * line_h + line_h / 2, { size = size, bold = true, align = "center", valign = "middle" })
    end
    local p, b = lessonBoard(lesson.face)
    local ry = py + top_h + gap
    local geo = self:fitGeometry(x, ry, w, uy - gap - ry, 4, true, Draw.S(100))
    drawSurface(bb, 0, 0, geo, p, b, {})
end

function TrainTracks:showRules()
    self.how_page = 1
    self:go(Game.HOWTO)
end

-- GameScreen hooks --------------------------------------------------------------------------------------------------------

function TrainTracks:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == Game.BOARD and self.game then
        self:paintBoard(bb, x, y, w, h)
    elseif self.view == Game.MENU and self.game then
        self:paintMenu(bb, x, y, w, h)
    elseif self.view == Game.HOWTO then
        self:paintHowTo(bb, x, y, w, h)
    else
        self:paintNew(bb, x, y, w, h)
    end
end

function TrainTracks:onBodyTap(lx, ly, w, h)
    if self.view == Game.BOARD then
        local r, c = self:squareAt(lx, ly, w, h)
        if r then self:tapSquare(r, c) end
        return false
    elseif self.view == Game.MENU then
        if self.game then self:go(Game.BOARD) end   -- tapping the picture continues
    elseif self.view == Game.NEWGAME then
        local L = self:levelRowLayout(w, h)
        if ly >= L.y - Draw.S(6) and ly <= L.y + L.h + Draw.S(6) then
            for level = 0, 2 do
                local bx = L.x + level * (L.w + L.gap)
                if lx >= bx - L.gap / 2 and lx <= bx + L.w + L.gap / 2 then
                    -- Any difficulty deals again, the one already chosen included: that is how to ask for a
                    -- different puzzle at the same level.
                    self:startPreview(level)
                    return false
                end
            end
        elseif self.preview and ly < L.y then
            self:playPreview()
        end
    end
    return false
end

function TrainTracks:onBodyHold(lx, ly, w, h)
    if self.view ~= Game.BOARD then return false end
    local r, c = self:squareAt(lx, ly, w, h)
    if r then self:holdSquare(r, c) end
    return false
end

function TrainTracks:howPage(delta)
    local nxt = self.how_page + delta
    if nxt < 1 or nxt > HOW_PAGES then return false end
    self.how_page = nxt
    self.status = self:statusText()
    self:rebuild()   -- the footer changes: Previous on or off, Next or Got it
    self:setStatus(self.status)
    self:refresh("full")
    return true
end

function TrainTracks:onKeyNext()
    if self.view == Game.BOARD then self:redo() elseif self.view == Game.HOWTO then self:howPage(1) end
    return false
end

function TrainTracks:onKeyPrev()
    if self.view == Game.BOARD then self:undo() elseif self.view == Game.HOWTO then self:howPage(-1) end
    return false
end

function TrainTracks:getButtons()
    if self.view == Game.BOARD then
        if self.game and self.game.solved then
            return { { text = _("New puzzle"), callback = function() self:enterNewGame(self.game.level) end } }
        end
        return {
            { text = _("Undo"), callback = function() self:undo() end },
            { text = _("Redo"), callback = function() self:redo() end },
            { text = _("Check"), callback = function() self:check() end },
            { text = _("Hint"), callback = function() self:hint() end },
        }
    elseif self.view == Game.MENU then
        return {
            { text = _("Continue"), callback = function() self:go(Game.BOARD) end },
            { text = _("New puzzle"), callback = function() self:enterNewGame(self.menu_level) end },
        }
    elseif self.view == Game.HOWTO then
        local last = self.how_page >= HOW_PAGES
        return {
            { text = _("Previous"), enabled = self.how_page > 1, callback = function() self:howPage(-1) end },
            { text = last and _("Got it") or _("Next"), callback = function()
                if last then self:go(Game.NEWGAME) else self:howPage(1) end
            end },
        }
    end
    return {
        { text = self.preview and _("Play puzzle") or _("Laying track\u{2026}"), enabled = self.preview ~= nil,
          callback = function() self:playPreview() end },
        { text = _("How to play"), callback = function() self.how_page = 1; self:go(Game.HOWTO) end },
    }
end

function TrainTracks:getMenuItems()
    local items = {}
    local function newPuzzle()
        table.insert(items, { text = _("New puzzle"), callback = function()
            self:enterNewGame(self.game and self.game.level or self.menu_level)
        end })
    end
    if self.view == Game.BOARD then
        if not (self.game and self.game.solved) then
            table.insert(items, { text = _("Start screen"), callback = function() self:go(Game.MENU); self:save() end })
        end
        newPuzzle()
    elseif self.view == Game.MENU then
        newPuzzle()
    elseif self.view == Game.NEWGAME and self:unfinished() then
        table.insert(items, { text = _("Back to the puzzle in progress"), callback = function() self:go(Game.MENU) end })
    end
    return items
end

return TrainTracks
