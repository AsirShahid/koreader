--[[--
Knucklebones screen. Port of CrossPlay's KnucklebonesActivity and KnucklebonesScreens, minus link
(two-device) play.

Modes: against the computer (your board is the bottom one) or two players on one device (the
player on the move drops into their own board). Tap a column of your board to drop the die there.
Page buttons: Back moves a marker over your columns, Forward drops the die in the marked column.
]]

local Core = require("shelf/items/knucklebones/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local Brain = Core.Brain

local Knucklebones = GameScreen:extend{
    item_id = "knucklebones",
    title = _("Knucklebones"),
    rules = _([[Two boards face each other, three columns each. On your turn the die is rolled for you. Drop it into one of your three columns (tap the column). Dice stack up from the edge of your board.

Matching dice in a column multiply: each number scores its value times how many of it the column holds, times that count again. One 4 is 4, two 4s are 16, three 4s are 36. Black dice are the ones in a match.

Placing a die destroys every die of the same number in the other player's facing column. Only that column, only that number. Stacking builds your score, and wrecking their stacks lowers theirs.

The match ends the moment either board is full, with no extra turn for the other player. The higher total wins. You can end it by filling your own board and still lose, so watch the scores.

Page buttons: Back moves a marker between your columns and Forward drops the die in the marked column.]]),
}

local STEP_SECS = 0.7

function Knucklebones:setup()
    local saved = Store.load(self.item_id) or {}
    self.record = saved.record or { wins = 0, losses = 0, draws = 0, last_mine = 0, last_theirs = 0 }
    self.mode = saved.mode or "computer"       -- "computer" | "two"
    self.counted = saved.counted or false
    self.game = nil
    if saved.game and Core.plausible(saved.game) then self.game = saved.game end
    if not self.game then
        self.game = Core.new(self:freshSeed())
        self.counted = false
    end
    self.cursor = 1
    self.note = saved.note
    self.cpu_busy = false
    self:afterChange()
end

function Knucklebones:save()
    Store.save(self.item_id, {
        game = self.game, mode = self.mode, record = self.record, counted = self.counted, note = self.note,
    })
end

function Knucklebones:freshSeed()
    return (os.time() * 2654435761 + math.floor(os.clock() * 1000000)) % 4294967295 + 1
end

function Knucklebones:computerTurn()
    return self.mode == "computer" and not Core.over(self.game) and self.game.turn == 2
end

function Knucklebones:humanTurn()
    return not Core.over(self.game) and not self:computerTurn()
end

function Knucklebones:names()
    if self.mode == "computer" then return _("You"), _("Computer") end
    return _("Player 1"), _("Player 2")
end

function Knucklebones:recordResult()
    if self.counted then return end
    self.counted = true
    if self.mode ~= "computer" then return end
    local r = self.record
    local mine, theirs = Core.score(self.game.grid[1]), Core.score(self.game.grid[2])
    if mine > theirs then r.wins = r.wins + 1 elseif theirs > mine then r.losses = r.losses + 1 else r.draws = r.draws + 1 end
    r.last_mine, r.last_theirs = mine, theirs
end

function Knucklebones:resultText()
    local w = Core.winner(self.game)
    if w == 0 then return _("A draw") end
    if self.mode == "computer" then return w == 1 and _("You win!") or _("The computer wins.") end
    return w == 1 and _("Player 1 wins!") or _("Player 2 wins!")
end

-- "Computer: 5 in column 2, knocked out 1." (computer games only)
function Knucklebones:describe(last)
    if not last or self.mode ~= "computer" then return nil end
    local who = last.seat == 1 and _("You") or _("Computer")
    local text = string.format(_("%s: %d in column %d"), who, last.value, last.col)
    if last.destroyed > 0 then text = text .. string.format(_(", knocked out %d"), last.destroyed) end
    return text .. "."
end

function Knucklebones:statusText()
    local g = self.game
    if Core.over(g) then
        return self:resultText() .. string.format("  %d - %d", Core.score(g.grid[1]), Core.score(g.grid[2]))
    end
    if self:computerTurn() then return _("Computer is playing\u{2026}") end
    local mover
    if self.mode == "two" then mover = g.turn == 1 and _("Player 1: ") or _("Player 2: ") else mover = "" end
    if self.note and self.mode == "computer" then
        return self.note .. string.format(_(" Your die: %d"), g.die)
    end
    return mover .. string.format(_("Drop the %d in a column"), g.die)
end

function Knucklebones:afterChange()
    local g = self.game
    if Core.over(g) then self:recordResult() end
    local text = self:statusText()
    if self.title_bar and text ~= self.status then self:setStatus(text) else self.status = text end
    if self:computerTurn() and not self.cpu_busy then
        self.cpu_busy = true
        self:later(self.step_secs or STEP_SECS, function() self:computerMove() end)
    end
end

function Knucklebones:computerMove()
    self.cpu_busy = false
    if not self:computerTurn() then return end
    local col = Brain.chooseColumn(self.game)
    if col then Core.place(self.game, col) end
    self.note = self:describe(self.game.last)
    self:afterChange()
    self:refreshBody()
end

function Knucklebones:drop(col)
    if not self:humanTurn() then return false end
    if not Core.place(self.game, col) then return false end
    self.note = self:describe(self.game.last)
    self.cursor = col
    self:afterChange()
    return true
end

function Knucklebones:newGame(mode)
    if mode then self.mode = mode end
    self.game = Core.new(self:freshSeed())
    self.counted = false
    self.note = nil
    self.cursor = 1
    self:afterChange()
    self:refresh("full")
end

-- Geometry -------------------------------------------------------------------

function Knucklebones:layout(w, h)
    local L = { w = w, h = h }
    local pad = math.floor(w * 0.015)
    local gap = math.max(6, math.floor(w * 0.008))
    local band = math.floor(h * 0.045)
    local cell = math.floor((h - 2 * pad - 2 * band - 2 * gap - 4 * gap) / 7)
    cell = math.min(cell, math.floor((w * 0.62 - 2 * gap) / 3))
    L.pad, L.gap, L.band, L.cell = pad, gap, band, cell
    L.gw = 3 * cell + 2 * gap
    L.gx = math.floor((w - L.gw) / 2)
    -- Vertical ladder: theirs (seat 2) grid, its column scores, the die, yours, its column scores.
    local total = 7 * cell + 2 * band + 6 * gap
    local top = pad + math.floor((h - 2 * pad - total) / 2)
    L.theirs_y = top
    L.theirs_band_y = L.theirs_y + L.gw + gap
    L.die_y = L.theirs_band_y + band + gap
    L.yours_y = L.die_y + cell + gap
    L.yours_band_y = L.yours_y + L.gw + gap
    return L
end

-- Top-left of cell (col, row) on the board of `seat`. Seat 2 hangs from the top edge, seat 1 stands on the bottom.
function Knucklebones:cellPos(L, seat, col, row)
    local x = L.gx + (col - 1) * (L.cell + L.gap)
    if seat == 2 then
        return x, L.theirs_y + (row - 1) * (L.cell + L.gap)
    end
    return x, L.yours_y + L.gw - L.cell - (row - 1) * (L.cell + L.gap)
end

function Knucklebones:columnRect(L, seat, col)
    local x = L.gx + (col - 1) * (L.cell + L.gap)
    local y = seat == 2 and L.theirs_y or L.yours_y
    return x, y, L.cell, L.gw
end

-- Whose board a drop goes to: yours, or the mover's in a two-player game.
function Knucklebones:targetSeat()
    if self.mode == "two" then return self.game.turn end
    return 1
end

-- Drawing --------------------------------------------------------------------

local function bracket(bb, x, y, w, h, arm, weight)
    Draw.rect(bb, x, y, arm, weight, Draw.BLACK); Draw.rect(bb, x + w - arm, y, arm, weight, Draw.BLACK)
    Draw.rect(bb, x, y + h - weight, arm, weight, Draw.BLACK); Draw.rect(bb, x + w - arm, y + h - weight, arm, weight, Draw.BLACK)
    Draw.rect(bb, x, y, weight, arm, Draw.BLACK); Draw.rect(bb, x + w - weight, y, weight, arm, Draw.BLACK)
    Draw.rect(bb, x, y + h - arm, weight, arm, Draw.BLACK); Draw.rect(bb, x + w - weight, y + h - arm, weight, arm, Draw.BLACK)
end

function Knucklebones:paintGrid(bb, x, y, L, seat)
    local g = self.game
    local grid = g.grid[seat]
    if seat == 2 then
        Draw.rect(bb, x + L.gx - 8, y + L.theirs_y - 8, L.gw + 16, L.gw + 16, Draw.LIGHT)
    end
    for col = 1, 3 do
        local cx = nil
        for row = 1, 3 do
            local px, py = self:cellPos(L, seat, col, row)
            local v = grid[col][row]
            cx = px
            if v ~= 0 then
                local same = 0
                for r = 1, 3 do if grid[col][r] == v then same = same + 1 end end
                Draw.die(bb, x + px, y + py, L.cell, v, { selected = same >= 2, ink = same == 3 and Draw.ink("orange", Draw.BLACK, 0x70) or Draw.ink("blue", Draw.BLACK, 0x58) })
            else
                Draw.box(bb, x + px, y + py, L.cell, L.cell, { fill = seat == 2 and Draw.LIGHT or Draw.WHITE, border = 2, border_color = Draw.GRAY, r = math.floor(L.cell * 0.15) })
            end
        end
        local total = Core.columnScore(grid, col)
        if total > 0 then
            local by = seat == 2 and L.theirs_band_y or L.yours_band_y
            Draw.text(bb, tostring(total), x + L.gx + (col - 1) * (L.cell + L.gap) + L.cell / 2, y + by + L.band / 2,
                { size = Draw.px2size(L.band * 0.92), bold = true, align = "center", valign = "middle" })
        end
    end
end

function Knucklebones:paintSides(bb, x, y, L)
    local g = self.game
    local side_w = L.gx - 2 * L.pad
    local function panel(seat, label, ty)
        local sx = seat == 2 and x + L.pad or x + L.gx + L.gw + L.pad
        local sw = side_w
        local on_turn = not Core.over(g) and ((self.mode == "two" and g.turn == seat) or (self.mode == "computer" and g.turn == seat))
        Draw.text(bb, label, sx + sw / 2, y + ty + L.gw * 0.28, { size = Draw.px2size(L.cell * 0.30), bold = on_turn, align = "center", valign = "middle", maxw = sw })
        Draw.text(bb, tostring(Core.score(g.grid[seat])), sx + sw / 2, y + ty + L.gw * 0.55, { size = Draw.px2size(L.cell * 0.72), bold = true, align = "center", valign = "middle" })
        if on_turn then
            Draw.rect(bb, sx + sw * 0.2, y + ty + L.gw * 0.74, sw * 0.6, 5, Draw.BLACK)
        end
    end
    if self.mode == "computer" then
        panel(2, _("THEM"), L.theirs_y)
        panel(1, _("YOU"), L.yours_y)
    else
        panel(2, _("PLAYER 2"), L.theirs_y)
        panel(1, _("PLAYER 1"), L.yours_y)
    end
end

function Knucklebones:paintDie(bb, x, y, L)
    local g = self.game
    if Core.over(g) then
        Draw.text(bb, self:resultText(), x + L.w / 2, y + L.die_y + L.cell * 0.28, { size = Draw.px2size(L.cell * 0.4), bold = true, align = "center", valign = "middle" })
        Draw.text(bb, string.format("%d - %d", Core.score(g.grid[1]), Core.score(g.grid[2])), x + L.w / 2, y + L.die_y + L.cell * 0.74,
            { size = Draw.px2size(L.cell * 0.34), bold = true, align = "center", valign = "middle" })
        return
    end
    local dx = x + math.floor((L.w - L.cell) / 2)
    Draw.die(bb, dx, y + L.die_y, L.cell, g.die, { held = true })
    -- A small arrow toward the board that gets the die.
    local seat = self:targetSeat()
    local size = math.floor(L.cell * 0.2)
    local ax = dx + L.cell + L.pad * 5
    local ay = y + L.die_y + L.cell / 2
    for i = 0, size do
        if seat == 2 then
            Draw.rect(bb, ax - i, ay - size / 2 + i, 2 * i + 1, 1, Draw.BLACK)
        else
            Draw.rect(bb, ax - i, ay + size / 2 - i, 2 * i + 1, 1, Draw.BLACK)
        end
    end
end

function Knucklebones:paintTargets(bb, x, y, L)
    if not self:humanTurn() then return end
    local seat = self:targetSeat()
    for col = 1, 3 do
        if Core.canPlace(self.game, col) then
            local rx, ry, rw, rh = self:columnRect(L, seat, col)
            bracket(bb, x + rx - 6, y + ry - 6, rw + 12, rh + 12, math.floor(L.cell * 0.14), 5)
            if self.cursor == col and self.show_cursor then
                Draw.frame(bb, x + rx - 12, y + ry - 12, rw + 24, rh + 24, 6, Draw.BLACK, 10)
            end
        end
    end
end

function Knucklebones:paintBody(bb, x, y, w, h)
    local L = self:layout(w, h)
    self:paintGrid(bb, x, y, L, 2)
    self:paintGrid(bb, x, y, L, 1)
    self:paintSides(bb, x, y, L)
    self:paintDie(bb, x, y, L)
    self:paintTargets(bb, x, y, L)
end

-- Input -------------------------------------------------------------------

function Knucklebones:columnAt(lx, ly, w, h)
    if not self:humanTurn() then return nil end
    local L = self:layout(w, h)
    local seat = self:targetSeat()
    local top = (seat == 2 and L.theirs_y or L.yours_y) - L.gap * 2
    if ly < top or ly > top + L.gw + L.band + L.gap * 4 then return nil end
    for col = 1, 3 do
        local rx = L.gx + (col - 1) * (L.cell + L.gap)
        if lx >= rx - L.gap and lx < rx + L.cell + L.gap then return col end
    end
    return nil
end

function Knucklebones:onBodyTap(lx, ly, w, h)
    local col = self:columnAt(lx, ly, w, h)
    if not col then return false end
    self.show_cursor = false
    return self:drop(col)
end

function Knucklebones:onKeyPrev()
    if not self:humanTurn() then return false end
    for _step = 1, 3 do
        self.cursor = self.cursor % 3 + 1
        if Core.canPlace(self.game, self.cursor) then break end
    end
    self.show_cursor = true
    self:refreshBody("fast")
end

function Knucklebones:onKeyNext()
    if not self:humanTurn() then return false end
    if not self.show_cursor then
        self.show_cursor = true
        for _step = 1, 3 do
            if Core.canPlace(self.game, self.cursor) then break end
            self.cursor = self.cursor % 3 + 1
        end
        return true
    end
    local ok = self:drop(self.cursor)
    if ok then self.show_cursor = false end
    return ok
end

function Knucklebones:getButtons()
    return {
        { text = _("New game"), callback = function() self:askNewGame() end },
        { text = _("Record"), callback = function() self:showRecord() end },
    }
end

function Knucklebones:askNewGame()
    self:choose(_("New game"), {
        { text = _("Play the computer"), callback = function() self:newGame("computer") end },
        { text = _("Play a friend on this device"), callback = function() self:newGame("two") end },
    })
end

function Knucklebones:showRecord()
    local r = self.record
    local text = string.format(_("Against the computer\n\nWon: %d\nLost: %d\nDrawn: %d"), r.wins, r.losses, r.draws)
    if r.wins + r.losses + r.draws > 0 then
        text = text .. string.format(_("\n\nLast match: %d - %d"), r.last_mine, r.last_theirs)
    end
    self:message(text)
end

function Knucklebones:getMenuItems()
    return {
        { text = _("Record"), callback = function() self:showRecord() end },
        { text = _("Reset record"), callback = function()
            self:ask(_("Reset the win, loss and draw record?"), _("Reset"), function()
                self.record = { wins = 0, losses = 0, draws = 0, last_mine = 0, last_theirs = 0 }
            end)
        end },
    }
end

return Knucklebones
