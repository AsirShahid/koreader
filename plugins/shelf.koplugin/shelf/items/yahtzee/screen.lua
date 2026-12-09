--[[--
Yahtzee screen. Port of CrossPlay's YahtzeeActivity and YahtzeeScreens, minus link (two-device) play.

Modes: against the computer (you are the left card) or two players on one device. Tap dice to keep
them, tap the big bar to roll, tap a box to pick it (it shows what it would score) and tap it again,
or the bar, to write the score in. Page buttons: Back moves a frame over the bar, the dice and the
open boxes, Forward does what the frame is on.
]]

local Brain = require("shelf/items/yahtzee/brain")
local Core = require("shelf/items/yahtzee/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local Yahtzee = GameScreen:extend{
    item_id = "yahtzee",
    title = _("Yahtzee"),
    rules = _([[Roll five dice. Tap the dice you want to keep, then roll again. You get up to three rolls a turn.

Then put the hand in one box on your card. Every box is used exactly once, so each player takes 13 turns. A box you cannot make can be taken for a zero.

To score a box, tap it (it shows what the dice would score there) and tap it again, or tap the bar.

Top half: Ones to Sixes score the dice of that number. Reach 63 or more in the top half and you get 35 more. 62 earns nothing.

Bottom half: Three of a kind and Four of a kind score all five dice. Full house is 25, small straight (four in a row) 30, large straight (five in a row) 40, Yahtzee (five of a kind) 50. Chance scores all five dice.

A second Yahtzee scores 100 more if your Yahtzee box holds 50. You must then use the matching top box if it is free. Otherwise you must use a bottom box, where full house and the straights pay in full. Only when the whole bottom half is full may you put a zero in a top box.

The game ends when both cards are full. Highest total wins.]]),
}

local STEP_SECS = 0.7

function Yahtzee:setup()
    local saved = Store.load(self.item_id) or {}
    self.record = saved.record or { played = 0, won = 0, best = 0, yahtzees = 0, face = 0 }
    self.mode = saved.mode or "computer"            -- "computer" | "two"
    self.counted = saved.counted or false
    self.game = nil
    if saved.game and Core.plausible(saved.game) then self.game = saved.game end
    if not self.game then
        self.game = Core.new(os.time() % 2147483647 + 1)
        self.counted = false
    end
    self.selected = nil      -- box picked, waiting for its second tap
    self.cursor = nil        -- page-button cursor: { kind = "capsule"|"die"|"row", index = n }
    self.view = Core.over(self.game) and "result" or "card"
    self.cpu_busy = false
    self:afterChange()
end

function Yahtzee:save()
    Store.save(self.item_id, {
        game = self.game, mode = self.mode, record = self.record, counted = self.counted,
    })
end

-- Turn logic ----------------------------------------------------------------

function Yahtzee:computerTurn()
    return self.mode == "computer" and not Core.over(self.game) and self.game.turn == 2
end

function Yahtzee:humanTurn()
    return not Core.over(self.game) and not self:computerTurn()
end

function Yahtzee:name(seat)
    if self.mode == "computer" then return seat == 1 and _("You") or _("Computer") end
    return seat == 1 and _("Player 1") or _("Player 2")
end

function Yahtzee:recordResult()
    if self.counted then return end
    self.counted = true
    if self.mode ~= "computer" then return end
    local r = self.record
    local mine, theirs = Core.total(self.game.card[1]), Core.total(self.game.card[2])
    r.played = r.played + 1
    if mine > theirs then r.won = r.won + 1 end
    if mine > r.best then r.best = mine end
    if self.game.card[1].box[Core.YAHTZEE] == 50 then r.yahtzees = r.yahtzees + 1 end
    r.yahtzees = r.yahtzees + self.game.card[1].bonuses
end

function Yahtzee:resultText()
    local a, b = Core.total(self.game.card[1]), Core.total(self.game.card[2])
    if a == b then return _("A tie") end
    if self.mode == "computer" then return a > b and _("You win!") or _("The computer wins.") end
    return a > b and _("Player 1 wins!") or _("Player 2 wins!")
end

function Yahtzee:statusText()
    local g = self.game
    if Core.over(g) then
        return self:resultText() .. string.format("  %d - %d", Core.total(g.card[1]), Core.total(g.card[2]))
    end
    if self:computerTurn() then return _("Computer is playing\u{2026}") end
    local who = self.mode == "two" and (g.turn == 1 and _("Player 1: ") or _("Player 2: ")) or ""
    if Core.jokerForcing(g, g.turn) then return who .. _("Yahtzee! Bonus 100. One box only.") end
    local stage = Core.stage(g)
    if stage == "fresh" then return who .. _("Roll to start your turn") end
    if stage == "spent" then return who .. _("Pick a box for this hand") end
    return who .. _("Keep dice and roll, or pick a box")
end

-- Status and the computer's moves after any change.
function Yahtzee:afterChange()
    local g = self.game
    if Core.over(g) then
        self:recordResult()
    end
    local text = self:statusText()
    if self.title_bar and text ~= self.status then self:setStatus(text) else self.status = text end
    if self:computerTurn() and not self.cpu_busy then
        self.cpu_busy = true
        self:later(self.step_secs or STEP_SECS, function() self:computerStep() end)
    end
end

-- One visible step at a time: roll, show the kept dice, roll again, take a box.
function Yahtzee:computerStep()
    self.cpu_busy = false
    if not self:computerTurn() then return end
    local g = self.game
    local card = g.card[g.turn]
    if g.rolls_used == 0 then
        Core.roll(g)
    elseif Core.canRoll(g) then
        local hold, mask = Brain.chooseHold(card, g.die)
        if mask == 31 then
            self:computerTake()
            return
        end
        if not self.cpu_rolled_held then
            -- First show what it keeps, then roll the rest on the next step.
            g.held = hold
            self.cpu_rolled_held = true
            self:refreshBody()
            self.cpu_busy = true
            self:later(self.step_secs or STEP_SECS, function() self:computerStep() end)
            return
        end
        self.cpu_rolled_held = false
        Core.roll(g)
    else
        self:computerTake()
        return
    end
    self:refreshBody()
    self.cpu_busy = true
    self:later(self.step_secs or STEP_SECS, function() self:computerStep() end)
end

function Yahtzee:computerTake()
    local g = self.game
    local box = Brain.chooseBox(g.card[g.turn], g.die)
    self.cpu_rolled_held = false
    if box then
        Core.take(g, box)
    end
    self.selected = nil
    self:afterChange()
    if Core.over(g) then self.view = "result" end
    self:refreshBody()
end

-- Human actions --------------------------------------------------------------

function Yahtzee:doRoll()
    if not self:humanTurn() then return false end
    if not Core.roll(self.game) then return false end
    self.selected = nil
    self.cursor = nil
    self:afterChange()
    return true
end

function Yahtzee:doHold(index)
    if not self:humanTurn() then return false end
    return Core.toggleHold(self.game, index)
end

--- Writes the selected box. Returns true when something was scored.
function Yahtzee:commit(cat)
    if not self:humanTurn() then return false end
    local g = self.game
    local five = Core.isYahtzee(g.die)
    local seat = g.turn
    local was = g.card[seat].bonuses
    if not Core.take(g, cat) then return false end
    if five and seat == 1 and self.mode == "computer" then self.record.face = g.die[1] end
    self.selected = nil
    self.cursor = nil
    if Core.over(g) then self.view = "result" end
    self:afterChange()
    return true
end

function Yahtzee:pickBox(cat)
    if not self:humanTurn() then return false end
    local g = self.game
    if not Core.takeable(g, g.turn)[cat] then return false end
    if self.selected == cat then return self:commit(cat) end
    self.selected = cat
    return true
end

function Yahtzee:newGame(mode)
    if mode then self.mode = mode end
    self.game = Core.new(os.time() % 2147483647 + 1 + math.floor(os.clock() * 1000) % 1000)
    self.counted = false
    self.selected = nil
    self.cursor = nil
    self.view = "card"
    self.cpu_rolled_held = false
    self:afterChange()
    self:refresh("full")
end

-- Geometry -----------------------------------------------------------------

function Yahtzee:layout(w, h)
    local L = { w = w, h = h }
    local pad = math.floor(w * 0.02)
    L.pad = pad
    local ds = math.min(math.floor((w - 2 * pad) / 5 - w * 0.03), math.floor(h * 0.125))
    L.ds = ds
    L.dgap = math.floor((w - 2 * pad - 5 * ds) / 4)
    L.dice_y = pad
    L.dice_h = ds + math.floor(ds * 0.26)       -- room for the HELD label
    L.cap_h = math.floor(h * 0.07)
    L.cap_y = L.dice_y + L.dice_h + pad
    L.cap_x = pad
    L.cap_w = w - 2 * pad
    L.table_y = L.cap_y + L.cap_h + pad
    L.row_h = math.min(66, math.floor((h - L.table_y - pad) / 16))
    L.col_w = math.floor(w * 0.2)
    L.col2_x = w - pad - L.col_w
    L.col1_x = L.col2_x - L.col_w - math.floor(w * 0.02)
    return L
end

-- Rows of the card, top to bottom: header, 6 upper boxes, bonus, 7 lower boxes, total.
function Yahtzee:rowY(L, slot) return L.table_y + slot * L.row_h end

local function slotOf(cat) return cat <= 6 and cat or cat + 1 end   -- slot 0 header, 7 = bonus line, 15 = total

function Yahtzee:dieRect(L, i)
    return L.pad + (i - 1) * (L.ds + L.dgap), L.dice_y, L.ds, L.ds
end

function Yahtzee:hit(lx, ly, w, h)
    local L = self:layout(w, h)
    if ly >= L.dice_y and ly < L.dice_y + L.dice_h then
        for i = 1, 5 do
            local dx = self:dieRect(L, i)
            if lx >= dx - L.dgap / 2 and lx < dx + L.ds + L.dgap / 2 then return "die", i end
        end
    end
    if ly >= L.cap_y and ly < L.cap_y + L.cap_h and lx >= L.cap_x and lx < L.cap_x + L.cap_w then return "capsule" end
    for cat = 1, 13 do
        local ry = self:rowY(L, slotOf(cat))
        if ly >= ry and ly < ry + L.row_h then return "row", cat end
    end
    return nil
end

-- Drawing --------------------------------------------------------------------

function Yahtzee:capsuleLabel()
    local g = self.game
    if self.selected then
        local seat = g.turn
        return string.format(_("Score %d in %s"), Core.scoreFor(g.card[seat], g.die, self.selected), _(Core.NAMES[self.selected])), true
    end
    if self:computerTurn() then return _("Computer is playing"), false end
    local stage = Core.stage(g)
    if stage == "spent" then
        if Core.jokerForcing(g, g.turn) then return _("Yahtzee! Take the marked box"), false end
        return _("Take a box"), false
    end
    if Core.jokerForcing(g, g.turn) then return _("Yahtzee! One box only"), true end
    local left = Core.ROLLS - g.rolls_used
    if left == Core.ROLLS then return _("ROLL"), true end
    return string.format(_("ROLL AGAIN (%d left)"), left), true
end

function Yahtzee:paintDice(bb, x, y, L)
    local g = self.game
    local stage = Core.stage(g)
    if Core.over(g) then
        Draw.text(bb, _("Game over"), x + L.w / 2, y + L.dice_y + L.ds / 2, {
            size = Draw.px2size(L.ds * 0.3), bold = true, align = "center", valign = "middle",
        })
        return
    end
    if stage == "fresh" then
        local text = self:humanTurn() and _("Roll to start your turn") or _("Computer is rolling")
        Draw.text(bb, text, x + L.w / 2, y + L.dice_y + L.ds / 2, {
            size = Draw.px2size(L.ds * 0.3), align = "center", valign = "middle",
        })
        return
    end
    local label_size = Draw.px2size(L.ds * 0.2)
    for i = 1, 5 do
        local dx, dy, s = self:dieRect(L, i)
        local held = g.held[i]
        Draw.die(bb, x + dx, y + dy, s, g.die[i], { selected = held, held = held })
        if held then
            Draw.text(bb, _("HELD"), x + dx + s / 2, y + dy + s + 2, { size = label_size, bold = true, align = "center" })
        end
    end
end

function Yahtzee:paintCapsule(bb, x, y, L)
    local label, active = self:capsuleLabel()
    local cx, cy = x + L.cap_x, y + L.cap_y
    local r = math.floor(L.cap_h / 2)
    local size = Draw.px2size(L.cap_h * 0.5)
    if active then
        Draw.box(bb, cx, cy, L.cap_w, L.cap_h, { fill = Draw.BLACK, r = r })
        Draw.text(bb, label, cx + L.cap_w / 2, cy + L.cap_h / 2, { size = size, bold = true, align = "center", valign = "middle", color = Draw.WHITE })
    else
        Draw.box(bb, cx, cy, L.cap_w, L.cap_h, { fill = Draw.WHITE, border = 3, border_color = Draw.GRAY, r = r })
        Draw.text(bb, label, cx + L.cap_w / 2, cy + L.cap_h / 2, { size = size, bold = true, align = "center", valign = "middle", color = Draw.DARK })
    end
end

function Yahtzee:bonusText(card)
    if Core.bonusEarned(card) > 0 then return "+" .. Core.UPPER_BONUS end
    if Core.upperBonusStillPossible(card) then return string.format(_("%d more"), Core.upperShortfall(card)) end
    return _("gone")
end

function Yahtzee:paintCard(bb, x, y, L)
    local g = self.game
    local rh = L.row_h
    local size = Draw.px2size(rh * 0.62)
    local small = Draw.px2size(rh * 0.56)
    local seat = g.turn
    local live = not Core.over(g)
    local take = (live and (self:humanTurn() or self.mode == "two")) and Core.takeable(g, seat) or {}
    local cols = { { x = L.col1_x, seat = 1 }, { x = L.col2_x, seat = 2 } }

    -- Column headers; the player on turn gets an underline.
    local hy = y + self:rowY(L, 0)
    for _i, col in ipairs(cols) do
        local label = self.mode == "computer" and (col.seat == 1 and _("YOU") or _("THEM")) or (col.seat == 1 and _("P1") or _("P2"))
        Draw.text(bb, label, x + col.x + L.col_w / 2, hy + rh / 2, { size = small, bold = true, align = "center", valign = "middle" })
        if live and col.seat == seat then
            Draw.rect(bb, x + col.x + 8, hy + rh - 4, L.col_w - 16, 4, Draw.BLACK)
        end
    end

    local function numberCell(cx, ry, text, style)
        local cw = L.col_w
        if style == "preview" or style == "chosen" then
            local bx, by, bw, bh = x + cx + 6, ry + 3, cw - 12, rh - 6
            if style == "chosen" then
                Draw.box(bb, bx, by, bw, bh, { fill = Draw.BLACK, r = 6 })
                Draw.text(bb, text, bx + bw / 2, by + bh / 2, { size = size, bold = true, align = "center", valign = "middle", color = Draw.WHITE })
            else
                Draw.box(bb, bx, by, bw, bh, { fill = Draw.WHITE, border = 3, r = 6 })
                Draw.text(bb, text, bx + bw / 2, by + bh / 2, { size = size, align = "center", valign = "middle" })
            end
        elseif style == "empty" then
            Draw.frame(bb, x + cx + 14, ry + 6, cw - 28, rh - 12, 1, Draw.GRAY, 4)
        else
            Draw.text(bb, text, x + cx + cw / 2, ry + rh / 2, { size = size, bold = true, align = "center", valign = "middle" })
        end
    end

    for cat = 1, 13 do
        local ry = y + self:rowY(L, slotOf(cat))
        Draw.text(bb, _(Core.NAMES[cat]), x + L.pad + 8, ry + rh / 2, { size = size, valign = "middle", maxw = L.col1_x - L.pad - 16 })
        Draw.rect(bb, x + L.pad, ry + rh - 1, L.w - 2 * L.pad, 1, Draw.LIGHT)
        for _i, col in ipairs(cols) do
            local card = g.card[col.seat]
            local v = card.box[cat]
            if v ~= Core.UNSCORED then
                numberCell(col.x, ry, tostring(v), "number")
            elseif col.seat == seat and take[cat] then
                local score = Core.scoreFor(card, g.die, cat)
                numberCell(col.x, ry, tostring(score), self.selected == cat and "chosen" or "preview")
            else
                numberCell(col.x, ry, "", "empty")
            end
        end
        if cat == Core.YAHTZEE and (g.card[1].bonuses > 0 or g.card[2].bonuses > 0) then
            -- The 100-point bonuses, next to the Yahtzee row.
            local b = {}
            for _i, col in ipairs(cols) do
                if g.card[col.seat].bonuses > 0 then b[#b + 1] = string.format("+%d", g.card[col.seat].bonuses * 100) end
            end
            Draw.text(bb, "(" .. table.concat(b, ", ") .. ")", x + L.col1_x - 12, ry + rh / 2, { size = small, align = "right", valign = "middle" })
        end
    end

    -- Bonus line between the sections.
    local by = y + self:rowY(L, 7)
    Draw.rect(bb, x + L.pad, by, L.w - 2 * L.pad, 3, Draw.BLACK)
    Draw.text(bb, _("Top half bonus"), x + L.pad + 8, by + rh / 2, { size = small, valign = "middle" })
    for _i, col in ipairs(cols) do
        Draw.text(bb, self:bonusText(g.card[col.seat]), x + col.x + L.col_w / 2, by + rh / 2, { size = small, align = "center", valign = "middle" })
    end

    -- Total.
    local ty = y + self:rowY(L, 15)
    Draw.rect(bb, x + L.pad, ty, L.w - 2 * L.pad, 4, Draw.BLACK)
    Draw.text(bb, _("TOTAL"), x + L.pad + 8, ty + rh / 2 + 2, { size = size, bold = true, valign = "middle" })
    for _i, col in ipairs(cols) do
        Draw.text(bb, tostring(Core.total(g.card[col.seat])), x + col.x + L.col_w / 2, ty + rh / 2 + 2, { size = size, bold = true, align = "center", valign = "middle" })
    end
end

function Yahtzee:paintCursor(bb, x, y, L)
    local c = self.cursor
    if not c then return end
    local rx, ry, rw, rh
    if c.kind == "capsule" then
        rx, ry, rw, rh = x + L.cap_x - 6, y + L.cap_y - 6, L.cap_w + 12, L.cap_h + 12
    elseif c.kind == "die" then
        local dx, dy, s = self:dieRect(L, c.index)
        rx, ry, rw, rh = x + dx - 8, y + dy - 8, s + 16, s + 16
    else
        rx, ry, rw, rh = x + L.pad, y + self:rowY(L, slotOf(c.index)), L.w - 2 * L.pad, L.row_h
    end
    Draw.frame(bb, rx, ry, rw, rh, 4, Draw.BLACK, 8)
end

-- The finish: totals, where it was won, and the two doors.
function Yahtzee:resultLayout(w, h)
    local pad = math.floor(w * 0.04)
    local bh = math.floor(h * 0.08)
    local R = { pad = pad, bh = bh, w = w, h = h }
    R.again = { x = pad, y = h - pad - bh * 2 - pad, w = w - 2 * pad, h = bh }
    R.card = { x = pad, y = h - pad - bh, w = w - 2 * pad, h = bh }
    return R
end

function Yahtzee:paintResult(bb, x, y, w, h)
    local R = self:resultLayout(w, h)
    local g = self.game
    local a, b = Core.total(g.card[1]), Core.total(g.card[2])
    Draw.text(bb, self:resultText(), x + w / 2, y + h * 0.05, { size = Draw.px2size(h * 0.06), bold = true, align = "center" })
    Draw.text(bb, string.format("%d - %d", a, b), x + w / 2, y + h * 0.15, { size = Draw.px2size(h * 0.11), bold = true, align = "center" })
    local names = self.mode == "computer" and { _("You"), _("Computer") } or { _("Player 1"), _("Player 2") }
    Draw.text(bb, names[1] .. " - " .. names[2], x + w / 2, y + h * 0.29, { size = Draw.px2size(h * 0.03), align = "center", color = Draw.DARK })

    -- The three boxes with the widest gap, either way.
    local line = math.floor(h * 0.055)
    local size = Draw.px2size(line * 0.62)
    local ly = y + h * 0.36
    Draw.text(bb, _("Biggest swings"), x + R.pad, ly, { size = size, bold = true })
    ly = ly + line
    local used = {}
    for _n = 1, 3 do
        local best, gap = nil, 0
        for i = 1, 13 do
            if not used[i] then
                local d = math.abs(g.card[1].box[i] - g.card[2].box[i])
                if not best or d > gap then best, gap = i, d end
            end
        end
        if not best or gap == 0 then break end
        used[best] = true
        Draw.text(bb, _(Core.NAMES[best]), x + R.pad, ly, { size = size })
        Draw.text(bb, string.format("%d - %d", g.card[1].box[best], g.card[2].box[best]), x + w - R.pad, ly, { size = size, align = "right", bold = true })
        Draw.rect(bb, x + R.pad, ly + line - 3, w - 2 * R.pad, 1, Draw.LIGHT)
        ly = ly + line
    end
    if Core.bonusEarned(g.card[1]) ~= Core.bonusEarned(g.card[2]) then
        Draw.text(bb, _("Top half bonus"), x + R.pad, ly, { size = size })
        Draw.text(bb, string.format("%d - %d", Core.bonusEarned(g.card[1]), Core.bonusEarned(g.card[2])), x + w - R.pad, ly, { size = size, align = "right", bold = true })
        ly = ly + line
    end
    if g.card[1].bonuses > 0 or g.card[2].bonuses > 0 then
        Draw.text(bb, _("Yahtzee bonuses"), x + R.pad, ly, { size = size })
        Draw.text(bb, string.format("%d - %d", g.card[1].bonuses * 100, g.card[2].bonuses * 100), x + w - R.pad, ly, { size = size, align = "right", bold = true })
    end
    if self.mode == "computer" then
        local r = self.record
        Draw.text(bb, string.format(_("Record: %d played, %d won, best %d"), r.played, r.won, r.best), x + w / 2, y + R.again.y - line * 1.4,
            { size = Draw.px2size(line * 0.55), align = "center", color = Draw.DARK })
    end
    local bsize = Draw.px2size(R.bh * 0.5)
    Draw.box(bb, x + R.again.x, y + R.again.y, R.again.w, R.again.h, { fill = Draw.BLACK, r = math.floor(R.bh / 2) })
    Draw.text(bb, _("PLAY AGAIN"), x + R.again.x + R.again.w / 2, y + R.again.y + R.again.h / 2, { size = bsize, bold = true, align = "center", valign = "middle", color = Draw.WHITE })
    Draw.box(bb, x + R.card.x, y + R.card.y, R.card.w, R.card.h, { fill = Draw.WHITE, border = 3, r = math.floor(R.bh / 2) })
    Draw.text(bb, _("SHOW SCORECARD"), x + R.card.x + R.card.w / 2, y + R.card.y + R.card.h / 2, { size = bsize, bold = true, align = "center", valign = "middle" })
end

function Yahtzee:paintBody(bb, x, y, w, h)
    if Core.over(self.game) and self.view == "result" then
        return self:paintResult(bb, x, y, w, h)
    end
    local L = self:layout(w, h)
    self:paintDice(bb, x, y, L)
    if not Core.over(self.game) then
        self:paintCapsule(bb, x, y, L)
    else
        Draw.text(bb, _("Game over. Tap here for the result."), x + L.cap_x + L.cap_w / 2, y + L.cap_y + L.cap_h / 2,
            { size = Draw.px2size(L.cap_h * 0.45), bold = true, align = "center", valign = "middle" })
    end
    self:paintCard(bb, x, y, L)
    self:paintCursor(bb, x, y, L)
end

-- Input -------------------------------------------------------------------

function Yahtzee:onBodyTap(lx, ly, w, h)
    if Core.over(self.game) then
        if self.view == "result" then
            local R = self:resultLayout(w, h)
            local function inside(b) return lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h end
            if inside(R.again) then self:newGame(); return false end
            if inside(R.card) then self.view = "card"; return true end
            return false
        end
        local kind = self:hit(lx, ly, w, h)
        if kind == "capsule" then self.view = "result"; return true end
        return false
    end
    local kind, n = self:hit(lx, ly, w, h)
    if not kind then
        if self.selected then self.selected = nil; return true end
        return false
    end
    self.cursor = nil
    if kind == "die" then
        self.selected = nil
        return self:doHold(n) or true
    elseif kind == "capsule" then
        if self.selected then return self:commit(self.selected) end
        return self:doRoll()
    else
        return self:pickBox(n)
    end
end

-- Page-button cursor: Back/Previous moves, Forward/Next acts.
function Yahtzee:cursorItems()
    local items = { { kind = "capsule" } }
    local g = self.game
    if not self:humanTurn() then return {} end
    if Core.canHold(g) then
        for i = 1, 5 do items[#items + 1] = { kind = "die", index = i } end
    end
    local take = Core.takeable(g, g.turn)
    for cat = 1, 13 do
        if take[cat] then items[#items + 1] = { kind = "row", index = cat } end
    end
    return items
end

function Yahtzee:onKeyPrev()
    if Core.over(self.game) then return false end
    local items = self:cursorItems()
    if #items == 0 then return false end
    local at = 0
    for i, it in ipairs(items) do
        if self.cursor and it.kind == self.cursor.kind and it.index == self.cursor.index then at = i end
    end
    self.cursor = items[at % #items + 1]
    self:refreshBody("fast")
end

function Yahtzee:onKeyNext()
    if Core.over(self.game) then
        if self.view == "result" then self:newGame() else self.view = "result"; return true end
        return false
    end
    local c = self.cursor
    if not c or c.kind == "capsule" then
        if self.selected then return self:commit(self.selected) end
        return self:doRoll()
    elseif c.kind == "die" then
        return self:doHold(c.index)
    else
        return self:pickBox(c.index)
    end
end

function Yahtzee:getButtons()
    return {
        { text = _("New game"), callback = function() self:askNewGame() end },
        { text = _("Record"), callback = function() self:showRecord() end },
    }
end

function Yahtzee:askNewGame()
    self:choose(_("New game"), {
        { text = _("Against the computer"), callback = function() self:newGame("computer") end },
        { text = _("Two players on this device"), callback = function() self:newGame("two") end },
    })
end

function Yahtzee:showRecord()
    local r = self.record
    local text = string.format(_("Against the computer\n\nPlayed: %d\nWon: %d\nBest score: %d\nYahtzees rolled: %d"), r.played, r.won, r.best, r.yahtzees)
    if r.face > 0 then text = text .. string.format(_("\nLast Yahtzee: five %ss"), r.face) end
    self:message(text)
end

function Yahtzee:getMenuItems()
    return {
        { text = _("Record"), callback = function() self:showRecord() end },
        { text = _("Reset record"), callback = function()
            self:ask(_("Reset the played, won and best score record?"), _("Reset"), function()
                self.record = { played = 0, won = 0, best = 0, yahtzees = 0, face = 0 }
            end)
        end },
    }
end

return Yahtzee
