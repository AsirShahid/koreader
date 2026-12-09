--[[--
Checkers screen. Port of CrossPlay's CheckersActivity, minus link (two-device) play.

Modes: against the computer (you are light and move first, or dark and move second) or two players
on one device. Tap a piece, then the square it lands on. Squares that hold a piece with a legal move
carry corner marks, which is how the compulsory capture shows: when you must take, only the pieces
that can take are marked. A picked piece shows a dot on each landing square and a cross on every
enemy piece that landing would capture, so a chain of jumps is one tap on its last square.
Page buttons step through the legal moves and the Play button plays the one shown.
Undo takes back your last move (and the computer's reply). The game is saved on close.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Brain = require("shelf/items/checkers/brain")
local Core = require("shelf/items/checkers/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local LEVEL_NAMES = { easy = _("Easy"), normal = _("Normal"), hard = _("Hard") }
local SQUARE = Blitbuffer.COLOR_GRAY_B

local Checkers = GameScreen:extend{
    item_id = "checkers",
    title = _("Checkers"),
    rules = _([[Checkers (English draughts) on an eight by eight board, played on the shaded squares. Each side starts with twelve men on the three rows nearest them. Light (outlined) moves first.

MEN AND CROWNS
A man steps one square diagonally forward. When it reaches the far row it is crowned and becomes a king.

TAKING
If you can jump an enemy piece (diagonally, into the empty square just beyond it) you must. If the piece can jump again from where it lands, it must keep going: a chain of jumps is one move. A man that is crowned in the middle of a jump stops there. When a capture is available, only the pieces that can capture are marked and no other move is allowed.

KINGS
A king moves and jumps one square diagonally in either direction.

You win when your opponent cannot move: every piece taken, or all that are left are blocked. Forty moves each with no capture and no man moved is a draw.

HOW TO PLAY
Tap a piece, then tap the square to move to. Small corner marks show which pieces can move. When a piece is picked, a dot shows each place it can land, and a cross shows each enemy piece that move would capture. Tap another piece to change your mind.
With the page buttons, step through the possible moves and press Play.
Undo takes back your last move and the computer's reply.]]),
}

function Checkers:setup()
    local saved = Store.load(self.item_id) or {}
    self.mode = saved.mode or "computer"          -- "computer" | "two"
    self.level = saved.level or "normal"
    self.human = saved.human or Core.LIGHT        -- your side against the computer
    self.stats = saved.stats or { wins = 0, losses = 0, draws = 0 }
    self.game, self.history = Core.replay(saved.history)
    self.counted = saved.counted or false         -- result already added to the record
    self.picked, self.dests = nil, {}
    self.kb = nil                                 -- move index chosen with the page buttons
    self:afterMove()
end

function Checkers:save()
    Store.save(self.item_id, {
        mode = self.mode, level = self.level, human = self.human, stats = self.stats,
        history = self.history, counted = self.counted,
    })
end

-- State ------------------------------------------------------------------

function Checkers:flipped() return self.mode == "computer" and self.human == Core.DARK_SEAT end

function Checkers:computerTurn()
    return self.mode == "computer" and self.game.turn ~= self.human and not Core.over(self.game)
end

function Checkers:humanTurn()
    return not Core.over(self.game) and (self.mode == "two" or self.game.turn == self.human)
end

function Checkers:statsText()
    local s = self.stats
    return string.format(_("%d won, %d lost, %d drawn"), s.wins, s.losses, s.draws)
end

function Checkers:resultText()
    local outcome = Core.outcome(self.game)
    if outcome == Core.DRAW then return _("A DRAW") end
    local winner = outcome == Core.LIGHT_WINS and Core.LIGHT or Core.DARK_SEAT
    if self.mode == "two" then return winner == Core.LIGHT and _("LIGHT WINS") or _("DARK WINS") end
    return winner == self.human and _("YOU WIN") or _("THEY WIN")
end

function Checkers:capsuleText()
    local g = self.game
    if Core.over(g) then return self:resultText() end
    local must = Core.captureAvailable(g)
    if self.mode == "two" then
        local side = g.turn == Core.LIGHT and _("LIGHT") or _("DARK")
        return must and (side .. _(" MUST TAKE")) or (side .. _(" TO MOVE"))
    end
    if g.turn ~= self.human then return _("THINKING...") end
    return must and _("YOU MUST TAKE") or _("YOUR MOVE")
end

-- Status line, record and the computer's reply after any change.
function Checkers:afterMove()
    local g = self.game
    self.picked, self.dests, self.kb = nil, {}, nil
    if Core.over(g) then
        if self.mode == "computer" and not self.counted then
            local outcome = Core.outcome(g)
            if outcome == Core.DRAW then self.stats.draws = self.stats.draws + 1
            elseif (outcome == Core.LIGHT_WINS) == (self.human == Core.LIGHT) then self.stats.wins = self.stats.wins + 1
            else self.stats.losses = self.stats.losses + 1 end
            self.counted = true
        end
        self.status = self:resultText():lower():gsub("^%l", string.upper)
        if self.mode == "computer" then self.status = self.status .. ".  " .. self:statsText() end
    elseif self:computerTurn() then
        self.status = _("Computer is thinking\u{2026}")
        self:later(0.1, function() self:computerMove() end)
    elseif self.mode == "two" then
        self.status = g.turn == Core.LIGHT and _("Light (outlined) to move") or _("Dark (solid) to move")
    else
        self.status = self:statsText()
    end
    if self.title_bar then self:setStatus(self.status) end
end

function Checkers:computerMove()
    if not self:computerTurn() then return end
    local move = Brain.choose(self.game, self.level)
    if move then
        local ok, played = Core.play(self.game, move)
        if ok then self.history[#self.history + 1] = { from = played.from, to = played.to } end
    end
    self:afterMove()
    self:refreshBody()
end

function Checkers:play(move)
    if not self:humanTurn() then return false end
    local ok, played = Core.play(self.game, move)
    if not ok then return false end
    self.history[#self.history + 1] = { from = played.from, to = played.to }
    self:afterMove()
    return true
end

function Checkers:newGame(opts)
    opts = opts or {}
    if opts.mode then self.mode = opts.mode end
    if opts.level then self.level = opts.level end
    if opts.human ~= nil then self.human = opts.human end
    self.game, self.history = Core.new(), {}
    self.counted = false
    self:afterMove()
    self:refresh("full")
end

function Checkers:undo()
    local n = #self.history
    if n == 0 or self:computerTurn() then return end
    local keep
    if self.mode == "computer" then
        for k = n - 1, 0, -1 do
            if (k == 0 and self.human == Core.LIGHT) or (k > 0 and Core.replay({ unpack(self.history, 1, k) }).turn == self.human) then
                keep = k
                break
            end
        end
    else
        keep = n - 1
    end
    if not keep then return end
    if Core.over(self.game) and self.counted and self.mode == "computer" then
        -- Taking back a finished game takes its result back too.
        local outcome = Core.outcome(self.game)
        if outcome == Core.DRAW then self.stats.draws = self.stats.draws - 1
        elseif (outcome == Core.LIGHT_WINS) == (self.human == Core.LIGHT) then self.stats.wins = self.stats.wins - 1
        else self.stats.losses = self.stats.losses - 1 end
        self.counted = false
    end
    self.game, self.history = Core.replay({ unpack(self.history, 1, keep) })
    self:afterMove()
    self:refreshBody()
end

-- Geometry ----------------------------------------------------------------

function Checkers:layout(w, h)
    local m = Draw.S(10)
    local strip = Draw.S(22)
    local capsule = Draw.S(36)
    local gap = Draw.S(8)
    local avail = h - 2 * m - 2 * strip - capsule - 3 * gap
    local cell = math.floor(math.min((w - 2 * m) / 8, avail / 8))
    local bs = cell * 8
    local total = bs + 3 * gap + 2 * strip + capsule
    local top = math.max(m, math.floor((h - total) / 2))
    return {
        cell = cell, bx = math.floor((w - bs) / 2), by = top, bs = bs, strip = strip, gap = gap, capsule = capsule,
        strip1_y = top + bs + gap, strip2_y = top + bs + gap + strip,
        capsule_y = top + bs + 2 * gap + 2 * strip,
    }
end

--- Square number at a body-local point, or nil.
function Checkers:squareAt(lx, ly, w, h)
    local L = self:layout(w, h)
    local dx, dy = lx - L.bx, ly - L.by
    if dx < 0 or dy < 0 or dx >= L.bs or dy >= L.bs then return nil end
    local dc, dr = math.floor(dx / L.cell), math.floor(dy / L.cell)
    if self:flipped() then dc, dr = 7 - dc, 7 - dr end
    return Core.square(dc, dr)
end

--- Top-left corner of a square in body-local pixels.
function Checkers:squareXY(L, sq)
    local file, rank = Core.fileOf(sq), Core.rankOf(sq)
    if self:flipped() then file, rank = 7 - file, 7 - rank end
    return L.bx + file * L.cell, L.by + rank * L.cell
end

-- Drawing -------------------------------------------------------------------

local function cornerMarks(bb, x, y, s, len, t)
    Draw.rect(bb, x, y, len, t); Draw.rect(bb, x, y, t, len)
    Draw.rect(bb, x + s - len, y, len, t); Draw.rect(bb, x + s - t, y, t, len)
    Draw.rect(bb, x, y + s - t, len, t); Draw.rect(bb, x, y + s - len, t, len)
    Draw.rect(bb, x + s - len, y + s - t, len, t); Draw.rect(bb, x + s - t, y + s - len, t, len)
end

local function drawPiece(bb, cx, cy, radius, dark, king)
    local ring = math.max(3, math.floor(radius * 0.17))
    if dark then
        Draw.disc(bb, cx, cy, radius, Draw.BLACK)
        if king then Draw.circle(bb, cx, cy, math.floor(radius * 0.62), math.max(2, ring - 1), Draw.WHITE) end
    else
        Draw.disc(bb, cx, cy, radius, Draw.BLACK)
        Draw.disc(bb, cx, cy, radius - ring, Draw.WHITE)
        if king then Draw.circle(bb, cx, cy, math.floor(radius * 0.58), math.max(2, ring - 1), Draw.BLACK) end
    end
end

function Checkers:paintBody(bb, x, y, w, h)
    local L = self:layout(w, h)
    local g = self.game
    local cell = L.cell
    local bx, by = x + L.bx, y + L.by
    local over = Core.over(g)
    local mine = self:humanTurn()
    local movable = (mine and not self.picked) and Core.movableSquares(g) or {}

    -- Squares.
    Draw.rect(bb, bx, by, L.bs, L.bs, Draw.WHITE)
    for rank = 0, 7 do
        for file = 0, 7 do
            if Core.playable(file, rank) then
                local sq = Core.square(file, rank)
                local sx, sy = self:squareXY(L, sq)
                Draw.rect(bb, x + sx, y + sy, cell, cell, SQUARE)
            end
        end
    end
    Draw.frame(bb, bx - Draw.S(5), by - Draw.S(5), L.bs + Draw.S(10), L.bs + Draw.S(10), Draw.S(5), Draw.BLACK)

    -- Last move: thin frames on where the piece left and where it landed.
    local last = g.last
    if last then
        for _i, sq in ipairs({ last.from, last.to }) do
            local sx, sy = self:squareXY(L, sq)
            Draw.frame(bb, x + sx + 3, y + sy + 3, cell - 6, cell - 6, 3, Draw.DARK)
        end
    end

    -- Victims of the picked piece's moves.
    local victims = {}
    for _i, m in ipairs(self.dests) do
        for _j, t in ipairs(m.taken) do victims[t] = true end
    end
    local kbmove = self.kb and self.kb_moves and self.kb_moves[self.kb]
    if kbmove then for _j, t in ipairs(kbmove.taken) do victims[t] = true end end

    -- Pieces.
    local radius = math.floor(cell * 0.37)
    for sq = 1, 64 do
        local v = g.cell[sq]
        if v ~= 0 then
            local sx, sy = self:squareXY(L, sq)
            local cx, cy = x + sx + cell / 2, y + sy + cell / 2
            local dark, king = Core.isDark(g, sq), Core.isKing(g, sq)
            drawPiece(bb, cx, cy, radius, dark, king)
            if victims[sq] then
                local d = math.floor(radius * 0.5)
                local ink = dark and Draw.WHITE or Draw.BLACK
                Draw.line(bb, cx - d, cy - d, cx + d, cy + d, math.max(4, math.floor(cell * 0.06)), ink)
                Draw.line(bb, cx - d, cy + d, cx + d, cy - d, math.max(4, math.floor(cell * 0.06)), ink)
            end
            if movable[sq] then
                cornerMarks(bb, x + sx + 4, y + sy + 4, cell - 8, math.floor(cell * 0.2), math.max(3, math.floor(cell * 0.04)))
            end
        end
    end

    -- The picked piece and where it may land.
    if self.picked then
        local sx, sy = self:squareXY(L, self.picked)
        Draw.frame(bb, x + sx, y + sy, cell, cell, math.max(5, math.floor(cell * 0.06)), Draw.BLACK)
        for _i, m in ipairs(self.dests) do
            local dx, dy = self:squareXY(L, m.to)
            local cx, cy = x + dx + cell / 2, y + dy + cell / 2
            Draw.disc(bb, cx, cy, math.floor(cell * 0.17), Draw.BLACK)
            if #m.path > 1 then
                -- A chain: small dots on the squares it passes through.
                for pi = 1, #m.path - 1 do
                    local px, py = self:squareXY(L, m.path[pi])
                    Draw.disc(bb, x + px + cell / 2, y + py + cell / 2, math.floor(cell * 0.1), Draw.BLACK)
                end
            end
        end
    end
    if kbmove then
        local dx, dy = self:squareXY(L, kbmove.to)
        local fx, fy = self:squareXY(L, kbmove.from)
        Draw.frame(bb, x + fx, y + fy, cell, cell, math.max(5, math.floor(cell * 0.06)), Draw.BLACK)
        Draw.disc(bb, x + dx + cell / 2, y + dy + cell / 2, math.floor(cell * 0.15), Draw.BLACK)
    end

    -- Material strips: what each side has lost, twelve slots each.
    local light_lost = Core.MEN - Core.pieceCount(g, Core.LIGHT)
    local dark_lost = Core.MEN - Core.pieceCount(g, Core.DARK_SEAT)
    local rows = {
        { seat = Core.DARK_SEAT, lost = dark_lost, y = L.strip1_y },
        { seat = Core.LIGHT, lost = light_lost, y = L.strip2_y },
    }
    local bottom_seat = self:flipped() and Core.DARK_SEAT or Core.LIGHT
    if bottom_seat == Core.DARK_SEAT then rows[1].y, rows[2].y = L.strip2_y, L.strip1_y end
    local dot = math.floor(L.strip * 0.4)
    local label_w = math.floor(w * 0.14)
    for _i, r in ipairs(rows) do
        local label
        if self.mode == "two" then
            label = r.seat == Core.LIGHT and _("LIGHT") or _("DARK")
        else
            label = r.seat == self.human and _("YOU") or _("THEM")
        end
        Draw.text(bb, label, bx, y + r.y + L.strip / 2, { size = Draw.px2size(L.strip * 0.7), bold = true, valign = "middle" })
        local pitch = math.floor((L.bs - label_w) / Core.MEN)
        for i = 1, Core.MEN do
            local cx = bx + label_w + (i - 0.5) * pitch
            local cy = y + r.y + L.strip / 2
            if i <= r.lost then
                drawPiece(bb, cx, cy, dot, r.seat == Core.DARK_SEAT, false)
            else
                Draw.circle(bb, cx, cy, dot, 1, Draw.GRAY)
            end
        end
    end

    -- Capsule.
    local cap_x, cap_y = bx, y + L.capsule_y
    Draw.box(bb, cap_x, cap_y, L.bs, L.capsule, { fill = Draw.BLACK, r = math.floor(L.capsule / 2) })
    Draw.text(bb, self:capsuleText(), cap_x + L.bs / 2, cap_y + L.capsule / 2,
        { size = Draw.px2size(L.capsule * 0.55), bold = true, align = "center", valign = "middle", color = Draw.WHITE })
end

-- Input -------------------------------------------------------------------

function Checkers:onBodyTap(lx, ly, w, h)
    local sq = self:squareAt(lx, ly, w, h)
    if not sq or not self:humanTurn() then return false end
    self.kb = nil
    if self.picked then
        local move = Core.moveBetween(self.game, self.picked, sq)
        if move then
            return self:play(move)
        end
    end
    if Core.canPick(self.game, sq) then
        if self.picked == sq then
            self.picked, self.dests = nil, {}
        else
            self.picked = sq
            self.dests = Core.destinations(self.game, sq)
        end
        return true
    elseif self.picked then
        self.picked, self.dests = nil, {}
        return true
    end
    return false
end

-- Page buttons step through the legal moves; Play plays the one shown.
function Checkers:stepMove(delta)
    if not self:humanTurn() then return false end
    self.kb_moves = Core.moves(self.game)
    local n = #self.kb_moves
    if n == 0 then return false end
    self.picked, self.dests = nil, {}
    self.kb = self.kb and ((self.kb - 1 + delta) % n + 1) or (delta > 0 and 1 or n)
    return true
end

function Checkers:onKeyNext() return self:stepMove(1) end
function Checkers:onKeyPrev() return self:stepMove(-1) end

function Checkers:playShown()
    if not self.kb then
        if self:stepMove(1) then self:refreshBody() end
        return
    end
    local move = self.kb_moves and self.kb_moves[self.kb]
    if move and self:play(move) then self:refreshBody() end
end

function Checkers:getButtons()
    return {
        { text = _("New game"), callback = function() self:askNewGame() end },
        { text = _("Undo"), callback = function() self:undo() end },
        { text = _("Play"), callback = function() self:playShown() end },
    }
end

function Checkers:askNewGame()
    self:choose(_("New game"), {
        { text = _("Against the computer, you are light (first)"), callback = function() self:newGame{ mode = "computer", human = Core.LIGHT } end },
        { text = _("Against the computer, you are dark (second)"), callback = function() self:newGame{ mode = "computer", human = Core.DARK_SEAT } end },
        { text = _("Two players on this device"), callback = function() self:newGame{ mode = "two" } end },
    })
end

function Checkers:getMenuItems()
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

return Checkers
