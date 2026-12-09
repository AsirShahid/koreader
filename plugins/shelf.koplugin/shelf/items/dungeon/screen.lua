--[[--
D&Diagrams screen. Port of CrossPlay's DungeonActivity and DungeonScreens.

Views: the campaign map (64 dungeons in eight tiers of eight, each with its own monster), the board, the
adventurer's guide (a tutorial taught on a real board) and the cleared screen.

Board: tap a square to cycle it: wall, then floor note, then clear. Walls are the answer; floor notes are
only for you. Each row and column number counts walls; its box goes solid black when you have placed exactly
that many and light gray when you have placed too many. Monsters and chests are fixed. Undo takes back the
last tap. Progress is saved per dungeon.
]]

local Core = require("shelf/items/dungeon/core")
local Guide = require("shelf/items/dungeon/guide")
local Art = require("shelf/items/dungeon/art")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local Dungeon = GameScreen:extend{
    item_id = "dungeon",
    title = _("D&Diagrams"),
    rules = _([[A dungeon is hidden in the grid. Find it by placing walls.

1. The number beside a row or column is how many walls it holds.
2. Every dead end holds a monster, and every monster is in a dead end.
3. Every chest sits in a 3x3 room of floor with exactly one way in.
4. Corridors are one square wide: no 2x2 of open floor outside a treasure room.
5. All the floor is connected.

Tap a square once for a wall, twice for a floor note, three times to clear it. Floor notes are only for you; the puzzle is solved when the walls are right. Squares with a monster or a chest cannot be changed.

A number turns solid black when its row or column has exactly that many walls, and light gray when it has too many. A right count can still be in the wrong places.

Every dungeon has exactly one solution. Pick one from the map and tap Play. The Tutorial walks through a small dungeon step by step.

Page buttons: on the map they move the selection; on the board, back is Undo.]]),
}

local SAVE_EVERY = 6

-- Icons -----------------------------------------------------------------------------------------------------------

-- A 36x36 bitmap scaled to `size` px by bilinear sampling and a 50% threshold (edges stay smooth where a
-- plain nearest-neighbour scale would stair-step). Returns a list of horizontal runs { x, y, w }, cached.
local run_cache = {}
local function iconRuns(rows, size)
    local key = rows
    run_cache[key] = run_cache[key] or {}
    local cached = run_cache[key][size]
    if cached then return cached end
    local src = #rows
    local function ink(x, y)
        x = math.max(0, math.min(src - 1, x))
        y = math.max(0, math.min(src - 1, y))
        return rows[y + 1]:byte(x + 1) == 35 and 1 or 0     -- "#"
    end
    local runs = {}
    for dy = 0, size - 1 do
        local sy = (dy + 0.5) * src / size - 0.5
        local y0 = math.floor(sy)
        local fy = sy - y0
        local run_start
        for dx = 0, size do
            local on = false
            if dx < size then
                local sx = (dx + 0.5) * src / size - 0.5
                local x0 = math.floor(sx)
                local fx = sx - x0
                local v = ink(x0, y0) * (1 - fx) * (1 - fy) + ink(x0 + 1, y0) * fx * (1 - fy)
                    + ink(x0, y0 + 1) * (1 - fx) * fy + ink(x0 + 1, y0 + 1) * fx * fy
                on = v >= 0.5
            end
            if on and not run_start then run_start = dx end
            if not on and run_start then
                runs[#runs + 1] = { run_start, dy, dx - run_start }
                run_start = nil
            end
        end
    end
    run_cache[key][size] = runs
    return runs
end

local function drawIcon(bb, rows, cx, cy, size, color)
    size = math.floor(size)
    local x0, y0 = math.floor(cx - size / 2), math.floor(cy - size / 2)
    for _i, run in ipairs(iconRuns(rows, size)) do
        bb:paintRect(x0 + run[1], y0 + run[2], run[3], 1, color)
    end
end

local function monsterArt(index) return Art.monsters[Core.monsterKind(index)] end

-- Shared surface (board, guide, win map) ----------------------------------------------------------------------------

--- Square board geometry: clue lane above and left of the grid, frame, cells.
local function surfaceLayout(w, h, n, cap_cell, reserve_h)
    local margin = Draw.S(8)
    local lane = Draw.S(30)
    local frame = Draw.S(2)
    local gap = frame + Draw.S(2)
    local cell = math.floor(math.min((w - 2 * margin - lane - gap) / n, (h - 2 * margin - lane - gap - reserve_h) / n))
    cell = math.min(cell, cap_cell)
    local total_w, total_h = lane + gap + n * cell, lane + gap + n * cell
    local ox = math.floor((w - total_w) / 2)
    local oy = margin + math.floor((h - 2 * margin - reserve_h - total_h) / 2)
    return { n = n, cell = cell, lane = lane, gap = gap, frame = frame, gx = ox + lane + gap, gy = oy + lane + gap, ox = ox, oy = oy }
end

local function cornerBrackets(bb, x, y, w, h, arm, t)
    t = t or Draw.S(2)
    arm = arm or Draw.S(10)
    Draw.rect(bb, x, y, arm, t, Draw.BLACK); Draw.rect(bb, x, y, t, arm, Draw.BLACK)
    Draw.rect(bb, x + w - arm, y, arm, t, Draw.BLACK); Draw.rect(bb, x + w - t, y, t, arm, Draw.BLACK)
    Draw.rect(bb, x, y + h - t, arm, t, Draw.BLACK); Draw.rect(bb, x, y + h - arm, t, arm, Draw.BLACK)
    Draw.rect(bb, x + w - arm, y + h - t, arm, t, Draw.BLACK); Draw.rect(bb, x + w - t, y + h - arm, t, arm, Draw.BLACK)
end

local function drawClue(bb, value, placed, chip_x, chip_y, chip_w, chip_h, size)
    local color = Draw.BLACK
    if placed == value then
        Draw.rect(bb, chip_x, chip_y, chip_w, chip_h, Draw.BLACK)
        color = Draw.WHITE
    elseif placed > value then
        Draw.rect(bb, chip_x, chip_y, chip_w, chip_h, Draw.LIGHT)
    end
    Draw.text(bb, tostring(value), chip_x + chip_w / 2, chip_y + chip_h / 2,
        { size = size, bold = true, align = "center", valign = "middle", color = color })
end

--- Draws clue lanes, frame, lattice and cells for board `b` at layout `L` (origin x, y).
local function drawSurface(bb, x, y, L, b, spot)
    local n, cell = L.n, L.cell
    local puzzle = Core.puzzles[b.index]
    local gx, gy = x + L.gx, y + L.gy
    local side = n * cell
    local font = Draw.px2size(L.lane * 0.7)
    local inset = math.floor(L.lane * 0.08)
    for i = 1, n do
        drawClue(bb, puzzle.col_clues[i], Core.colWalls(b, i), gx + (i - 1) * cell, gy - L.gap - L.lane + inset, cell,
            L.lane - 2 * inset, font)
        drawClue(bb, puzzle.row_clues[i], Core.rowWalls(b, i), gx - L.gap - L.lane + inset, gy + (i - 1) * cell,
            L.lane - 2 * inset, cell, font)
    end
    Draw.rect(bb, gx, gy, side, side, Draw.WHITE)
    local info = Core.info(b.index)
    for r = 1, n do
        for c = 1, n do
            if b.marks[r][c] == Core.WALL then
                Draw.rect(bb, gx + (c - 1) * cell, gy + (r - 1) * cell, cell, cell, Draw.BLACK)
            end
        end
    end
    local line = math.max(1, Draw.S(1))
    for i = 1, n - 1 do
        Draw.rect(bb, gx + i * cell - math.floor(line / 2), gy, line, side, Draw.GRAY)
        Draw.rect(bb, gx, gy + i * cell - math.floor(line / 2), side, line, Draw.GRAY)
    end
    Draw.frame(bb, gx - L.frame, gy - L.frame, side + 2 * L.frame, side + 2 * L.frame, L.frame, Draw.BLACK)
    local art = math.floor(cell * 0.74)
    local mon_rows = monsterArt(b.index)
    for r = 1, n do
        for c = 1, n do
            local cx, cy = gx + (c - 0.5) * cell, gy + (r - 0.5) * cell
            if info.monster[r][c] then
                drawIcon(bb, mon_rows, cx, cy, art, Draw.BLACK)
            elseif info.chest[r][c] then
                drawIcon(bb, Art.chest, cx, cy, art, Draw.BLACK)
            elseif b.marks[r][c] == Core.FLOOR then
                Draw.disc(bb, cx, cy, math.max(3, cell * 0.07), Draw.BLACK)
            end
        end
    end
    if spot then
        if spot.lanes then
            local o = math.floor(cell * 0.1)
            cornerBrackets(bb, gx + o - 4, gy - L.gap - L.lane - 4, side - 2 * o + 8, L.lane + 8)
            cornerBrackets(bb, gx - L.gap - L.lane - 4, gy + o - 4, L.lane + 8, side - 2 * o + 8)
        elseif spot.width and spot.width > 0 then
            cornerBrackets(bb, gx + spot.col * cell + 3, gy + spot.row * cell + 3, spot.width * cell - 6,
                spot.height * cell - 6, math.floor(cell * 0.22))
        end
    end
end

-- State -----------------------------------------------------------------------------------------------------------

function Dungeon:setup()
    local saved = Store.load(self.item_id) or {}
    self.solved = {}
    if type(saved.solved) == "table" then
        for index, v in pairs(saved.solved) do
            if v and Core.isPlayable(index) then self.solved[index] = true end
        end
    end
    self.boards = {}
    if type(saved.boards) == "table" then
        for index, snap in pairs(saved.boards) do
            if Core.isPlayable(index) and type(snap) == "table" then
                local b = Core.restore(snap)
                if b and b.index == index and Core.touched(b) and not Core.solved(b) then self.boards[index] = snap end
            end
        end
    end
    self.board = nil
    self.view = "picker"
    self.guide_page = 1
    self.unsaved = 0
    local current = Core.isPlayable(saved.current) and self.boards[saved.current] and saved.current or nil
    if not current then
        for index in pairs(self.boards) do
            if not current or index < current then current = index end
        end
    end
    self.sel = current or Core.nextUnsolved(self.solved)
    self.status = self:pickerStatus()
end

function Dungeon:save()
    if self.board and not Core.solved(self.board) and Core.touched(self.board) then
        self.boards[self.board.index] = Core.snapshot(self.board)
    end
    Store.save(self.item_id, {
        solved = self.solved, boards = self.boards,
        current = self.board and self.boards[self.board.index] and self.board.index or nil,
    })
    self.unsaved = 0
end

function Dungeon:pickerStatus()
    return string.format(_("Cleared %d of %d"), Core.solvedCount(self.solved), Core.campaign_count)
end

function Dungeon:go(view, status)
    self.view = view
    self.status = status
    self:rebuild()
    self:setStatus(status)
    self:refresh("full")
end

function Dungeon:showPicker()
    if self.board then
        if not Core.solved(self.board) and Core.touched(self.board) then
            self.boards[self.board.index] = Core.snapshot(self.board)
        else
            self.boards[self.board.index] = nil
        end
        self.sel = self.board.index
    end
    self.board = nil
    self:save()
    self:go("picker", self:pickerStatus())
end

function Dungeon:openPuzzle(index)
    if not Core.isPlayable(index) then index = Core.FIRST end
    local b = self.boards[index] and Core.restore(self.boards[index]) or nil
    self.board = b or Core.new(index)
    self.sel = index
    self.won = nil
    self:go("board", Core.puzzles[index].name)
end

function Dungeon:showGuide()
    self.guide_page = 1
    self:go("guide", string.format("%s  %d/%d", _("Tutorial"), 1, #Guide))
end

function Dungeon:setGuidePage(page)
    self.guide_page = page
    self:rebuild()
    self:setStatus(string.format("%s  %d/%d", _("Tutorial"), page, #Guide))
    self:refresh()
end

function Dungeon:guideStep(delta)
    local page = self.guide_page + delta
    if page < 1 or page > #Guide then
        self:showPicker()
    else
        self:setGuidePage(page)
    end
end

function Dungeon:clearBoard()
    if not self.board then return end
    Core.reset(self.board)
    self.boards[self.board.index] = nil
    self:save()
    self:refreshBody("full")
end

function Dungeon:undo()
    if self.view ~= "board" or not self.board then return end
    if Core.undo(self.board) then
        self:touchSave()
        self:refreshBody()
    end
end

function Dungeon:touchSave(now)
    self.unsaved = self.unsaved + 1
    if now or self.unsaved >= SAVE_EVERY then self:save() end
end

function Dungeon:onSolved()
    local b = self.board
    local index = b.index
    self.solved[index] = true
    self.boards[index] = nil
    self.won = { index = index, board = b }
    self.board = nil
    self.more = Core.solvedCount(self.solved) < Core.campaign_count
    self.next_index = self.more and Core.nextUnsolved(self.solved) or nil
    self.sel = self.next_index or index
    self:save()
    self:go("won", self:pickerStatus())
end

-- Painting ------------------------------------------------------------------------------------------------------------

function Dungeon:boardLayout(w, h)
    local n = self.board and self.board.size or 8
    return surfaceLayout(w, h, n, Draw.S(80), 0)
end

function Dungeon:cellAt(lx, ly, w, h)
    local L = self:boardLayout(w, h)
    if lx < L.gx or ly < L.gy then return nil end
    local c = math.floor((lx - L.gx) / L.cell) + 1
    local r = math.floor((ly - L.gy) / L.cell) + 1
    if r < 1 or r > L.n or c < 1 or c > L.n then return nil end
    return r, c
end

function Dungeon:pickerLayout(w, h)
    local margin = Draw.S(8)
    local lane = Draw.S(22)
    local gap = Draw.S(3)
    local band_h = Draw.S(34)
    local cell = math.floor(math.min((w - 2 * margin - lane - 7 * gap) / 8, (h - 2 * margin - band_h - 7 * gap) / 8))
    local grid = 8 * cell + 7 * gap
    local left = math.floor((w - lane - grid) / 2)
    return {
        margin = margin, lane = lane, gap = gap, cell = cell, gx = left + lane, gy = margin + math.floor((h - 2 * margin - band_h - grid) / 2),
        lx = left, band = { y = h - margin - band_h, h = band_h }, left = left,
    }
end

function Dungeon:indexAt(lx, ly, w, h)
    local L = self:pickerLayout(w, h)
    local pitch = L.cell + L.gap
    local col = math.floor((lx - L.gx) / pitch)
    local row = math.floor((ly - L.gy) / pitch)
    if lx < L.gx or ly < L.gy or col < 0 or col > 7 or row < 0 or row > 7 then return nil end
    return Core.FIRST + row * 8 + col
end

function Dungeon:paintPicker(bb, x, y, w, h)
    local L = self:pickerLayout(w, h)
    local pitch = L.cell + L.gap
    for tier = 0, 7 do
        local ry = y + L.gy + tier * pitch
        local done = 0
        for slot = 0, 7 do
            local index = Core.FIRST + tier * 8 + slot
            local cx = x + L.gx + slot * pitch
            local cleared = self.solved[index]
            local fg = cleared and Draw.WHITE or Draw.BLACK
            if cleared then
                done = done + 1
                Draw.rect(bb, cx, ry, L.cell, L.cell, Draw.BLACK)
            else
                Draw.frame(bb, cx, ry, L.cell, L.cell, math.max(1, Draw.S(1)), Draw.BLACK)
            end
            drawIcon(bb, monsterArt(index), cx + L.cell / 2, ry + L.cell / 2, math.floor(L.cell * 0.62), fg)
            if self.boards[index] then
                local th = math.floor(L.cell * 0.16)
                for i = 0, th - 1 do
                    local dist = math.abs(i - (th - 1) / 2)
                    local wd = math.floor(th * 0.85 * (1 - dist / (th / 2)))
                    if wd > 0 then Draw.rect(bb, cx + 5, ry + 5 + i, wd, 1, fg) end
                end
            end
            if index == self.sel then
                local o = Draw.S(3)
                cornerBrackets(bb, cx - o, ry - o, L.cell + 2 * o, L.cell + 2 * o, math.floor(L.cell * 0.28), Draw.S(2))
            end
        end
        local chip_w = L.lane - Draw.S(3)
        if done == 8 then Draw.rect(bb, x + L.lx, ry, chip_w, L.cell, Draw.BLACK) end
        Draw.text(bb, tostring(tier + 1), x + L.lx + chip_w / 2, ry + L.cell / 2,
            { size = Draw.px2size(L.cell * 0.3), bold = true, align = "center", valign = "middle", color = done == 8 and Draw.WHITE or Draw.BLACK })
    end
    -- The selected dungeon, named at the foot with its creature.
    local p = Core.puzzles[self.sel]
    local by = y + L.band.y
    local icon = L.band.h
    drawIcon(bb, monsterArt(self.sel), x + L.margin + icon / 2, by + L.band.h / 2, icon, Draw.BLACK)
    local tw = w - 2 * L.margin - icon - Draw.S(8)
    Draw.text(bb, p.name, x + L.margin + icon + Draw.S(8), by + L.band.h / 2,
        { size = Draw.fitSize(p.name, tw, L.band.h * 0.9, { bold = true }), bold = true, valign = "middle", maxw = tw })
end

function Dungeon:paintBoard(bb, x, y, w, h)
    local L = self:boardLayout(w, h)
    drawSurface(bb, x, y, L, self.board, nil)
end

function Dungeon:paintGuide(bb, x, y, w, h)
    local page = Guide[self.guide_page]
    local b = Core.guideBoard(self.guide_page)
    local caption_h = Draw.S(96)
    local L = surfaceLayout(w, h, b.size, Draw.S(82), caption_h + Draw.S(8))
    drawSurface(bb, x, y, L, b, page.spotlight)
    local ty = y + L.gy + b.size * L.cell + Draw.S(14)
    Draw.text(bb, _(page.title), x + w / 2, ty, { size = Draw.px2size(Draw.S(22)), bold = true, align = "center" })
    Draw.para(bb, _(page.body), x + Draw.S(14), ty + Draw.S(28), w - Draw.S(28),
        { size = Draw.px2size(Draw.S(18)), align = "center" })
end

function Dungeon:paintWon(bb, x, y, w, h)
    local won = self.won
    if not won then return end
    local p = Core.puzzles[won.index]
    local margin = Draw.S(10)
    local name_h = Draw.S(30)
    Draw.text(bb, _("CLEARED"), x + w / 2, y + margin + Draw.S(10), { size = Draw.px2size(Draw.S(22)), bold = true, align = "center", valign = "middle" })
    Draw.text(bb, p.name, x + w / 2, y + margin + Draw.S(38) + name_h / 2,
        { size = Draw.fitSize(p.name, w - 2 * margin, name_h, { bold = true }), bold = true, align = "center", valign = "middle", maxw = w - 2 * margin })
    local top = y + margin + Draw.S(38) + name_h + Draw.S(12)
    local area = math.min(w - 4 * margin, h - (top - y) - margin)
    local n = p.size
    local cell = math.floor(area / n)
    local mx = x + math.floor((w - cell * n) / 2)
    local my = top + math.floor((area - cell * n) / 2)
    local info = Core.info(won.index)
    local t = Draw.S(2)
    Draw.frame(bb, mx - t, my - t, cell * n + 2 * t, cell * n + 2 * t, t, Draw.BLACK)
    for r = 1, n do
        for c = 1, n do
            local cx, cy = mx + (c - 1) * cell, my + (r - 1) * cell
            if info.wall[r][c] then
                Draw.rect(bb, cx, cy, cell, cell, Draw.BLACK)
            elseif info.monster[r][c] then
                drawIcon(bb, monsterArt(won.index), cx + cell / 2, cy + cell / 2, math.floor(cell * 0.74), Draw.BLACK)
            elseif info.chest[r][c] then
                drawIcon(bb, Art.chest, cx + cell / 2, cy + cell / 2, math.floor(cell * 0.74), Draw.BLACK)
            end
        end
    end
end

-- GameScreen hooks ----------------------------------------------------------------------------------------------------

function Dungeon:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == "board" and self.board then
        self:paintBoard(bb, x, y, w, h)
    elseif self.view == "guide" then
        self:paintGuide(bb, x, y, w, h)
    elseif self.view == "won" then
        self:paintWon(bb, x, y, w, h)
    else
        self:paintPicker(bb, x, y, w, h)
    end
end

function Dungeon:onBodyTap(lx, ly, w, h)
    if self.view == "board" and self.board then
        local r, c = self:cellAt(lx, ly, w, h)
        if not r then return false end
        if not Core.tap(self.board, r, c) then return false end
        if Core.solved(self.board) then
            self:onSolved()
            return false
        end
        self:touchSave()
        return true
    elseif self.view == "picker" then
        local index = self:indexAt(lx, ly, w, h)
        if not index then return false end
        if index == self.sel then
            self:openPuzzle(index)    -- a second tap on the chosen dungeon opens it
            return false
        end
        return self:select(index)
    end
    return false
end

--- Picks a dungeon on the map. The footer says Resume or Play, so it is rebuilt when that changes.
function Dungeon:select(index)
    if index == self.sel then return false end
    local relabel = (self.boards[index] ~= nil) ~= (self.boards[self.sel] ~= nil)
    self.sel = index
    if relabel then
        self:rebuild()
        self:refresh()
        return false
    end
    return true
end

function Dungeon:moveSelection(delta)
    local sel = self.sel + delta
    if sel < Core.FIRST or sel > Core.count then return false end
    return self:select(sel)
end

function Dungeon:onKeyNext()
    if self.view == "picker" then return self:moveSelection(1) end
    if self.view == "guide" then self:guideStep(1) end
    return false
end

function Dungeon:onKeyPrev()
    if self.view == "picker" then return self:moveSelection(-1) end
    if self.view == "board" then self:undo() return false end
    if self.view == "guide" then self:guideStep(-1) end
    return false
end

--- Back steps out one level: board to map, guide to the page before (or the map), map closes the game.
function Dungeon:onShelfClose()
    if self.view == "picker" or self.setup_error then
        self:close()
    elseif self.view == "guide" and self.guide_page > 1 then
        self:setGuidePage(self.guide_page - 1)
    else
        self:showPicker()
    end
    return true
end

function Dungeon:getButtons()
    if self.view == "board" then
        return {
            { text = _("Undo"), callback = function() self:undo() end },
            { text = _("Clear"), callback = function()
                self:ask(_("Remove every mark from this dungeon?"), _("Clear"), function() self:clearBoard() end)
            end },
            { text = _("Dungeons"), callback = function() self:showPicker() end },
        }
    elseif self.view == "guide" then
        local last = self.guide_page == #Guide
        return {
            { text = self.guide_page == 1 and _("Back") or _("Prev"), callback = function() self:guideStep(-1) end },
            { text = last and _("Done") or _("Next"), callback = function() self:guideStep(1) end },
        }
    elseif self.view == "won" then
        local more = self.next_index ~= nil
        local buttons = {}
        if more then
            table.insert(buttons, { text = _("Next"), callback = function() self:openPuzzle(self.next_index) end })
        end
        table.insert(buttons, { text = _("Dungeons"), callback = function() self:showPicker() end })
        return buttons
    end
    return {
        { text = _("Tutorial"), callback = function() self:showGuide() end },
        { text = self.boards[self.sel] and _("Resume") or _("Play"), callback = function() self:openPuzzle(self.sel) end },
    }
end

function Dungeon:getMenuItems()
    local items = {}
    if self.view == "board" then
        table.insert(items, { text = _("Undo"), callback = function() self:undo() end })
        table.insert(items, { text = _("Back to the dungeon map"), callback = function() self:showPicker() end })
    end
    if self.view ~= "guide" then
        table.insert(items, { text = _("Tutorial"), callback = function() self:showGuide() end })
    end
    if self.view == "picker" then
        table.insert(items, { text = _("Reset all D&Diagrams progress"), callback = function()
            self:ask(_("Forget every cleared dungeon and all progress?"), _("Reset"), function()
                self.solved, self.boards, self.board = {}, {}, nil
                self.sel = Core.FIRST
                self:save()
                self:go("picker", self:pickerStatus())
            end)
        end })
    end
    return items
end

return Dungeon
