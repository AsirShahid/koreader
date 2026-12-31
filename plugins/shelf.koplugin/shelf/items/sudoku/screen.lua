--[[--
Sudoku screen. Port of CrossPlay's SudokuActivity and SudokuScreens.

Pick a digit on the pad under the grid, then tap cells to write it. Tap your own digit again to clear it,
tap a clue to pick its digit up. Hold a cell (or switch Pencil on) to pencil the digit as a small mark.
Digits that clash with a peer turn black. Hint names a cell you can solve and the rule that proves it.
Page buttons: Forward and Back step the pad digit.

Puzzles are generated on the device by the same technique-graded generator as the C++ app, in short
time slices so the screen stays alive, and every puzzle has exactly one solution and the level it says.
]]

local Core = require("shelf/items/sudoku/core")
local Draw = require("shelf/lib/draw")
local Game = require("shelf/items/sudoku/game")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local bit = require("bit")
local _ = require("gettext")

local LEVEL_LABEL = { [0] = _("Easy"), _("Medium"), _("Hard"), _("Expert") }
local TECHNIQUE_LABEL = {
    [0] = _("nothing"), _("Only digit"), _("Only cell"), _("Locked"), _("Cell pair"), _("Digit pair"),
    _("Cell trio"), _("Digit trio"), _("Rectangle"), _("Y chain"), _("Swordfish"),
}

local Sudoku = GameScreen:extend{
    item_id = "sudoku",
    title = _("Sudoku"),
    rules = _([[Fill the grid so every row, every column and every 3x3 box holds the digits 1 to 9, with no digit twice in any of them.

Writing: pick a digit on the pad under the grid, then tap a cell to write it. Every copy of that digit on the board gets corner marks. Tap a clue to pick up its digit.

Clearing: tap your own digit again to clear it. Tapping a different digit writes over it.

Pencil: hold a cell to pencil the picked digit in as a small mark, and hold again to rub it out. Or switch Pencil on and just tap. Marks hide by themselves when a neighbour takes that digit.

Mistakes: a digit that clashes with another in its row, column or box turns black. A wrong digit that clashes with nothing is not shown, so check your work, or use Hint.

Hint: names a cell you can solve now and the rule that proves it, never the digit itself. If one of your digits is wrong, Hint points at it first. A solve that used hints does not set a best time.

Undo steps back your last 24 changes. The clock runs while you play and is shown at the end.

Levels: Easy needs only singles. Medium adds locked candidates. Hard adds pairs. Expert may need triples, rectangles, Y chains or swordfish. Every puzzle has exactly one solution and needs no guessing.

Page buttons: Forward and Back step the pad digit.]]),
}

local SLICE_SECS = 0.25     -- CPU time spent generating per pass before yielding to the screen

function Sudoku:setup()
    local saved = Store.load(self.item_id) or {}
    self.record = Game.newRecord()
    if type(saved.record) == "table" and type(saved.record.solved) == "table" then
        for level = 0, 3 do
            self.record.solved[level] = tonumber(saved.record.solved[level]) or 0
            self.record.best_ms[level] = tonumber(saved.record.best_ms and saved.record.best_ms[level]) or 0
        end
        self.record.hints_taken = tonumber(saved.record.hints_taken) or 0
    end
    self.level = (saved.level and saved.level >= 0 and saved.level <= 3) and saved.level or Core.EASY
    self.pencil = saved.pencil == true
    self.game = saved.game and Game.deserialize(saved.game) or nil
    self.counted = saved.counted == true
    if self.game and not self.game.solved then self.level = self.game.puzzle.level end
    self.view = "board"
    self.notice = nil
    self.new_best = false
    self.generating = false
    self.rng = { state = (os.time() * 2654435761 + math.floor(os.clock() * 1000000)) % 4294967295 + 1 }
    self.last_tick = os.time()
    if self.game and self.game.solved and not self.counted then self:recordSolve() end
    self.status = self:levelTitle()
    if not self.game then
        self:later(0.3, function() self:askNewPuzzle() end)
    end
    self:tickLoop()
end

function Sudoku:levelTitle()
    if self.game then return LEVEL_LABEL[self.game.puzzle.level] end
    return ""
end

function Sudoku:save()
    self:tick()
    Store.save(self.item_id, {
        game = self.game and Game.serialize(self.game) or nil,
        record = self.record, level = self.level, pencil = self.pencil, counted = self.counted,
    })
end

-- Clock -------------------------------------------------------------------------

function Sudoku:tick()
    local now = os.time()
    local dt = now - (self.last_tick or now)
    self.last_tick = now
    if dt > 0 and self.game and not self.game.solved and not self.generating and self.view == "board" then
        -- Idle time (the device asleep, put down) is capped so it does not count as solving.
        self.game.elapsed_ms = self.game.elapsed_ms + math.min(dt, 60) * 1000
    end
end

function Sudoku:tickLoop()
    self:later(15, function()
        self:tick()
        self:tickLoop()
    end)
end

function Sudoku.formatTime(ms)
    local s = math.floor(ms / 1000)
    local h = math.floor(s / 3600)
    if h > 0 then return string.format("%d:%02d:%02d", h, math.floor(s / 60) % 60, s % 60) end
    return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

-- Starting a puzzle -------------------------------------------------------------

function Sudoku:askNewPuzzle()
    local entries = {}
    for level = 0, 3 do
        local mark = (self.game and self.game.puzzle.level == level and not self.game.solved) and _("  (playing)") or ""
        table.insert(entries, {
            text = LEVEL_LABEL[level] .. mark,
            callback = function() self:confirmStart(level) end,
        })
    end
    self:choose(_("New puzzle"), entries)
end

function Sudoku:inProgress()
    local g = self.game
    if not g or g.solved then return false end
    for cell = 1, 81 do
        if g.entry[cell] ~= 0 or g.note[cell] ~= 0 then return true end
    end
    return false
end

function Sudoku:confirmStart(level)
    if self:inProgress() then
        self:ask(_("Start a new puzzle? Your current one will be lost."), _("New puzzle"), function() self:startPuzzle(level) end)
    else
        self:startPuzzle(level)
    end
end

--- Generates a puzzle of `level` in time slices (the screen shows "Making one"), then starts it.
function Sudoku:startPuzzle(level)
    if self.generating then return end
    self.level = level
    self.generating = true
    self.gen_level = level
    self.gen_attempts = 0
    self.view = "board"
    self.notice = nil
    self:setStatus(string.format(_("Making a %s puzzle\u{2026}"), LEVEL_LABEL[level]))
    self:refreshBody()
    self:later(0.15, function() self:generateSlice() end)
end

function Sudoku:generateSlice()
    if not self.generating then return end
    local t0 = os.clock()
    local puzzle
    repeat
        puzzle = Core.generate(self.gen_level, self.rng, 1)
        self.gen_attempts = self.gen_attempts + 1
    until puzzle or os.clock() - t0 > (self.slice_secs or SLICE_SECS)
    if not puzzle then
        self:later(0.05, function() self:generateSlice() end)
        return
    end
    self.generating = false
    self.game = Game.new(puzzle)
    self.counted = false
    self.new_best = false
    self.last_tick = os.time()
    self:setStatus(self:levelTitle())
    self:refresh("full")
end

-- Actions -----------------------------------------------------------------------

function Sudoku:recordSolve()
    if self.counted or not self.game then return end
    self.counted = true
    self.new_best = Game.recordSolve(self.record, self.game.puzzle.level, self.game.elapsed_ms, self.game.hints_used)
end

function Sudoku:afterEdit()
    self.notice = nil
    if self.game.solved and not self.counted then
        self:tick()
        self:recordSolve()
    end
end

function Sudoku:tapCell(cell)
    if not self.game or self.generating then return false end
    self:tick()
    if self.game.solved then
        -- A finished grid is a picture; taps do nothing but arm a digit.
        if Game.isGiven(self.game, cell) or Game.valueAt(self.game, cell) ~= 0 then
            self.game.armed = Game.valueAt(self.game, cell)
            return true
        end
        return false
    end
    if self.pencil then Game.holdCell(self.game, cell) else Game.tapCell(self.game, cell) end
    self:afterEdit()
    return true
end

function Sudoku:undo()
    if not self.game or self.generating then return end
    if Game.undoOnce(self.game) then
        self.notice = nil
        self:refreshBody()
    end
end

function Sudoku:hint()
    if not self.game or self.generating or self.game.solved then return end
    local kind, cell, technique = Game.takeHint(self.game)
    if kind == "wrong" then
        self.notice = _("A digit here is wrong")
    elseif kind == "found" then
        self.notice = string.format(_("Hint: %s"), TECHNIQUE_LABEL[technique])
    else
        self.notice = _("Nothing yet")
    end
    self:refreshBody()
end

function Sudoku:togglePencil()
    self.pencil = not self.pencil
    self:refreshBody("fast")
end

-- Geometry -------------------------------------------------------------------------

function Sudoku:layout(w, h)
    local L = { w = w, h = h }
    local pad = math.floor(w * 0.014)
    L.pad = pad
    L.strip_h = math.floor(h * 0.05)
    L.key_h = math.floor(h * 0.085)
    L.key_w = math.floor((w - 2 * pad) / 9)
    local avail = h - L.strip_h - L.key_h - pad * 4
    local cell = math.floor(math.min(w - 2 * pad, avail) / 9)
    L.cell = cell
    L.gs = cell * 9
    L.gx = math.floor((w - L.gs) / 2)
    L.gy = L.strip_h + pad * 2
    L.pad_x = math.floor((w - L.key_w * 9) / 2)
    L.pad_y = L.gy + L.gs + pad * 2
    return L
end

function Sudoku:cellAt(lx, ly, w, h)
    local L = self:layout(w, h)
    if lx < L.gx or ly < L.gy or lx >= L.gx + L.gs or ly >= L.gy + L.gs then return nil end
    local c = math.floor((lx - L.gx) / L.cell)
    local r = math.floor((ly - L.gy) / L.cell)
    return r * 9 + c + 1
end

function Sudoku:padKeyAt(lx, ly, w, h)
    local L = self:layout(w, h)
    if ly < L.pad_y - L.pad or ly >= L.pad_y + L.key_h + L.pad then return nil end
    if lx < L.pad_x or lx >= L.pad_x + L.key_w * 9 then return nil end
    return math.floor((lx - L.pad_x) / L.key_w) + 1
end

-- Drawing --------------------------------------------------------------------------

local function bracket(bb, x, y, s, arm, weight, color)
    Draw.rect(bb, x, y, arm, weight, color); Draw.rect(bb, x + s - arm, y, arm, weight, color)
    Draw.rect(bb, x, y + s - weight, arm, weight, color); Draw.rect(bb, x + s - arm, y + s - weight, arm, weight, color)
    Draw.rect(bb, x, y, weight, arm, color); Draw.rect(bb, x + s - weight, y, weight, arm, color)
    Draw.rect(bb, x, y + s - arm, weight, arm, color); Draw.rect(bb, x + s - weight, y + s - arm, weight, arm, color)
end

function Sudoku:statusLine()
    local g = self.game
    if self.generating then return string.format(_("Making a %s puzzle\u{2026}"), LEVEL_LABEL[self.gen_level]) end
    if not g then return _("Choose a level") end
    if g.solved then return _("SOLVED. Tap for details") end
    if self.notice then return self.notice end
    return string.format(_("%d left"), Game.emptyCount(g))
end

function Sudoku:paintStrip(bb, x, y, L)
    local g = (not self.generating) and self.game or nil
    local size = Draw.px2size(L.strip_h * 0.62)
    if g or self.generating then
        Draw.text(bb, LEVEL_LABEL[self.generating and self.gen_level or g.puzzle.level], x + L.pad + 6, y + L.strip_h / 2 + L.pad / 2, { size = size, bold = true, valign = "middle" })
    end
    local text = self:statusLine()
    if g and g.solved then
        local bw = math.floor(L.w * 0.55)
        local bx = x + L.w - L.pad - bw
        Draw.box(bb, bx, y + 4, bw, L.strip_h, { fill = Draw.BLACK, r = math.floor(L.strip_h / 2) })
        Draw.text(bb, text, bx + bw / 2, y + 4 + L.strip_h / 2, { size = size, bold = true, align = "center", valign = "middle", color = Draw.WHITE, maxw = bw - 20 })
    else
        Draw.text(bb, text, x + L.w - L.pad - 6, y + L.strip_h / 2 + L.pad / 2, { size = size, align = "right", valign = "middle", maxw = L.w * 0.62 })
    end
    if self.pencil and g and not g.solved then
        Draw.text(bb, _("PENCIL"), x + L.w * 0.3, y + L.strip_h / 2 + L.pad / 2, { size = size, bold = true, valign = "middle" })
        Draw.rect(bb, x + L.w * 0.3, y + L.strip_h + L.pad / 2, L.w * 0.14, 4, Draw.BLACK)
    end
end

function Sudoku:paintGrid(bb, x, y, L)
    local g = (not self.generating) and self.game or nil
    local cell = L.cell
    local gx, gy = x + L.gx, y + L.gy
    local digit_size = Draw.px2size(cell * 0.66)
    local note_size = Draw.px2size(cell * 0.38)
    -- Cell backgrounds and contents.
    for r = 0, 8 do
        for c = 0, 8 do
            local idx = r * 9 + c + 1
            local cx, cy = gx + c * cell, gy + r * cell
            local given = g and Game.isGiven(g, idx)
            local value = g and Game.valueAt(g, idx) or 0
            local clash = g and value ~= 0 and Game.isClashing(g, idx)
            if clash then
                Draw.rect(bb, cx, cy, cell, cell, Draw.ink("red", Draw.BLACK, 0x50))
            elseif given then
                Draw.rect(bb, cx, cy, cell, cell, Draw.LIGHT)
            end
            if value ~= 0 then
                Draw.text(bb, tostring(value), cx + cell / 2, cy + cell / 2 + cell * 0.02, {
                    size = digit_size, bold = given or false, align = "center", valign = "middle",
                    color = clash and Draw.WHITE or given and Draw.BLACK or Draw.ink("blue", Draw.BLACK, 0x50),
                })
                if g.armed == value and not clash then
                    bracket(bb, cx + 5, cy + 5, cell - 10, math.floor(cell * 0.2), 4, Draw.BLACK)
                end
            elseif g then
                local notes = Game.visibleNotes(g, idx)
                if notes ~= 0 then
                    for d = 1, 9 do
                        if bit.band(notes, bit.lshift(1, d - 1)) ~= 0 then
                            local nx = cx + ((d - 1) % 3 + 0.5) * cell / 3
                            local ny = cy + (math.floor((d - 1) / 3) + 0.5) * cell / 3
                            Draw.text(bb, tostring(d), nx, ny, { size = note_size, align = "center", valign = "middle", bold = d == g.armed })
                        end
                    end
                end
            end
        end
    end
    -- Hint marker.
    if g and g.hint_cell ~= 0 then
        local r, c = math.floor((g.hint_cell - 1) / 9), (g.hint_cell - 1) % 9
        Draw.frame(bb, gx + c * cell + 3, gy + r * cell + 3, cell - 6, cell - 6, 8, Draw.BLACK, 10)
    end
    -- Grid lines: thin between cells, thick on the 3x3 box borders.
    for i = 0, 9 do
        if i % 3 ~= 0 then
            Draw.rect(bb, gx + i * cell - 1, gy, 2, L.gs, Draw.DARK)
            Draw.rect(bb, gx, gy + i * cell - 1, L.gs, 2, Draw.DARK)
        end
    end
    for i = 0, 9, 3 do
        local t = (i == 0 or i == 9) and 8 or 6
        local half = math.floor(t / 2)
        Draw.rect(bb, gx + i * cell - half, gy - 4, t, L.gs + 8, Draw.BLACK)
        Draw.rect(bb, gx - 4, gy + i * cell - half, L.gs + 8, t, Draw.BLACK)
    end
end

function Sudoku:paintPad(bb, x, y, L)
    local g = (not self.generating) and self.game or nil
    local size = Draw.px2size(L.key_h * 0.6)
    for d = 1, 9 do
        local kx = x + L.pad_x + (d - 1) * L.key_w
        local ky = y + L.pad_y
        local armed = g and g.armed == d
        local done = g and Game.placedCount(g, d) >= 9
        local inset = 4
        if armed then
            Draw.box(bb, kx + inset, ky, L.key_w - 2 * inset, L.key_h, { fill = Draw.BLACK, r = 8 })
            Draw.text(bb, tostring(d), kx + L.key_w / 2, ky + L.key_h / 2, { size = size, bold = true, align = "center", valign = "middle", color = Draw.WHITE })
        else
            Draw.box(bb, kx + inset, ky, L.key_w - 2 * inset, L.key_h, { fill = Draw.WHITE, border = 3, r = 8, border_color = done and Draw.GRAY or Draw.BLACK })
            Draw.text(bb, tostring(d), kx + L.key_w / 2, ky + L.key_h / 2, { size = size, bold = true, align = "center", valign = "middle", color = done and Draw.GRAY or Draw.BLACK })
        end
    end
end

function Sudoku:resultLayout(w, h)
    local pad = math.floor(w * 0.04)
    local bh = math.floor(h * 0.08)
    return {
        pad = pad, bh = bh,
        again = { x = pad, y = h - pad - bh * 2 - pad, w = w - 2 * pad, h = bh },
        back = { x = pad, y = h - pad - bh, w = w - 2 * pad, h = bh },
    }
end

function Sudoku:paintResult(bb, x, y, w, h)
    local g = self.game
    local R = self:resultLayout(w, h)
    local level = g.puzzle.level
    Draw.text(bb, _("Solved!"), x + w / 2, y + h * 0.04, { size = Draw.px2size(h * 0.07), bold = true, align = "center" })
    Draw.text(bb, LEVEL_LABEL[level], x + w / 2, y + h * 0.13, { size = Draw.px2size(h * 0.035), align = "center", color = Draw.DARK })
    Draw.text(bb, Sudoku.formatTime(g.elapsed_ms), x + w / 2, y + h * 0.2, { size = Draw.px2size(h * 0.1), bold = true, align = "center" })
    local under
    local best = self.record.best_ms[level]
    if g.hints_used > 0 then
        under = string.format(g.hints_used == 1 and _("%d hint, so no time recorded") or _("%d hints, so no time recorded"), g.hints_used)
    elseif self.new_best then
        under = string.format(_("New best for %s"), LEVEL_LABEL[level])
    elseif best > 0 then
        under = string.format(_("Your best is %s"), Sudoku.formatTime(best))
    else
        under = _("Unaided")
    end
    local line = math.floor(h * 0.05)
    local size = Draw.px2size(line * 0.62)
    Draw.text(bb, under, x + w / 2, y + h * 0.33, { size = size, bold = true, align = "center", maxw = w - 2 * R.pad })
    local ly = y + h * 0.43
    local rows = {
        { _("Clues"), tostring(g.puzzle.clues) },
        { _("Hardest rule needed"), TECHNIQUE_LABEL[g.puzzle.hardest] },
        { _("Hints used"), tostring(g.hints_used) },
        { string.format(_("%s solved"), LEVEL_LABEL[level]), tostring(self.record.solved[level]) },
        { _("All levels solved"), tostring(Game.totalSolved(self.record)) },
    }
    for _i, row in ipairs(rows) do
        Draw.text(bb, row[1], x + R.pad, ly, { size = size })
        Draw.text(bb, row[2], x + w - R.pad, ly, { size = size, bold = true, align = "right" })
        Draw.rect(bb, x + R.pad, ly + line - 4, w - 2 * R.pad, 1, Draw.LIGHT)
        ly = ly + line
    end
    local bsize = Draw.px2size(R.bh * 0.5)
    Draw.box(bb, x + R.again.x, y + R.again.y, R.again.w, R.again.h, { fill = Draw.BLACK, r = math.floor(R.bh / 2) })
    Draw.text(bb, string.format(_("ANOTHER %s PUZZLE"), string.upper(LEVEL_LABEL[level])), x + R.again.x + R.again.w / 2, y + R.again.y + R.again.h / 2,
        { size = bsize, bold = true, align = "center", valign = "middle", color = Draw.WHITE })
    Draw.box(bb, x + R.back.x, y + R.back.y, R.back.w, R.back.h, { fill = Draw.WHITE, border = 3, r = math.floor(R.bh / 2) })
    Draw.text(bb, _("BACK TO THE GRID"), x + R.back.x + R.back.w / 2, y + R.back.y + R.back.h / 2, { size = bsize, bold = true, align = "center", valign = "middle" })
end

function Sudoku:paintBody(bb, x, y, w, h)
    if self.view == "result" and self.game and self.game.solved then
        return self:paintResult(bb, x, y, w, h)
    end
    local L = self:layout(w, h)
    self:paintStrip(bb, x, y, L)
    self:paintGrid(bb, x, y, L)
    self:paintPad(bb, x, y, L)
    if self.generating or not self.game then
        -- Cover the empty grid with a message while there is nothing to play.
        local text = self.generating and string.format(_("Making a %s puzzle\u{2026}"), LEVEL_LABEL[self.gen_level]) or _("Tap New to choose a level")
        Draw.box(bb, x + L.gx + L.cell, y + L.gy + L.cell * 3.5, L.cell * 7, L.cell * 2, { fill = Draw.WHITE, border = 5, r = 14 })
        Draw.text(bb, text, x + L.gx + L.cell * 4.5, y + L.gy + L.cell * 4.5, { size = Draw.px2size(L.cell * 0.5), bold = true, align = "center", valign = "middle", maxw = L.cell * 6.6 })
    end
end

-- Input -------------------------------------------------------------------------

function Sudoku:onBodyTap(lx, ly, w, h)
    if self.view == "result" and self.game and self.game.solved then
        local R = self:resultLayout(w, h)
        local function inside(b) return lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h end
        if inside(R.again) then self:startPuzzle(self.game.puzzle.level); return false end
        if inside(R.back) then self.view = "board"; return true end
        return false
    end
    if self.generating then return false end
    local L = self:layout(w, h)
    -- The solved capsule is the door to the stats.
    if self.game and self.game.solved and ly < L.strip_h + L.pad and lx > L.w * 0.4 then
        self.view = "result"
        return true
    end
    local cell = self:cellAt(lx, ly, w, h)
    if cell then return self:tapCell(cell) end
    local key = self:padKeyAt(lx, ly, w, h)
    if key and self.game then
        self.game.armed = key
        self.notice = nil
        return true
    end
    return false
end

function Sudoku:onBodyHold(lx, ly, w, h)
    if not self.game or self.generating or self.game.solved then return false end
    local cell = self:cellAt(lx, ly, w, h)
    if not cell then return false end
    self:tick()
    Game.holdCell(self.game, cell)
    self:afterEdit()
    return true
end

function Sudoku:onKeyNext()
    if not self.game or self.generating then return false end
    self.game.armed = self.game.armed % 9 + 1
    return true
end

function Sudoku:onKeyPrev()
    if not self.game or self.generating then return false end
    self.game.armed = (self.game.armed - 2) % 9 + 1
    return true
end

function Sudoku:getButtons()
    return {
        { text = _("Undo"), callback = function() self:undo() end },
        { text = _("Hint"), callback = function() self:hint() end },
        { text = _("Pencil"), callback = function() self:togglePencil() end },
        { text = _("New"), callback = function() self:askNewPuzzle() end },
    }
end

function Sudoku:showRecord()
    local r = self.record
    local lines = {}
    for level = 0, 3 do
        local best = r.best_ms[level] > 0 and Sudoku.formatTime(r.best_ms[level]) or "-"
        table.insert(lines, string.format(_("%s: %d solved, best %s"), LEVEL_LABEL[level], r.solved[level], best))
    end
    table.insert(lines, "")
    table.insert(lines, string.format(_("Hints taken: %d"), r.hints_taken))
    self:message(table.concat(lines, "\n"))
end

function Sudoku:getMenuItems()
    local items = {
        { text = _("New puzzle"), callback = function() self:askNewPuzzle() end },
        { text = _("Records"), callback = function() self:showRecord() end },
        { text = _("Reset records"), callback = function()
            self:ask(_("Reset solved counts and best times?"), _("Reset"), function() self.record = Game.newRecord() end)
        end },
    }
    return items
end

return Sudoku
