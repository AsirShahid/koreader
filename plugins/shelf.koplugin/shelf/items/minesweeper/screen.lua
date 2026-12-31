--[[--
Minesweeper screen. Port of CrossPlay's MinesweeperActivity.

Tap a cell to dig it. A dug cell shows how many mines touch it, or opens its neighbours if that is zero.
Hold a cell to plant or lift a flag; or switch on Flag mode (button below, or the DIG/FLAG pill above the
board) and plain taps flag. Tap a number that already carries all its flags to open the rest of its
neighbours at once (a chord). The first tap is always safe. The settled board stays on screen with the
mines bared; tap the bar under it for the result. CrossPlay's board is "Classic" (8 x 10, 10 mines);
Small, Medium and Large and the timer and best times were added for the Verta.
The game is saved on close and resumes with its clock where it was.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Core = require("shelf/items/minesweeper/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local bit = require("bit")
local MINE, REVEALED, FLAGGED = Core.MINE, Core.REVEALED, Core.FLAGGED
local COVERED = Blitbuffer.COLOR_GRAY_B
-- The numbers' usual colours, 1 to 8 (black on a gray screen).
local DIGIT = { { "blue", 0x58 }, { "green", 0x60 }, { "red", 0x58 }, { "purple", 0x40 }, { "brown", 0x50 }, { "teal", 0x60 }, { "pink", 0x60 }, { "orange", 0x70 } }

local SIZE_NAMES = { small = _("Small"), classic = _("Classic"), medium = _("Medium"), large = _("Large") }

-- Pauses longer than this between two taps do not count towards the clock.
local MAX_GAP = 30

local Minesweeper = GameScreen:extend{
    item_id = "minesweeper",
    title = _("Minesweeper"),
    rules = _([[Find every safe cell without opening a mine.

Tap a cell to dig it. A number tells you how many of the eight cells around it hold a mine. A cell with no number (zero) opens everything around it, and so on.

FLAGS
Hold a cell to plant a flag where you think a mine is, and hold again to lift it. Or press Flag mode (under the board, or tap the DIG/FLAG pill) and plain taps plant and lift flags. A flag cannot be dug, and opening a blank area stops at it. The counter shows the mines left to find, minus your flags.

CHORDING
Tap a number that already has as many flags around it as its value, and all of its other neighbours open at once. This is a shortcut for tapping them one by one: if a flag is in the wrong place, you will open a mine. A number with the wrong count does nothing.

THE FIRST TAP
The first cell you dig, and the cells around it, never hold a mine, so you always start with an open area.

WINNING
Open every safe cell to win. Open a mine and the game is over: the mines are shown, wrong flags are crossed out, and the mine you hit is black. Tap the bar under the board for the result.

SIZES AND TIMES
Classic is the CrossPlay board, 8 by 10 with 10 mines. Small, Medium and Large are other sizes. The clock starts at your first tap. A pause of more than 30 seconds between taps is not counted. Your best time for each size is kept.]]),
    rules_colour = {
        { _("the mine you hit is black"), _("the mine you hit is on red") },
    },
}

-- State ---------------------------------------------------------------------

local function newSeed()
    return math.floor(os.time() * 1000 + (os.clock() * 1e6) % 1000003) % 4294967296
end

local function emptyStats() return { wins = 0, losses = 0, best = nil } end

function Minesweeper:setup()
    local saved = Store.load(self.item_id) or {}
    self.stats = saved.stats or {}
    self.size_id = saved.size or "classic"
    self.flag_mode = saved.flag_mode or false
    self.elapsed = saved.elapsed or 0
    self.counted = saved.counted or false
    self.stamp = os.time()
    self.cursor = nil
    self.game = Core.unpack(saved.game)
    if self.game then
        local matched = false
        for _i, s in ipairs(Core.SIZES) do
            if s.cols == self.game.cols and s.rows == self.game.rows and s.mines == self.game.mines then
                self.size_id, matched = s.id, true
            end
        end
        if not matched then self.game = nil end
    end
    if not self.game then self:resetGame(self.size_id) end
    self:updateStatus()
end

function Minesweeper:save()
    self:tick()
    Store.save(self.item_id, {
        size = self.size_id, game = Core.pack(self.game), elapsed = self.elapsed,
        flag_mode = self.flag_mode, stats = self.stats, counted = self.counted,
    })
end

function Minesweeper:sizeInfo() return Core.sizeById(self.size_id) end

function Minesweeper:sizeStats()
    local s = self.stats[self.size_id]
    if not s then
        s = emptyStats()
        self.stats[self.size_id] = s
    end
    return s
end

function Minesweeper:resetGame(size_id)
    local size = Core.sizeById(size_id)
    self.size_id = size.id
    self.game = Core.new(size.cols, size.rows, size.mines, newSeed())
    self.elapsed, self.stamp, self.counted = 0, os.time(), false
end

-- Clock -------------------------------------------------------------------------

--- Adds the time since the last tap (capped) to the clock while a game is running.
function Minesweeper:tick()
    local now = os.time()
    if self.game.status == "playing" then
        self.elapsed = self.elapsed + math.min(math.max(now - self.stamp, 0), MAX_GAP)
    end
    self.stamp = now
end

function Minesweeper:seconds()
    if self.game.status == "playing" then
        return self.elapsed + math.min(math.max(os.time() - self.stamp, 0), MAX_GAP)
    end
    return self.elapsed
end

local function clockText(seconds)
    seconds = math.floor(seconds)
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

function Minesweeper:updateStatus()
    local size = self:sizeInfo()
    local best = self:sizeStats().best
    local text = string.format(_("%s, %d x %d, %d mines"), SIZE_NAMES[size.id], size.cols, size.rows, size.mines)
    if best then text = text .. string.format(_(". Best %s"), clockText(best)) end
    self.status = text
    if self.title_bar then self:setStatus(text) end
end

-- Flow ------------------------------------------------------------------------------

function Minesweeper:newGame(size_id)
    self:resetGame(size_id or self.size_id)
    self.cursor = nil
    self:updateStatus()
    self:refresh("full")
end

--- Called after every change: starts the clock, and records the result once.
function Minesweeper:afterChange(was)
    local g = self.game
    if was == "fresh" and g.status ~= "fresh" then self.elapsed, self.stamp = 0, os.time() end
    if Core.over(g) and not self.counted then
        self:tick()
        self.counted = true
        local s = self:sizeStats()
        if g.status == "won" then
            s.wins = s.wins + 1
            local t = math.max(1, math.floor(self.elapsed))
            self.new_best = (s.best == nil or t < s.best)
            if self.new_best then s.best = t end
        else
            s.losses = s.losses + 1
            self.new_best = false
        end
        self:updateStatus()
        self:save()
    end
end

function Minesweeper:dig(col, row)
    local g = self.game
    local was = g.status
    self:tick()
    local changed
    if self.flag_mode then
        changed = Core.toggleFlag(g, col, row)
    else
        changed = Core.dig(g, col, row)
    end
    if changed then self:afterChange(was) end
    return changed
end

function Minesweeper:flag(col, row)
    self:tick()
    return Core.toggleFlag(self.game, col, row)
end

function Minesweeper:showResult()
    local g = self.game
    local s = self:sizeStats()
    local size = self:sizeInfo()
    local lines = {}
    if g.status == "won" then
        lines[1] = string.format(_("You win! Time %s."), clockText(self.elapsed))
        if self.new_best then lines[#lines + 1] = _("New best time for this size.") end
    else
        lines[1] = _("You hit a mine.")
        lines[#lines + 1] = string.format(_("Time %s."), clockText(self.elapsed))
    end
    local revealed, right = 0, 0
    for c = 0, g.cols - 1 do
        for r = 0, g.rows - 1 do
            local v = g.cell[c][r]
            if bit.band(v, REVEALED) ~= 0 and bit.band(v, MINE) == 0 then revealed = revealed + 1 end
            if bit.band(v, FLAGGED) ~= 0 and bit.band(v, MINE) ~= 0 then right = right + 1 end
        end
    end
    lines[#lines + 1] = string.format(_("%d of %d safe cells opened. Flags on mines: %d."), revealed, g.cols * g.rows - g.mines, right)
    lines[#lines + 1] = string.format(_("%s: %d won, %d lost%s."), SIZE_NAMES[size.id], s.wins, s.losses,
        s.best and (", best " .. clockText(s.best)) or "")
    self:choose(table.concat(lines, "\n"), {
        { text = _("Play again"), callback = function() self:newGame(self.size_id) end },
        { text = _("Choose a size"), callback = function() self:askNewGame() end },
        { text = _("Back to the board"), callback = function() end },
    })
end

-- Geometry ------------------------------------------------------------------------------

function Minesweeper:layout(w, h)
    local g = self.game
    local m = Draw.S(8)
    local frame = Draw.S(3)
    local strip = Draw.S(28)
    local capsule = Draw.S(32)
    local gap = Draw.S(6)
    local cell = math.floor(math.min((w - 2 * m - 2 * frame) / g.cols, (h - 2 * m - strip - capsule - 2 * gap - 2 * frame) / g.rows))
    local bw, bh = cell * g.cols, cell * g.rows
    local total = strip + gap + bh + 2 * frame + gap + capsule
    local top = math.max(m, math.floor((h - total) / 2))
    return {
        m = m, frame = frame, strip = strip, capsule = capsule, gap = gap, cell = cell, bw = bw, bh = bh,
        strip_y = top, bx = math.floor((w - bw) / 2), by = top + strip + gap + frame,
        capsule_y = top + strip + gap + bh + 2 * frame + gap,
        pill_w = Draw.S(70),
    }
end

function Minesweeper:cellAt(lx, ly, w, h)
    local L = self:layout(w, h)
    local g = self.game
    local dx, dy = lx - L.bx, ly - L.by
    if dx < 0 or dy < 0 or dx >= L.bw or dy >= L.bh then return nil end
    return math.floor(dx / L.cell), math.floor(dy / L.cell)
end

-- Drawing ----------------------------------------------------------------------------------

local function drawMine(bb, cx, cy, s, ink, hole)
    local r = math.floor(s * 0.2)
    local t = math.max(3, math.floor(s * 0.05))
    local len = math.floor(s * 0.32)
    Draw.line(bb, cx - len, cy, cx + len, cy, t, ink)
    Draw.line(bb, cx, cy - len, cx, cy + len, t, ink)
    local d = math.floor(len * 0.72)
    Draw.line(bb, cx - d, cy - d, cx + d, cy + d, t, ink)
    Draw.line(bb, cx - d, cy + d, cx + d, cy - d, t, ink)
    Draw.disc(bb, cx, cy, r, ink)
    Draw.disc(bb, cx - r * 0.35, cy - r * 0.35, math.max(2, math.floor(r * 0.3)), hole)
end

local function drawFlag(bb, cx, cy, s)
    local pole_w = math.max(3, math.floor(s * 0.07))
    local pole_x = math.floor(cx - s * 0.1)
    local top = math.floor(cy - s * 0.3)
    local bottom = math.floor(cy + s * 0.27)
    Draw.rect(bb, pole_x, top, pole_w, bottom - top, Draw.BLACK)
    local th = math.floor(s * 0.3)
    local tw = math.floor(s * 0.3)
    for i = 0, th - 1 do
        local k = 1 - math.abs(i - (th - 1) / 2) / (th / 2)
        Draw.rect(bb, pole_x + pole_w, top + i, math.max(1, math.floor(tw * k)), 1, Draw.ink("red", Draw.BLACK, 0x50))
    end
    Draw.rect(bb, math.floor(cx - s * 0.22), bottom - math.max(2, math.floor(s * 0.03)), math.floor(s * 0.38), math.max(4, math.floor(s * 0.07)), Draw.BLACK)
end

function Minesweeper:paintBody(bb, x, y, w, h)
    local g = self.game
    local L = self:layout(w, h)
    local cell = L.cell
    local over = Core.over(g)
    local bx, by = x + L.bx, y + L.by

    -- Strip: mines left, clock, tap mode.
    local size = Draw.px2size(L.strip * 0.68)
    local sy = y + L.strip_y + L.strip / 2
    Draw.text(bb, string.format(_("MINES %d"), g.status == "won" and 0 or Core.minesRemaining(g)), bx, sy, { size = size, bold = true, valign = "middle" })
    Draw.text(bb, clockText(self:seconds()), x + w / 2, sy, { size = size, bold = true, align = "center", valign = "middle" })
    local px = bx + L.bw - L.pill_w
    if self.flag_mode then
        Draw.box(bb, px, y + L.strip_y, L.pill_w, L.strip, { fill = Draw.BLACK, r = math.floor(L.strip / 2) })
        Draw.text(bb, _("FLAG"), px + L.pill_w / 2, sy, { size = size, bold = true, align = "center", valign = "middle", color = Draw.WHITE })
    else
        Draw.box(bb, px, y + L.strip_y, L.pill_w, L.strip, { fill = Draw.WHITE, border = Draw.S(2), r = math.floor(L.strip / 2) })
        Draw.text(bb, _("DIG"), px + L.pill_w / 2, sy, { size = size, bold = true, align = "center", valign = "middle" })
    end

    -- Board.
    Draw.frame(bb, bx - L.frame, by - L.frame, L.bw + 2 * L.frame, L.bh + 2 * L.frame, L.frame, Draw.BLACK)
    local digit_size = Draw.px2size(cell * 0.62)
    local struck = g.struck
    for c = 0, g.cols - 1 do
        for r = 0, g.rows - 1 do
            local v = g.cell[c][r]
            local cx0, cy0 = bx + c * cell, by + r * cell
            local mid_x, mid_y = cx0 + cell / 2, cy0 + cell / 2
            local is_mine = bit.band(v, MINE) ~= 0
            local flagged = bit.band(v, FLAGGED) ~= 0
            local revealed = bit.band(v, REVEALED) ~= 0
            if revealed then
                if is_mine then
                    -- The mine that was struck: black with a white mine.
                    local ground = Draw.ink("red", Draw.BLACK, 0x50)
                    Draw.rect(bb, cx0, cy0, cell, cell, ground)
                    drawMine(bb, mid_x, mid_y, cell, Draw.WHITE, ground)
                else
                    Draw.rect(bb, cx0, cy0, cell, cell, Draw.WHITE)
                    local n = Core.neighbouringMines(g, c, r)
                    if n > 0 then
                        Draw.text(bb, tostring(n), mid_x, mid_y, { size = digit_size, bold = true, align = "center", valign = "middle",
                            color = Draw.ink(DIGIT[n][1], Draw.BLACK, DIGIT[n][2]) })
                    end
                end
            else
                Draw.rect(bb, cx0, cy0, cell, cell, COVERED)
                if over and is_mine and not flagged then
                    -- Settled: bare the mines (or flag them all when you won).
                    if g.status == "won" then drawFlag(bb, mid_x, mid_y, cell) else drawMine(bb, mid_x, mid_y, cell, Draw.BLACK, COVERED) end
                elseif flagged then
                    drawFlag(bb, mid_x, mid_y, cell)
                    if over and not is_mine then
                        -- A wrong flag: crossed out.
                        local d = math.floor(cell * 0.32)
                        local t = math.max(4, math.floor(cell * 0.07))
                        Draw.line(bb, mid_x - d, mid_y - d, mid_x + d, mid_y + d, t, Draw.BLACK)
                        Draw.line(bb, mid_x - d, mid_y + d, mid_x + d, mid_y - d, t, Draw.BLACK)
                    end
                end
            end
        end
    end
    if self.cursor and not over then
        local kx, ky = bx + self.cursor[1] * cell, by + self.cursor[2] * cell
        local len, t = math.max(10, math.floor(cell * 0.3)), math.max(4, math.floor(cell * 0.07))
        Draw.rect(bb, kx + 2, ky + 2, len, t); Draw.rect(bb, kx + 2, ky + 2, t, len)
        Draw.rect(bb, kx + cell - len - 2, ky + 2, len, t); Draw.rect(bb, kx + cell - t - 2, ky + 2, t, len)
        Draw.rect(bb, kx + 2, ky + cell - t - 2, len, t); Draw.rect(bb, kx + 2, ky + cell - len - 2, t, len)
        Draw.rect(bb, kx + cell - len - 2, ky + cell - t - 2, len, t); Draw.rect(bb, kx + cell - t - 2, ky + cell - len - 2, t, len)
    end
    -- Grid lines over the cells.
    for c = 1, g.cols - 1 do Draw.rect(bb, bx + c * cell - 1, by, 2, L.bh, Draw.DARK) end
    for r = 1, g.rows - 1 do Draw.rect(bb, bx, by + r * cell - 1, L.bw, 2, Draw.DARK) end

    -- Capsule: hint while playing, verdict when settled.
    local cx, cy, cw, ch = bx - L.frame, y + L.capsule_y, L.bw + 2 * L.frame, L.capsule
    local text
    if g.status == "won" then
        text = string.format(_("YOU WIN: %s  (TAP FOR RESULT)"), clockText(self.elapsed))
    elseif g.status == "lost" then
        text = _("BOOM  (TAP FOR RESULT)")
    elseif g.status == "fresh" then
        text = _("TAP ANY CELL: THE FIRST IS SAFE")
    else
        text = self.flag_mode and _("TAP OR HOLD TO FLAG") or _("TAP TO DIG, HOLD TO FLAG")
    end
    local tsize = Draw.px2size(ch * 0.5)
    if over then
        Draw.box(bb, cx, cy, cw, ch, { fill = Draw.BLACK, r = math.floor(ch / 2) })
        Draw.text(bb, text, cx + cw / 2, cy + ch / 2, { size = tsize, bold = true, align = "center", valign = "middle", color = Draw.WHITE })
    else
        Draw.box(bb, cx, cy, cw, ch, { fill = Draw.WHITE, border = Draw.S(2), r = math.floor(ch / 2) })
        Draw.text(bb, text, cx + cw / 2, cy + ch / 2, { size = tsize, bold = true, align = "center", valign = "middle" })
    end
end

-- Input -----------------------------------------------------------------------------------

function Minesweeper:onBodyTap(lx, ly, w, h)
    local L = self:layout(w, h)
    -- The DIG/FLAG pill above the board toggles the tap mode.
    if ly >= L.strip_y - L.gap and ly < L.strip_y + L.strip + L.gap and lx >= L.bx + L.bw - L.pill_w - Draw.S(10) and lx < L.bx + L.bw + Draw.S(6) then
        self.flag_mode = not self.flag_mode
        return true
    end
    if ly >= L.capsule_y and ly < L.capsule_y + L.capsule and Core.over(self.game) then
        self:showResult()
        return false
    end
    local col, row = self:cellAt(lx, ly, w, h)
    if not col then return false end
    return self:dig(col, row)
end

function Minesweeper:onBodyHold(lx, ly, w, h)
    local col, row = self:cellAt(lx, ly, w, h)
    if not col then return false end
    return self:flag(col, row)
end

function Minesweeper:toggleFlagMode()
    self.flag_mode = not self.flag_mode
    self:refreshBody()
end

-- Page buttons: Next/Previous move a cursor over the cells in reading order (corner marks), and the
-- "Dig / flag" button acts on it like a tap would (Flag mode decides which).
function Minesweeper:stepCursor(delta)
    local g = self.game
    if Core.over(g) then return false end
    local n = g.cols * g.rows
    local at = self.cursor and (self.cursor[2] * g.cols + self.cursor[1]) or (delta > 0 and -1 or n)
    at = (at + delta) % n
    self.cursor = { at % g.cols, math.floor(at / g.cols) }
    return true
end

function Minesweeper:onKeyNext() return self:stepCursor(1) end
function Minesweeper:onKeyPrev() return self:stepCursor(-1) end

function Minesweeper:useCursor()
    if not self.cursor then
        if self:stepCursor(1) then self:refreshBody() end
        return
    end
    if self:dig(self.cursor[1], self.cursor[2]) then self:refreshBody() end
end

function Minesweeper:getButtons()
    return {
        { text = _("New game"), callback = function() self:askNewGame() end },
        { text = _("Flag mode"), callback = function() self:toggleFlagMode() end },
        { text = _("Dig / flag"), callback = function() self:useCursor() end },
    }
end

function Minesweeper:askNewGame()
    local entries = {}
    for _i, s in ipairs(Core.SIZES) do
        table.insert(entries, {
            text = string.format(_("%s: %d x %d, %d mines"), SIZE_NAMES[s.id], s.cols, s.rows, s.mines) .. (s.id == self.size_id and "  \u{2713}" or ""),
            callback = function() self:newGame(s.id) end,
        })
    end
    self:choose(_("New game"), entries)
end

function Minesweeper:getMenuItems()
    local items = {}
    for _i, s in ipairs(Core.SIZES) do
        table.insert(items, {
            text = string.format(_("New %s game (%d x %d)"), SIZE_NAMES[s.id], s.cols, s.rows),
            callback = function() self:newGame(s.id) end,
        })
    end
    table.insert(items, { text = _("Best times and records"), callback = function() self:showRecords() end })
    table.insert(items, { text = _("Reset records"), callback = function()
        self.stats = {}
        self:updateStatus()
    end })
    return items
end

function Minesweeper:showRecords()
    local lines = {}
    for _i, s in ipairs(Core.SIZES) do
        local st = self.stats[s.id] or emptyStats()
        lines[#lines + 1] = string.format(_("%s (%d x %d): %d won, %d lost, best %s"), SIZE_NAMES[s.id], s.cols, s.rows, st.wins, st.losses,
            st.best and clockText(st.best) or "-")
    end
    self:message(table.concat(lines, "\n"))
end

return Minesweeper
