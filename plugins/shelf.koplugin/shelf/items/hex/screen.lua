--[[--
Hex screen. Port of CrossPlay's HexActivity, HexScreens and HexFlow, minus link (two-device) play.

The board is the 11 x 11 rhombus of flat-top hexagons, drawn one way up for both players: Black joins
the top edge to the bottom edge (solid black bands), White joins the left edge to the right edge
(outlined bands). Black stones are solid, White stones are outlined. A stone goes down in one tap.
The two notches the rhombus leaves (top right, bottom left) hold the two seat cards.

Modes: against the computer (play Black and move first, or White and move second; three levels) or two
players on one device. Page buttons move a cell cursor through the empty cells and Place plays there;
a swipe on the board moves the cursor one cell. Undo takes back your last move (and the reply).
]]

local Blitbuffer = require("ffi/blitbuffer")
local Brain = require("shelf/items/hex/brain")
local Core = require("shelf/items/hex/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local BLACK, WHITE = Core.BLACK, Core.WHITE
local SQRT3 = 1.7320508
local TO_MOVE_FILL = Blitbuffer.Color8(0xE4)

local LEVEL_NAMES = { easy = _("Easy"), normal = _("Normal"), hard = _("Hard") }

local Hex = GameScreen:extend{
    item_id = "hex",
    title = _("Hex"),
    rules = _([[Hex is played on a board of hexagons shaped like a diamond. Black owns the top and bottom edges, White owns the left and right edges (the bands round the board show which: solid for Black, outlined for White). Black moves first.

Take turns placing one stone on any empty hexagon. Stones never move and are never captured.

You win when your stones form an unbroken chain of touching hexagons between your two edges. The winning chain is marked when the game ends. A game of Hex can never be drawn: when the board is full, exactly one player has a chain.

Black stones are solid, White stones are outlined. The small dot marks the last stone played.

Tap a hexagon to place a stone. With the page buttons, the marker steps through the empty hexagons and Place plays there; swiping on the board moves the marker one hexagon.

There is no swap rule, so Black has a real advantage. Against the computer, choose White for a harder game.

The computer has three levels. Easy and Normal search briefly; Hard thinks the longest. Undo takes back your last move and the computer's reply.]]),
}

-- State ----------------------------------------------------------------------------------------------------

function Hex:setup()
    local saved = Store.load(self.item_id) or {}
    self.mode = saved.mode == "two" and "two" or "computer"        -- "computer" | "two"
    self.level = LEVEL_NAMES[saved.level] and saved.level or "normal"
    self.human = saved.human == WHITE and WHITE or BLACK              -- your side against the computer
    self.stats = saved.stats or { wins = 0, losses = 0 }
    self.stats.wins, self.stats.losses = self.stats.wins or 0, self.stats.losses or 0
    self.game = Core.replay(saved.moves)
    self.counted = saved.counted or false                             -- result already added to stats
    self.cursor = nil
    self.brain = Brain.new()
    self.brain:setSeed(os.time() + math.floor(os.clock() * 1000))
    self:afterMove()
end

function Hex:save()
    Store.save(self.item_id, {
        mode = self.mode, level = self.level, human = self.human, stats = self.stats,
        moves = self.game.moves, counted = self.counted,
    })
end

function Hex:computerTurn()
    return self.mode == "computer" and not Core.over(self.game) and self.game.toMove ~= self.human
end

local function colourName(colour) return colour == BLACK and _("Black") or _("White") end

function Hex:statsText()
    if self.mode ~= "computer" then return "" end
    local s = self.stats
    return string.format(_("%d won, %d lost"), s.wins, s.losses)
end

function Hex:resultText()
    local winner = self.game.winner
    if self.mode == "two" then
        return winner == BLACK and _("Black wins!") or _("White wins!")
    end
    return winner == self.human and _("You win!") or _("The computer wins.")
end

-- Status line, record and the computer's reply after any change.
function Hex:afterMove()
    local g = self.game
    if Core.over(g) then
        if self.mode == "computer" and not self.counted then
            if g.winner == self.human then self.stats.wins = self.stats.wins + 1
            else self.stats.losses = self.stats.losses + 1 end
            self.counted = true
        end
        self.status = self:resultText()
    elseif self:computerTurn() then
        self.status = _("Computer is thinking\u{2026}")
        self:later(0.1, function() self:computerMove() end)
    elseif self.mode == "two" then
        self.status = g.toMove == BLACK and _("Black to move") or _("White to move")
    else
        self.status = _("Your move") .. " (" .. colourName(self.human) .. ")"
    end
    if self.title_bar then self:setStatus(self.status) end
end

function Hex:computerMove()
    if not self:computerTurn() then return end
    local t0 = os.clock()
    local cell = self.brain:chooseForLevel(self.game, self.level)
    self.last_think = os.clock() - t0
    if cell and Core.play(self.game, cell) then self.cursor = nil end
    self:afterMove()
    self:refreshBody()
end

function Hex:play(cell)
    if Core.over(self.game) or self:computerTurn() then return false end
    if not Core.play(self.game, cell) then return false end
    self.cursor = nil
    self:afterMove()
    return true
end

function Hex:newGame(opts)
    opts = opts or {}
    if opts.mode then self.mode = opts.mode end
    if opts.level then self.level = opts.level end
    if opts.human then self.human = opts.human end
    self.game = Core.new()
    self.counted = false
    self.cursor = nil
    self.brain:reset()
    self:afterMove()
    self:refresh("full")
end

function Hex:undo()
    local moves = self.game.moves
    if #moves == 0 or self:computerTurn() then return end
    local keep = #moves - 1
    if self.mode == "computer" then
        -- Back to the last position where it was your move.
        local g = Core.replay({ unpack(moves, 1, keep) })
        while keep > 0 and g.toMove ~= self.human do
            keep = keep - 1
            g = Core.replay({ unpack(moves, 1, keep) })
        end
        if g.toMove ~= self.human then return end     -- nothing of yours to take back yet
    end
    if Core.over(self.game) and self.counted and self.mode == "computer" then
        -- Taking back a finished game takes its result back too.
        if self.game.winner == self.human then self.stats.wins = self.stats.wins - 1
        else self.stats.losses = self.stats.losses - 1 end
        self.counted = false
    end
    self.game = Core.replay({ unpack(moves, 1, keep) })
    self.cursor = nil
    self:afterMove()
    self:refreshBody()
end

-- Geometry ----------------------------------------------------------------------------------------------------
-- A hexagon's centre is at (2a + 3a*col, hp + 2hp*row + hp*col) in the board box, 34a by 32hp, where `a`
-- is half the flat edge and `hp` half the vertical pitch (the two integers every vertex is built from, so
-- neighbouring hexagons share exact vertices).

function Hex:layout(w, h)
    local m = Draw.S(8)
    local band = math.max(10, Draw.S(7))
    local hp = math.floor((h - 2 * m - band) / 32)
    local a = math.floor(hp / SQRT3 + 0.5)
    if 34 * a + band + 2 * m > w then
        a = math.floor((w - band - 2 * m) / 34)
        hp = math.floor(a * SQRT3 + 0.5)
    end
    local bw, bh = 34 * a, 32 * hp
    local bx = math.floor((w - bw) / 2)
    local by = math.floor((h - bh) / 2)
    local L = { a = a, hp = hp, bx = bx, by = by, bw = bw, bh = bh, band = band, margin = m,
                radius = math.floor(hp * 0.82), w = w, h = h }
    -- Seat cards in the two notches: how far the card must start from the board's left so that no hexagon
    -- of the staircase edge (cell (0, c) tops out at y = hp * c) pokes into it.
    local gap = Draw.S(8)
    L.card_h = math.floor(hp * 3.6)
    L.gap = gap
    local c0 = math.ceil((L.card_h + band + gap) / hp)
    local left = bx + a * (3 * c0 + 1) + gap
    local right = w - m
    L.card_w = math.min(right - left, math.floor(hp * 12.5))
    L.top_card = { x = right - L.card_w, y = by, w = L.card_w, h = L.card_h }
    L.bottom_card = { x = w - right, y = by + bh - L.card_h, w = L.card_w, h = L.card_h }
    -- Free width beside the board under the top card (and mirrored above the bottom one).
    local text_y = by + L.card_h + gap
    local text_h = math.floor(hp * 2.9)
    local c1 = math.ceil((text_y + text_h + band + gap - by) / hp)
    L.top_text = { x = right, y = text_y, h = text_h, room = right - (bx + a * (3 * c1 + 1) + gap) }
    L.bottom_text = { x = m, y = by + bh - L.card_h - gap - text_h, h = text_h, room = L.top_text.room }
    return L
end

function Hex:cellCentre(L, cell)
    local row, col = Core.rowOf(cell), Core.colOf(cell)
    return L.bx + 2 * L.a + 3 * L.a * col, L.by + L.hp + 2 * L.hp * row + L.hp * col
end

local function vertices(cx, cy, a, hp)
    return {
        { cx + 2 * a, cy }, { cx + a, cy + hp }, { cx - a, cy + hp },
        { cx - 2 * a, cy }, { cx - a, cy - hp }, { cx + a, cy - hp },
    }
end

-- The cell under a point (cube rounding of the fractional axial coordinate), or nil.
function Hex:cellAtPoint(lx, ly, w, h)
    local L = self:layout(w, h)
    local q = (lx - L.bx - 2 * L.a) / (3 * L.a)
    local r = (ly - L.by - L.hp - L.hp * q) / (2 * L.hp)
    local s = -q - r
    local rq, rr, rs = math.floor(q + 0.5), math.floor(r + 0.5), math.floor(s + 0.5)
    local dq, dr, ds = math.abs(rq - q), math.abs(rr - r), math.abs(rs - s)
    if dq > dr and dq > ds then rq = -rr - rs
    elseif dr > ds then rr = -rq - rs end
    if not Core.onBoard(rr, rq) then return nil end
    return Core.cellAt(rr, rq)
end

-- Drawing --------------------------------------------------------------------------------------------------------

-- A railway line (black rails, white core) through a list of points; all rails first, then all cores,
-- so the joints stay clean.
local function railwayPath(bb, pts, t)
    for i = 1, #pts do
        if i > 1 then Draw.line(bb, pts[i - 1][1], pts[i - 1][2], pts[i][1], pts[i][2], t, Draw.BLACK) end
        Draw.disc(bb, pts[i][1], pts[i][2], t / 2, Draw.BLACK)
    end
    local c = math.max(2, math.floor(t * 0.4))
    for i = 1, #pts do
        if i > 1 then Draw.line(bb, pts[i - 1][1], pts[i - 1][2], pts[i][1], pts[i][2], c, Draw.WHITE) end
        Draw.disc(bb, pts[i][1], pts[i][2], c / 2, Draw.WHITE)
    end
end

-- Every border edge as { owner, x0, y0, x1, y1 }. The two edges shared by both players' borders (at the
-- two obtuse corners) go to Black.
function Hex:borderEdges(L)
    local edges = {}
    for cell = 1, Core.CELLS do
        local cx, cy = self:cellCentre(L, cell)
        local v = vertices(cx, cy, L.a, L.hp)
        for dir = 1, 6 do
            if not Core.NEIGHBOURS[cell][dir] then
                local row, col = Core.rowOf(cell), Core.colOf(cell)
                local black = (row == 0 and (dir == 5 or dir == 6)) or (row == 10 and (dir == 2 or dir == 3))
                local p, q = v[dir], v[dir % 6 + 1]
                edges[#edges + 1] = { black and BLACK or WHITE, p[1], p[2], q[1], q[2] }
            end
        end
    end
    return edges
end

function Hex:drawStone(bb, cx, cy, r, colour)
    if colour == BLACK then
        Draw.disc(bb, cx, cy, r, Draw.BLACK)
    else
        Draw.disc(bb, cx, cy, r, Draw.BLACK)
        Draw.disc(bb, cx, cy, r - math.max(4, math.floor(r * 0.16)), Draw.WHITE)
    end
end

function Hex:drawCard(bb, box, colour, name, edges, to_move)
    local border = to_move and Draw.S(5) or Draw.S(1.5)
    Draw.box(bb, box.x, box.y, box.w, box.h, { fill = to_move and TO_MOVE_FILL or Draw.WHITE, border = math.max(2, math.floor(border)), r = Draw.S(6) })
    local r = math.floor(box.h * 0.26)
    local sx, sy = box.x + r + math.floor(box.h * 0.18), box.y + box.h / 2
    self:drawStone(bb, sx, sy, r, colour)
    local tx = sx + r + math.floor(box.h * 0.16)
    local room = box.x + box.w - tx - Draw.S(8)
    Draw.text(bb, name, tx, box.y + box.h * 0.08, { size = Draw.px2size(box.h * 0.36), bold = true, maxw = room })
    Draw.text(bb, edges, tx, box.y + box.h * 0.55, { size = Draw.px2size(box.h * 0.27), maxw = room })
end

function Hex:seatNames()
    -- Names for { black, white }.
    if self.mode == "two" then return { _("Black"), _("White") } end
    if self.human == BLACK then return { _("You"), _("Computer") } end
    return { _("Computer"), _("You") }
end

function Hex:paintBody(bb, x, y, w, h)
    local L = self:layout(w, h)
    local g = self.game
    local a, hp = L.a, L.hp
    local ox, oy = x, y
    -- Shift the layout to absolute coordinates.
    L.bx, L.by = L.bx + ox, L.by + oy
    for _i, k in ipairs({ "top_card", "bottom_card" }) do L[k].x, L[k].y = L[k].x + ox, L[k].y + oy end
    L.top_text.x, L.top_text.y = L.top_text.x + ox, L.top_text.y + oy
    L.bottom_text.x, L.bottom_text.y = L.bottom_text.x + ox, L.bottom_text.y + oy

    local over = Core.over(g)
    local chain_list
    if over then chain_list = select(2, Core.winningChain(g)) end

    -- Grid: edges 1..3 of every hexagon (the other three are shared with a neighbour or are border).
    local grid_t = math.max(2, Draw.S(1.2))
    for cell = 1, Core.CELLS do
        local cx, cy = self:cellCentre(L, cell)
        local v = vertices(cx, cy, a, hp)
        for dir = 1, 3 do
            Draw.line(bb, v[dir][1], v[dir][2], v[dir % 6 + 1][1], v[dir % 6 + 1][2], grid_t, Draw.GRAY)
        end
    end

    -- Border bands: White's are outlined rails, Black's are solid.
    local edges = self:borderEdges(L)
    local T = L.band
    local core_t = math.max(2, T - 2 * math.max(2, math.floor(T / 4)))
    for _i, e in ipairs(edges) do
        if e[1] == WHITE then
            Draw.line(bb, e[2], e[3], e[4], e[5], T, Draw.BLACK)
            Draw.disc(bb, e[2], e[3], T / 2, Draw.BLACK)
            Draw.disc(bb, e[4], e[5], T / 2, Draw.BLACK)
        end
    end
    for _i, e in ipairs(edges) do
        if e[1] == WHITE then
            Draw.line(bb, e[2], e[3], e[4], e[5], core_t, Draw.WHITE)
            Draw.disc(bb, e[2], e[3], core_t / 2, Draw.WHITE)
            Draw.disc(bb, e[4], e[5], core_t / 2, Draw.WHITE)
        end
    end
    for _i, e in ipairs(edges) do
        if e[1] == BLACK then
            Draw.line(bb, e[2], e[3], e[4], e[5], T, Draw.BLACK)
            Draw.disc(bb, e[2], e[3], T / 2, Draw.BLACK)
            Draw.disc(bb, e[4], e[5], T / 2, Draw.BLACK)
        end
    end

    -- Cursor marker (page buttons): a heavy hexagon outline.
    if self.cursor and not over then
        local cx, cy = self:cellCentre(L, self.cursor)
        local v = vertices(cx, cy, a - 2, hp - 2)
        local t = math.max(4, Draw.S(3))
        for i = 1, 6 do
            local p, q = v[i], v[i % 6 + 1]
            Draw.line(bb, p[1], p[2], q[1], q[2], t, Draw.BLACK)
            Draw.disc(bb, p[1], p[2], t / 2, Draw.BLACK)
        end
    end

    -- Stones.
    for cell = 1, Core.CELLS do
        local colour = g.cells[cell]
        if colour ~= 0 then
            local cx, cy = self:cellCentre(L, cell)
            self:drawStone(bb, cx, cy, L.radius, colour)
            if g.lastMove == cell and not over then
                -- The last stone: a dot in the other ink.
                Draw.disc(bb, cx, cy, math.floor(L.radius * 0.24), colour == BLACK and Draw.WHITE or Draw.BLACK)
            end
        end
    end

    -- Winning chain: a railway line through the stones that won.
    if chain_list then
        local pts = {}
        for i, cell in ipairs(chain_list) do
            local px, py = self:cellCentre(L, cell)
            pts[i] = { px, py }
        end
        railwayPath(bb, pts, math.max(8, math.floor(L.radius * 0.45)))
    end

    -- Seat cards. Top right: the opponent (White when you are Black); bottom left: you.
    local names = self:seatNames()
    local theirs = self.mode == "two" and WHITE or Core.other(self.human)
    local yours = self.mode == "two" and BLACK or self.human
    local function edgesText(colour) return colour == BLACK and _("top to bottom") or _("left to right") end
    if over then
        local c = L.top_card
        Draw.box(bb, c.x, c.y, c.w, c.h, { fill = Draw.BLACK, r = Draw.S(6) })
        Draw.text(bb, self.status, c.x + c.w / 2, c.y + c.h * 0.10, { size = Draw.px2size(c.h * 0.32), bold = true, color = Draw.WHITE, align = "center", maxw = c.w - Draw.S(12) })
        Draw.text(bb, string.format(_("%d moves"), g.moveNumber), c.x + c.w / 2, c.y + c.h * 0.58, { size = Draw.px2size(c.h * 0.24), color = Draw.WHITE, align = "center" })
    else
        self:drawCard(bb, L.top_card, theirs, names[theirs], edgesText(theirs), g.toMove == theirs)
    end
    self:drawCard(bb, L.bottom_card, yours, names[yours], edgesText(yours), g.toMove == yours and not over)

    -- Words in the notches.
    local lines = {}
    if self.mode == "computer" then
        lines[1] = string.format(_("%s level"), LEVEL_NAMES[self.level])
        lines[2] = self:statsText()
    else
        lines[1] = _("Two players")
    end
    local tt = L.top_text
    local fsize = Draw.px2size(tt.h * 0.36)
    for i, line in ipairs(lines) do
        Draw.text(bb, line, tt.x, tt.y + (i - 1) * tt.h * 0.45, { size = fsize, align = "right", maxw = math.max(40, tt.room) })
    end
    if not over then
        local bt = L.bottom_text
        Draw.text(bb, string.format(_("Move %d"), g.moveNumber + 1), bt.x, bt.y + bt.h * 0.55, { size = fsize, maxw = math.max(40, bt.room) })
    end
end

-- Input -------------------------------------------------------------------------------------------------------------

function Hex:onBodyTap(lx, ly, w, h)
    if Core.over(self.game) then return false end
    local cell = self:cellAtPoint(lx, ly, w, h)
    if not cell then return false end
    return self:play(cell)
end

-- Page buttons: step through the empty cells in reading order.
function Hex:stepCursor(delta)
    local g = self.game
    local start = self.cursor or (g.lastMove or Core.cellAt(5, 5))
    local cell = start
    for _i = 1, Core.CELLS do
        cell = (cell - 1 + delta) % Core.CELLS + 1
        if g.cells[cell] == 0 then self.cursor = cell return end
    end
end

function Hex:onKeyNext()
    if Core.over(self.game) then return false end
    if not self.cursor then
        local mid = Core.cellAt(5, 5)
        if self.game.cells[mid] == 0 then self.cursor = mid else self:stepCursor(1) end
    else
        self:stepCursor(1)
    end
    self:refreshBody("fast")
end

function Hex:onKeyPrev()
    if Core.over(self.game) then return false end
    if not self.cursor then
        local mid = Core.cellAt(5, 5)
        if self.game.cells[mid] == 0 then self.cursor = mid else self:stepCursor(-1) end
    else
        self:stepCursor(-1)
    end
    self:refreshBody("fast")
end

-- A swipe moves the marker one hexagon: east and west along a row, north and south along a column.
function Hex:onBodySwipe(direction)
    if Core.over(self.game) then return false end
    local from = self.cursor or Core.cellAt(5, 5)
    local row, col = Core.rowOf(from), Core.colOf(from)
    if not self.cursor then self.cursor = from self:refreshBody("fast") return end
    if direction == "east" then col = col + 1
    elseif direction == "west" then col = col - 1
    elseif direction == "south" then row = row + 1
    elseif direction == "north" then row = row - 1
    else return false end
    if Core.onBoard(row, col) then
        self.cursor = Core.cellAt(row, col)
        self:refreshBody("fast")
    end
end

function Hex:placeAtCursor()
    if not self.cursor then return end
    local cell = self.cursor
    if self:play(cell) then self:refreshBody() end
end

function Hex:getButtons()
    return {
        { text = _("New game"), callback = function() self:askNewGame() end },
        { text = _("Place"), callback = function() self:placeAtCursor() end },
        { text = _("Undo"), callback = function() self:undo() end },
    }
end

function Hex:askNewGame()
    self:choose(_("New game"), {
        { text = _("Against the computer, you play Black"), callback = function() self:newGame{ mode = "computer", human = BLACK } end },
        { text = _("Against the computer, you play White"), callback = function() self:newGame{ mode = "computer", human = WHITE } end },
        { text = _("Two players on this device"), callback = function() self:newGame{ mode = "two" } end },
    })
end

function Hex:getMenuItems()
    local items = {}
    for _i, level in ipairs(Brain.LEVELS) do
        table.insert(items, {
            text = _("Computer: ") .. LEVEL_NAMES[level] .. (self.level == level and "  \u{2713}" or ""),
            callback = function() self.level = level; self:refreshBody() end,
        })
    end
    table.insert(items, { text = _("Reset win/loss record"), callback = function()
        self.stats = { wins = 0, losses = 0 }
        self:refreshBody()
    end })
    return items
end

return Hex
