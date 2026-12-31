--[[--
Battleship screen. Port of CrossPlay's BattleshipActivity, minus link (two-device) play.

Placement: the fleet is dealt at random (Shuffle). Tap a ship to pick it up, tap a cell to put its bow
there (it runs right or down), tap the picked ship again (or press Turn) to rotate it. Ready starts.
Playing: tap a cell of their water to aim, tap it again (or the Fire button) to fire. Your own fleet is
the small grid under it, with the five enemy ships listed beside it (sunk ships go solid). Marks:
ring = miss, black square = hit, solid cell = sunk ship. Two players on one device (added for the
Verta, CrossPlay only has two-device play) swap the device with a cover screen between turns.
The game is saved after every shot.
]]

local Core = require("shelf/items/battleship/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local SHIP_NAMES = { _("Carrier"), _("Battleship"), _("Cruiser"), _("Submarine"), _("Destroyer") }
local SIZE, CELLS = Core.SIZE, Core.CELLS
local LETTERS = "ABCDEFGHIJ"

local Battleship = GameScreen:extend{
    item_id = "battleship",
    title = _("Battleship"),
    rules = _([[Two fleets hide on a ten by ten sea: a carrier (5 cells), battleship (4), cruiser (3), submarine (3) and destroyer (2). Take turns firing at a cell of the other sea. A hit does not give you another shot. Sink all five enemy ships to win.

SETTING UP
Your fleet is dealt at random. Tap Shuffle for a new layout, or arrange it yourself: tap a ship to pick it up, tap a cell to put its front end there (it runs to the right or down), and tap the picked ship again, or press Turn, to rotate it. Tap Ready when you like it.

FIRING
Tap a cell of the big grid to aim (corner marks show the aim). Tap the same cell again, or press Fire, to shoot. Columns are letters and rows are numbers, so a shot is named like C4.

MARKS
A ring is a miss. A black square is a hit. When every cell of a ship has been hit it turns solid black (sunk). On your own small grid, light gray shows your ships, black a hit on one, and a dot a shot that missed.

THE COMPUTER
It hunts on a chessboard pattern, and once it hits a ship it follows the line until the ship sinks.

TWO PLAYERS
Choose "Two players on this device" in New game. Each player arranges a fleet while the other looks away. A cover screen appears between turns: pass the device, and the next player taps to continue.

The game is saved when you leave. Wins and streak against the computer are kept.]]),
    rules_colour = {
        { _("A ring is a miss."), _("A blue ring is a miss.") },
        { _("A black square is a hit."), _("A red square is a hit.") },
        { _("it turns solid black (sunk)"), _("it turns solid dark red (sunk)") },
        { _("black a hit on one, and a dot"), _("red a hit on one, and a blue dot") },
    },
}

-- State ---------------------------------------------------------------------

local function newSeed()
    return math.floor(os.time() * 1000 + (os.clock() * 1e6) % 1000003) % 4294967296
end

local function packFleet(fleet)
    local out = {}
    for i = 1, 5 do out[i] = { fleet.ships[i].bow, fleet.ships[i].horizontal and 1 or 0 } end
    return out
end

local function unpackFleet(list)
    if type(list) ~= "table" or #list ~= 5 then return nil end
    local fleet = Core.newFleet()
    for i = 1, 5 do
        local s = list[i]
        if type(s) ~= "table" or type(s[1]) ~= "number" then return nil end
        fleet.ships[i] = { bow = s[1], horizontal = s[2] == 1 }
    end
    for i = 1, 5 do
        if not Core.canPlace(fleet, i, fleet.ships[i]) then return nil end
    end
    return fleet
end

local function packGame(g)
    local sides = {}
    for n = 0, 1 do
        local shots = {}
        for cell = 0, CELLS - 1 do if g.side[n].shots[cell] then shots[#shots + 1] = cell end end
        sides[n + 1] = { fleet = packFleet(g.side[n].fleet), shots = shots, placed = g.side[n].placed }
    end
    return { sides = sides, turn = g.turn, last_shot = g.last_shot }
end

local function unpackGame(data)
    if type(data) ~= "table" or type(data.sides) ~= "table" then return nil end
    local g = Core.new()
    for n = 0, 1 do
        local s = data.sides[n + 1]
        if type(s) ~= "table" or not s.placed then return nil end
        local fleet = unpackFleet(s.fleet)
        if not fleet then return nil end
        g.side[n].fleet = fleet
        g.side[n].placed = true
        for _i, cell in ipairs(s.shots or {}) do Core.markShot(g.side[n], cell) end
    end
    g.turn = data.turn == 1 and 1 or 0
    g.last_shot = data.last_shot
    return g
end

function Battleship:setup()
    local saved = Store.load(self.item_id) or {}
    self.rng = Core.newRng(newSeed())
    self.mode = saved.mode or "computer"            -- "computer" | "two"
    self.stats = saved.stats or { played = 0, won = 0, streak = 0 }
    self.game = Core.new()
    self.fleet = Core.newFleet()
    self.selected, self.aim, self.passing = nil, nil, false
    self.viewer = 0
    self.log1, self.log2, self.hint = "", "", ""
    local restored = unpackGame(saved.game)
    if restored and not Core.over(restored) then
        self.game = restored
        if self.mode == "two" then
            self.view = "cover"
            self.cover = { side = restored.turn, action = "fire" }
        else
            self.view = "play"
            self.viewer = 0
            self.log1 = _("Game resumed.")
            self:afterShot()
        end
    else
        self:beginPlacement(self.mode)
    end
    self:updateStatus()
end

function Battleship:save()
    local data = { mode = self.mode, stats = self.stats }
    if Core.bothPlaced(self.game) and not Core.over(self.game) then data.game = packGame(self.game) end
    Store.save(self.item_id, data)
end

function Battleship:opponent() return 1 - self.viewer end

function Battleship:playerName(side)
    if self.mode == "two" then return string.format(_("Player %d"), side + 1) end
    return side == 0 and _("You") or _("The computer")
end

function Battleship:myTurn()
    return Core.bothPlaced(self.game) and not Core.over(self.game) and self.game.turn == self.viewer
        and not self.passing and self.view == "play"
end

function Battleship:statsText()
    local s = self.stats
    return string.format(_("Played %d, won %d, streak %d"), s.played, s.won, s.streak)
end

function Battleship:updateStatus()
    local text
    local g = self.game
    if self.view == "cover" then
        text = _("Pass the device")
    elseif self.view == "place" then
        text = self.mode == "two" and string.format(_("%s: arrange your fleet"), self:playerName(self.placing)) or _("Arrange your fleet")
    elseif Core.over(g) then
        text = self:resultText()
        if self.mode == "computer" then text = text .. ".  " .. self:statsText() end
    elseif self.mode == "two" then
        text = string.format(_("%s to fire"), self:playerName(g.turn))
    elseif g.turn == 0 then
        text = self:statsText()
    else
        text = _("Computer is firing\u{2026}")
    end
    self.status = text
    if self.title_bar then self:setStatus(text) end
end

function Battleship:resultText()
    local w = Core.winner(self.game)
    if self.mode == "two" then return string.format(_("%s wins"), self:playerName(w)) end
    local shots = Core.shotsTaken(self.game.side[1 - w])
    if w == 0 then return string.format(_("You win in %d shots"), shots) end
    return string.format(_("The computer wins in %d shots"), shots)
end

-- Flow ----------------------------------------------------------------------

function Battleship:setView(view)
    local changed_footer = (self.view == "place") ~= (view == "place") or (self.view == "cover") ~= (view == "cover")
    self.view = view
    if self.title_bar and changed_footer then self:rebuild() end
end

function Battleship:beginPlacement(mode)
    self.mode = mode or self.mode
    self.game = Core.new()
    self.selected, self.aim, self.passing = nil, nil, false
    self.counted = false
    self.viewer = 0
    self.log1, self.log2 = "", ""
    self.placing = 0
    Core.randomFleet(self.fleet, self.rng)
    self.hint = _("Tap a ship to move it.")
    if self.mode == "two" then
        self.cover = { side = 0, action = "place" }
        self:setView("cover")
    else
        self:setView("place")
    end
end

function Battleship:newGame(mode)
    self:beginPlacement(mode)
    self:updateStatus()
    if self.title_bar then self:refresh("full") end
end

function Battleship:shuffle()
    Core.randomFleet(self.fleet, self.rng)
    self.selected = nil
    self.hint = _("Tap a ship to move it.")
end

function Battleship:selectShip(i)
    self.selected = i
    self.hint = _("Tap a cell to move it, or the ship again to turn it.")
end

function Battleship:rotateSelected()
    local i = self.selected
    if not i then return end
    local cur = self.fleet.ships[i]
    local cand = { bow = cur.bow, horizontal = not cur.horizontal }
    if Core.canPlace(self.fleet, i, cand) then
        self.fleet.ships[i] = cand
        return
    end
    -- At an edge: walk the bow back along the new axis rather than refusing.
    local length = Core.LENGTH[i]
    for back = 1, length - 1 do
        local row = Core.rowOf(cur.bow) - (cand.horizontal and 0 or back)
        local col = Core.colOf(cur.bow) - (cand.horizontal and back or 0)
        if row < 0 or col < 0 then break end
        local shifted = { bow = Core.cellOf(row, col), horizontal = cand.horizontal }
        if Core.canPlace(self.fleet, i, shifted) then
            self.fleet.ships[i] = shifted
            return
        end
    end
    self.hint = _("It will not turn there.")
end

function Battleship:moveSelected(cell)
    local i = self.selected
    if not i then return end
    local cand = { bow = cell, horizontal = self.fleet.ships[i].horizontal }
    if not Core.canPlace(self.fleet, i, cand) then
        self.hint = _("It will not fit there.")
        return
    end
    self.fleet.ships[i] = cand
    self.hint = _("Tap a cell, or the ship again to turn it.")
end

function Battleship:handlePlaceTap(cell)
    local ship = Core.shipAt(self.fleet, cell)
    if ship then
        if ship == self.selected then self:rotateSelected() else self:selectShip(ship) end
        return
    end
    if not self.selected then
        self.hint = _("Tap a ship to move it.")
        return
    end
    self:moveSelected(cell)
end

function Battleship:commitFleet()
    local side = self.placing
    if not Core.place(self.game, side, self.fleet) then
        self.hint = _("That fleet is not legal.")
        return
    end
    self.selected = nil
    if self.mode == "computer" then
        local theirs = Core.newFleet()
        Core.randomFleet(theirs, self.rng)
        Core.place(self.game, 1, theirs)
        self.viewer = 0
        self.aim = nil
        self.log1, self.log2 = _("Your move."), ""
        self:setView("play")
        self:afterShot()
    elseif Core.bothPlaced(self.game) then
        self.cover = { side = self.game.turn, action = "fire" }
        self:setView("cover")
    else
        self.placing = self.game.turn
        Core.randomFleet(self.fleet, self.rng)
        self.hint = _("Tap a ship to move it.")
        self.cover = { side = self.placing, action = "place" }
        self:setView("cover")
    end
    self:updateStatus()
    self:save()
    if self.title_bar then self:refresh("full") end
end

function Battleship:acceptCover()
    local c = self.cover
    if not c then return end
    self.viewer = c.side
    self.aim, self.passing = nil, false
    if c.action == "place" then
        self.placing = c.side
        self:setView("place")
    else
        self.log1 = ""
        self.log2 = self:lastShotAtMe()
        self:setView("play")
    end
    self:updateStatus()
    if self.title_bar then self:refresh("full") end
end

--- What the other player just did to the viewer's fleet (shown when a player takes over).
function Battleship:lastShotAtMe()
    local g = self.game
    if g.last_shot == nil then return string.format(_("%s fires first."), self:playerName(g.turn)) end
    -- The turn has passed, so the last shot was fired at the side whose turn it is now.
    return self:describeShot(1 - g.turn, g.turn)
end

--- "Player 1 hit you at C4" style text for the last shot, fired by `shooter` at `target`.
function Battleship:describeShot(shooter, target)
    local g = self.game
    local where = Core.cellName(g.last_shot)
    local sank = Core.lastShotSank(g)
    local hit = Core.lastShotHit(g)
    if shooter == self.viewer then
        if sank then return string.format(_("You sank their %s!"), SHIP_NAMES[sank]) end
        return string.format(hit and _("%s: Hit") or _("%s: Miss"), where)
    end
    local name = self:playerName(shooter)
    if sank then return string.format(_("%s sank your %s!"), name, SHIP_NAMES[sank]) end
    return string.format(hit and _("%s hit you at %s") or _("%s missed at %s"), name, where)
end

-- Called after any shot or when play starts: settles who moves next.
function Battleship:afterShot()
    local g = self.game
    if Core.over(g) then
        self:finishGame()
        return
    end
    if self.mode == "computer" and g.turn == 1 then
        self:later(0.7, function() self:computerShot() end)
    end
    self:updateStatus()
end

function Battleship:finishGame()
    if self.mode == "computer" and not self.counted then
        self.counted = true
        local s = self.stats
        s.played = s.played + 1
        if Core.winner(self.game) == 0 then
            s.won = s.won + 1
            s.streak = s.streak + 1
        else
            s.streak = 0
        end
    end
    self.aim = nil
    self:updateStatus()
    self:save()
end

function Battleship:computerShot()
    local g = self.game
    if self.mode ~= "computer" or g.turn ~= 1 or Core.over(g) then return end
    local cell = Core.chooseShot(g.side[0], self.rng)
    if not cell or not Core.fire(g, cell) then return end
    self.log2 = self:describeShot(1, 0)
    self:afterShot()
    self:save()
    self:refreshBody()
end

function Battleship:fireAtAim()
    if not self:myTurn() or not self.aim then return false end
    local g = self.game
    local cell = self.aim
    if not Core.fire(g, cell) then return false end
    self.aim = nil
    self.log1 = self:describeShot(self.viewer, self:opponent())
    if self.mode == "computer" then
        self.log2 = ""
    else
        self.log2 = ""
        self.passing = not Core.over(g)
    end
    self:afterShot()
    self:save()
    return true
end

function Battleship:passDevice()
    self.cover = { side = self.game.turn, action = "fire" }
    self:setView("cover")
    self:updateStatus()
    self:refresh("full")
end

-- Geometry ---------------------------------------------------------------------

function Battleship:layout(w, h)
    local L = {}
    local m = Draw.S(8)
    local frame = Draw.S(3)
    local line_h = Draw.S(17)
    local label_w = Draw.S(14)
    local label_h = Draw.S(13)
    L.m, L.frame, L.line_h, L.label_w, L.label_h = m, frame, line_h, label_w, label_h
    if self.view == "place" then
        local row_h = Draw.S(19)
        L.roster_row = row_h
        local avail_h = h - 2 * m - line_h - label_h - 2 * frame - 5 * row_h - m
        local cell = math.floor(math.min((w - 2 * m - label_w - 2 * frame) / SIZE, avail_h / SIZE))
        L.cell = cell
        local gw = cell * SIZE
        L.gx = math.floor((w - gw + label_w) / 2)
        L.gy = m + line_h + label_h + frame
        L.hint_y = m
        L.roster_y = L.gy + gw + frame + m
        L.roster_x = L.gx - label_w
        L.roster_w = gw + label_w
        return L
    end
    local capsule = Draw.S(32)
    local fleet_cell = Draw.S(16)
    local gap = Draw.S(6)
    L.capsule, L.fleet_cell, L.gap = capsule, fleet_cell, gap
    local fixed = 2 * m + 2 * line_h + label_h + 2 * frame + gap + fleet_cell * SIZE + gap + capsule + gap
    local cell = math.floor(math.min((w - 2 * m - label_w - 2 * frame) / SIZE, (h - fixed) / SIZE))
    L.cell = cell
    local gw = cell * SIZE
    L.gx = math.floor((w - gw + label_w) / 2)
    L.log_y = m
    L.gy = m + 2 * line_h + label_h + frame
    L.fleet_x = L.gx - label_w + frame
    L.fleet_y = L.gy + gw + frame + gap
    L.capsule_y = L.fleet_y + fleet_cell * SIZE + gap
    L.capsule_x, L.capsule_w = m, w - 2 * m
    L.roster_x = L.fleet_x + fleet_cell * SIZE + Draw.S(10)
    L.roster_w = (L.gx + gw) - L.roster_x
    return L
end

local function cellAt(L, lx, ly)
    local cx, cy = lx - L.gx, ly - L.gy
    if cx < 0 or cy < 0 then return nil end
    local col, row = math.floor(cx / L.cell), math.floor(cy / L.cell)
    if col < 0 or col >= SIZE or row < 0 or row >= SIZE then return nil end
    return Core.cellOf(row, col)
end

-- Drawing ------------------------------------------------------------------------

local function cornerMarks(bb, x, y, s, len, t)
    Draw.rect(bb, x, y, len, t); Draw.rect(bb, x, y, t, len)
    Draw.rect(bb, x + s - len, y, len, t); Draw.rect(bb, x + s - t, y, t, len)
    Draw.rect(bb, x, y + s - t, len, t); Draw.rect(bb, x, y + s - len, t, len)
    Draw.rect(bb, x + s - len, y + s - t, len, t); Draw.rect(bb, x + s - t, y + s - len, t, len)
end

local function lattice(bb, x, y, cell, hair)
    local side = cell * SIZE
    for i = 1, SIZE - 1 do
        Draw.rect(bb, x + i * cell, y, hair, side, Draw.GRAY)
        Draw.rect(bb, x, y + i * cell, side, hair, Draw.GRAY)
    end
end

local function axisLabels(bb, x, y, L)
    local size = Draw.px2size(L.label_h * 0.8)
    for i = 0, SIZE - 1 do
        Draw.text(bb, LETTERS:sub(i + 1, i + 1), x + L.gx + (i + 0.5) * L.cell, y + L.gy - L.frame - 1,
            { size = size, align = "center", valign = "bottom", bold = true })
        Draw.text(bb, tostring(i + 1), x + L.gx - L.frame - Draw.S(3), y + L.gy + (i + 0.5) * L.cell,
            { size = size, align = "right", valign = "middle", bold = true })
    end
end

local function capsuleButton(bb, x, y, w, h, text, active)
    if active then
        Draw.box(bb, x, y, w, h, { fill = Draw.BLACK, r = math.floor(h / 2) })
        Draw.text(bb, text, x + w / 2, y + h / 2, { size = Draw.px2size(h * 0.55), bold = true, align = "center", valign = "middle", color = Draw.WHITE })
    else
        Draw.box(bb, x, y, w, h, { fill = Draw.WHITE, border = Draw.S(2), r = math.floor(h / 2) })
        Draw.text(bb, text, x + w / 2, y + h / 2, { size = Draw.px2size(h * 0.55), bold = true, align = "center", valign = "middle" })
    end
end

function Battleship:paintPlace(bb, x, y, w, h)
    local L = self:layout(w, h)
    local cell = L.cell
    local gx, gy = x + L.gx, y + L.gy
    Draw.para(bb, self.hint, x + L.m, y + L.hint_y, w - 2 * L.m, { size = Draw.px2size(L.line_h * 0.8), bold = true })
    axisLabels(bb, x, y, L)
    Draw.frame(bb, gx - L.frame, gy - L.frame, cell * SIZE + 2 * L.frame, cell * SIZE + 2 * L.frame, L.frame, Draw.BLACK)
    lattice(bb, gx, gy, cell, 1)
    for i = 1, 5 do
        local ship = self.fleet.ships[i]
        local length = Core.LENGTH[i]
        local bx, by = gx + Core.colOf(ship.bow) * cell, gy + Core.rowOf(ship.bow) * cell
        local hw, hh = ship.horizontal and cell * length or cell, ship.horizontal and cell or cell * length
        local chosen = i == self.selected
        Draw.box(bb, bx + 3, by + 3, hw - 6, hh - 6, { fill = Draw.LIGHT, border = chosen and math.max(5, math.floor(cell * 0.08)) or 2, r = math.floor(cell * 0.2) })
        -- Bow marker: a dot at the front end, so the turn button and tap-to-move make sense.
        Draw.disc(bb, bx + cell / 2, by + cell / 2, math.floor(cell * 0.12), Draw.BLACK)
    end
    -- Roster: the five ships by name and length, the picked one inverted.
    local rh = L.roster_row
    for i = 1, 5 do
        local ry = y + L.roster_y + (i - 1) * rh
        local chosen = i == self.selected
        local ink = chosen and Draw.WHITE or Draw.BLACK
        if chosen then Draw.rect(bb, x + L.roster_x, ry, L.roster_w, rh - 2, Draw.BLACK)
        else Draw.frame(bb, x + L.roster_x, ry, L.roster_w, rh - 2, 1, Draw.GRAY) end
        Draw.text(bb, SHIP_NAMES[i], x + L.roster_x + Draw.S(6), ry + (rh - 2) / 2, { size = Draw.px2size(rh * 0.6), bold = true, valign = "middle", color = ink })
        Draw.text(bb, string.format(_("%d cells"), Core.LENGTH[i]), x + L.roster_x + L.roster_w - Draw.S(6), ry + (rh - 2) / 2,
            { size = Draw.px2size(rh * 0.55), valign = "middle", align = "right", color = ink })
    end
end

function Battleship:paintCover(bb, x, y, w, h)
    local c = self.cover or { side = 0, action = "fire" }
    local m = Draw.S(14)
    Draw.box(bb, x + m, y + m, w - 2 * m, h - 2 * m, { fill = Draw.WHITE, border = Draw.S(4), r = Draw.S(10) })
    local cx = x + w / 2
    Draw.text(bb, _("PASS THE DEVICE"), cx, y + h * 0.22, { size = Draw.px2size(h * 0.05), bold = true, align = "center", valign = "middle" })
    Draw.text(bb, self:playerName(c.side), cx, y + h * 0.36, { size = Draw.px2size(h * 0.09), bold = true, align = "center", valign = "middle" })
    local msg
    if c.action == "place" then
        msg = string.format(_("%s, arrange your fleet. The other player should look away."), self:playerName(c.side))
    else
        msg = string.format(_("%s, it is your turn to fire. The other player should look away."), self:playerName(c.side))
    end
    Draw.para(bb, msg, x + m * 3, y + h * 0.47, w - m * 6, { size = Draw.px2size(h * 0.03), align = "center" })
    Draw.box(bb, x + w * 0.2, y + h * 0.7, w * 0.6, Draw.S(36), { fill = Draw.BLACK, r = Draw.S(18) })
    Draw.text(bb, _("TAP WHEN READY"), cx, y + h * 0.7 + Draw.S(18), { size = Draw.px2size(Draw.S(20)), bold = true, align = "center", valign = "middle", color = Draw.WHITE })
end

function Battleship:paintTarget(bb, x, y, L)
    local g = self.game
    local theirs = g.side[self:opponent()]
    local cell = L.cell
    local gx, gy = x + L.gx, y + L.gy
    local over = Core.over(g)
    axisLabels(bb, x, y, L)
    Draw.frame(bb, gx - L.frame, gy - L.frame, cell * SIZE + 2 * L.frame, cell * SIZE + 2 * L.frame, L.frame, Draw.BLACK)
    lattice(bb, gx, gy, cell, 1)
    for c = 0, CELLS - 1 do
        local cx, cy = gx + Core.colOf(c) * cell, gy + Core.rowOf(c) * cell
        local ship = Core.shipAt(theirs.fleet, c)
        if not Core.shotAt(theirs, c) then
            -- Their fleet is only consulted once the game is over, when there is nothing left to keep secret.
            if over and ship then Draw.rect(bb, cx + 3, cy + 3, cell - 6, cell - 6, Draw.LIGHT) end
        elseif not ship then
            Draw.circle(bb, cx + cell / 2, cy + cell / 2, math.floor(cell * 0.2), math.max(3, math.floor(cell * 0.06)), Draw.ink("blue", Draw.BLACK, 0x60))
        elseif Core.sunk(theirs, ship) then
            Draw.rect(bb, cx, cy, cell, cell, Draw.ink("red", Draw.BLACK, 0x48))
        else
            local peg = math.floor(cell * 0.5)
            Draw.box(bb, cx + (cell - peg) / 2, cy + (cell - peg) / 2, peg, peg, { fill = Draw.ink("red", Draw.BLACK, 0x60), r = 4 })
        end
    end
    if self.aim and self:myTurn() then
        local cx, cy = gx + Core.colOf(self.aim) * cell, gy + Core.rowOf(self.aim) * cell
        cornerMarks(bb, cx + 2, cy + 2, cell - 4, math.max(10, math.floor(cell * 0.3)), math.max(4, math.floor(cell * 0.07)))
    end
end

function Battleship:paintFleet(bb, x, y, L)
    local g = self.game
    local mine = g.side[self.viewer]
    local c = L.fleet_cell
    local fx, fy = x + L.fleet_x, y + L.fleet_y
    for cell = 0, CELLS - 1 do
        local cx, cy = fx + Core.colOf(cell) * c, fy + Core.rowOf(cell) * c
        local ship = Core.shipAt(mine.fleet, cell)
        if ship then Draw.rect(bb, cx, cy, c, c, Draw.LIGHT) end
        if Core.shotAt(mine, cell) then
            if ship then
                Draw.rect(bb, cx + 1, cy + 1, c - 2, c - 2, Draw.ink("red", Draw.BLACK, 0x60))
            else
                local d = math.max(4, math.floor(c * 0.18))
                Draw.disc(bb, cx + c / 2, cy + c / 2, d, Draw.ink("blue", Draw.BLACK, 0x60))
            end
        end
    end
    lattice(bb, fx, fy, c, 1)
    Draw.frame(bb, fx - 1, fy - 1, c * SIZE + 2, c * SIZE + 2, 2, Draw.BLACK)
    -- Their fleet: five names, solid once sunk.
    local theirs = g.side[self:opponent()]
    local rows = 6
    local rh = math.floor(c * SIZE / rows)
    local rx, rw = x + L.roster_x, L.roster_w
    Draw.text(bb, self.mode == "two" and _("THEIR FLEET") or _("ENEMY FLEET"), rx, fy + rh / 2, { size = Draw.px2size(rh * 0.6), bold = true, valign = "middle" })
    for i = 1, 5 do
        local ry = fy + i * rh
        local down = Core.sunk(theirs, i)
        if down then Draw.rect(bb, rx, ry, rw, rh - 2, Draw.BLACK)
        else Draw.frame(bb, rx, ry, rw, rh - 2, 1, Draw.GRAY) end
        Draw.text(bb, SHIP_NAMES[i], rx + Draw.S(5), ry + (rh - 2) / 2, { size = Draw.px2size(rh * 0.6), bold = down, valign = "middle", color = down and Draw.WHITE or Draw.BLACK })
        Draw.text(bb, tostring(Core.LENGTH[i]), rx + rw - Draw.S(5), ry + (rh - 2) / 2, { size = Draw.px2size(rh * 0.6), align = "right", valign = "middle", color = down and Draw.WHITE or Draw.BLACK })
    end
end

function Battleship:capsuleInfo()
    local g = self.game
    if Core.over(g) then return _("PLAY AGAIN"), true end
    if self.passing then return _("PASS THE DEVICE"), true end
    if not self:myTurn() then
        return self.mode == "computer" and _("INCOMING") or _("WAIT"), false
    end
    if not self.aim then return _("TAP A TARGET"), false end
    return string.format(_("FIRE AT %s"), Core.cellName(self.aim)), true
end

function Battleship:paintPlay(bb, x, y, w, h)
    local L = self:layout(w, h)
    local size = Draw.px2size(L.line_h * 0.8)
    local line1, line2 = self.log1, self.log2
    if line1 == "" then line1, line2 = line2, "" end
    Draw.text(bb, line1, x + L.m, y + L.log_y, { size = size, bold = true, maxw = w - 2 * L.m })
    Draw.text(bb, line2, x + L.m, y + L.log_y + L.line_h, { size = size, maxw = w - 2 * L.m })
    self:paintTarget(bb, x, y, L)
    self:paintFleet(bb, x, y, L)
    local text, active = self:capsuleInfo()
    capsuleButton(bb, x + L.capsule_x, y + L.capsule_y, L.capsule_w, L.capsule, text, active)
end

function Battleship:paintBody(bb, x, y, w, h)
    if self.view == "cover" then return self:paintCover(bb, x, y, w, h) end
    if self.view == "place" then return self:paintPlace(bb, x, y, w, h) end
    return self:paintPlay(bb, x, y, w, h)
end

-- Input ----------------------------------------------------------------------------

function Battleship:handleTargetTap(cell)
    local g = self.game
    if not self:myTurn() then return false end
    if Core.shotAt(g.side[self:opponent()], cell) then
        self.log1 = _("Already fired there.")
        return true
    end
    if cell == self.aim then return self:fireAtAim() end
    self.aim = cell
    return true
end

function Battleship:onBodyTap(lx, ly, w, h)
    if self.view == "cover" then
        self:acceptCover()
        return false
    end
    local L = self:layout(w, h)
    if self.view == "place" then
        local cell = cellAt(L, lx, ly)
        if cell then self:handlePlaceTap(cell) return true end
        if lx >= L.roster_x and lx < L.roster_x + L.roster_w and ly >= L.roster_y then
            local row = math.floor((ly - L.roster_y) / L.roster_row) + 1
            if row >= 1 and row <= 5 then self:selectShip(row) return true end
        end
        return false
    end
    -- Playing: the capsule is a button when it says something to press.
    if ly >= L.capsule_y and ly < L.capsule_y + L.capsule and lx >= L.capsule_x and lx < L.capsule_x + L.capsule_w then
        return self:capsuleTap()
    end
    local cell = cellAt(L, lx, ly)
    if cell then return self:handleTargetTap(cell) end
    return false
end

function Battleship:capsuleTap()
    if Core.over(self.game) then
        self:newGame(self.mode)
        return false
    end
    if self.passing then
        self:passDevice()
        return false
    end
    if self:myTurn() and self.aim then return self:fireAtAim() end
    return false
end

-- Page buttons: move the aim to the next or previous cell not yet fired at (or cycle the picked ship).
function Battleship:stepAim(delta)
    if self.view == "place" then
        local i = self.selected or (delta > 0 and 0 or 6)
        i = i + delta
        if i < 1 then i = 5 elseif i > 5 then i = 1 end
        self:selectShip(i)
        return true
    end
    if not self:myTurn() then return false end
    local theirs = self.game.side[self:opponent()]
    local at = self.aim or (delta > 0 and -1 or CELLS)
    for _n = 1, CELLS do
        at = (at + delta) % CELLS
        if not Core.shotAt(theirs, at) then
            self.aim = at
            return true
        end
    end
    return false
end

function Battleship:onKeyNext() return self:stepAim(1) end
function Battleship:onKeyPrev() return self:stepAim(-1) end

function Battleship:getButtons()
    if self.view == "cover" then return nil end
    if self.view == "place" then
        return {
            { text = _("Shuffle"), callback = function() self:shuffle(); self:refreshBody() end },
            { text = _("Turn"), callback = function() self:rotateSelected(); self:refreshBody() end },
            { text = _("Ready"), callback = function() self:commitFleet() end },
        }
    end
    return {
        { text = _("New game"), callback = function() self:askNewGame() end },
        { text = _("Fire"), callback = function() if self:fireAtAim() then self:refreshBody() end end },
    }
end

function Battleship:askNewGame()
    self:choose(_("New game"), {
        { text = _("Against the computer"), callback = function() self:newGame("computer") end },
        { text = _("Two players on this device"), callback = function() self:newGame("two") end },
    })
end

function Battleship:getMenuItems()
    return {
        { text = _("New game against the computer"), callback = function() self:newGame("computer") end },
        { text = _("New game, two players"), callback = function() self:newGame("two") end },
        { text = _("Reset record"), callback = function()
            self.stats = { played = 0, won = 0, streak = 0 }
            self:updateStatus()
        end },
    }
end

return Battleship
