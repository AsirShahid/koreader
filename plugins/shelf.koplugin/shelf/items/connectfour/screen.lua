--[[--
Connect Four screen. Port of CrossPlay's ConnectFourActivity, minus link (two-device) play.

Modes: against the computer (you are outlined and move first, or solid and move second) or two
players on one device. Tap a column to drop; the page buttons move a column cursor and the Drop
button drops there. Undo takes back your last move (and the computer's reply).
]]

local Brain = require("shelf/items/connectfour/brain")
local Core = require("shelf/items/connectfour/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local LEVEL_NAMES = { easy = _("Easy"), normal = _("Normal"), hard = _("Hard") }

local ConnectFour = GameScreen:extend{
    item_id = "connectfour",
    title = _("Connect Four"),
    rules = _([[Take turns dropping a disc into one of the seven columns. It falls to the lowest empty space.

Get four of your discs in a line (across, up and down, or diagonally) to win. A full board with no line is a draw.

Outlined discs always move first.

Tap a column to drop a disc there. With the page buttons, move the marker above the board, then tap Drop.

Against the computer, Undo takes back your last move and its reply.]]),
    rules_colour = { { _("Outlined discs always move first."), _("Yellow always moves first.") } },
}

--- What a side is called: by its disc, which is yellow or red on a colour screen.
local function sideText(side, gray_light, gray_dark, colour_light, colour_dark)
    if Draw.colour() then return side == Core.LIGHT and colour_light or colour_dark end
    return side == Core.LIGHT and gray_light or gray_dark
end

function ConnectFour:setup()
    local saved = Store.load(self.item_id) or {}
    self.mode = saved.mode or "computer"        -- "computer" | "two"
    self.level = saved.level or "hard"
    self.human = saved.human or Core.LIGHT      -- your side against the computer
    self.stats = saved.stats or { wins = 0, losses = 0, draws = 0 }
    self.game = Core.replay(saved.moves)
    self.cursor = 4
    self.counted = saved.counted or false        -- result already added to stats
    self:afterMove()
end

function ConnectFour:save()
    Store.save(self.item_id, {
        mode = self.mode, level = self.level, human = self.human, stats = self.stats,
        moves = self.game.moves, counted = self.counted,
    })
end

function ConnectFour:computerTurn()
    return self.mode == "computer" and not Core.over(self.game) and self.game.turn ~= self.human
end

-- Status line, stats and the computer's reply after any change.
function ConnectFour:afterMove()
    local g = self.game
    if Core.over(g) then
        local winner = Core.winner(g)
        if self.mode == "computer" and not self.counted then
            if winner == self.human then self.stats.wins = self.stats.wins + 1
            elseif winner then self.stats.losses = self.stats.losses + 1
            else self.stats.draws = self.stats.draws + 1 end
            self.counted = true
        end
        local text
        if not winner then text = _("Draw. The board is full.")
        elseif self.mode == "two" then text = sideText(winner, _("Outlined wins!"), _("Solid wins!"), _("Yellow wins!"), _("Red wins!"))
        else text = winner == self.human and _("You win!") or _("The computer wins.") end
        self.status = text .. self:statsText()
    elseif self:computerTurn() then
        self.status = _("Computer is thinking\u{2026}")
        self:later(0.1, function() self:computerMove() end)
    elseif self.mode == "two" then
        self.status = sideText(g.turn, _("Outlined to move"), _("Solid to move"), _("Yellow to move"), _("Red to move"))
    else
        self.status = _("Your turn") .. sideText(self.human, _(" (outlined)"), _(" (solid)"), _(" (yellow)"), _(" (red)")) .. self:statsText()
    end
    if self.title_bar then self:setStatus(self.status) end
end

function ConnectFour:statsText()
    if self.mode ~= "computer" then return "" end
    local s = self.stats
    return string.format(_("   %d won, %d lost, %d drawn"), s.wins, s.losses, s.draws)
end

function ConnectFour:computerMove()
    if not self:computerTurn() then return end
    local c = Brain.chooseColumn(self.game, self.level)
    if c then
        Core.drop(self.game, c)
        self.cursor = c
    end
    self:afterMove()
    self:refreshBody()
end

function ConnectFour:play(c)
    if Core.over(self.game) or self:computerTurn() then return false end
    if not Core.drop(self.game, c) then return false end
    self.cursor = c
    self:afterMove()
    return true
end

function ConnectFour:newGame(opts)
    opts = opts or {}
    if opts.mode then self.mode = opts.mode end
    if opts.level then self.level = opts.level end
    if opts.human then self.human = opts.human end
    self.game = Core.new()
    self.counted = false
    self.cursor = 4
    self:afterMove()
    self:refresh("full")
end

function ConnectFour:undo()
    local moves = self.game.moves
    if #moves == 0 or self:computerTurn() then return end
    local keep = #moves - 1
    if self.mode == "computer" then
        -- Back to the last position where it was your move.
        local g = Core.replay({ unpack(moves, 1, keep) })
        while keep > 0 and g.turn ~= self.human do
            keep = keep - 1
            g = Core.replay({ unpack(moves, 1, keep) })
        end
    end
    if Core.over(self.game) and self.counted and self.mode == "computer" then
        -- Taking back a finished game takes its result back too.
        local winner = Core.winner(self.game)
        if winner == self.human then self.stats.wins = self.stats.wins - 1
        elseif winner then self.stats.losses = self.stats.losses - 1
        else self.stats.draws = self.stats.draws - 1 end
        self.counted = false
    end
    self.game = Core.replay({ unpack(moves, 1, keep) })
    self:afterMove()
    self:refreshBody()
end

-- Geometry ----------------------------------------------------------------

function ConnectFour:layout(w, h)
    local margin = Draw.S(12)
    local cursor_h = Draw.S(36)
    local cell = math.floor(math.min((w - 2 * margin) / Core.COLUMNS, (h - 2 * margin - cursor_h) / Core.ROWS))
    local bw, bh = cell * Core.COLUMNS, cell * Core.ROWS
    local bx = math.floor((w - bw) / 2)
    local by = math.floor((h - bh - cursor_h) / 2) + cursor_h
    return { cell = cell, bx = bx, by = by, bw = bw, bh = bh, cursor_h = cursor_h }
end

function ConnectFour:paintBody(bb, x, y, w, h)
    local L = self:layout(w, h)
    local g = self.game
    local bx, by, cell = x + L.bx, y + L.by, L.cell
    -- Column marker (page-button cursor) above the board.
    if not Core.over(g) then
        local cx = bx + (self.cursor - 0.5) * cell
        local s = math.floor(L.cursor_h * 0.6)
        for i = 0, s do
            Draw.rect(bb, cx - (s - i) / 2, by - L.cursor_h + i * 0.7, s - i, 1, Draw.BLACK)
        end
    end
    Draw.box(bb, bx, by, L.bw, L.bh, { fill = Draw.ink("blue", Draw.LIGHT, 0x88), border = Draw.S(3), r = Draw.S(8) })
    local win = Core.over(g) and (Core.winningLine(g, Core.LIGHT) or Core.winningLine(g, Core.DARK)) or nil
    local radius = math.floor(cell * 0.4)
    for c = 1, Core.COLUMNS do
        for r = 1, Core.ROWS do
            local cx = bx + (c - 0.5) * cell
            local cy = by + (Core.ROWS - r + 0.5) * cell
            local v = g.cell[c][r]
            Draw.disc(bb, cx, cy, radius, v == Core.LIGHT and Draw.ink("yellow", Draw.WHITE, 0xC8) or Draw.WHITE)
            if v == Core.LIGHT then
                Draw.circle(bb, cx, cy, radius, Draw.colour() and 2 or math.max(3, math.floor(cell * 0.09)), Draw.BLACK)
            elseif v == Core.DARK then
                Draw.disc(bb, cx, cy, radius, Draw.ink("red", Draw.BLACK, 0x58))
            else
                Draw.circle(bb, cx, cy, radius, 1, Draw.GRAY)
            end
            if g.last_c == c and g.last_r == r and not win then
                -- Mark the last disc with a small dot in the other ink.
                Draw.disc(bb, cx, cy, math.floor(cell * 0.09), v == Core.DARK and Draw.WHITE or Draw.BLACK)
            end
        end
    end
    if win then
        local a, b = win[1], win[#win]
        Draw.line(bb, bx + (a[1] - 0.5) * cell, by + (Core.ROWS - a[2] + 0.5) * cell,
            bx + (b[1] - 0.5) * cell, by + (Core.ROWS - b[2] + 0.5) * cell, math.floor(cell * 0.14), Draw.colour() and Draw.BLACK or Draw.GRAY)
    end
end

function ConnectFour:columnAt(lx, ly, w, h)
    local L = self:layout(w, h)
    if lx < L.bx or lx >= L.bx + L.bw then return nil end
    return math.floor((lx - L.bx) / L.cell) + 1
end

-- Input -------------------------------------------------------------------

function ConnectFour:onBodyTap(lx, ly, w, h)
    local c = self:columnAt(lx, ly, w, h)
    if not c then return false end
    if Core.over(self.game) then return false end
    return self:play(c)
end

function ConnectFour:onKeyNext()
    if Core.over(self.game) then return false end
    self.cursor = self.cursor % Core.COLUMNS + 1
    self:refreshBody("fast")
end

function ConnectFour:onKeyPrev()
    if Core.over(self.game) then return false end
    self.cursor = (self.cursor - 2) % Core.COLUMNS + 1
    self:refreshBody("fast")
end

function ConnectFour:getButtons()
    return {
        { text = _("New game"), callback = function() self:askNewGame() end },
        { text = _("Drop"), callback = function() if self:play(self.cursor) then self:refreshBody() end end },
        { text = _("Undo"), callback = function() self:undo() end },
    }
end

function ConnectFour:askNewGame()
    self:choose(_("New game"), {
        { text = _("Against the computer, you go first"), callback = function() self:newGame{ mode = "computer", human = Core.LIGHT } end },
        { text = _("Against the computer, it goes first"), callback = function() self:newGame{ mode = "computer", human = Core.DARK } end },
        { text = _("Two players on this device"), callback = function() self:newGame{ mode = "two" } end },
    })
end

function ConnectFour:getMenuItems()
    local items = {}
    for _i, level in ipairs({ "easy", "normal", "hard" }) do
        table.insert(items, {
            text = _("Computer: ") .. LEVEL_NAMES[level] .. (self.level == level and "  \u{2713}" or ""),
            callback = function() self.level = level; self:afterMove() end,
        })
    end
    table.insert(items, { text = _("Reset win/loss record"), callback = function()
        self.stats = { wins = 0, losses = 0, draws = 0 }
        self:afterMove()
    end })
    return items
end

return ConnectFour
