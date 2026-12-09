--[[--
Picross screen. Port of CrossPlay's PicrossActivity and PicrossScreens.

Three views: the puzzle picker (four size tabs over a paged grid of tiles), the board, and the win screen
that reveals the picture and its name. Names are hidden until a puzzle is solved (the name is the answer).

Board: tap a cell to FILL it or to MARK it, whichever mode is on (the page buttons switch: back = Fill,
forward = Mark). A wrong fill locks in as a counted mistake (shown as an asterisk); marks are free notes.
A finished line crosses its blank cells and its clue numbers are struck through. Undo takes back the last
move. Progress is saved per puzzle: leave any puzzle half done and it is waiting when you come back.
]]

local Core = require("shelf/items/picross/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local Picross = GameScreen:extend{
    item_id = "picross",
    title = _("Picross"),
    rules = _([[Fill in the grid to reveal a hidden picture.

The numbers beside a row or column are the lengths of the runs of filled squares in that line, in order. A "3 1" means a run of three filled squares, then at least one gap, then one filled square. A "0" means the line is empty.

FILL commits a square. If it really is part of the picture it turns black. If it is not, it becomes an asterisk: a mistake that stays and is counted.

MARK is a free note ("I think this is empty") shown as an X. Marks are never mistakes and tap again to remove one.

When a line has all its black squares, the rest of it is crossed for you and its numbers are struck through. Solve the puzzle by filling every black square.

Undo takes back your last move (a mistake you already made stays counted).

Pick a puzzle by size. A solved puzzle shows its picture in the list, and its name is revealed when you solve it.

Page buttons: on the board, back selects FILL and forward selects MARK. In the list they turn the page.]]),
}

local MARK_SAVE_EVERY = 12   -- marks batch their saves, fills save at once

-- State -------------------------------------------------------------------------------------------------------

function Picross:setup()
    local saved = Store.load(self.item_id) or {}
    self.solved = {}
    if type(saved.solved) == "table" then
        for index, v in pairs(saved.solved) do
            if v and Core.isPlayable(index) then self.solved[index] = true end
        end
    end
    self.rules_mode = saved.rules == "free" and "free" or "punish"
    self.boards = {}                             -- per-puzzle progress: index -> snapshot
    if type(saved.boards) == "table" then
        for index, snap in pairs(saved.boards) do
            if Core.isPlayable(index) and type(snap) == "table" then
                local b = Core.restore(snap, self.rules_mode)
                if b and b.index == index and Core.touched(b) and not Core.solved(b) then self.boards[index] = snap end
            end
        end
    end
    self.board = nil
    self.mode = "fill"
    self.view = "picker"
    self.unsaved = 0
    -- Open the picker on the puzzle in progress (the one played last), else the next unsolved one.
    local current = Core.isPlayable(saved.current) and self.boards[saved.current] and saved.current or nil
    if not current then
        for index in pairs(self.boards) do
            if not current or index < current then current = index end
        end
    end
    self.sel = current or Core.nextUnsolved(self.solved)
    self.groups = Core.groups()
    self.tab, self.page = 1, 1
    self.follow = true                            -- resolve tab and page from `sel` at the first paint
    self.status = self:pickerStatus()
end

function Picross:save()
    if self.board and not Core.solved(self.board) and Core.touched(self.board) then
        self.boards[self.board.index] = Core.snapshot(self.board)
    end
    local boards = {}
    for index, snap in pairs(self.boards) do boards[index] = snap end
    Store.save(self.item_id, {
        solved = self.solved, boards = boards, rules = self.rules_mode,
        current = self.board and self.boards[self.board.index] and self.board.index or nil,
    })
    self.unsaved = 0
end

function Picross:touchSave(committed)
    self.unsaved = self.unsaved + 1
    if committed or self.unsaved >= MARK_SAVE_EVERY then self:save() end
end

function Picross:groupOf(index)
    for gi, g in ipairs(self.groups) do
        if index >= g.first and index < g.first + g.len then return gi end
    end
    return 1
end

-- Views ---------------------------------------------------------------------------------------------------------

function Picross:pickerStatus()
    return string.format(_("Solved %d of %d"), Core.solvedCount(self.solved), Core.count)
end

function Picross:boardStatus()
    local m = self.board.mistakes
    if m == 0 then return _("No mistakes") end
    return string.format(m == 1 and _("%d mistake") or _("%d mistakes"), m)
end

--- Switches view, rebuilds the footer for it and repaints.
function Picross:go(view, status)
    self.view = view
    self.status = status
    self:rebuild()
    self:setStatus(status)
    self:refresh("full")
end

function Picross:showPicker()
    if self.board then
        if Core.solved(self.board) then
            self.boards[self.board.index] = nil
        elseif Core.touched(self.board) then
            self.boards[self.board.index] = Core.snapshot(self.board)
        else
            self.boards[self.board.index] = nil
        end
        self.sel = self.board.index
    end
    self.board = nil
    self.follow = true
    self:save()
    self:go("picker", self:pickerStatus())
end

--- Opens a puzzle: its saved progress if it has some, else a clean board.
function Picross:openPuzzle(index)
    if not Core.isPlayable(index) then return end
    local b = self.boards[index] and Core.restore(self.boards[index], self.rules_mode) or nil
    self.board = b or Core.new(index, self.rules_mode)
    self.sel = index
    self.mode = "fill"       -- every puzzle opens in FILL, as in the C++ version
    self.won = nil
    self:go("board", self:boardStatus())
end

function Picross:restartPuzzle()
    if not self.board then return end
    Core.reset(self.board)
    self.boards[self.board.index] = nil
    self:save()
    self:setStatus(self:boardStatus())
    self:refresh("full")
end

function Picross:undo()
    if self.view ~= "board" or not self.board then return end
    if Core.undo(self.board) then
        self:touchSave(false)
        self:setStatus(self:boardStatus())
        self:refreshBody()
    end
end

function Picross:setMode(mode)
    if self.view ~= "board" or self.mode == mode then return false end
    self.mode = mode
    return true
end

function Picross:onSolved()
    local b = self.board
    local index = b.index
    self.solved[index] = true
    self.boards[index] = nil
    self.won = { index = index, mistakes = b.mistakes }
    self.board = nil
    -- NEXT stays in the size you are playing; only a finished size falls back to the whole bank.
    local size = Core.puzzles[index].size
    self.next_index = Core.nextUnsolvedAtSize(self.solved, size)
    if not self.next_index and Core.solvedCount(self.solved) < Core.count then
        self.next_index = Core.nextUnsolved(self.solved)
    end
    self.sel = self.next_index or index
    self.follow = true
    self:save()
    self:go("won", string.format(_("Solved %d of %d"), Core.solvedCount(self.solved), Core.count))
end

-- Geometry: board ---------------------------------------------------------------------------------------------

local function maxRuns(b)
    local rr, cr = 1, 1
    for i = 1, b.size do
        rr = math.max(rr, #Core.rowClues(b, i))
        cr = math.max(cr, #Core.colClues(b, i))
    end
    return rr, cr
end

function Picross:boardLayout(w, h)
    local b = self.board
    local n = b.size
    local margin = Draw.S(8)
    local mode_h = Draw.S(50)
    local mode_gap = Draw.S(10)
    local frame = Draw.S(2)
    local gap = frame + Draw.S(3)
    local avail_w = w - 2 * margin
    local avail_h = h - 2 * margin - mode_h - mode_gap
    local rr, cr = maxRuns(b)
    local cell = Draw.S(78)
    local factor = 0.6
    while cell > 10 do
        if rr * math.floor(cell * factor) + gap + n * cell <= avail_w
            and cr * math.floor(cell * factor * 1.03) + gap + n * cell <= avail_h then break end
        cell = cell - 1
    end
    -- The clue boxes only need to be as big as the worst case forces: when there is room at this cell size,
    -- make the numbers bigger.
    for _i, f in ipairs({ 0.8, 0.74, 0.68 }) do
        if rr * math.floor(cell * f) + gap + n * cell <= avail_w
            and cr * math.floor(cell * f * 1.03) + gap + n * cell <= avail_h then
            factor = f
            break
        end
    end
    local slot_w, slot_h = math.floor(cell * factor), math.floor(cell * factor * 1.03)
    local total_w = rr * slot_w + gap + n * cell
    local total_h = cr * slot_h + gap + n * cell
    local ox = math.floor((w - total_w) / 2)
    local oy = margin + math.floor((avail_h - total_h) / 2)
    self._fit = self._fit or {}
    -- Size the numbers for the widest one this puzzle has: only a run of 10 needs two digits.
    local widest = "9"
    for i = 1, n do
        for _j, v in ipairs(Core.rowClues(b, i)) do if v >= 10 then widest = "10" end end
        for _j, v in ipairs(Core.colClues(b, i)) do if v >= 10 then widest = "10" end end
    end
    local key = slot_w .. "x" .. slot_h .. "/" .. widest
    if not self._fit[key] then
        self._fit[key] = Draw.fitSize(widest, slot_w - 2, slot_h - 2, { bold = true })
    end
    return {
        n = n, cell = cell, slot_w = slot_w, slot_h = slot_h, gap = gap, frame = frame, font = self._fit[key],
        gx = ox + rr * slot_w + gap, gy = oy + cr * slot_h + gap,
        mode = { x = margin, y = h - margin - mode_h, w = w - 2 * margin, h = mode_h },
    }
end

function Picross:cellAt(lx, ly, w, h)
    local L = self:boardLayout(w, h)
    if lx < L.gx or ly < L.gy then return nil end
    local c = math.floor((lx - L.gx) / L.cell) + 1
    local r = math.floor((ly - L.gy) / L.cell) + 1
    if r < 1 or r > L.n or c < 1 or c > L.n then return nil end
    return r, c
end

local function drawX(bb, x, y, cell, color)
    local pad = math.floor(cell / 4)
    local t = math.max(2, math.floor(cell / 22))
    Draw.line(bb, x + pad, y + pad, x + cell - pad, y + cell - pad, t, color)
    Draw.line(bb, x + cell - pad, y + pad, x + pad, y + cell - pad, t, color)
end

local function drawAsterisk(bb, x, y, cell, color)
    local cx, cy = x + cell / 2, y + cell / 2
    local r = cell * 0.3
    local t = math.max(2, math.floor(cell / 22))
    local dx, dy = r * 0.866, r * 0.5
    Draw.line(bb, cx, cy - r, cx, cy + r, t, color)
    Draw.line(bb, cx - dx, cy - dy, cx + dx, cy + dy, t, color)
    Draw.line(bb, cx - dx, cy + dy, cx + dx, cy - dy, t, color)
end

local function drawClue(bb, value, bx, by, bw, bh, size, struck)
    local cx, cy = bx + bw / 2, by + bh / 2
    local str = tostring(value)
    if struck and value > 0 then
        local tw, th = Draw.textSize(str, { size = size, bold = true })
        local cw, ch = math.min(bw - 1, tw + Draw.S(5)), math.min(bh - 1, math.floor(th * 0.9))
        Draw.rect(bb, cx - cw / 2, cy - ch / 2, cw, ch, Draw.LIGHT)
    end
    Draw.text(bb, str, cx, cy, { size = size, bold = true, align = "center", valign = "middle" })
    if struck and value > 0 then
        local reach = math.floor(math.min(bw, bh) * 0.36)
        Draw.line(bb, cx - reach, cy + reach, cx + reach, cy - reach, 2, Draw.BLACK)
    end
end

function Picross:paintBoard(bb, x, y, w, h)
    local b = self.board
    local L = self:boardLayout(w, h)
    local n, cell = L.n, L.cell
    local gx, gy = x + L.gx, y + L.gy
    local side = n * cell
    -- Clues first (they sit left of and above the grid).
    for c = 1, n do
        local clues = Core.colClues(b, c)
        local struck = Core.colSatisfied(b, c)
        if #clues == 0 then clues = { 0 } end
        for i, v in ipairs(clues) do
            local top = gy - L.gap - (#clues - i + 1) * L.slot_h
            drawClue(bb, v, gx + (c - 1) * cell + (cell - L.slot_w) / 2, top, L.slot_w, L.slot_h, L.font, struck)
        end
    end
    for r = 1, n do
        local clues = Core.rowClues(b, r)
        local struck = Core.rowSatisfied(b, r)
        if #clues == 0 then clues = { 0 } end
        for i, v in ipairs(clues) do
            local left = gx - L.gap - (#clues - i + 1) * L.slot_w
            drawClue(bb, v, left, gy + (r - 1) * cell + (cell - L.slot_h) / 2, L.slot_w, L.slot_h, L.font, struck)
        end
    end
    -- Filled cells, then grid lines over them, then the marks.
    Draw.rect(bb, gx, gy, side, side, Draw.WHITE)
    for r = 1, n do
        for c = 1, n do
            if b.cells[r][c] == Core.FILLED then
                Draw.rect(bb, gx + (c - 1) * cell, gy + (r - 1) * cell, cell, cell, Draw.BLACK)
            end
        end
    end
    local minor = math.max(1, Draw.S(1))
    local major = math.max(3, Draw.S(2))
    for i = 1, n - 1 do
        local heavy = i % 5 == 0
        local t = heavy and major or minor
        local col = heavy and Draw.BLACK or Draw.GRAY
        Draw.rect(bb, gx + i * cell - math.floor(t / 2), gy, t, side, col)
        Draw.rect(bb, gx, gy + i * cell - math.floor(t / 2), side, t, col)
    end
    Draw.frame(bb, gx - L.frame, gy - L.frame, side + 2 * L.frame, side + 2 * L.frame, L.frame, Draw.BLACK)
    for r = 1, n do
        for c = 1, n do
            local v = b.cells[r][c]
            local cx, cy = gx + (c - 1) * cell, gy + (r - 1) * cell
            if v == Core.CROSSED then
                drawX(bb, cx, cy, cell, Draw.BLACK)
            elseif v == Core.MISTAKE then
                drawAsterisk(bb, cx, cy, cell, Draw.BLACK)
            end
        end
    end
    -- Mode switch: one capsule, the active half inverted.
    local m = L.mode
    local mx, my = x + m.x, y + m.y
    Draw.box(bb, mx, my, m.w, m.h, { fill = Draw.WHITE, border = Draw.S(1.5), r = math.floor(m.h / 2) })
    local half = math.floor(m.w / 2)
    local fsize = Draw.px2size(m.h * 0.5)
    for i, name in ipairs({ "fill", "mark" }) do
        local bx = mx + (i - 1) * half
        local on = self.mode == name
        if on then
            Draw.box(bb, bx + 3, my + 3, half - 6, m.h - 6, { fill = Draw.BLACK, r = math.floor(m.h / 2) - 3 })
        end
        Draw.text(bb, name == "fill" and _("FILL") or _("MARK"), bx + half / 2, my + m.h / 2,
            { size = fsize, bold = true, align = "center", valign = "middle", color = on and Draw.WHITE or Draw.BLACK })
    end
end

-- Pictures and tiles ----------------------------------------------------------------------------------------------

local bit = require("bit")

--- A finished picture, black squares only, centred in the area.
local function drawPicture(bb, puzzle, ax, ay, aw, ah, color)
    local n = puzzle.size
    local cell = math.floor(math.min(aw, ah) / n)
    if cell <= 0 then return end
    local ox = ax + math.floor((aw - cell * n) / 2)
    local oy = ay + math.floor((ah - cell * n) / 2)
    for r = 1, n do
        local bits = puzzle.rows[r]
        local c = 1
        while c <= n do
            if bit.band(bits, bit.lshift(1, c - 1)) ~= 0 then
                local c2 = c
                while c2 < n and bit.band(bits, bit.lshift(1, c2)) ~= 0 do c2 = c2 + 1 end
                Draw.rect(bb, ox + (c - 1) * cell, oy + (r - 1) * cell, (c2 - c + 1) * cell, cell, color or Draw.BLACK)
                c = c2 + 1
            else
                c = c + 1
            end
        end
    end
end

function Picross:pickerLayout(w, h)
    local margin = Draw.S(8)
    local gap = Draw.S(6)
    local tab_h = Draw.S(48)
    local dots_h = Draw.S(16)
    local cols = 4
    local tabs_y = margin
    local grid_top = tabs_y + tab_h + gap * 2
    local dots_y = h - margin - dots_h
    local avail_h = dots_y - gap - grid_top
    local cw = math.floor((w - 2 * margin - (cols - 1) * gap) / cols)
    local cell = math.min(cw, math.floor((avail_h - 3 * gap) / 4))
    local rows = math.max(1, math.floor((avail_h + gap) / (cell + gap)))
    local grid_w = cols * cell + (cols - 1) * gap
    return {
        margin = margin, gap = gap, cols = cols, rows = rows, cell = cell, per_page = cols * rows,
        gx = math.floor((w - grid_w) / 2), gy = grid_top,
        tabs = { x = margin, y = tabs_y, w = w - 2 * margin, h = tab_h },
        dots = { y = dots_y, h = dots_h },
    }
end

function Picross:pageCount(L)
    local g = self.groups[self.tab]
    return math.max(1, math.ceil(g.len / L.per_page))
end

--- Land on the tab and page holding `sel` (called when the picker appears).
function Picross:resolveFollow(w, h)
    if not self.follow then return end
    local L = self:pickerLayout(w, h)
    self.tab = self:groupOf(self.sel)
    local g = self.groups[self.tab]
    self.page = math.floor((self.sel - g.first) / L.per_page) + 1
    self.follow = false
end

function Picross:drawTile(bb, x, y, size, index, selected)
    local puzzle = Core.puzzles[index]
    local solved = self.solved[index]
    local in_progress = self.boards[index] ~= nil
    local bg, fg = selected and Draw.BLACK or Draw.WHITE, selected and Draw.WHITE or Draw.BLACK
    Draw.box(bb, x, y, size, size, { fill = bg, border = Draw.S(1.5), r = Draw.S(6) })
    if solved then
        local pad = math.floor(size * 0.12)
        local name_h = math.floor(size * 0.17)
        drawPicture(bb, puzzle, x + pad, y + pad, size - 2 * pad, size - 2 * pad - name_h, fg)
        Draw.text(bb, puzzle.name, x + size / 2, y + size - pad / 2 - name_h / 2 - 2,
            { size = Draw.px2size(name_h * 0.9), align = "center", valign = "middle", color = fg, maxw = size - 2 * pad + pad })
    else
        Draw.text(bb, tostring(index), x + size / 2, y + size / 2,
            { size = Draw.px2size(size * 0.3), bold = true, align = "center", valign = "middle", color = fg })
    end
    if in_progress then
        -- A small play triangle in the corner marks a puzzle with progress.
        local th = math.floor(size * 0.17)
        local px, py = x + math.floor(size * 0.07), y + math.floor(size * 0.07)
        for i = 0, th - 1 do
            local dist = math.abs(i - (th - 1) / 2)
            local wd = math.floor(th * 0.85 * (1 - dist / (th / 2)))
            if wd > 0 then Draw.rect(bb, px, py + i, wd, 1, fg) end
        end
    end
end

function Picross:paintPicker(bb, x, y, w, h)
    self:resolveFollow(w, h)
    local L = self:pickerLayout(w, h)
    local pages = self:pageCount(L)
    self.page = math.max(1, math.min(self.page, pages))
    -- Size tabs, each with its solved count.
    local gcount = #self.groups
    local tgap = Draw.S(6)
    local tw = math.floor((L.tabs.w - (gcount - 1) * tgap) / gcount)
    for gi, g in ipairs(self.groups) do
        local tx, ty = x + L.tabs.x + (gi - 1) * (tw + tgap), y + L.tabs.y
        local on = gi == self.tab
        local fg = on and Draw.WHITE or Draw.BLACK
        Draw.box(bb, tx, ty, tw, L.tabs.h, { fill = on and Draw.BLACK or Draw.WHITE, border = Draw.S(1.5), r = math.floor(L.tabs.h / 2) })
        local done = 0
        for i = g.first, g.first + g.len - 1 do if self.solved[i] then done = done + 1 end end
        Draw.text(bb, string.format("%dx%d", g.size, g.size), tx + tw / 2, ty + L.tabs.h * 0.36,
            { size = Draw.px2size(L.tabs.h * 0.4), bold = true, align = "center", valign = "middle", color = fg })
        Draw.text(bb, string.format("%d/%d", done, g.len), tx + tw / 2, ty + L.tabs.h * 0.76,
            { size = Draw.px2size(L.tabs.h * 0.3), align = "center", valign = "middle", color = fg })
    end
    -- Tiles.
    local g = self.groups[self.tab]
    local first = g.first + (self.page - 1) * L.per_page
    local last = math.min(g.first + g.len - 1, first + L.per_page - 1)
    for index = first, last do
        local k = index - first
        local tx = x + L.gx + (k % L.cols) * (L.cell + L.gap)
        local ty = y + L.gy + math.floor(k / L.cols) * (L.cell + L.gap)
        self:drawTile(bb, tx, ty, L.cell, index, index == self.sel)
    end
    -- Page dots.
    if pages > 1 then
        local d, dgap = Draw.S(9), Draw.S(9)
        local total = pages * d + (pages - 1) * dgap
        local dx = x + math.floor((w - total) / 2)
        local dy = y + L.dots.y + math.floor((L.dots.h - d) / 2)
        for p = 1, pages do
            local cx = dx + (p - 1) * (d + dgap)
            if p == self.page then
                Draw.disc(bb, cx + d / 2, dy + d / 2, d / 2, Draw.BLACK)
            else
                Draw.circle(bb, cx + d / 2, dy + d / 2, d / 2, math.max(1, Draw.S(1)), Draw.BLACK)
            end
        end
    end
end

--- Index of the tile under a body-local point on the picker, or nil.
function Picross:tileAt(lx, ly, w, h)
    local L = self:pickerLayout(w, h)
    if lx < L.gx or ly < L.gy then return nil end
    local pitch = L.cell + L.gap
    local col = math.floor((lx - L.gx) / pitch)
    local row = math.floor((ly - L.gy) / pitch)
    if col < 0 or col >= L.cols or row < 0 or row >= L.rows then return nil end
    local g = self.groups[self.tab]
    local index = g.first + (self.page - 1) * L.per_page + row * L.cols + col
    if index >= g.first + g.len then return nil end
    return index
end

function Picross:tabAt(lx, ly, w, h)
    local L = self:pickerLayout(w, h)
    if ly < L.tabs.y or ly > L.tabs.y + L.tabs.h then return nil end
    local gcount = #self.groups
    local tgap = Draw.S(6)
    local tw = math.floor((L.tabs.w - (gcount - 1) * tgap) / gcount)
    for gi = 1, gcount do
        local tx = L.tabs.x + (gi - 1) * (tw + tgap)
        if lx >= tx - tgap / 2 and lx <= tx + tw + tgap / 2 then return gi end
    end
    return nil
end

function Picross:showTab(gi)
    if gi == self.tab then return false end
    self.tab, self.page = gi, 1
    self.follow = false
    return true
end

function Picross:stepPage(delta)
    local w, h = self:bodySize()
    local L = self:pickerLayout(w, h)
    local pages = self:pageCount(L)
    local nxt = math.max(1, math.min(pages, self.page + delta))
    if nxt == self.page then return false end
    self.page = nxt
    self.follow = false
    return true
end

-- Win screen ------------------------------------------------------------------------------------------------------

function Picross:paintWon(bb, x, y, w, h)
    local won = self.won
    if not won then return end
    local puzzle = Core.puzzles[won.index]
    local margin = Draw.S(10)
    local name_h = Draw.S(34)
    local grade_h = Draw.S(22)
    local pic = math.min(w - 2 * margin, h - 2 * margin - name_h - grade_h - Draw.S(14))
    local px = x + math.floor((w - pic) / 2)
    local py = y + margin
    drawPicture(bb, puzzle, px, py, pic, pic, Draw.BLACK)
    local ny = py + pic + Draw.S(10)
    Draw.text(bb, puzzle.name, x + w / 2, ny + name_h / 2,
        { size = Draw.fitSize(puzzle.name, w - 2 * margin, name_h, { bold = true }), bold = true, align = "center", valign = "middle", maxw = w - 2 * margin })
    local grade
    if won.mistakes == 0 then grade = _("Perfect: no mistakes")
    elseif won.mistakes == 1 then grade = _("Solved with 1 mistake")
    else grade = string.format(_("Solved with %d mistakes"), won.mistakes) end
    Draw.text(bb, grade, x + w / 2, ny + name_h + grade_h / 2,
        { size = Draw.px2size(grade_h * 0.9), align = "center", valign = "middle" })
end

-- GameScreen hooks ------------------------------------------------------------------------------------------------

function Picross:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == "board" and self.board then
        self:paintBoard(bb, x, y, w, h)
    elseif self.view == "won" then
        self:paintWon(bb, x, y, w, h)
    else
        self:paintPicker(bb, x, y, w, h)
    end
end

function Picross:onBodyTap(lx, ly, w, h)
    if self.view == "board" and self.board then
        local L = self:boardLayout(w, h)
        local m = L.mode
        if ly >= m.y and ly <= m.y + m.h and lx >= m.x and lx <= m.x + m.w then
            return self:setMode(lx < m.x + m.w / 2 and "fill" or "mark")
        end
        local r, c = self:cellAt(lx, ly, w, h)
        if not r then return false end
        local b = self.board
        local changed
        if self.mode == "mark" then changed = Core.mark(b, r, c) else changed = Core.fill(b, r, c) end
        if not changed then return false end
        if Core.solved(b) then
            self:onSolved()
            return false
        end
        self:touchSave(self.mode == "fill")
        local want = self:boardStatus()
        if want ~= self.status then
            self.status = want
            self.title_bar:setSubTitle(want, true)
            self:refresh()
            return false
        end
        return true
    elseif self.view == "picker" then
        self:resolveFollow(w, h)
        local gi = self:tabAt(lx, ly, w, h)
        if gi then
            if self:showTab(gi) then self:refresh("full") end
            return false
        end
        local index = self:tileAt(lx, ly, w, h)
        if index then self:openPuzzle(index) end
        -- dots band: tap left or right half to turn the page
        local L = self:pickerLayout(w, h)
        if ly >= L.dots.y - Draw.S(8) and ly <= L.dots.y + L.dots.h + Draw.S(8) then
            return self:stepPage(lx < w / 2 and -1 or 1)
        end
    end
    return false
end

function Picross:onBodySwipe(direction)
    if self.view == "picker" then
        if direction == "west" then return self:stepPage(1) end
        if direction == "east" then return self:stepPage(-1) end
    end
    return false
end

function Picross:onKeyNext()
    if self.view == "board" then return self:setMode("mark") end
    if self.view == "picker" then return self:stepPage(1) end
    return false
end

function Picross:onKeyPrev()
    if self.view == "board" then return self:setMode("fill") end
    if self.view == "picker" then return self:stepPage(-1) end
    return false
end

--- The Back key steps out one level (board and win go to the picker); the picker closes the game.
function Picross:onShelfClose()
    if self.view == "picker" or self.setup_error then
        self:close()
    else
        self:showPicker()
    end
    return true
end

function Picross:getButtons()
    if self.view == "board" then
        return {
            { text = _("Undo"), callback = function() self:undo() end },
            { text = _("Restart"), callback = function()
                self:ask(_("Clear this puzzle and start again?"), _("Restart"), function() self:restartPuzzle() end)
            end },
            { text = _("Puzzles"), callback = function() self:showPicker() end },
        }
    elseif self.view == "won" then
        local more = self.next_index ~= nil
        return {
            { text = more and _("Next") or _("Puzzles"), callback = function()
                if more then self:openPuzzle(self.next_index) else self:showPicker() end
            end },
            { text = _("Puzzles"), callback = function() self:showPicker() end },
        }
    end
    return {
        { text = _("Prev page"), callback = function() if self:stepPage(-1) then self:refreshBody() end end },
        { text = self.boards[self.sel] and _("Resume") or _("Play"), callback = function() self:openPuzzle(self.sel) end },
        { text = _("Next page"), callback = function() if self:stepPage(1) then self:refreshBody() end end },
    }
end

function Picross:getMenuItems()
    local items = {}
    if self.view == "board" then
        table.insert(items, { text = _("Undo"), callback = function() self:undo() end })
        table.insert(items, { text = _("Back to the puzzle list"), callback = function() self:showPicker() end })
    end
    local lock = self.rules_mode == "punish"
    table.insert(items, {
        text = _("Wrong fill: ") .. (lock and _("locks as a mistake") or _("just crosses the square")),
        callback = function()
            self.rules_mode = lock and "free" or "punish"
            if self.board then self.board.rules = self.rules_mode end
            self:message(self.rules_mode == "punish"
                and _("A wrong fill now locks in as a counted mistake.")
                or _("A wrong fill now just becomes an X. Nothing is counted."))
            self:save()
        end,
    })
    if self.view == "picker" then
        table.insert(items, { text = _("Reset all Picross progress"), callback = function()
            self:ask(_("Forget every solved puzzle and all progress?"), _("Reset"), function()
                self.solved, self.boards, self.board = {}, {}, nil
                self.sel = 1
                self.follow = true
                self:save()
                self:go("picker", self:pickerStatus())
            end)
        end })
    end
    return items
end

return Picross
