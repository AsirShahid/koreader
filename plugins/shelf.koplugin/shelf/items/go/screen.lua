--[[--
Go screen. Port of CrossPlay's GoActivity and GoScreens, minus the two-device (nearby) play.

Views, as in CrossPlay: the front door ("menu": the game you are in drawn small, Play or Resume, Settings),
"settings" (opponent, level, handicap, colour, board), the "board", "count" (agree which stones are dead)
and "result".

A stone goes down in two taps: the first tap aims (a ghost stone and a warning if the point fills your own
eye or the stone would be in atari), the second tap on the same point places it. Tap somewhere else to move
the aim. The Place button also commits the aim, and the page buttons step the aim along the empty points.
Pass ends your turn; two passes start the count. The computer guesses which stones are dead; tap a group to
flip it. Against the computer, Accept ends the game only if it agrees with your marking, otherwise play
resumes. Undo takes back your last move (and the computer's reply).
]]

local Brain = require("shelf/items/go/brain")
local Core = require("shelf/items/go/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local BLACK, WHITE = Core.BLACK, Core.WHITE

local LEVEL_NAMES = { easy = _("Easy"), medium = _("Medium"), hard = _("Hard") }
local LEVEL_NOTES = {
    easy = _("It looks one fight ahead and misses things on the far side of the board."),
    medium = _("It sees the whole board and does not always play its best move."),
    hard = _("It thinks as long as it is allowed: a few seconds a move on the device."),
}

local Go = GameScreen:extend{
    item_id = "go",
    title = _("Go"),
    rules = _([[Take turns putting a stone on an empty point where lines cross. Black goes first (with a handicap, White does).

Stones that touch along a line form a group. A group needs at least one empty point next to it, a liberty. When its last liberty is filled the group is captured and lifted off the board. A stone may not be played where its group would have no liberty, unless it captures. A move may not recreate an earlier position (ko).

To play: tap a point to aim. The status line warns if the stone would fill your own eye or be in atari. Tap the same point again, or press Place, to put the stone down. Tap somewhere else to move the aim. The page buttons step the aim along the empty points.

Pass when nothing useful is left. Two passes in a row end the game.

Then you agree which stones are dead. The computer makes a guess and the dead groups are crossed out. Tap a group to change it. Accept counts the game. Against the computer, if your marking differs from its own, play goes on instead so the board can settle it. Play on also continues the game.

Scoring is by area: your stones plus the empty points only you surround. Points both colours touch count for nobody, so nobody has to fill them in. White gets komi 7.5 points (0.5 with a handicap), so there are no draws.

Settings: Easy, Medium and Hard change how long the computer thinks. A handicap gives Black stones on the star points and White the first move. The board can be 9x9, 13x13 or 19x19, and a change starts a new game. 19x19 points are small: use the aim step, then confirm.

Undo takes back your last move and the computer's reply.]]),
}

local ROW_NAMES = { "opponent", "level", "handicap", "colour", "board" }

local function copyList(t)
    local out = {}
    for i, v in ipairs(t or {}) do out[i] = v end
    return out
end

function Go:setup()
    local saved = Store.load(self.item_id) or {}
    self.wins = saved.wins or 0
    self.losses = saved.losses or 0
    self.hasHistory = saved.hasHistory or false
    self.lastWon = saved.lastWon or false
    self.lastMargin = saved.lastMargin or 0
    self.lastSize = saved.lastSize
    self.lastCells = saved.lastCells
    self.opponent = saved.opponent == "human" and "human" or "computer"
    self.level = LEVEL_NAMES[saved.level or ""] and saved.level or "medium"
    self.playAs = saved.playAs == WHITE and WHITE or BLACK
    self.handicap = (saved.handicap and saved.handicap >= 2 and saved.handicap <= Core.MAX_HANDICAP) and saved.handicap or 0
    self.boardSize = Core.isBoardSize(saved.boardSize) and saved.boardSize or 9
    self.brain = { seed = saved.seed or ((os.time() * 2654435761) % 4294967296) }
    if self.brain.seed == 0 then self.brain.seed = 0x9E3779B9 end
    self.seat = saved.seat or BLACK
    self.counted = saved.counted or false
    self.inProgress = false
    self.thinking = false
    self.disagreed = false
    self.playedThrough = false
    self.aimed, self.caution = nil, nil
    self.game = Core.new(self.boardSize)
    if saved.inProgress and saved.start and Core.isBoardSize(saved.start.size) then
        local g = Core.replay(saved.start, saved.moves)
        if g.stage ~= "over" then
            for _i, p in ipairs(saved.dead or {}) do
                if g.cell[p] ~= 0 then g.dead[p] = true end
            end
            self.game = g
            self.inProgress = true
            self.savedDead = (g.stage == "scoring" and saved.dead) and true or false
        end
    end
    self.view = "menu"
    self.status = self:statusText()
end

function Go:save()
    local g = self.game
    local dead = {}
    for p in pairs(g.dead) do dead[#dead + 1] = p end
    table.sort(dead)
    Store.save(self.item_id, {
        wins = self.wins, losses = self.losses, hasHistory = self.hasHistory, lastWon = self.lastWon,
        lastMargin = self.lastMargin, lastSize = self.lastSize, lastCells = self.lastCells,
        opponent = self.opponent, level = self.level, playAs = self.playAs, handicap = self.handicap,
        boardSize = self.boardSize, seed = self.brain.seed, counted = self.counted,
        inProgress = self.inProgress, seat = self.seat,
        start = g.start, moves = copyList(g.moves), dead = dead,
    })
end

-- State ---------------------------------------------------------------------------------------------

function Go:isComputerGame() return self.opponent == "computer" end

function Go:humanTurn()
    local g = self.game
    if g.stage ~= "playing" then return false end
    if not self:isComputerGame() then return true end
    return g.toMove == self.seat
end

function Go:computerToMove()
    local g = self.game
    return self:isComputerGame() and g.stage == "playing" and g.toMove ~= self.seat
end

function Go:seatName(colour)
    if not self:isComputerGame() then return colour == BLACK and _("Black") or _("White") end
    return colour == self.seat and _("You") or _("Computer")
end

function Go:recordText()
    if self.wins + self.losses == 0 then return _("No games yet") end
    return string.format(_("%d won, %d lost"), self.wins, self.losses)
end

function Go:statusText()
    local view = self.view
    local g = self.game
    if view == "menu" then return self:recordText() end
    if view == "settings" then return _("Settings") end
    if view == "count" then
        return string.format(_("Black %s, White %s. Tap a dead group."), Core.halvesText(self.blackHalves or 0), Core.halvesText(self.whiteHalves or 0))
    end
    if view == "result" then
        local b, w = self.blackHalves or 0, self.whiteHalves or 0
        local blackWon = b > w
        local margin = Core.halvesText(math.abs(b - w))
        local who
        if not self:isComputerGame() then who = blackWon and _("Black wins") or _("White wins")
        else who = ((blackWon and BLACK or WHITE) == self.seat) and _("You win") or _("The computer wins") end
        return string.format(_("%s by %s"), who, margin)
    end
    -- the board
    local yourTurn = self:humanTurn()
    if self.disagreed then return _("It disagrees. Keep playing.") end
    if self.thinking then return _("Thinking\u{2026}") end
    local nothingLeft = g.stage == "playing" and not Core.hasUsefulMove(g, g.toMove)
    if nothingLeft then return yourTurn and _("Nothing left: pass") or _("Their move") end
    if self.caution == "eye" then return _("That fills your own eye") end
    if self.caution == "atari" then return _("That stone would be in atari") end
    if self.playedThrough and self:isComputerGame() then
        -- your pass was answered with a stone: say why the game is not over
        local free = Core.freePoints(g, g.toMove)
        if Core.explainsPlayedOn(true, free, self.disagreed, self.thinking, self.caution) then
            return string.format(_("Not over: %d free points"), free)
        end
    end
    if g.lastMove == Core.PASS and yourTurn then
        return self:isComputerGame() and _("The computer passed") or _("They passed")
    end
    if not self:isComputerGame() then return g.toMove == BLACK and _("Black to play") or _("White to play") end
    return yourTurn and _("Your move") or _("Their move")
end

function Go:refreshStatus()
    self.status = self:statusText()
    if self.title_bar then self:setStatus(self.status) end
end

function Go:go(view)
    self.view = view
    self.status = self:statusText()
    self:rebuild()
    self:refresh()
end

function Go:clearAim()
    self.aimed, self.caution = nil, nil
end

-- Playing ---------------------------------------------------------------------------------------------

function Go:startGame()
    local handicap = self:isComputerGame() and self.handicap or 0
    self.game = Core.new(self.boardSize, handicap, Core.komiForHandicap(handicap))
    if not self:isComputerGame() then self.seat = BLACK
    elseif handicap > 0 then self.seat = BLACK
    else self.seat = self.playAs end
    self.inProgress = true
    self.counted = false
    self.thinking = false
    self.disagreed = false
    self.playedThrough = false
    self.opinion = nil
    self:clearAim()
    self:save()
    self:go("board")
    self:refresh("full")
    self:afterMove(true)
end

function Go:discardGame()
    self.inProgress = false
    self.thinking = false
    self:clearAim()
    self.game = Core.new(self.boardSize)
    self:save()
    self:refreshStatus()
    self:refresh()
end

function Go:resume()
    local g = self.game
    self.thinking = false
    self.disagreed = false
    self:clearAim()
    if g.stage == "scoring" then
        self:enterCounting(self.savedDead)
    else
        self:go("board")
        self:afterMove(true)
    end
end

-- After any change to the position: start the count, or let the computer move.
function Go:afterMove(skipSave)
    local g = self.game
    self:clearAim()
    self.inProgress = true
    if not skipSave then self:save() end
    if g.stage == "scoring" then
        self:enterCounting(false)
        return
    end
    if self.view ~= "board" then return end
    if self:computerToMove() then
        self.thinking = true
        self:think(function() self:computerMove() end, _("Thinking\u{2026}"))
    else
        self.thinking = false
        self:refreshStatus()
        self:refreshBody()
    end
end

function Go:computerMove()
    if self.view ~= "board" or not self:computerToMove() then
        self.thinking = false
        return
    end
    local g = self.game
    local move = Brain.chooseMove(g, self.level, self.brain)
    self.playedThrough = g.passes >= 1 and move ~= Core.PASS
    self.thinking = false
    if not Core.play(g, move) then Core.play(g, Core.PASS) end
    self:afterMove()
end

function Go:place(p)
    local g = self.game
    if not self:humanTurn() or not Core.play(g, p) then return false end
    self.disagreed = false
    self.playedThrough = false
    self:afterMove()
    return true
end

function Go:pass()
    if not self:humanTurn() then return end
    if not Core.play(self.game, Core.PASS) then return end
    self.disagreed = false
    self:afterMove()
end

function Go:aim(p)
    self.aimed = p
    self.caution = Core.cautionFor(self.game, p, self.game.toMove)
    self:refreshStatus()
end

--- Tap on a point: aim, move the aim, or place.
function Go:tapPoint(p)
    local g = self.game
    if not self:humanTurn() then return false end
    if not Core.legal(g, p, g.toMove) then
        local why
        if g.cell[p] ~= 0 then why = _("That point is taken")
        elseif p == g.ko then why = _("Ko: you cannot take back at once")
        elseif Core.libertiesAfter(g, p, g.toMove) == 0 then why = _("No liberty there")
        else why = _("That would repeat an earlier position") end
        if why then
            self.status = why
            if self.title_bar then self:setStatus(why) end
        end
        return false
    end
    if self.aimed == p then return self:place(p) and false end
    self:aim(p)
    return true
end

function Go:stepAim(dir)
    local g = self.game
    if not self:humanTurn() then return false end
    local n = g.points
    local from = self.aimed or (g.lastMove and g.lastMove > 0 and g.lastMove) or math.ceil(n / 2)
    for i = 1, n do
        local p = (from - 1 + dir * i) % n + 1
        if g.cell[p] == 0 and Core.legal(g, p, g.toMove) then
            self:aim(p)
            return true
        end
    end
    return false
end

function Go:undo()
    if self.view ~= "board" or self.thinking then return end
    local g = self.game
    local moves = g.moves
    for keep = #moves - 1, 0, -1 do
        local prefix = {}
        for i = 1, keep do prefix[i] = moves[i] end
        local candidate = Core.replay(g.start, prefix)
        if candidate.stage == "playing" and (not self:isComputerGame() or candidate.toMove == self.seat) then
            self.game = candidate
            self.disagreed = false
            self.playedThrough = false
            self:afterMove()
            return
        end
    end
    self.status = _("Nothing to undo")
    if self.title_bar then self:setStatus(self.status) end
end

-- Counting --------------------------------------------------------------------------------------------

function Go:refreshCount()
    self.owner = Core.territory(self.game)
    self.blackHalves, self.whiteHalves = Core.score(self.game)
end

function Go:enterCounting(keepMarks)
    self.thinking = false
    self:clearAim()
    self:think(function()
        local g = self.game
        self.opinion = Brain.opinionOnDead(g)
        if not keepMarks then
            g.dead = {}
            for p in pairs(self.opinion) do g.dead[p] = true end
        end
        self.savedDead = false
        self:refreshCount()
        self:save()
        self:go("count")
    end, _("Counting\u{2026}"))
end

function Go:toggleDeadAt(p)
    local g = self.game
    if g.cell[p] == 0 then return false end
    local stones = Core.group(g, p)
    local nowDead = not g.dead[p]
    for _i, s in ipairs(stones) do g.dead[s] = nowDead or nil end
    self:refreshCount()
    self:save()
    self:refreshStatus()
    return true
end

function Go:accept()
    local g = self.game
    local agrees = Core.sameDead(self.opinion or {}, g.dead)
    if Core.acceptEndsTheGame(self:isComputerGame(), agrees) then
        self:finish()
    else
        -- It disagrees, so the board settles it.
        Core.resume(g)
        self.disagreed = true
        self:save()
        self:go("board")
        self:afterMove(true)
    end
end

function Go:playOn()
    Core.resume(self.game)
    self.disagreed = false
    self:save()
    self:go("board")
    self:afterMove(true)
end

function Go:finish()
    local g = self.game
    g.stage = "over"
    self:refreshCount()
    self.inProgress = false
    if not self.counted then
        self.counted = true
        local blackWon = self.blackHalves > self.whiteHalves
        local winner = blackWon and BLACK or WHITE
        -- two people sharing the device have no "you": the record counts Black's result
        self.lastWon = (not self:isComputerGame()) and blackWon or (winner == self.seat)
        if self.lastWon then self.wins = self.wins + 1 else self.losses = self.losses + 1 end
        self.lastMargin = math.abs(self.blackHalves - self.whiteHalves)
        self.lastCells = copyList(g.cell)
        self.lastSize = g.size
        self.hasHistory = true
    end
    self:save()
    self:go("result")
end

-- Settings -------------------------------------------------------------------------------------------

function Go:settingRows()
    local computer = self:isComputerGame()
    local handicapText = self.handicap > 0 and string.format(_("%d stones"), self.handicap) or _("None")
    local colourText = (not computer) and "--" or ((self.handicap > 0 or self.playAs == BLACK) and _("Black") or _("White"))
    return {
        { id = "opponent", label = _("Opponent"), value = computer and _("Computer") or _("2 players"), enabled = true },
        { id = "level", label = _("Level"), value = computer and LEVEL_NAMES[self.level] or "--", enabled = computer },
        { id = "handicap", label = _("Handicap"), value = computer and handicapText or "--", enabled = computer },
        { id = "colour", label = _("You play"), value = colourText, enabled = computer and self.handicap == 0 },
        { id = "board", label = _("Board"), value = string.format("%dx%d", self.boardSize, self.boardSize), enabled = true },
    }
end

function Go:changeSetting(id)
    if id == "opponent" then
        self.opponent = self:isComputerGame() and "human" or "computer"
    elseif id == "level" then
        if not self:isComputerGame() then return end
        self.level = Brain.nextLevel(self.level)
    elseif id == "handicap" then
        if not self:isComputerGame() then return end
        self.handicap = self.handicap >= Core.MAX_HANDICAP and 0 or (self.handicap == 0 and 2 or self.handicap + 1)
    elseif id == "colour" then
        if not self:isComputerGame() or self.handicap > 0 then return end
        self.playAs = 3 - self.playAs
    elseif id == "board" then
        self.boardSize = Core.nextBoardSize(self.boardSize)
    end
    -- Any of them drops a game in progress: most cannot be applied to a position under way.
    self.inProgress = false
    self.thinking = false
    self.game = Core.new(self.boardSize)
    self:save()
    self:refreshStatus()
    return true
end

-- Geometry -----------------------------------------------------------------------------------------------

function Go:boardLayout(w, h)
    local size = self.game.size
    local margin = Draw.S(8)
    local infoH = Draw.S(66)
    local side = math.floor(math.min(w - 2 * margin, h - infoH - margin))
    local pitch = side / (size - 1 + 1.5)
    local pad = pitch * 0.62
    local bx = math.floor((w - side) / 2)
    return {
        size = size, side = side, pitch = pitch, pad = pad, bx = bx, by = margin,
        gx = bx + pad, gy = margin + pad, infoY = margin + side + Draw.S(4),
    }
end

function Go:pointAtXY(lx, ly, w, h)
    local L = self:boardLayout(w, h)
    if lx < L.bx or lx > L.bx + L.side or ly < L.by or ly > L.by + L.side then return nil end
    local col = math.floor((lx - L.gx) / L.pitch + 0.5)
    local row = math.floor((ly - L.gy) / L.pitch + 0.5)
    col = math.max(0, math.min(L.size - 1, col))
    row = math.max(0, math.min(L.size - 1, row))
    return Core.pointAt(L.size, row, col)
end

local function stoneCentre(L, p)
    local row, col = Core.row(L.size, p), Core.col(L.size, p)
    return L.gx + col * L.pitch, L.gy + row * L.pitch
end

-- Drawing ---------------------------------------------------------------------------------------------------

local function stars(size)
    if size == 9 then return { { 2, 2 }, { 2, 6 }, { 6, 2 }, { 6, 6 }, { 4, 4 } } end
    if size == 13 then return { { 3, 3 }, { 3, 9 }, { 9, 3 }, { 9, 9 }, { 6, 6 } } end
    local out = {}
    for _i, r in ipairs({ 3, 9, 15 }) do
        for _j, c in ipairs({ 3, 9, 15 }) do out[#out + 1] = { r, c } end
    end
    return out
end

local function drawStone(bb, cx, cy, radius, colour)
    if colour == BLACK then
        Draw.disc(bb, cx, cy, radius, Draw.BLACK)
    else
        Draw.disc(bb, cx, cy, radius, Draw.BLACK)
        Draw.disc(bb, cx, cy, radius - math.max(3, math.floor(radius * 0.16)), Draw.WHITE)
    end
end

local function drawGrid(bb, x, y, L)
    local n = L.size
    local line = math.max(2, math.floor(L.pitch / 22))
    local span = (n - 1) * L.pitch
    for i = 0, n - 1 do
        local t = (i == 0 or i == n - 1) and line * 2 or line
        local gy = math.floor(y + L.gy + i * L.pitch)
        local gx = math.floor(x + L.gx + i * L.pitch)
        Draw.rect(bb, x + L.gx - line, gy - math.floor(t / 2), span + 2 * line, t, Draw.BLACK)
        Draw.rect(bb, gx - math.floor(t / 2), y + L.gy - line, t, span + 2 * line, Draw.BLACK)
    end
    local r = math.max(4, math.floor(L.pitch * 0.1))
    for _i, s in ipairs(stars(n)) do
        Draw.disc(bb, x + L.gx + s[2] * L.pitch, y + L.gy + s[1] * L.pitch, r, Draw.BLACK)
    end
end

-- A small ghost square for territory: solid for Black, outlined for White.
local function territoryMark(bb, cx, cy, half, owner)
    if owner == BLACK then
        Draw.rect(bb, cx - half, cy - half, half * 2, half * 2, Draw.BLACK)
    else
        Draw.rect(bb, cx - half, cy - half, half * 2, half * 2, Draw.BLACK)
        Draw.rect(bb, cx - half + 3, cy - half + 3, half * 2 - 6, half * 2 - 6, Draw.WHITE)
    end
end

function Go:paintBoardView(bb, x, y, w, h)
    local g = self.game
    local L = self:boardLayout(w, h)
    local view = self.view
    drawGrid(bb, x, y, L)
    local radius = math.floor(L.pitch * 0.47)
    local half = math.max(5, math.floor(L.pitch * 0.2))
    local owner = (view ~= "board") and (self.owner or Core.territory(g)) or nil
    for p = 1, g.points do
        local cx, cy = stoneCentre(L, p)
        cx, cy = x + cx, y + cy
        local c = g.cell[p]
        local dead = g.dead[p]
        if c ~= 0 and not (dead and view == "result") then
            drawStone(bb, cx, cy, radius, c)
            if dead then
                -- crossed out: the stone is being counted as the other colour's
                local ink = c == BLACK and Draw.WHITE or Draw.BLACK
                local d = math.floor(radius * 0.55)
                Draw.line(bb, cx - d, cy - d, cx + d, cy + d, math.max(3, math.floor(radius * 0.2)), ink)
                Draw.line(bb, cx - d, cy + d, cx + d, cy - d, math.max(3, math.floor(radius * 0.2)), ink)
            end
        elseif owner and owner[p] ~= 0 then
            territoryMark(bb, cx, cy, half, owner[p])
        end
    end
    if view == "board" then
        -- the point ko forbids
        if g.ko and g.ko > 0 and g.stage == "playing" then
            local cx, cy = stoneCentre(L, g.ko)
            Draw.frame(bb, x + cx - half, y + cy - half, half * 2, half * 2, 3, Draw.BLACK)
        end
        -- the last move
        local last = g.lastMove
        if last and last > 0 and g.cell[last] ~= 0 then
            local cx, cy = stoneCentre(L, last)
            local ink = g.cell[last] == BLACK and Draw.WHITE or Draw.BLACK
            Draw.disc(bb, x + cx, y + cy, math.max(4, math.floor(radius * 0.32)), ink)
        end
        -- the aimed point: a ghost stone with corner marks
        if self.aimed and self:humanTurn() then
            local cx, cy = stoneCentre(L, self.aimed)
            cx, cy = x + cx, y + cy
            local colour = g.toMove
            Draw.disc(bb, cx, cy, radius, Draw.BLACK)
            Draw.disc(bb, cx, cy, radius - 3, colour == BLACK and Draw.GRAY or Draw.LIGHT)
            local o = L.pitch * 0.5
            local arm = L.pitch * 0.34
            local t = math.max(4, math.floor(L.pitch * 0.08))
            for _i, sx in ipairs({ -1, 1 }) do
                for _j, sy in ipairs({ -1, 1 }) do
                    local x0, y0 = cx + sx * o, cy + sy * o
                    Draw.rect(bb, sx > 0 and x0 - arm or x0, y0 - math.floor(t / 2), arm, t, Draw.BLACK)
                    Draw.rect(bb, x0 - math.floor(t / 2), sy > 0 and y0 - arm or y0, t, arm, Draw.BLACK)
                end
            end
        end
    end
    self:paintInfo(bb, x, y, w, h, L)
end

local function seatIcon(bb, cx, cy, r, colour)
    drawStone(bb, cx, cy, r, colour)
end

function Go:paintInfo(bb, x, y, w, h, L)
    local g = self.game
    local top = y + L.infoY
    local lineH = Draw.S(30)
    local size = Draw.px2size(Draw.S(28))
    local iconR = Draw.S(9)
    if self.view == "board" then
        local lw = L.bx
        seatIcon(bb, x + lw + iconR, top + lineH / 2, iconR, BLACK)
        Draw.text(bb, string.format(_("%s, %d taken"), self:seatName(BLACK), g.captured[BLACK]), x + lw + iconR * 2 + Draw.S(6), top, { size = size, bold = true })
        local rx = x + L.bx + L.side
        Draw.text(bb, string.format(_("%s, %d taken"), self:seatName(WHITE), g.captured[WHITE]), rx - iconR * 2 - Draw.S(6), top, { size = size, bold = true, align = "right" })
        seatIcon(bb, rx - iconR, top + lineH / 2, iconR, WHITE)
        local extra = string.format(_("Move %d"), g.moveNumber) .. "    " .. string.format(_("Komi %s"), Core.halvesText(g.komiHalves))
        if g.handicap > 0 then extra = extra .. "    " .. string.format(_("Handicap %d"), g.handicap) end
        extra = extra .. "    " .. string.format("%dx%d", g.size, g.size)
        Draw.text(bb, extra, x + w / 2, top + lineH + Draw.S(2), { size = Draw.px2size(Draw.S(24)), align = "center" })
    else
        local bigger = Draw.px2size(Draw.S(30))
        local b, wh = self.blackHalves or 0, self.whiteHalves or 0
        local blackLine = string.format(_("Black  %s"), Core.halvesText(b))
        if g.handicap > 0 and self.view == "result" then blackLine = blackLine .. string.format(_("  (%d stones)"), g.handicap) end
        local whiteLine = string.format(_("White  %s  (komi %s)"), Core.halvesText(wh), Core.halvesText(g.komiHalves))
        seatIcon(bb, x + L.bx + iconR, top + lineH / 2, iconR, BLACK)
        Draw.text(bb, blackLine, x + L.bx + iconR * 2 + Draw.S(8), top, { size = bigger, bold = true })
        seatIcon(bb, x + L.bx + iconR, top + lineH * 1.5 + 4, iconR, WHITE)
        Draw.text(bb, whiteLine, x + L.bx + iconR * 2 + Draw.S(8), top + lineH + 4, { size = bigger, bold = true })
    end
end

-- Front door --------------------------------------------------------------------------------------------------

local function miniBoard(bb, x, y, side, size, cells)
    Draw.frame(bb, x, y, side, side, 3, Draw.BLACK)
    if not cells or not size then return end
    local pitch = side / (size + 0.0)
    local r = math.max(2, math.floor(pitch * 0.45))
    for i = 1, size do
        local lx = x + (i - 0.5) * pitch
        Draw.rect(bb, math.floor(lx), math.floor(y + 0.5 * pitch), 1, math.floor((size - 1) * pitch), Draw.GRAY)
        Draw.rect(bb, math.floor(x + 0.5 * pitch), math.floor(y + (i - 0.5) * pitch), math.floor((size - 1) * pitch), 1, Draw.GRAY)
    end
    for p = 1, size * size do
        local c = cells[p]
        if c == BLACK or c == WHITE then
            local row, col = Core.row(size, p), Core.col(size, p)
            drawStone(bb, x + (col + 0.5) * pitch, y + (row + 0.5) * pitch, r, c)
        end
    end
end

function Go:menuLayout(w, h)
    local rowH = Draw.S(60)
    local gap = Draw.S(10)
    local margin = Draw.S(16)
    local rows = {}
    local bottom = h - margin
    rows.settings = { x = margin, y = bottom - rowH, w = w - 2 * margin, h = rowH }
    local playY = rows.settings.y - gap - rowH
    local trashW = Draw.S(96)
    if self.inProgress then
        rows.play = { x = margin, y = playY, w = w - 2 * margin - trashW - gap, h = rowH }
        rows.discard = { x = w - margin - trashW, y = playY, w = trashW, h = rowH }
    else
        rows.play = { x = margin, y = playY, w = w - 2 * margin, h = rowH }
    end
    local avail = playY - gap - Draw.S(50)
    local side = math.floor(math.min(w * 0.82, avail - margin))
    rows.board = { x = math.floor((w - side) / 2), y = margin, w = side, h = side }
    rows.caption = { x = 0, y = margin + side + Draw.S(8), w = w }
    return rows
end

local function button(bb, r, text, opts)
    opts = opts or {}
    Draw.box(bb, r.x, r.y, r.w, r.h, { fill = Draw.WHITE, border = opts.thin and 2 or 4, r = Draw.S(6) })
    Draw.text(bb, text, r.x + r.w / 2, r.y + r.h / 2, {
        size = Draw.px2size(r.h * (opts.thin and 0.3 or 0.4)), bold = true, align = "center", valign = "middle",
    })
end

function Go:paintMenu(bb, x, y, w, h)
    local R = self:menuLayout(w, h)
    local b = R.board
    if self.inProgress then
        local g = self.game
        miniBoard(bb, x + b.x, y + b.y, b.w, g.size, g.cell)
        Draw.text(bb, string.format(_("In progress    %dx%d    move %d"), g.size, g.size, g.moveNumber), x + w / 2, y + R.caption.y,
            { size = Draw.px2size(Draw.S(24)), align = "center" })
    elseif self.hasHistory and self.lastCells then
        miniBoard(bb, x + b.x, y + b.y, b.w, self.lastSize, self.lastCells)
        Draw.text(bb, string.format(_("Last game: %s by %s"), self.lastWon and _("won") or _("lost"), Core.halvesText(self.lastMargin)),
            x + w / 2, y + R.caption.y, { size = Draw.px2size(Draw.S(24)), align = "center" })
    else
        miniBoard(bb, x + b.x, y + b.y, b.w, self.boardSize, {})
        Draw.text(bb, string.format(_("%dx%d board, nothing played yet"), self.boardSize, self.boardSize), x + w / 2, y + R.caption.y,
            { size = Draw.px2size(Draw.S(24)), align = "center" })
    end
    local function at(r) return { x = x + r.x, y = y + r.y, w = r.w, h = r.h } end
    button(bb, at(R.play), self.inProgress and _("Resume game") or _("Play"))
    if R.discard then button(bb, at(R.discard), _("Discard"), { thin = true }) end
    button(bb, at(R.settings), _("Settings"))
end

function Go:settingsLayout(w, h)
    local rowH = Draw.S(62)
    local gap = Draw.S(8)
    local top = Draw.S(14)
    local rows = {}
    for i = 1, #ROW_NAMES do
        rows[i] = { x = Draw.S(16), y = top + (i - 1) * (rowH + gap), w = w - Draw.S(32), h = rowH }
    end
    return rows, top + #ROW_NAMES * (rowH + gap) + Draw.S(6)
end

function Go:paintSettings(bb, x, y, w, h)
    local rows, below = self:settingsLayout(w, h)
    local data = self:settingRows()
    for i, row in ipairs(data) do
        local r = rows[i]
        Draw.box(bb, x + r.x, y + r.y, r.w, r.h, { fill = Draw.WHITE, border = 3, r = Draw.S(6) })
        Draw.text(bb, row.label, x + r.x + Draw.S(14), y + r.y + r.h / 2, { size = Draw.px2size(r.h * 0.4), bold = true, valign = "middle" })
        Draw.text(bb, row.value, x + r.x + r.w - Draw.S(14), y + r.y + r.h / 2, { size = Draw.px2size(r.h * 0.4), align = "right", valign = "middle" })
        if not row.enabled then Draw.dim(bb, x + r.x, y + r.y, r.w, r.h, 0.55) end
    end
    local note = self:isComputerGame() and LEVEL_NOTES[self.level] or _("Two people share this device. Black goes first.")
    local ph = Draw.para(bb, note, x + Draw.S(20), y + below, w - Draw.S(40), { size = Draw.px2size(Draw.S(24)) })
    Draw.para(bb, _("Tap a row to change it. Changing a setting ends a game in progress. The board size applies to the next game."),
        x + Draw.S(20), y + below + ph + Draw.S(14), w - Draw.S(40), { size = Draw.px2size(Draw.S(20)), color = Draw.DARK })
end

function Go:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == "menu" then return self:paintMenu(bb, x, y, w, h) end
    if self.view == "settings" then return self:paintSettings(bb, x, y, w, h) end
    return self:paintBoardView(bb, x, y, w, h)
end

-- Input -------------------------------------------------------------------------------------------------------

local function inside(r, x, y) return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

function Go:onBodyTap(lx, ly, w, h)
    local view = self.view
    if view == "menu" then
        local R = self:menuLayout(w, h)
        if R.discard and inside(R.discard, lx, ly) then
            self:discardGame()
            return true
        end
        if inside(R.play, lx, ly) then
            if self.inProgress and self.game.stage ~= "over" then self:resume() else self:startGame() end
            return false
        end
        if inside(R.settings, lx, ly) then
            self:go("settings")
            return false
        end
        return false
    end
    if view == "settings" then
        local rows = self:settingsLayout(w, h)
        local data = self:settingRows()
        for i, r in ipairs(rows) do
            if inside(r, lx, ly) then
                if data[i].enabled and self:changeSetting(data[i].id) then return true end
                return false
            end
        end
        return false
    end
    local p = self:pointAtXY(lx, ly, w, h)
    if not p then return false end
    if view == "board" then return self:tapPoint(p) end
    if view == "count" then return self:toggleDeadAt(p) end
    return false
end

function Go:onKeyNext()
    if self.view == "board" then return self:stepAim(1) end
end

function Go:onKeyPrev()
    if self.view == "board" then return self:stepAim(-1) end
end

function Go:getButtons()
    local view = self.view
    if view == "board" then
        return {
            { text = _("Menu"), callback = function() self:leaveBoard() end },
            { text = _("Pass"), callback = function() self:pass() end },
            { text = _("Undo"), callback = function() self:undo() end },
            { text = _("Place"), callback = function() self:placeAimed() end },
        }
    elseif view == "count" then
        return {
            { text = _("Accept"), callback = function() self:accept() end },
            { text = _("Play on"), callback = function() self:playOn() end },
        }
    elseif view == "result" then
        return {
            { text = _("Play again"), callback = function() self:startGame() end },
            { text = _("Done"), callback = function() self:go("menu") end },
        }
    elseif view == "settings" then
        return { { text = _("Back"), callback = function() self:go("menu") end } }
    end
    return nil
end

function Go:leaveBoard()
    self.thinking = false
    self:save()
    self:go("menu")
end

function Go:placeAimed()
    if self.view ~= "board" then return end
    if not self.aimed then
        self.status = _("Tap a point first")
        if self.title_bar then self:setStatus(self.status) end
        return
    end
    self:place(self.aimed)
end

function Go:askNewGame()
    local function start() self:startGame() end
    if self.inProgress and self.game.moveNumber > 0 then
        self:ask(_("Start a new game? The game in progress will be lost."), _("New game"), start)
    else
        start()
    end
end

function Go:getMenuItems()
    return {
        { text = _("New game"), callback = function() self:askNewGame() end },
        { text = _("Settings"), callback = function() self:go("settings") end },
        { text = _("Start screen"), callback = function() self:leaveBoard() end },
        { text = _("Reset win/loss record"), callback = function()
            self.wins, self.losses = 0, 0
            self:save()
            self:refreshStatus()
        end },
    }
end

function Go:onCloseWidget()
    self.thinking = false
    require("shelf/items/go/michi").forget()
    GameScreen.onCloseWidget(self)
end

return Go
