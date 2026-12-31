--[[--
Chess screen. Port of CrossPlay's ChessActivity and ChessScreens, minus link (two-device) play.

Three views, as in the C++: a start menu (Continue, New game, Settings, with the saved position drawn as a
small board), the board, and Settings (opponent, level, colour, move hints, new game, take back).

Play: tap a piece, then a square. Dots mark where it can go, corner marks a capture. Page buttons move a
marker through the pieces you can move (and then through the squares that piece can reach); the Select
button picks the piece or plays the move. Pawns that reach the last rank ask for the new piece.

Opponents: the computer (Easy / Normal / Hard), pass and play (the board turns to face whoever moves), or
face to face (the device lies flat between two people and Black's pieces are turned upside down).
Back goes up one level (board to menu); the close button on the title bar leaves the game.
]]

local Blitbuffer = require("ffi/blitbuffer")
local bit = require("bit")
local Core = require("shelf/items/chess/core")
local Draw = require("shelf/lib/draw")
local Engine = require("shelf/items/chess/engine")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local DARK_SQUARE = Blitbuffer.COLOR_GRAY_B
local BLACK, WHITE = Draw.BLACK, Draw.WHITE

local LEVEL_NAMES = { easy = _("Easy"), normal = _("Normal"), hard = _("Hard") }
local OPPONENTS = { "computer", "pass", "face" }
local OPPONENT_NAMES = { computer = _("Computer"), pass = _("Pass and play"), face = _("Face to face") }
local OPPONENT_NOTES = {
    computer = _("You play against the computer. Undo takes back your move and its reply."),
    pass = _("Two players share the device. The board turns to face whoever is to move."),
    face = _("Lay the device flat between two players. Black's pieces are turned to face Black."),
}

-- White outline glyphs U+2654..2659 (king, queen, rook, bishop, knight, pawn); the black solids are U+265A..265F.
local OUTLINE = { [6] = "\u{2654}", [5] = "\u{2655}", [4] = "\u{2656}", [3] = "\u{2657}", [2] = "\u{2658}", [1] = "\u{2659}" }
local SOLID = { [6] = "\u{265A}", [5] = "\u{265B}", [4] = "\u{265C}", [3] = "\u{265D}", [2] = "\u{265E}", [1] = "\u{265F}" }
local VALUE = { 1, 3, 3, 5, 9 }
local PROMO_NAMES = { [5] = _("Queen"), [4] = _("Rook"), [3] = _("Bishop"), [2] = _("Knight") }

local Chess = GameScreen:extend{
    item_id = "chess",
    title = _("Chess"),
    rules = _([[Standard chess. White moves first.

Tap one of your pieces, then tap the square to move it to. Dots mark the squares it can reach; corner marks show a capture. Tap the piece again to put it down. The last move is outlined.

With the page buttons, move the marker to a piece and press Select, then move the marker to a square and press Select again.

Castling: move the king two squares toward a rook. En passant works as usual. When a pawn reaches the far side you choose the new piece.

The game ends by checkmate, stalemate, the same position three times, 50 moves by each side without a capture or pawn move, or when neither side has enough pieces left to mate.

Against the computer you pick Easy (looks 1 move ahead), Normal (3 moves) or Hard (4 moves), and whether you play White or Black. Pass and play turns the board to face whoever moves. Face to face is for a device lying flat between two people: Black's pieces are turned upside down.

Undo takes back your last move and the computer's reply. Settings are under Settings on the start menu, or in the menu at the top left.]]),
}

-- State -----------------------------------------------------------------------------

function Chess:setup()
    local saved = Store.load(self.item_id) or {}
    self.opponent = OPPONENT_NAMES[saved.opponent] and saved.opponent or "computer"
    self.level = LEVEL_NAMES[saved.level] and saved.level or "normal"
    self.human_white = saved.human_white ~= false
    self.hints = saved.hints ~= false
    self.started_opponent = OPPONENT_NAMES[saved.started_opponent] and saved.started_opponent or self.opponent
    self.started_human_white = saved.started_human_white
    if self.started_human_white == nil then self.started_human_white = self.human_white end
    self.game = Core.replay(saved.moves)
    self.view = "menu"
    self.settings_from = "menu"
    self.selected, self.cursor = nil, nil
    self.thinking = false
    self.sel_row = 1
    self._glyph_cache = {}
    self.status = "" -- the start menu has no status line
end

function Chess:save()
    Store.save(self.item_id, {
        opponent = self.opponent, level = self.level, human_white = self.human_white, hints = self.hints,
        started_opponent = self.started_opponent, started_human_white = self.started_human_white,
        moves = Core.moveStrings(self.game),
    })
end

function Chess:onCloseWidget()
    for _k, bb in pairs(self._glyph_cache or {}) do bb:free() end
    self._glyph_cache = {}
    GameScreen.onCloseWidget(self)
end

function Chess:vsComputer() return self.opponent == "computer" end

function Chess:computerSideIsWhite() return not self.human_white end

--- True when the computer owes a move (its turn, game on).
function Chess:computerToMove()
    local g = self.game
    return self:vsComputer() and not g.over and g.pos.white == self:computerSideIsWhite()
end

function Chess:whiteAtBottom()
    if self._picture then return true end -- the start menu's picture of the game
    if self.opponent == "computer" then return self.human_white end
    if self.opponent == "pass" then return self.game.pos.white end
    return true
end

function Chess:hasGame() return #self.game.hist > 0 end

function Chess:restartPending()
    return self.opponent ~= self.started_opponent
        or (self:vsComputer() and self.human_white ~= self.started_human_white)
end

function Chess:resultText()
    local g = self.game
    if not g.over then return nil end
    if g.reason == "checkmate" then
        if self:vsComputer() then
            return (g.result == "white") == self.human_white and _("Checkmate. You win!") or _("Checkmate. The computer wins.")
        end
        return g.result == "white" and _("Checkmate. White wins.") or _("Checkmate. Black wins.")
    elseif g.reason == "stalemate" then
        return _("Stalemate. It is a draw.")
    elseif g.reason == "repetition" then
        return _("Draw: same position three times.")
    elseif g.reason == "fifty" then
        return _("Draw: 50 moves without a capture or pawn move.")
    end
    return _("Draw: not enough pieces left to mate.")
end

function Chess:statusText()
    local g = self.game
    if g.over then return self:resultText() end
    if self.thinking or self:computerToMove() then return _("Computer is thinking\u{2026}") end
    local turn
    if self:vsComputer() then
        turn = self.human_white and _("Your move (White)") or _("Your move (Black)")
    else
        turn = g.pos.white and _("White to move") or _("Black to move")
    end
    if g.check then return _("Check! ") .. turn end
    return turn
end

--- Sets the line under the title; the caller repaints.
function Chess:updateStatus()
    self.status = self:statusText()
    if self.title_bar then self.title_bar:setSubTitle(self.status, true) end
end

-- Views ------------------------------------------------------------------------------

function Chess:setView(view)
    local old = self.view
    self.view = view
    self.selected, self.cursor = nil, nil
    if (old == "board") ~= (view == "board") then self:rebuild() end
    if view == "board" then
        self:updateStatus()
        self:maybeComputerMove()
    else
        self.status = view == "settings" and _("Settings") or ""
        self.title_bar:setSubTitle(self.status, true)
    end
    self:refresh("full")
end

function Chess:getButtons()
    if self.view ~= "board" then return nil end
    return {
        { text = _("Menu"), callback = function() self:setView("menu") end },
        { text = _("Undo"), callback = function() self:takeBack() end },
        { text = _("Select"), callback = function() self:onSelectButton() end },
    }
end

function Chess:onShelfClose()
    if self.view == "board" then
        self:setView("menu")
    elseif self.view == "settings" then
        self:closeSettings()
    else
        self:close()
    end
    return true
end

-- Playing --------------------------------------------------------------------------------

function Chess:startGame()
    self.game = Core.newGame()
    self.selected, self.cursor = nil, nil
    self.thinking = false
    self.started_opponent = self.opponent
    self.started_human_white = self.human_white
    self:save()
end

function Chess:newGame()
    self:startGame()
    if self.view ~= "board" then
        self:setView("board")
    else
        self:updateStatus()
        self:refresh("full")
        self:maybeComputerMove()
    end
end

function Chess:maybeComputerMove()
    if self.view == "board" and self:computerToMove() and not self.thinking then
        self.thinking = true
        self:updateStatus()
        self:refresh()
        self:later(0.1, function() self:computerMove() end)
    end
end

function Chess:computerMove()
    self.thinking = false
    if self.view ~= "board" or not self:computerToMove() then return end
    local result = Engine.choose(self.game.pos, self.level)
    if result then
        Core.play(self.game, result.move)
        self.last_nodes = result.nodes
    end
    self.selected, self.cursor = nil, nil
    self:updateStatus()
    self:save()
    self:refresh()
end

--- Squares in reading order of the current board orientation, so key navigation moves the way the eye does.
function Chess:orderedSquares()
    local out = {}
    local white_bottom = self:whiteAtBottom()
    for row = 0, 7 do
        for col = 0, 7 do
            local file = white_bottom and col or 7 - col
            local rank = white_bottom and 7 - row or row
            out[#out + 1] = Core.sqAt(file, rank)
        end
    end
    return out
end

function Chess:ownPiece(sq)
    local piece = self.game.pos.sq[sq]
    if piece == 0 then return false end
    return (piece >= 9) == (not self.game.pos.white)
end

function Chess:destinations(from)
    local set = {}
    for _i, m in ipairs(Core.movesFrom(self.game, from)) do set[Core.moveTo(m)] = true end
    return set
end

function Chess:canAct()
    return self.view == "board" and not self.game.over and not self.thinking and not self:computerToMove()
end

--- Tries to move selected -> to. Asks for the piece when promoting. Returns true when something happened.
function Chess:tryMove(from, to)
    local m = Core.findMove(self.game, from, to, 5)
    if not m then return false end
    if bit.band(Core.moveFlags(m), Core.PROMO) ~= 0 then
        local entries = {}
        for _i, t in ipairs({ 5, 4, 3, 2 }) do
            table.insert(entries, { text = PROMO_NAMES[t], callback = function()
                self:playMove(Core.findMove(self.game, from, to, t))
            end })
        end
        self:choose(_("Promote the pawn to"), entries)
        return true
    end
    self:playMove(m)
    return true
end

function Chess:playMove(m)
    if not m or not Core.play(self.game, m) then return end
    self.selected, self.cursor = nil, nil
    self:updateStatus()
    self:save()
    self:refresh()
    self:maybeComputerMove()
end

function Chess:activateSquare(sq)
    if not self:canAct() then return false end
    if self.selected and self:tryMove(self.selected, sq) then
        return false -- playMove repaints
    end
    if self:ownPiece(sq) and sq ~= self.selected then
        self.selected = sq
    else
        self.selected = nil
    end
    return true
end

function Chess:canTakeBack()
    local n = #self.game.hist
    if self.thinking then return false end
    if self:vsComputer() then
        return n > (self.human_white and 0 or 1)
    end
    return n > 0
end

function Chess:takeBack()
    if self.view ~= "board" or not self:canTakeBack() then return end
    local plies = 1
    if self:vsComputer() and not self:computerToMove() then plies = 2 end
    if self:vsComputer() and not self.human_white then plies = math.min(plies, #self.game.hist - 1) end
    plies = math.min(plies, #self.game.hist)
    Core.undo(self.game, plies)
    self.selected, self.cursor = nil, nil
    self:updateStatus()
    self:save()
    self:refresh()
    self:maybeComputerMove()
end

-- Page buttons ------------------------------------------------------------------------------

function Chess:candidates()
    local out = {}
    if not self:canAct() then return out end
    if self.selected then
        out[1] = self.selected
        local dest = self:destinations(self.selected)
        for _i, sq in ipairs(self:orderedSquares()) do
            if dest[sq] then out[#out + 1] = sq end
        end
    else
        local movable = {}
        for i = 1, self.game.nlegal do movable[Core.moveFrom(self.game.legal[i])] = true end
        for _i, sq in ipairs(self:orderedSquares()) do
            if movable[sq] then out[#out + 1] = sq end
        end
    end
    return out
end

function Chess:stepCursor(delta)
    if self.view ~= "board" then return false end
    local list = self:candidates()
    if #list == 0 then return false end
    local index
    for i, sq in ipairs(list) do if sq == self.cursor then index = i break end end
    if not index then
        index = delta > 0 and 1 or #list
    else
        index = (index - 1 + delta) % #list + 1
    end
    self.cursor = list[index]
    self:refreshBody("fast")
    return false
end

function Chess:onKeyNext() return self:stepCursor(1) end
function Chess:onKeyPrev() return self:stepCursor(-1) end

function Chess:onSelectButton()
    if self.view ~= "board" then return end
    if self.game.over then return end
    if not self.cursor then
        self:stepCursor(1)
        return
    end
    local sq = self.cursor
    if self.selected and sq == self.selected then
        self.selected = nil
    elseif self.selected then
        if self:tryMove(self.selected, sq) then return end
    else
        self.selected = sq
        -- Move the marker on to the first place this piece can go.
        local list = self:candidates()
        if list[2] then self.cursor = list[2] end
    end
    self:refreshBody()
end

-- Geometry -----------------------------------------------------------------------------------

function Chess:boardLayout(w, h)
    local margin = math.floor(w * 0.012)
    local strip = math.floor(w * 0.046)
    local gap = math.floor(w * 0.006)
    local list_h = math.floor(w * 0.12)
    local avail = h - 2 * strip - 4 * gap - list_h - margin
    local sq = math.floor(math.min((w - 2 * margin) / 8, avail / 8))
    local bx = math.floor((w - 8 * sq) / 2)
    local top_y = gap
    local by = top_y + strip + gap
    local bottom_y = by + 8 * sq + gap
    local list_y = bottom_y + strip + gap
    return { sq = sq, bx = bx, by = by, top_y = top_y, bottom_y = bottom_y, strip = strip, list_y = list_y,
             list_h = h - list_y - margin, w = w, margin = margin }
end

function Chess:squareCenter(L, sq, x0, y0)
    local f, r = Core.FILE[sq], Core.RANK[sq]
    local wb = self:whiteAtBottom()
    local col = wb and f or 7 - f
    local row = wb and 7 - r or r
    return x0 + L.bx + (col + 0.5) * L.sq, y0 + L.by + (row + 0.5) * L.sq, x0 + L.bx + col * L.sq, y0 + L.by + row * L.sq
end

function Chess:squareAt(L, lx, ly)
    local col = math.floor((lx - L.bx) / L.sq)
    local row = math.floor((ly - L.by) / L.sq)
    if lx < L.bx or ly < L.by or col < 0 or col > 7 or row < 0 or row > 7 then return nil end
    local wb = self:whiteAtBottom()
    local file = wb and col or 7 - col
    local rank = wb and 7 - row or row
    return Core.sqAt(file, rank)
end

-- Drawing ------------------------------------------------------------------------------------

--- One piece centred on (cx, cy), `size` px tall. White pieces are an outline over a white fill so they read
-- on both square colours; black pieces are the solid glyph.
function Chess:drawPiece(bb, piece, cx, cy, size)
    local t = piece % 8
    local fsize = Draw.px2size(size * 1.5) -- FreeSerif's pieces fill only about half the em box
    local dy = size * 0.03
    if piece >= 9 then
        Draw.symbol(bb, SOLID[t], cx, cy + dy, fsize, BLACK)
    else
        Draw.symbol(bb, SOLID[t], cx, cy + dy, fsize, WHITE)
        Draw.symbol(bb, OUTLINE[t], cx, cy + dy, fsize, BLACK)
    end
end

--- Piece turned upside down (face to face), drawn through a small buffer that is rotated once and cached.
function Chess:drawTurnedPiece(bb, piece, x, y, sq, shade)
    local key = piece .. ":" .. shade
    local cached = self._glyph_cache[key]
    if not cached then
        local tmp = Blitbuffer.new(sq, sq, Blitbuffer.TYPE_BB8)
        tmp:fill(shade == "d" and DARK_SQUARE or WHITE)
        self:drawPiece(tmp, piece, sq / 2, sq / 2, sq * 0.9)
        cached = tmp:rotatedCopy(180)
        tmp:free()
        self._glyph_cache[key] = cached
    end
    bb:blitFrom(cached, x, y, 0, 0, sq, sq)
end

local function cornerMarks(bb, x, y, s, arm, t)
    Draw.rect(bb, x, y, arm, t, BLACK); Draw.rect(bb, x, y, t, arm, BLACK)
    Draw.rect(bb, x + s - arm, y, arm, t, BLACK); Draw.rect(bb, x + s - t, y, t, arm, BLACK)
    Draw.rect(bb, x, y + s - t, arm, t, BLACK); Draw.rect(bb, x, y + s - arm, t, arm, BLACK)
    Draw.rect(bb, x + s - arm, y + s - t, arm, t, BLACK); Draw.rect(bb, x + s - t, y + s - arm, t, arm, BLACK)
end

--- Board squares and pieces. opts: hints, marks (last move, selection, cursor), labels, turned (face to face).
function Chess:drawBoard(bb, L, x0, y0, opts)
    local g = self.game
    local p = g.pos
    local sq = L.sq
    local dest = opts.marks and self.selected and self:destinations(self.selected) or {}
    local last = g.hist[#g.hist]
    local last_from, last_to = last and Core.moveFrom(last.move), last and Core.moveTo(last.move)
    local wb = self:whiteAtBottom()
    local king = g.check and (p.white and p.wk or p.bk) or nil
    for s = 1, 64 do
        local cx, cy, x, y = self:squareCenter(L, s, x0, y0)
        local dark = (Core.FILE[s] + Core.RANK[s]) % 2 == 0
        if dark then Draw.rect(bb, x, y, sq, sq, DARK_SQUARE) end
        local piece = p.sq[s]
        if piece ~= 0 then
            if opts.turned and piece >= 9 then
                self:drawTurnedPiece(bb, piece, x, y, sq, dark and "d" or "l")
            else
                self:drawPiece(bb, piece, cx, cy, sq * 0.92)
            end
        end
        if opts.marks then
            local t = math.max(2, math.floor(sq * 0.025))
            if s == last_from or s == last_to then
                Draw.frame(bb, x + t * 2, y + t * 2, sq - t * 4, sq - t * 4, t * 2, Draw.ink("blue", Blitbuffer.COLOR_GRAY_5))
            end
            if s == king then
                Draw.frame(bb, x + t, y + t, sq - 2 * t, sq - 2 * t, t * 2, Draw.ink("red", BLACK, 0x58))
            end
            if self.hints and dest[s] then
                if piece == 0 then
                    Draw.disc(bb, cx, cy, math.max(6, math.floor(sq * 0.12)), Draw.ink("green", BLACK, 0x58))
                else
                    cornerMarks(bb, x + 2, y + 2, sq - 4, math.floor(sq * 0.28), math.max(4, math.floor(sq * 0.05)))
                end
            end
        end
    end
    if opts.labels then
        local size = Draw.px2size(sq * 0.2)
        for col = 0, 7 do
            local file = wb and col or 7 - col
            local _cx, _cy, x, y = self:squareCenter(L, Core.sqAt(file, wb and 0 or 7), x0, y0)
            Draw.text(bb, string.char(97 + file), x + sq - 4, y + sq - 4, { size = size, align = "right", valign = "bottom", color = Draw.DARK })
        end
        for row = 0, 7 do
            local rank = wb and 7 - row or row
            local _cx, _cy, x, y = self:squareCenter(L, Core.sqAt(wb and 0 or 7, rank), x0, y0)
            Draw.text(bb, tostring(rank + 1), x + 4, y + 2, { size = size, color = Draw.DARK })
        end
    end
    if opts.marks then
        local t = math.max(4, math.floor(sq * 0.06))
        if self.selected then
            local _cx, _cy, x, y = self:squareCenter(L, self.selected, x0, y0)
            Draw.frame(bb, x, y, sq, sq, t + 2, BLACK)
        end
        if self.cursor then
            local _cx, _cy, x, y = self:squareCenter(L, self.cursor, x0, y0)
            local inset = t + 6
            Draw.frame(bb, x + inset, y + inset, sq - 2 * inset, sq - 2 * inset, t, BLACK)
            cornerMarks(bb, x, y, sq, math.floor(sq * 0.3), t)
        end
    end
    local border = math.max(3, math.floor(sq * 0.03))
    Draw.frame(bb, x0 + L.bx - border, y0 + L.by - border, 8 * sq + 2 * border, 8 * sq + 2 * border, border, BLACK)
end

--- Pieces a side has taken, as a small row; "+n" when ahead on material.
function Chess:drawStrip(bb, x, y, w, h, taken_white, lead)
    -- taken_white: the captured pieces are White's (taken by Black)
    local missing = Core.missing(self.game.pos)[taken_white and "white" or "black"]
    local px = x + math.floor(h * 0.3)
    local size = h * 0.95
    local order = { 5, 4, 3, 2, 1 }
    for _i, t in ipairs(order) do
        for _k = 1, missing[t] do
            self:drawPiece(bb, t + (taken_white and 0 or 8), px, y + h / 2, size)
            px = px + h * (t == 1 and 0.62 or 0.95)
        end
    end
    if lead and lead > 0 then
        Draw.text(bb, "+" .. lead, px + h * 0.2, y + h / 2, { size = Draw.px2size(h * 0.6), valign = "middle", bold = true })
    end
end

function Chess:materialLead()
    local m = Core.missing(self.game.pos)
    local lost_w, lost_b = 0, 0
    for t = 1, 5 do
        lost_w = lost_w + m.white[t] * VALUE[t]
        lost_b = lost_b + m.black[t] * VALUE[t]
    end
    return lost_b - lost_w -- positive: White is ahead
end

--- The tail of the score sheet that fits in `lines` lines of width w.
function Chess:moveListTail(w, lines, size)
    local hist = self.game.hist
    if #hist == 0 then return "" end
    local parts = {}
    for i = 1, #hist, 2 do
        parts[#parts + 1] = string.format("%d. %s%s", (i - 1) / 2 + 1, hist[i].san, hist[i + 1] and (" " .. hist[i + 1].san) or "")
    end
    local first = math.max(1, #parts - lines * 4 + 1)
    local text
    repeat
        text = (first > 1 and "\u{2026} " or "") .. table.concat(parts, "   ", first)
        local height = Draw.paraHeight(text, w, { size = size })
        local _w, line_h = Draw.textSize("Ag", { size = size })
        if height <= lines * line_h + 2 or first >= #parts then break end
        first = first + 1
    until false
    return text
end

function Chess:paintBoardView(bb, x, y, w, h)
    local L = self:boardLayout(w, h)
    self.L = L
    local g = self.game
    local lead = self:materialLead()
    local wb = self:whiteAtBottom()
    -- Strip above the board: what the player at the top has taken (pieces of the bottom colour).
    self:drawStrip(bb, x + L.bx, y + L.top_y, L.sq * 8, L.strip, wb, (wb and lead < 0) and -lead or ((not wb and lead > 0) and lead or 0))
    self:drawStrip(bb, x + L.bx, y + L.bottom_y, L.sq * 8, L.strip, not wb, (wb and lead > 0) and lead or ((not wb and lead < 0) and -lead or 0))
    self:drawBoard(bb, L, x, y, { marks = true, labels = true, turned = self.opponent == "face" })
    local size = Draw.px2size(L.strip * 0.7)
    if g.over then
        local _tw, line_h = Draw.textSize("Ag", { size = size, bold = true })
        Draw.text(bb, self:resultText(), x + w / 2, y + L.list_y, { size = size, bold = true, align = "center", maxw = w - 20 })
        local bw = math.floor(w * 0.34)
        local bh = math.max(50, L.list_h - line_h - 8)
        local bx, by = x + (w - bw) / 2, y + L.list_y + line_h + 6
        Draw.box(bb, bx, by, bw, bh, { fill = WHITE, border = 3, r = 10 })
        Draw.text(bb, _("Play again"), bx + bw / 2, by + bh / 2, { size = size, bold = true, align = "center", valign = "middle" })
        self.again_rect = { x = bx - x, y = by - y, w = bw, h = bh }
    else
        self.again_rect = nil
        local text = self:moveListTail(w - 2 * L.margin - 10, 2, size)
        Draw.para(bb, text, x + L.margin + 6, y + L.list_y, w - 2 * L.margin - 12, { size = size })
    end
end

function Chess:paintButton(bb, rect, label, opts)
    opts = opts or {}
    Draw.box(bb, rect.x, rect.y, rect.w, rect.h, { fill = WHITE, border = opts.thick and 5 or 3, r = 10 })
    Draw.text(bb, label, rect.x + rect.w / 2, rect.y + rect.h / 2,
        { size = Draw.px2size(rect.h * 0.4), bold = true, align = "center", valign = "middle", maxw = rect.w - 20 })
end

-- Start menu ---------------------------------------------------------------------------------

function Chess:menuRows()
    local rows = {}
    if self:hasGame() then
        local g = self.game
        local detail
        if g.over then
            detail = _("Game over")
        else
            detail = string.format(_("Move %d, %s"), math.floor(#g.hist / 2) + 1, g.pos.white and _("White") or _("Black"))
        end
        rows[#rows + 1] = { id = "continue", label = _("Continue"), value = detail }
    end
    rows[#rows + 1] = { id = "new", label = _("New game") }
    rows[#rows + 1] = { id = "settings", label = _("Settings") }
    return rows
end

function Chess:menuLayout(w, h)
    local rows = self:menuRows()
    local row_h = math.floor(w * 0.13)
    local gap = math.floor(w * 0.025)
    local margin = math.floor(w * 0.04)
    local rows_h = #rows * row_h + (#rows - 1) * gap
    local rects = {}
    local top = h - margin - rows_h
    for i, row in ipairs(rows) do
        rects[i] = { id = row.id, x = margin, y = top + (i - 1) * (row_h + gap), w = w - 2 * margin, h = row_h, row = row }
    end
    local board_area = top - margin
    local sq = math.floor(math.min((w - 2 * margin) / 8, (board_area - margin) / 8))
    local L = { sq = sq, bx = math.floor((w - 8 * sq) / 2), by = margin, w = w }
    return rects, L
end

function Chess:paintMenu(bb, x, y, w, h)
    local rects, L = self:menuLayout(w, h)
    -- A picture of the saved game, White at the bottom; not a seat at it.
    self._picture = true
    local ok, err = pcall(self.drawBoard, self, bb, L, x, y, { marks = false, labels = false })
    self._picture = false
    if not ok then error(err) end
    for i, rect in ipairs(rects) do
        local r = { x = x + rect.x, y = y + rect.y, w = rect.w, h = rect.h }
        Draw.box(bb, r.x, r.y, r.w, r.h, { fill = WHITE, border = 3, r = 10 })
        local size = Draw.px2size(r.h * 0.42)
        Draw.text(bb, rect.row.label, r.x + 28, r.y + r.h / 2, { size = size, bold = true, valign = "middle" })
        if rect.row.value then
            Draw.text(bb, rect.row.value, r.x + r.w - 28, r.y + r.h / 2, { size = Draw.px2size(r.h * 0.36), align = "right", valign = "middle" })
        end
    end
end

function Chess:tapMenu(lx, ly, w, h)
    local rects = self:menuLayout(w, h)
    for _i, rect in ipairs(rects) do
        if lx >= rect.x and lx < rect.x + rect.w and ly >= rect.y and ly < rect.y + rect.h then
            if rect.id == "continue" then
                self:setView("board")
            elseif rect.id == "new" then
                self:newGame()
            else
                self.settings_from = "menu"
                self:setView("settings")
            end
            return false
        end
    end
    return false
end

-- Settings --------------------------------------------------------------------------------------

function Chess:settingsRows()
    local rows = {}
    local from_board = self.settings_from == "board"
    if from_board then
        rows[#rows + 1] = { id = "new", label = _("New game") }
        rows[#rows + 1] = { id = "takeback", label = _("Take back"), value = self:canTakeBack() and "" or _("None") }
    end
    rows[#rows + 1] = { id = "opponent", label = _("Opponent"), value = OPPONENT_NAMES[self.opponent] }
    if self:vsComputer() then
        rows[#rows + 1] = { id = "level", label = _("Level"), value = LEVEL_NAMES[self.level] }
        rows[#rows + 1] = { id = "playas", label = _("Play as"), value = self.human_white and _("White") or _("Black") }
    end
    rows[#rows + 1] = { id = "hints", label = _("Move hints"), value = self.hints and _("On") or _("Off") }
    return rows
end

function Chess:settingsLayout(w, h)
    local rows = self:settingsRows()
    local row_h = math.floor(w * 0.12)
    local gap = math.floor(w * 0.02)
    local margin = math.floor(w * 0.04)
    local rects = {}
    local top = margin
    for i, row in ipairs(rows) do
        rects[i] = { id = row.id, x = margin, y = top + (i - 1) * (row_h + gap), w = w - 2 * margin, h = row_h, row = row }
    end
    local close = { id = "close", x = margin, y = h - margin - row_h, w = w - 2 * margin, h = row_h }
    local note_y = top + #rows * (row_h + gap) + gap
    return rects, close, note_y
end

function Chess:closeLabel()
    if self:restartPending() then return _("Start new game") end
    return self.settings_from == "menu" and _("Back to menu") or _("Back to board")
end

function Chess:paintSettings(bb, x, y, w, h)
    local rects, close, note_y = self:settingsLayout(w, h)
    for _i, rect in ipairs(rects) do
        local r = { x = x + rect.x, y = y + rect.y, w = rect.w, h = rect.h }
        Draw.box(bb, r.x, r.y, r.w, r.h, { fill = WHITE, border = 3, r = 10 })
        Draw.text(bb, rect.row.label, r.x + 28, r.y + r.h / 2, { size = Draw.px2size(r.h * 0.4), bold = true, valign = "middle" })
        if rect.row.value and rect.row.value ~= "" then
            Draw.text(bb, rect.row.value, r.x + r.w - 28, r.y + r.h / 2, { size = Draw.px2size(r.h * 0.4), align = "right", valign = "middle" })
        end
    end
    local margin = math.floor(w * 0.04)
    Draw.para(bb, OPPONENT_NOTES[self.opponent], x + margin + 6, y + note_y, w - 2 * margin - 12, { size = Draw.px2size(w * 0.04) })
    if self.settings_from == "board" and self:restartPending() then
        -- nothing extra: the close button says what leaving will do
    end
    local c = { x = x + close.x, y = y + close.y, w = close.w, h = close.h }
    self:paintButton(bb, c, self:closeLabel(), { thick = self:restartPending() })
end

function Chess:closeSettings()
    local from = self.settings_from
    if self:restartPending() then self:startGame() end
    self:save()
    if from == "menu" then
        self:setView("menu")
    else
        self:setView("board")
    end
end

function Chess:tapSettings(lx, ly, w, h)
    local rects, close = self:settingsLayout(w, h)
    if lx >= close.x and lx < close.x + close.w and ly >= close.y and ly < close.y + close.h then
        self:closeSettings()
        return false
    end
    for _i, rect in ipairs(rects) do
        if lx >= rect.x and lx < rect.x + rect.w and ly >= rect.y and ly < rect.y + rect.h then
            local id = rect.id
            if id == "new" then
                self:startGame()
                self:setView("board")
                return false
            elseif id == "takeback" then
                if self:canTakeBack() then
                    self:setView("board")
                    self:takeBack()
                end
                return false
            elseif id == "opponent" then
                for i, name in ipairs(OPPONENTS) do
                    if name == self.opponent then self.opponent = OPPONENTS[i % #OPPONENTS + 1] break end
                end
            elseif id == "level" then
                local levels = Engine.LEVELS
                for i, name in ipairs(levels) do
                    if name == self.level then self.level = levels[i % #levels + 1] break end
                end
            elseif id == "playas" then
                self.human_white = not self.human_white
            elseif id == "hints" then
                self.hints = not self.hints
            end
            self:save()
            return true
        end
    end
    return false
end

-- Entry points ---------------------------------------------------------------------------------------

function Chess:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == "board" then
        self:paintBoardView(bb, x, y, w, h)
    elseif self.view == "settings" then
        self:paintSettings(bb, x, y, w, h)
    else
        self:paintMenu(bb, x, y, w, h)
    end
end

function Chess:onBodyTap(lx, ly, w, h)
    if self.view == "menu" then return self:tapMenu(lx, ly, w, h) end
    if self.view == "settings" then return self:tapSettings(lx, ly, w, h) end
    local g = self.game
    if g.over then
        local r = self.again_rect
        if r and lx >= r.x and lx < r.x + r.w and ly >= r.y and ly < r.y + r.h then
            self:newGame()
        end
        return false
    end
    local L = self.L or self:boardLayout(w, h)
    local sq = self:squareAt(L, lx, ly)
    if not sq then return false end
    self.cursor = nil
    return self:activateSquare(sq)
end

function Chess:getMenuItems()
    local items = {
        { text = _("New game"), callback = function() self:newGame() end },
        { text = _("Take back"), callback = function()
            if self.view == "board" then self:takeBack() end
        end },
        { text = _("Move list"), callback = function() self:showMoveList() end },
        { text = _("Settings"), callback = function()
            self.settings_from = self.view == "board" and "board" or "menu"
            self:setView("settings")
        end },
    }
    return items
end

function Chess:showMoveList()
    local text = Core.moveListText(self.game)
    if text == "" then text = _("No moves yet.") end
    local TextViewer = require("ui/widget/textviewer")
    UIManager:show(TextViewer:new{ title = _("Move list"), text = text })
end

return Chess
