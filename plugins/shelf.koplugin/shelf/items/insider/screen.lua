--[[--
Insider screen. Port of CrossPlay's InsiderActivity and InsiderScreens (one device passed round a
table of four to eight players).

Phases: menu (player count, record, last 16 rounds), pass-around (tap to see your role, then
"pass to the next player" hides it again), questions (five minute clock), the vote, the reveal.
The device is a prop: it keeps the secret, holds the clock and settles the argument.
]]

local Core = require("shelf/items/insider/core")
local Art = require("shelf/items/insider/art")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Geom = require("ui/geometry")
local Kit = require("shelf/items/insider/kit")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local ROLE_NAME = { master = _("MASTER"), insider = _("INSIDER"), citizen = _("CITIZEN") }
local ROLE_ADVICE = {
    master = _("Answer yes or no. Nothing else."),
    insider = _("You know it. Do not look like it."),
    citizen = _("Find the word. Then find the Insider."),
}

local Insider = GameScreen:extend{
    item_id = "insider",
    title = _("Insider"),
    rules = _([[One player is the Master and knows a secret word. One of the others is the Insider and knows it too. Everybody else is a Citizen and knows nothing.

Before the roles are dealt, one is thrown away. So there is a 1 in n chance that nobody is the Insider, and the table can vote for exactly that.

Pass the device round. Each player taps to see their role, then taps again to hide it and pass it on. After the last player, the clock starts.

You have five minutes to ask the Master yes or no questions and say the word out loud. When someone does, tap "We said the word". If the clock runs out first, everybody loses.

Then vote on who the Insider was (or "Nobody was"). Naming the Insider wins. Naming anyone else loses, and so does naming nobody when there was an Insider.

The Insider is trying to steer the room to the answer without looking like they knew it.]]),
}

local TUTORIAL = {
    { title = _("The roles"), caption = _("The Master and the Insider both know a secret word. The Citizens know nothing at all."), art = "roles" },
    { title = _("The deal"), caption = _("Pass it round. Each of you looks at your own role, then hands it on."), art = "pass" },
    { title = _("The questions"), caption = _("Ask the Master yes or no questions. You have five minutes to say the word out loud."), art = "clock" },
    { title = _("The vote"), caption = _("Found it in time? Now point at whoever you think the Insider was."), art = "vote" },
    { title = _("The twist"), caption = _("Every role but the Master's goes in a bag and one goes back, face down. Nobody sees which. If it was the Insider, there is no Insider, so \"Nobody\" is an answer you can vote for."), art = "twist" },
}

-- Icons are stored as run-length rows; paint them as rectangles at integer scale.
local function paintIcon(bb, name, x, y, size)
    local rows = Art[name]
    local s = size / 96
    for r = 1, 96 do
        local y0 = math.floor(y + (r - 1) * s)
        local y1 = math.floor(y + r * s)
        for _i, run in ipairs(rows[r]) do
            local x0 = math.floor(x + run[1] * s)
            local x1 = math.floor(x + (run[1] + run[2]) * s)
            bb:paintRect(x0, y0, x1 - x0, math.max(1, y1 - y0), Draw.BLACK)
        end
    end
end

function Insider:setup()
    local saved = Store.load(self.item_id) or {}
    self.players = saved.players or 5
    if self.players < Core.MIN_PLAYERS or self.players > Core.MAX_PLAYERS then self.players = 5 end
    self.deck = Core.Deck.new()
    self.deck:setMask(saved.deck)
    self.record = Core.Record.from(saved.record)
    self.round = Core.Round.new()
    self.view = "menu"
    self.seat = 0
    self.revealed = false
    self.chosen = nil              -- vote: a seat, Core.NO_INSIDER, or nil while still arguing
    self.accused = Core.NO_INSIDER
    self.outcome = Core.WON
    self.tutorial_page = 1
    self.clock = function() return os.time() end   -- replaced by tests
    self.hits = {}
    self:updateStatus()
end

function Insider:save()
    Store.save(self.item_id, {
        players = self.players,
        deck = self.deck:mask(),
        record = self.record:data(),
    })
end

-- Flow ---------------------------------------------------------------------------------

function Insider:go(view, flash)
    self.view = view
    self:updateStatus()
    if view ~= "questions" then self:stopClock() end
    self:refresh(flash and "full" or nil)
end

function Insider:updateStatus()
    local v = self.view
    local text = ""
    if v == "pass" then
        text = string.format(_("Player %d of %d"), self.seat + 1, self.round:players())
    elseif v == "questions" then
        text = string.format(_("%d players"), self.round:players())
    elseif v == "vote" then
        text = _("The vote")
    elseif v == "rules" then
        text = string.format(_("%d of %d"), self.tutorial_page, #TUTORIAL)
    elseif v == "reveal" then
        text = _("Round over")
    else
        text = string.format(_("%d to %d players"), Core.MIN_PLAYERS, Core.MAX_PLAYERS)
    end
    if self.title_bar then self:setStatus(text) else self.status = text end
end

function Insider:deal()
    local rng = Core.Rng.new(Core.seed())
    local word = self.deck:draw(rng)
    self.round:deal(self.players, word, rng)
    self.seat = 0
    self.revealed = false
    self.chosen = nil
    self.accused = Core.NO_INSIDER
    self:save()            -- the deck moved on: a word must never be dealt twice
    self:go("pass")
end

function Insider:advancePass()
    if not self.revealed then
        self.revealed = true
        self:refreshBody()
        return
    end
    self.revealed = false
    if self.seat + 1 < self.round:players() then
        self.seat = self.seat + 1
        self:updateStatus()
        self:refresh("full")   -- wipe the previous player's role before the device moves on
    else
        self:startClock()
    end
end

function Insider:startClock()
    self.start_time = self.clock()
    self.last_tick = Core.clockTick(Core.QUESTION_SECONDS)
    self.last_awake = self.start_time
    self.view = "questions"
    self:updateStatus()
    self:refresh()
    self:scheduleTick()
end

function Insider:secondsLeft()
    local elapsed = self.clock() - (self.start_time or self.clock())
    return math.max(0, Core.QUESTION_SECONDS - elapsed)
end

function Insider:scheduleTick()
    self:stopClock()
    self.tick_fn = self:later(1, function() self:tick() end)
end

function Insider:stopClock()
    if self.tick_fn then self:cancel(self.tick_fn) end
    self.tick_fn = nil
end

--- Once a second: repaint only when the clock face would change (28 repaints in a round).
function Insider:tick()
    self.tick_fn = nil
    if self.view ~= "questions" then return end
    local left = self:secondsLeft()
    if left <= 0 then
        self.accused = Core.NO_INSIDER
        self:settle(Core.OUT_OF_TIME)
        return
    end
    local tick = Core.clockTick(left)
    if tick ~= self.last_tick then
        self.last_tick = tick
        self:refreshClock()
    end
    -- Keep the device awake while the table talks: nobody touches the glass for minutes.
    if self.clock() - (self.last_awake or 0) >= 30 then
        self.last_awake = self.clock()
        pcall(function() UIManager.event_hook:execute("InputEvent") end)
    end
    self:scheduleTick()
end

function Insider:refreshClock()
    local r = self.clock_box
    if not r or not self.body_dimen then return self:refreshBody("fast") end
    local b = self.body_dimen
    UIManager:setDirty(self, function()
        return self:refreshMode("fast"), Geom:new{ x = b.x + r.x, y = b.y + r.y, w = r.w, h = r.h }
    end)
end

function Insider:settle(outcome)
    self.outcome = outcome
    self.record:push(outcome)
    self:save()
    self:go("reveal", true)   -- the one moment worth the full blink
end

-- Painting -----------------------------------------------------------------------------

function Insider:paintBody(bb, x, y, w, h)
    Kit.begin(self, x, y, w, h)
    local v = self.view
    if v == "menu" then self:paintMenu(bb, x, y, w, h)
    elseif v == "pass" then self:paintPass(bb, x, y, w, h)
    elseif v == "questions" then self:paintQuestions(bb, x, y, w, h)
    elseif v == "vote" then self:paintVote(bb, x, y, w, h)
    elseif v == "reveal" then self:paintReveal(bb, x, y, w, h)
    elseif v == "rules" then self:paintTutorial(bb, x, y, w, h)
    end
end

-- A seat at the table: this game's one unit of material.
-- look: "plain" | "filled" | "dimmed"
local function seatChip(bb, x, y, s, number, look)
    local r = Draw.S(10)
    if look == "filled" then
        Draw.box(bb, x, y, s, s, { fill = Draw.BLACK, r = r })
    elseif look == "dimmed" then
        Draw.box(bb, x, y, s, s, { fill = Draw.LIGHT, border = 2, border_color = Draw.GRAY, r = r })
    else
        Draw.box(bb, x, y, s, s, { fill = Draw.WHITE, border = math.max(3, Draw.S(2)), r = r })
    end
    local color = look == "filled" and Draw.WHITE or (look == "dimmed" and Draw.DARK or Draw.BLACK)
    Draw.text(bb, tostring(number), x + s / 2, y + s / 2, {
        size = Draw.px2size(s * 0.6), bold = true, align = "center", valign = "middle", color = color,
    })
end

function Insider:paintRecordGrid(bb, x, y, w, h)
    local cols, rows = 8, 2
    local gap = Draw.S(6)
    local cell = math.floor((w - (cols - 1) * gap) / cols)
    local gh = rows * cell + (rows - 1) * gap
    local oy = y + math.floor((h - gh) / 2)
    for i = 0, cols * rows - 1 do
        local cx = x + (i % cols) * (cell + gap)
        local cy = oy + math.floor(i / cols) * (cell + gap)
        local o = self.record:at(i)
        if o == Core.WON then
            Draw.rect(bb, cx, cy, cell, cell, Draw.BLACK)
        elseif o == Core.LOST then
            Draw.frame(bb, cx, cy, cell, cell, Draw.S(3), Draw.BLACK)
        elseif o == Core.OUT_OF_TIME then
            Draw.frame(bb, cx, cy, cell, cell, Draw.S(3), Draw.BLACK)
            Draw.line(bb, cx, cy, cx + cell - 1, cy + cell - 1, Draw.S(3), Draw.BLACK)
        else
            Draw.rect(bb, cx, cy, cell, cell, Draw.LIGHT)
        end
    end
end

function Insider:paintMenu(bb, x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    -- Headline and steppers
    local step = Draw.S(64)
    local gap = Draw.S(8)
    local hy = y + Draw.S(14)
    Kit.fit(bb, string.format(_("%d PLAYERS"), self.players), x + m, hy + (step - Draw.S(40)) / 2, inner - 2 * step - gap - Draw.S(12), Draw.S(40),
        { bold = true, align = "left" })
    local can_less = self.players > Core.MIN_PLAYERS
    local can_more = self.players < Core.MAX_PLAYERS
    Kit.button(self, bb, x + w - m - 2 * step - gap, hy, step, step, "-", {
        style = can_less and "solid" or "disabled", px = Draw.S(44),
        fn = function() self:setPlayers(-1) end, tag = "less" })
    Kit.button(self, bb, x + w - m - step, hy, step, step, "+", {
        style = can_more and "solid" or "disabled", px = Draw.S(44),
        fn = function() self:setPlayers(1) end, tag = "more" })

    local ry = hy + step + Draw.S(14)
    Kit.rule(bb, x + m, ry, inner)
    local r = self.record
    Kit.line(bb, string.format(_("%d rounds   %d caught   %d got away   %d ran out of time"),
        r.rounds, r.won, r.lost, r.out_of_time), x + m, ry + Draw.S(12), inner, Draw.S(22), { align = "left" })

    -- The table you are about to deal to
    local ty = ry + Draw.S(60)
    Kit.line(bb, _("AT THE TABLE"), x, ty, w, Draw.S(22), { bold = true })
    local chair, cgap = Draw.S(52), Draw.S(8)
    local row = self.players * chair + (self.players - 1) * cgap
    local cx = x + math.floor((w - row) / 2)
    for i = 0, self.players - 1 do
        seatChip(bb, cx + i * (chair + cgap), ty + Draw.S(34), chair, i + 1, "plain")
    end

    -- The last sixteen rounds
    local gy = ty + Draw.S(34) + chair + Draw.S(40)
    Kit.line(bb, _("LAST 16 ROUNDS"), x, gy, w, Draw.S(22), { bold = true })
    local gw = math.min(inner - Draw.S(80), Draw.S(330))
    local gh = Draw.S(96)
    local gx = x + math.floor((w - gw) / 2)
    local by = gy + Draw.S(40)
    Kit.brackets(bb, gx - Draw.S(18), by - Draw.S(12), gw + Draw.S(36), gh + Draw.S(24), Draw.S(24))
    self:paintRecordGrid(bb, gx, by, gw, gh)
    local ly = by + gh + Draw.S(22)
    Kit.line(bb, _("solid: caught   outline: got away   cross: ran out of time"), x + m, ly, inner, Draw.S(18), { color = Draw.DARK })

    -- Doors, quietest first from the bottom
    local bh = Draw.S(52)
    local how_y = y + h - m - bh
    Kit.button(self, bb, x + m, how_y, inner, bh, _("HOW TO PLAY"), { style = "outline", fn = function()
        self.tutorial_page = 1
        self:go("rules")
    end, tag = "how" })
    local deal_y = how_y - Draw.S(8) - Draw.S(64)
    Kit.button(self, bb, x + m, deal_y, inner, Draw.S(64), _("DEAL"), { style = "solid", px = Draw.S(40), fn = function() self:deal() end, tag = "deal" })
end

function Insider:setPlayers(delta)
    local n = self.players + delta
    if n < Core.MIN_PLAYERS or n > Core.MAX_PLAYERS then return end
    self.players = n
    self:save()
    self:refreshBody()
end

function Insider:paintPass(bb, x, y, w, h)
    local m = Draw.S(24)
    local n = self.round:players()
    if not self.revealed then
        -- Progress dots anchored low; the whole body is the target.
        local dot, dgap = Draw.S(34), Draw.S(12)
        local row = n * dot + (n - 1) * dgap
        local sx = x + math.floor((w - row) / 2)
        for i = 0, n - 1 do
            local dx, dy = sx + i * (dot + dgap), y + h - m - dot
            if i < self.seat then
                Draw.disc(bb, dx + dot / 2, dy + dot / 2, dot / 2, Draw.BLACK)
            elseif i == self.seat then
                Draw.circle(bb, dx + dot / 2, dy + dot / 2, dot / 2, Draw.S(4), Draw.BLACK)
            else
                Draw.circle(bb, dx + dot / 2, dy + dot / 2, dot / 2, 2, Draw.GRAY)
            end
        end
        local cy = y + h / 2 - Draw.S(50)
        Kit.fit(bb, string.format(_("PLAYER %d"), self.seat + 1), x + m, cy, w - 2 * m, Draw.S(64), { bold = true })
        Kit.line(bb, _("Tap to see your role"), x, cy + Draw.S(80), w, Draw.S(32))
        Kit.line(bb, _("Everyone else, look away"), x, cy + Draw.S(124), w, Draw.S(24), { color = Draw.DARK })
        Kit.hit(self, x, y, w, h, function() self:advancePass() end, "reveal")
        return
    end

    -- Revealed: the tap has to be aimed, an accidental one takes the card away.
    local last = self.seat + 1 >= n
    local label = last and _("START THE CLOCK") or string.format(_("HIDE AND PASS TO PLAYER %d"), self.seat + 2)
    local bh = Draw.S(64)
    Kit.button(self, bb, x + m, y + h - m - bh, w - 2 * m, bh, label, { style = "solid", fn = function() self:advancePass() end, tag = "pass" })

    local cx, cy, cw, ch = x + m, y + m, w - 2 * m, h - 2 * m - bh - Draw.S(14)
    Kit.brackets(bb, cx, cy, cw, ch, Draw.S(40))
    local role = self.round:roleOf(self.seat)
    local knows = role ~= Core.CITIZEN
    local art = Draw.S(150)
    local block = art + Draw.S(24) + Draw.S(60) + (knows and Draw.S(190) or Draw.S(120))
    local by = cy + math.floor((ch - block) / 2)
    paintIcon(bb, role, x + (w - art) / 2, by, art)
    by = by + art + Draw.S(24)
    Kit.fit(bb, ROLE_NAME[role], x + m, by, w - 2 * m, Draw.S(60), { bold = true })
    by = by + Draw.S(60)
    if knows then
        Kit.line(bb, _("THE WORD IS"), x, by + Draw.S(20), w, Draw.S(24), { bold = true })
        Kit.fit(bb, self.round:secretWord(), x + Draw.S(50), by + Draw.S(56), w - Draw.S(100), Draw.S(90), { bold = true })
        by = by + Draw.S(150)
    else
        by = by + Draw.S(20)
    end
    Kit.para(bb, ROLE_ADVICE[role], x + Draw.S(60), by + Draw.S(10), w - Draw.S(120), Draw.S(30))
end

function Insider:paintQuestions(bb, x, y, w, h)
    local m = Draw.S(24)
    local bh = Draw.S(64)
    Kit.button(self, bb, x + m, y + h - m - bh, w - 2 * m, bh, _("WE SAID THE WORD"), { style = "solid", fn = function()
        self:go("vote")
    end, tag = "found" })
    local left = self:secondsLeft()
    local block = Draw.S(30) + Draw.S(24) + Draw.S(150) + Draw.S(24) + Draw.S(60) + Draw.S(30) + Draw.S(24)
    local top = y + math.floor((h - bh - m - block) / 2)
    Kit.line(bb, string.format(_("PLAYER %d ANSWERS"), self.round:masterSeat() + 1), x, top, w, Draw.S(36), { bold = true })
    local cy = top + Draw.S(54)
    -- The clock region: digits and bar, the only thing repainted as time passes.
    local box_y = cy
    local digits = Core.formatClock(left)
    Draw.text(bb, digits, x + w / 2, cy, { size = Draw.px2size(Draw.S(150)), bold = true, align = "center" })
    local ty = cy + Draw.S(172)
    local trough_h = Draw.S(60)
    local tx, tw = x + m, w - 2 * m
    local t = math.max(3, Draw.S(2))
    Draw.frame(bb, tx, ty, tw, trough_h, t + 1, Draw.BLACK, Draw.S(10))
    local segments = 10
    local ix, iy, iw, ih = tx + t + 4, ty + t + 4, tw - 2 * (t + 4), trough_h - 2 * (t + 4)
    local filled = left <= 0 and 0 or math.floor((left * segments + Core.QUESTION_SECONDS - 1) / Core.QUESTION_SECONDS)
    if filled > 0 then
        Draw.rect(bb, ix, iy, math.floor(iw * filled / segments), ih, Draw.BLACK)
        for i = 1, filled - 1 do
            Draw.rect(bb, ix + math.floor(iw * i / segments), iy, 4, ih, Draw.WHITE)
        end
    end
    self.clock_box = { x = x - self.ox + m, y = box_y - self.oy - Draw.S(8), w = w - 2 * m, h = Draw.S(172) + trough_h + Draw.S(24) }
    Kit.line(bb, _("Ask anything. Yes or no only."), x, ty + trough_h + Draw.S(34), w, Draw.S(28))
    Kit.line(bb, _("Say the word out loud to win."), x, ty + trough_h + Draw.S(74), w, Draw.S(24), { color = Draw.DARK })
end

function Insider:paintVote(bb, x, y, w, h)
    local m = Draw.S(24)
    local ready = self.chosen ~= nil
    local label
    if not ready then label = _("CHOOSE SOMEBODY")
    elseif self.chosen == Core.NO_INSIDER then label = _("SAY NOBODY")
    else label = string.format(_("ACCUSE PLAYER %d"), self.chosen + 1) end
    local bh = Draw.S(64)
    Kit.button(self, bb, x + m, y + h - m - bh, w - 2 * m, bh, label, {
        style = ready and "solid" or "disabled", fn = function() self:confirmVote() end, tag = "confirm" })
    local nob_y = y + h - m - bh - Draw.S(10) - bh
    Kit.line(bb, _("Sometimes the role was never dealt."), x, nob_y - Draw.S(44), w, Draw.S(22), { color = Draw.DARK })
    Kit.button(self, bb, x + m, nob_y, w - 2 * m, bh, _("NOBODY WAS"), {
        style = self.chosen == Core.NO_INSIDER and "solid" or "outline",
        fn = function() self:accuse(Core.NO_INSIDER) end, tag = "nobody" })

    Kit.line(bb, _("WHO WAS THE INSIDER?"), x, y + Draw.S(10), w, Draw.S(36), { bold = true })
    local cols, gap = 4, Draw.S(14)
    local chip = math.floor((w - 2 * m - (cols - 1) * gap) / cols)
    local gy = y + Draw.S(70)
    local master = self.round:masterSeat()
    for i = 0, self.round:players() - 1 do
        local cx = x + m + (i % cols) * (chip + gap)
        local cy = gy + math.floor(i / cols) * (chip + gap)
        if i == master then
            seatChip(bb, cx, cy, chip, i + 1, "dimmed")
            Kit.line(bb, _("MASTER"), cx, cy + chip - Draw.S(34), chip, Draw.S(20), { bold = true, color = Draw.DARK })
        else
            seatChip(bb, cx, cy, chip, i + 1, i == self.chosen and "filled" or "plain")
            Kit.hit(self, cx, cy, chip, chip, function() self:accuse(i) end, "seat" .. i)
        end
    end
end

function Insider:accuse(seat)
    self.chosen = seat
    self:refreshBody()
end

function Insider:confirmVote()
    if self.chosen == nil then return end
    self.accused = self.chosen
    self:settle(self.round:judge(self.accused))
end

function Insider:paintReveal(bb, x, y, w, h)
    local m = Draw.S(24)
    local had = self.round:hasInsider()
    local verdict = _("TIME UP")
    if self.outcome == Core.WON then
        verdict = had and _("CAUGHT") or _("NOBODY, AND YOU KNEW IT")
    elseif self.outcome == Core.LOST then
        verdict = had and _("THEY GOT AWAY") or _("THERE WAS NOBODY")
    end
    local ch = Draw.S(84)
    Draw.box(bb, x + m, y + m, w - 2 * m, ch, { fill = Draw.BLACK, r = Draw.S(30) })
    Kit.fit(bb, verdict, x + m + Draw.S(24), y + m + (ch - Draw.S(44)) / 2, w - 2 * m - Draw.S(48), Draw.S(44), { bold = true, color = Draw.WHITE })

    local sy = y + m + ch + Draw.S(34)
    if had then
        Kit.line(bb, _("THE INSIDER WAS"), x, sy, w, Draw.S(24), { bold = true })
        local chip = Draw.S(110)
        seatChip(bb, x + (w - chip) / 2, sy + Draw.S(40), chip, self.round:insiderSeat() + 1, "filled")
    else
        Kit.para(bb, _("There was no Insider. The role was never dealt."), x + m, sy + Draw.S(20), w - 2 * m, Draw.S(34))
    end
    if self.outcome == Core.LOST then
        local said = self.accused == Core.NO_INSIDER and _("You said nobody") or string.format(_("You accused player %d"), self.accused + 1)
        Kit.line(bb, said, x, sy + Draw.S(176), w, Draw.S(26), { color = Draw.DARK })
    elseif self.outcome == Core.OUT_OF_TIME then
        Kit.line(bb, _("Nobody said the word in time."), x, sy + Draw.S(176), w, Draw.S(26), { color = Draw.DARK })
    end

    local wy = sy + Draw.S(236)
    Kit.line(bb, _("THE WORD WAS"), x, wy, w, Draw.S(24), { bold = true })
    Kit.fit(bb, self.round:secretWord(), x + m, wy + Draw.S(34), w - 2 * m, Draw.S(90), { bold = true })

    local bh = Draw.S(56)
    Kit.button(self, bb, x + m, y + h - m - bh, w - 2 * m, bh, _("BACK TO THE MENU"), { style = "outline", fn = function() self:go("menu") end, tag = "menu" })
    Kit.button(self, bb, x + m, y + h - m - 2 * bh - Draw.S(8), w - 2 * m, bh, _("DEAL AGAIN"), { style = "solid", fn = function() self:deal() end, tag = "again" })
end

function Insider:paintTutorial(bb, x, y, w, h)
    local m = Draw.S(24)
    local page = TUTORIAL[self.tutorial_page]
    Kit.hit(self, x, y, w, h, function() self:nextTutorial() end, "next")
    Kit.fit(bb, page.title:upper(), x + m, y + Draw.S(20), w - 2 * m, Draw.S(50), { bold = true })
    local ay = y + Draw.S(100)
    local art = page.art
    local cw = w - 2 * m
    if art == "roles" then
        Kit.line(bb, _("IN A GAME OF FIVE"), x, ay, w, Draw.S(24), { bold = true })
        local names = { "master", "insider", "citizen" }
        local counts = { "1", "1", "3" }
        local cardw, cgap = Draw.S(130), Draw.S(14)
        local total = cardw * 3 + cgap * 2
        local cx = x + (w - total) / 2
        for i = 1, 3 do
            Draw.frame(bb, cx, ay + Draw.S(40), cardw, Draw.S(190), Draw.S(3), Draw.BLACK, Draw.S(8))
            paintIcon(bb, names[i], cx + (cardw - Draw.S(64)) / 2, ay + Draw.S(56), Draw.S(64))
            Kit.line(bb, ROLE_NAME[names[i]], cx, ay + Draw.S(130), cardw, Draw.S(22), { bold = true })
            Kit.line(bb, counts[i], cx, ay + Draw.S(164), cardw, Draw.S(50), { bold = true })
            cx = cx + cardw + cgap
        end
    elseif art == "pass" then
        local dw, dh, dgap = Draw.S(96), Draw.S(130), Draw.S(50)
        local total = dw * 3 + dgap * 2
        local cx = x + (w - total) / 2
        for i = 1, 3 do
            Draw.frame(bb, cx, ay + Draw.S(30), dw, dh, Draw.S(3), Draw.BLACK, Draw.S(6))
            Draw.rect(bb, cx + Draw.S(10), ay + Draw.S(42), dw - Draw.S(20), dh - Draw.S(40), Draw.LIGHT)
            if i < 3 then Kit.triangle(bb, cx + dw + Draw.S(10), ay + Draw.S(30) + dh / 2 - Draw.S(14), Draw.S(28), Draw.S(28), "right") end
            cx = cx + dw + dgap
        end
    elseif art == "clock" then
        Kit.line(bb, "? ? ?", x, ay, w, Draw.S(80), { bold = true })
        local ty = ay + Draw.S(110)
        Draw.frame(bb, x + m, ty, cw, Draw.S(60), Draw.S(3), Draw.BLACK, Draw.S(8))
        Draw.rect(bb, x + m + Draw.S(8), ty + Draw.S(8), math.floor((cw - Draw.S(16)) * 0.6), Draw.S(44), Draw.BLACK)
    elseif art == "vote" then
        local chip, cgap = Draw.S(80), Draw.S(14)
        local total = chip * 5 + cgap * 4
        local cx = x + (w - total) / 2
        for i = 0, 4 do
            seatChip(bb, cx + i * (chip + cgap), ay + Draw.S(30), chip, i + 1, i == 3 and "filled" or "plain")
        end
    else -- twist
        Kit.line(bb, _("EVERY ROLE BUT THE MASTER"), x, ay, w, Draw.S(22), { bold = true })
        local cardw, cgap = Draw.S(76), Draw.S(12)
        local total = cardw * 5 + cgap * 4
        local cx = x + (w - total) / 2
        for i = 0, 4 do
            Draw.frame(bb, cx + i * (cardw + cgap), ay + Draw.S(34), cardw, Draw.S(100), Draw.S(3), Draw.BLACK, Draw.S(6))
            paintIcon(bb, i == 1 and "insider" or "citizen", cx + i * (cardw + cgap) + (cardw - Draw.S(48)) / 2, ay + Draw.S(60), Draw.S(48))
        end
        Kit.triangle(bb, x + w / 2 - Draw.S(14), ay + Draw.S(148), Draw.S(28), Draw.S(36), "down")
        Kit.line(bb, _("ONE GOES BACK, FACE DOWN"), x, ay + Draw.S(194), w, Draw.S(22), { bold = true })
        Draw.box(bb, x + (w - cardw) / 2, ay + Draw.S(230), cardw, Draw.S(100), { fill = Draw.LIGHT, border = Draw.S(3), r = Draw.S(6) })
        Draw.text(bb, "?", x + w / 2, ay + Draw.S(280), { size = Draw.px2size(Draw.S(60)), bold = true, align = "center", valign = "middle" })
    end
    local art_h = { roles = 240, pass = 190, clock = 190, vote = 140, twist = 345 }
    Kit.para(bb, page.caption, x + m, ay + Draw.S(art_h[art] + 30), cw, Draw.S(30))

    -- Page dots and the continue hint
    local pages = #TUTORIAL
    local dot, dgap = Draw.S(16), Draw.S(12)
    local row = pages * dot + (pages - 1) * dgap
    local sx = x + (w - row) / 2
    local dy = y + h - m - dot
    for i = 1, pages do
        if i == self.tutorial_page then
            Draw.disc(bb, sx + (i - 1) * (dot + dgap) + dot / 2, dy + dot / 2, dot / 2, Draw.BLACK)
        else
            Draw.circle(bb, sx + (i - 1) * (dot + dgap) + dot / 2, dy + dot / 2, dot / 2, 2, Draw.GRAY)
        end
    end
    Kit.line(bb, self.tutorial_page == pages and _("Tap to finish") or _("Tap to continue"), x, dy - Draw.S(44), w, Draw.S(24), { color = Draw.DARK })
end

function Insider:nextTutorial()
    if self.tutorial_page < #TUTORIAL then
        self.tutorial_page = self.tutorial_page + 1
        self:updateStatus()
        self:refreshBody()
    else
        self:go("menu")
    end
end

-- Input --------------------------------------------------------------------------------

function Insider:onBodyTap(lx, ly)
    return Kit.tap(self, lx, ly) and false   -- every action repaints itself
end

--- Page buttons: forward does the main thing on each screen, back steps the tutorial or players.
function Insider:onKeyNext()
    local v = self.view
    if v == "menu" then self:deal()
    elseif v == "pass" then self:advancePass()
    elseif v == "questions" then self:go("vote")
    elseif v == "vote" then self:confirmVote()
    elseif v == "reveal" then self:deal()
    elseif v == "rules" then self:nextTutorial() end
end

function Insider:onKeyPrev()
    local v = self.view
    if v == "menu" then self:setPlayers(-1)
    elseif v == "rules" and self.tutorial_page > 1 then
        self.tutorial_page = self.tutorial_page - 1
        self:updateStatus()
        self:refreshBody()
    elseif v == "reveal" or v == "vote" or v == "rules" then self:go("menu") end
end

--- Back from any screen but the menu abandons the round (nothing is recorded).
function Insider:onShelfClose()
    if self.view ~= "menu" then
        self:go("menu")
    else
        self:close()
    end
    return true
end

function Insider:getMenuItems()
    local items = {}
    if self.view ~= "menu" then
        table.insert(items, { text = _("Abandon round, back to menu"), callback = function() self:go("menu") end })
    end
    table.insert(items, { text = _("Reset record and word deck"), callback = function()
        self:ask(_("Clear the record and start the word list from the top?"), _("Reset"), function()
            self.record = Core.Record.new()
            self.deck:reset()
            self:save()
            self:refreshBody()
        end)
    end })
    return items
end

function Insider:onCloseWidget()
    self:stopClock()
    GameScreen.onCloseWidget(self)
end

return Insider
