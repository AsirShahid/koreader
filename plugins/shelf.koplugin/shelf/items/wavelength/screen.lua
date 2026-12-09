--[[--
Wavelength screen. Port of CrossPlay's WavelengthActivity and WavelengthScreens.

The rule everything defers to: the board is public and only the target is hidden. From the clue
onward the device lies flat on the table and anyone may touch it; the holder is not a role.

Round: PASS LEFT (the next clue-giver takes the device) > PICK ONE of two spectra > YOUR TARGET
(tap to see the number, tap to hide it) > SAY IT OUT LOUD > DIAL (tap a slot, page buttons nudge,
LOCK IT IN) > REVEAL. Back inside a round opens a pause (resume, or abandon and say so). Round one
is practice. Co-op is the C++ game; Teams adds the shelved side call (the opposing team's bet).
A saved evening is offered ("is this the same group?") when it was left by an earlier run.
]]

local Core = require("shelf/items/wavelength/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Kit = require("shelf/items/wavelength/kit")
local Store = require("shelf/lib/store")
local _ = require("gettext")

local K = Core.SLOTS
local BOOT_ID = Core.seed()          -- "which run of the app wrote this save"
if BOOT_ID == 0 then BOOT_ID = 1 end

local COMMITTED = { peek = true, clue = true, dial = true, call = true, reveal = true }
local RESUMABLE_ROUND = { peek = true, clue = true, dial = true, call = true, reveal = true }

local SCORE_TABLE = {
    { _("EXACT"), "5" }, { _("ONE OFF"), "3" }, { _("TWO OFF"), "1" }, { _("FURTHER OFF"), "0" },
}

local Wavelength = GameScreen:extend{
    item_id = "wavelength",
    title = _("Wavelength"),
    rules = _([[A strip runs between two opposite words, with slot 1 at the bottom and slot 20 at the top. One player (the clue-giver) sees a hidden target number from 1 to 20 and says ONE clue out loud that, to them, sits exactly there. Everyone else argues, moves the guess along the strip and locks it in.

Scoring: exact 5, one off 3, two off 1, further off nothing. The whole table shares one score and the device passes left each round. Round one is practice and does not score.

The board is public and only the target is hidden. Once the clue is given, put the device on the table: anyone may touch it. The clue-giver stays out of it.

Guess where their words sit, not what you really think.

Tap a slot to move the guess, or use the page buttons to move it one slot. LOCK IT IN when the table agrees.

Back during a round opens a pause. You can resume, or abandon the round (the next player gets a new number and the pass screen says so). Abandons are counted so nobody can redraw until they like their target.

Teams mode adds a side call: after the lock, the opposing team says whether the number is nearer the top end or the bottom end. A right call is worth 1 more point. An exact lock has no side and pays nothing extra.

If the app was closed in the middle of an evening, it asks whether this is the same group before it carries on.]]),
}

-- Setup, save ----------------------------------------------------------------------------------

function Wavelength:setup()
    local saved = Store.load(self.item_id) or {}
    self.mode = saved.mode == Core.TEAMS and Core.TEAMS or Core.COOP
    self.records = {
        [Core.COOP] = Core.Record.from(saved.records and saved.records[Core.COOP]),
        [Core.TEAMS] = Core.Record.from(saved.records and saved.records[Core.TEAMS]),
    }
    self.deck = Core.Deck.new(Core.PAIR_COUNT)
    self.deck:setSeenList(saved.seen)
    self.rng = Core.Rng.new(Core.seed())
    self.session = Core.Session.from(saved.session)
    self.session_started = saved.session_started == true
    self.abandoned_count = saved.abandoned or 0
    self.view = "menu"
    self.paused_from = "dial"
    self.spectrum, self.dealt, self.target, self.guess = -1, 0, 0, K / 2
    self.choice = { -1, -1 }
    self.last_points, self.call_was_right = 0, false
    self.has_peeked, self.peeking, self.abandoned = false, false, false
    self.practice_round = self.session:isPractice()
    self.now = function() return require("socket").gettime() end   -- replaced by tests
    self.settle_secs = 0.8        -- taps this soon after a screen change are swallowed (slow panel, double taps)
    self.entered = self.now()
    self.hits = {}

    local want = saved.screen
    local usable = false
    if type(want) == "string" and self:resumable(want, saved) then
        usable = true
        self.view = want
        self.paused_from = saved.resume_screen or "dial"
        self.spectrum = saved.spectrum or -1
        self.choice = { (saved.choice or {})[1] or -1, (saved.choice or {})[2] or -1 }
        self.dealt = saved.dealt or 0
        self.target = saved.target or 0
        self.guess = saved.guess and saved.guess >= 1 and saved.guess or K / 2
        self.last_points = saved.last_points or 0
        self.has_peeked = saved.has_peeked == true
        self.practice_round = saved.practice_round ~= false
        self.call_was_right = saved.call_was_right == true
        self.abandoned = saved.abandoned_round == true
    end
    if not usable then
        self.view = "menu"
        self.practice_round = self.session:isPractice()
    end
    local verdict = Core.resumeFor(saved, BOOT_ID)
    if verdict == "ask" then
        self.pending_view = self.view
        local under = self.pending_view == "paused" and self.paused_from or self.pending_view
        self.resume_in_flight = COMMITTED[under] == true and under ~= "reveal"
        self.resume_minutes_ago = Core.minutesSince(saved.saved_at, self:wallClock())
        self.view = "resume"
    end
    self.load_verdict = verdict
    self:updateStatus()
    self:keepAwake()
end

function Wavelength:wallClock()
    local now = os.time()
    return now >= Core.CLOCK_FLOOR and now or 0
end

function Wavelength:resumable(view, saved)
    local pairs_n = Core.PAIR_COUNT
    if RESUMABLE_ROUND[view] then
        return saved.spectrum ~= nil and saved.spectrum >= 0 and saved.spectrum < pairs_n
            and saved.target ~= nil and saved.target >= 1 and saved.target <= K
            and saved.guess ~= nil and saved.guess >= 1 and saved.guess <= K
    elseif view == "pick" then
        local c = saved.choice or {}
        return (saved.dealt or 0) > 0 and c[1] ~= nil and c[1] >= 0 and c[1] < pairs_n
            and ((saved.dealt or 0) < 2 or (c[2] ~= nil and c[2] >= 0 and c[2] < pairs_n))
    elseif view == "paused" then
        local from = saved.resume_screen
        return type(from) == "string" and from ~= "paused" and RESUMABLE_ROUND[from] == true and self:resumable(from, saved)
    elseif view == "passleft" or view == "menu" then
        return true
    end
    return false
end

function Wavelength:save()
    if self.view == "resume" then return end   -- the question is up: leave the card untouched
    Store.save(self.item_id, {
        mode = self.mode,
        records = { [Core.COOP] = self.records[Core.COOP]:data(), [Core.TEAMS] = self.records[Core.TEAMS]:data() },
        seen = self.deck:seenList(),
        session = self.session:data(),
        session_started = self.session_started,
        abandoned = self.abandoned_count,
        boot_id = BOOT_ID,
        saved_at = self:wallClock(),
        screen = self.view,
        resume_screen = self.paused_from,
        spectrum = self.spectrum,
        choice = { self.choice[1], self.choice[2] },
        dealt = self.dealt,
        target = self.target,
        guess = self.guess,
        last_points = self.last_points,
        has_peeked = self.has_peeked,
        practice_round = self.practice_round,
        call_was_right = self.call_was_right,
        abandoned_round = self.abandoned,
    })
end

function Wavelength:record() return self.records[self.mode] end
function Wavelength:spectrumAt(index)
    local p = Core.PAIRS[index + 1]
    if p then return { top = p[1], bottom = p[2] } end
    return { top = "", bottom = "" }
end

function Wavelength:updateStatus()
    local v = self.view
    local s = self.session
    local text
    if v == "menu" then
        text = self.mode == Core.TEAMS and _("Teams") or _("Co-op")
    elseif v == "passleft" or v == "pick" or v == "peek" or v == "clue" or v == "dial" or v == "call" then
        text = self.practice_round and _("Practice round") or string.format(_("Round %d, %d points"), s.round, s.total)
    elseif v == "reveal" then
        text = self.practice_round and _("Practice round") or string.format(_("Round %d, %d points"), s.round - 1, s.total)
    elseif v == "paused" then text = _("Paused")
    elseif v == "summary" then text = _("Session score")
    elseif v == "resume" then text = _("Is this the same group?")
    else text = _("How to play") end
    if self.title_bar then self:setStatus(text) else self.status = text end
end

--- While the table is arguing over a round nobody touches the glass, so keep the device awake
-- (the C++ suppresses auto-sleep for the whole round, the pause and the pass and pick screens).
function Wavelength:keepAwake()
    if self.awake_fn then self:cancel(self.awake_fn) end
    self.awake_fn = nil
    local v = self.view
    if COMMITTED[v] or v == "passleft" or v == "pick" or v == "paused" then
        self.awake_fn = self:later(30, function()
            self.awake_fn = nil
            pcall(function() require("ui/uimanager").event_hook:execute("InputEvent") end)
            self:keepAwake()
        end)
    end
end

--- Changes screen: records the time (for the double-tap guard), saves and repaints.
function Wavelength:go(view, mode)
    self.view = view
    self.peeking = false
    self.entered = self.now()
    self:updateStatus()
    self:save()
    self:keepAwake()
    self:refresh(mode)
end

-- Flow --------------------------------------------------------------------------------------------

function Wavelength:deal()
    local n, a, b = self.deck:dealChoice(self.rng)
    if n == 0 then
        self.deck:forgetSeen()
        n, a, b = self.deck:dealChoice(self.rng)
    end
    self.dealt, self.choice = n, { a, b }
    self:go("pick")
end

function Wavelength:pickSpectrum(which)
    if which > self.dealt then return end
    self.spectrum = self.choice[which]
    self.deck:markSeen(self.spectrum)          -- the one passed over goes back in the pool
    self.target = Core.drawTarget(self.rng)
    self.has_peeked, self.abandoned = false, false
    self.guess = K / 2
    self.practice_round = self.session:isPractice()
    self:go("peek")
end

function Wavelength:step(delta)
    local n = self.guess + delta
    if n < 1 or n > K then return end
    self.guess = n
    self:save()
    self:refreshBody("fast")
end

function Wavelength:setGuess(slot)
    if slot == self.guess then return end
    self.guess = slot
    self:save()
    self:refreshBody("fast")
end

function Wavelength:lockIn()
    if self.mode == Core.TEAMS then
        self:go("call")
    else
        self:makeCall(Core.TOP)       -- co-op never reads the call
    end
end

function Wavelength:makeCall(call)
    self.call_was_right = Core.endCallCorrect(self.guess, self.target, call)
    local was_practice = self.session:isPractice()
    self.last_points = self.session:record(self.guess, self.target, call, self.mode)
    if not was_practice then
        local rec = self:record()
        rec:add(self.guess, self.target, call, self.mode)
        local avg = self.session:averageTenths()
        if avg > rec.best_round_tenths then rec.best_round_tenths = avg end
    end
    self:go("reveal", "full")      -- the reveal is the payoff
end

function Wavelength:startNewSession()
    self.session = Core.Session.new()
    self.abandoned_count = 0
    self.session_started = false
    self.practice_round = true
    self.guess = K / 2
    self.spectrum, self.target, self.dealt = -1, 0, 0
    self.choice = { -1, -1 }
    self.has_peeked, self.abandoned = false, false
    self.last_points, self.call_was_right = 0, false
    self.paused_from = "dial"
end

function Wavelength:startRound()
    self.session_started = true
    self.practice_round = self.session:isPractice()
    self.abandoned = false
    self:go("passleft")
end

function Wavelength:nextRound()
    self.practice_round = self.session:isPractice()
    self.abandoned = false
    self:go("passleft")
end

function Wavelength:abandon()
    self.abandoned_count = self.abandoned_count + 1
    self.abandoned = true
    self:go("passleft", "full")
end

-- Painting helpers -----------------------------------------------------------------------------

--- Geometry of the strip. `top` and `bottom` are the board's limits inside the body (local px).
local function layout(x, y, w, h, top, bottom)
    local m = Draw.S(24)
    local g = { m = m, x = x, y = y, w = w, h = h }
    g.board_top = y + top
    g.slot = math.floor((bottom - top) / K)
    g.board_bottom = g.board_top + g.slot * K
    g.board_x = x + m + Draw.S(60)
    g.board_w = math.floor(w * 0.30)
    g.right_x = g.board_x + g.board_w + Draw.S(44)
    g.right_w = x + w - m - g.right_x
    return g
end

local function slotTop(g, slot) return g.board_top + (K - slot) * g.slot end

local function drawScale(bb, g)
    local t = math.max(3, Draw.S(2))
    for j = 1, K do
        local major = j % 5 == 0 or j == 1
        local cy = slotTop(g, j) + g.slot / 2
        local inset = (j % 5 == 0) and 0 or (j == 1 and 0 or math.floor(g.board_w / 3))
        Draw.rect(bb, g.board_x + inset, cy - t / 2, g.board_w - inset, t, Draw.BLACK)
        if major then
            Draw.text(bb, tostring(j), g.board_x - Draw.S(34), cy, {
                size = Draw.px2size(Draw.S(24)), align = "right", valign = "middle" })
        end
    end
end

local function drawBand(bb, g, target)
    local lo = math.max(1, target - Core.BAND_RADIUS)
    local hi = math.min(K, target + Core.BAND_RADIUS)
    local top = slotTop(g, hi) - 5
    local height = (hi - lo + 1) * g.slot + 10
    Kit.brackets(bb, g.board_x - Draw.S(18), top, g.board_w + Draw.S(36), height, Draw.S(16), Draw.S(3))
    Draw.rect(bb, g.board_x + 6, slotTop(g, target) + 2, g.board_w - 12, g.slot - 4, Draw.BLACK)
end

local function drawGuessFrame(bb, g, guess)
    local bx, by = g.board_x - Draw.S(10), slotTop(g, guess) - 3
    local bw, bh = g.board_w + Draw.S(20), g.slot + 6
    Draw.rect(bb, bx, by - 3, bw, bh + 6, Draw.WHITE)
    Draw.frame(bb, bx, by, bw, bh, math.max(4, Draw.S(3)), Draw.BLACK)
end

local function drawMarker(bb, g, guess)
    local cy = slotTop(g, guess) + g.slot / 2
    local t = math.max(8, Draw.S(6))
    Draw.rect(bb, g.board_x - Draw.S(14), cy - t / 2, g.board_w + Draw.S(28), t, Draw.BLACK)
end

--- An end word fitted on one line (up to the full width), bold.
local function endWord(bb, text, x, y, w, h, align)
    Kit.fit(bb, text, x, y, w, h, { bold = true, align = align or "left" })
end

local function scoreTable(bb, x, y, w, rowh, teams)
    local px = rowh * 0.62
    for i, r in ipairs(SCORE_TABLE) do
        local ry = y + (i - 1) * rowh
        Draw.text(bb, r[1], x, ry, { size = Draw.px2size(px), align = "left" })
        Draw.text(bb, r[2], x + w, ry, { size = Draw.px2size(px), bold = true, align = "right" })
    end
    if teams then
        local ry = y + #SCORE_TABLE * rowh
        Draw.text(bb, _("RIGHT SIDE CALL"), x, ry, { size = Draw.px2size(px), align = "left" })
        Draw.text(bb, "+1", x + w, ry, { size = Draw.px2size(px), bold = true, align = "right" })
        return #SCORE_TABLE + 1
    end
    return #SCORE_TABLE
end

local function bottomButton(self, bb, x, y, w, h, label, fn, tag, style)
    Kit.button(self, bb, x, y, w, h, label, { style = style or "solid", fn = fn, tag = tag })
end

-- Painting -----------------------------------------------------------------------------------------

function Wavelength:paintBody(bb, x, y, w, h)
    Kit.begin(self, x, y, w, h)
    local v = self.view
    local f = self["paint_" .. v]
    if f then f(self, bb, x, y, w, h) end
end

--- The three doors at the bottom of the menu, quietest last. The pass-on question reuses `play`
-- so a returning table's blind tap lands on the safe answer.
local function doorRects(x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    local small, big, gap = Draw.S(50), Draw.S(64), Draw.S(8)
    local end_r = { x = x + m, y = y + h - m - small, w = inner, h = small }
    local how_r = { x = x + m, y = end_r.y - gap - small, w = inner, h = small }
    local play_r = { x = x + m, y = how_r.y - gap - big, w = inner, h = big }
    return play_r, how_r, end_r
end

function Wavelength:paint_menu(bb, x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    local s, rec = self.session, self:record()
    local in_session = self.session_started and s.round > 1
    local play_r, how_r, end_r = doorRects(x, y, w, h)
    local cy = y + Draw.S(10)
    Kit.fit(bb, "WAVELENGTH", x + m, cy, inner, Draw.S(54), { bold = true, align = "left" })
    cy = cy + Draw.S(66)
    Kit.rule(bb, x + m, cy, inner)
    cy = cy + Draw.S(12)
    -- This session
    Draw.text(bb, _("THIS SESSION"), x + m, cy, { size = Draw.px2size(Draw.S(22)), bold = true, align = "left" })
    if in_session then
        Draw.text(bb, string.format(_("%d points in %d rounds"), s.total, s.scored_rounds), x + w - m, cy, { size = Draw.px2size(Draw.S(22)), align = "right" })
    else
        Draw.text(bb, _("No session running. Tap start."), x + w - m, cy, { size = Draw.px2size(Draw.S(20)), align = "right", color = Draw.DARK, maxw = inner * 0.62 })
    end
    cy = cy + Draw.S(38)
    -- Mode row
    local locked = in_session
    local mode_label = self.mode == Core.TEAMS and _("Teams: the other team makes the side call") or _("Co-op: the whole table plays together")
    Kit.button(self, bb, x + m, cy, inner, Draw.S(46), "", { style = locked and "disabled" or "outline", fn = function() self:toggleMode() end, tag = "mode" })
    Draw.text(bb, _("MODE"), x + m + Draw.S(16), cy + Draw.S(23), { size = Draw.px2size(Draw.S(20)), bold = true, align = "left", valign = "middle", color = locked and Draw.DARK or Draw.BLACK })
    Draw.text(bb, self.mode == Core.TEAMS and _("TEAMS") or _("CO-OP"), x + w - m - Draw.S(16), cy + Draw.S(23), { size = Draw.px2size(Draw.S(24)), bold = true, align = "right", valign = "middle", color = locked and Draw.DARK or Draw.BLACK })
    Kit.line(bb, locked and _("The mode is fixed until the session ends.") or mode_label, x + m, cy + Draw.S(52), inner, Draw.S(18), { align = "left", color = Draw.DARK })
    cy = cy + Draw.S(84)
    -- All-time numbers
    Draw.text(bb, _("ROUNDS ALL TIME"), x + m, cy, { size = Draw.px2size(Draw.S(22)), align = "left" })
    Draw.text(bb, tostring(rec.rounds), x + w - m, cy, { size = Draw.px2size(Draw.S(22)), bold = true, align = "right" })
    cy = cy + Draw.S(30)
    local avg = rec:averageTenths()
    Draw.text(bb, _("POINTS PER ROUND"), x + m, cy, { size = Draw.px2size(Draw.S(22)), align = "left" })
    Draw.text(bb, string.format("%d.%d", math.floor(avg / 10), avg % 10), x + w - m, cy, { size = Draw.px2size(Draw.S(22)), bold = true, align = "right" })
    cy = cy + Draw.S(38)
    -- Ornament: how far off, all time, filling what is left above the doors
    self:paintOrnament(bb, x + m, cy, inner, play_r.y - Draw.S(12) - cy, rec)

    Kit.button(self, bb, end_r.x, end_r.y, end_r.w, end_r.h, in_session and _("SEE THE SCORE SO FAR") or _("NO SCORE YET"), {
        style = in_session and "outline" or "disabled", fn = function() self:go("summary") end, tag = "summary" })
    Kit.button(self, bb, how_r.x, how_r.y, how_r.w, how_r.h, _("HOW TO PLAY"), { style = "outline", fn = function() self:go("howto") end, tag = "howto" })
    Kit.button(self, bb, play_r.x, play_r.y, play_r.w, play_r.h, in_session and string.format(_("PLAY ROUND %d"), s.round) or _("START"), {
        style = "solid", px = Draw.S(36), fn = function() self:startRound() end, tag = "play" })
end

function Wavelength:toggleMode()
    if self.session_started and self.session.round > 1 then return end
    self.mode = self.mode == Core.TEAMS and Core.COOP or Core.TEAMS
    self:updateStatus()
    self:save()
    self:refreshBody()
end

function Wavelength:paintOrnament(bb, x, y, w, h, rec)
    Draw.text(bb, _("HOW FAR OFF, ALL TIME"), x, y, { size = Draw.px2size(Draw.S(22)), bold = true, align = "left" })
    local top = y + Draw.S(34)
    local bh = h - Draw.S(34)
    Kit.brackets(bb, x, top, w, bh, Draw.S(16), Draw.S(3))
    local labels = { "0", "1", "2", "3-5", "6+" }
    local row_h = math.floor((bh - Draw.S(14)) / Core.BUCKET_COUNT)
    local mark, gap = Draw.S(14), Draw.S(6)
    local left = x + Draw.S(80)
    local room = x + w - Draw.S(80) - left
    local max_marks = math.floor(room / (mark + gap))
    local peak = rec:peak()
    for i = 1, Core.BUCKET_COUNT do
        local ry = top + Draw.S(7) + (i - 1) * row_h
        Draw.text(bb, labels[i], x + Draw.S(20), ry + row_h / 2, { size = Draw.px2size(Draw.S(20)), align = "left", valign = "middle" })
        local count = rec.buckets[i]
        local marks = 0
        if peak > 0 then
            marks = peak <= max_marks and count or math.ceil(count * max_marks / peak)
            if count > 0 and marks == 0 then marks = 1 end
        end
        for k = 0, marks - 1 do
            Draw.rect(bb, left + k * (mark + gap), ry + row_h / 2 - mark / 2, mark, mark, Draw.BLACK)
        end
        Draw.text(bb, tostring(count), x + w - Draw.S(20), ry + row_h / 2, { size = Draw.px2size(Draw.S(20)), align = "right", valign = "middle" })
    end
    if peak == 0 then
        Kit.line(bb, _("Rounds you play fill this in"), x, top + bh / 2 - Draw.S(12), w, Draw.S(22), { color = Draw.DARK })
    end
end

function Wavelength:paint_howto(bb, x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    Kit.fit(bb, _("HOW TO PLAY"), x + m, y + Draw.S(14), inner, Draw.S(56), { bold = true, align = "left" })
    local lines = {
        _("The clue-giver sees a hidden number from 1 to 20 and says ONE clue that sits there."),
        _("The guessers move the guess along the strip and lock it in."),
        _("The score is shared by the whole table. The device passes left each round. Round one is practice."),
        _("Guess where their words sit, not what you really think."),
    }
    local cy = y + Draw.S(90)
    for _i, line in ipairs(lines) do
        cy = cy + Kit.para(bb, line, x + m, cy, inner, Draw.S(26), { align = "left" }) + Draw.S(14)
    end
    cy = cy + Draw.S(6)
    Kit.rule(bb, x + m, cy, inner)
    cy = cy + Draw.S(14)
    Draw.text(bb, _("POINTS FOR THE ROUND"), x + m, cy, { size = Draw.px2size(Draw.S(24)), bold = true, align = "left" })
    cy = cy + Draw.S(42)
    local rows = scoreTable(bb, x + m, cy, inner, Draw.S(36), self.mode == Core.TEAMS)
    cy = cy + rows * Draw.S(36) + Draw.S(10)
    Kit.line(bb, _("Tap the scale to move the guess. LOCK IT IN when the table agrees."), x + m, cy, inner, Draw.S(20), { align = "left", color = Draw.DARK })
    bottomButton(self, bb, x + m, y + h - m - Draw.S(60), inner, Draw.S(60), _("BACK"), function() self:go("menu") end, "back", "outline")
end

function Wavelength:paint_passleft(bb, x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    local top = y + Draw.S(60)
    if self.abandoned then
        Kit.line(bb, _("Last round was abandoned"), x, top, w, Draw.S(30), { bold = true })
        Kit.line(bb, string.format(_("%d abandoned so far"), self.abandoned_count), x, top + Draw.S(36), w, Draw.S(22), { color = Draw.DARK })
    end
    local py = top + Draw.S(110)
    Kit.fit(bb, _("PASS THE DEVICE"), x + m, py, inner, Draw.S(60), { bold = true })
    local ly = py + Draw.S(90)
    Kit.triangle(bb, x + m + Draw.S(10), ly + Draw.S(10), Draw.S(90), Draw.S(90), "left")
    Draw.rect(bb, x + m + Draw.S(100), ly + Draw.S(55) - Draw.S(7), Draw.S(70), Draw.S(14), Draw.BLACK)
    Draw.text(bb, _("LEFT"), x + w / 2, ly, { size = Draw.px2size(Draw.S(120)), bold = true, align = "center" })
    local ry = ly + Draw.S(150)
    Kit.rule(bb, x + Draw.S(90), ry, w - Draw.S(180))
    Kit.line(bb, _("Whoever takes it gives the clue."), x, ry + Draw.S(18), w, Draw.S(28))
    Kit.line(bb, _("Everyone else, look away."), x, ry + Draw.S(62), w, Draw.S(34), { bold = true })
    local sy = ry + Draw.S(130)
    if self.practice_round then
        Kit.line(bb, _("PRACTICE ROUND"), x, sy, w, Draw.S(40), { bold = true })
        Kit.line(bb, _("This one does not count."), x, sy + Draw.S(46), w, Draw.S(24), { color = Draw.DARK })
    else
        local s = self.session
        Kit.line(bb, string.format(_("Round %d   %d point%s"), s.round, s.total, s.total == 1 and "" or "s"), x, sy, w, Draw.S(30))
    end
    bottomButton(self, bb, x + m, y + h - m - Draw.S(66), inner, Draw.S(66), _("I HAVE THE DEVICE"), function() self:deal() end, "ready")
end

function Wavelength:paint_pick(bb, x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    Kit.fit(bb, _("PICK ONE"), x + m, y + Draw.S(20), inner, Draw.S(60), { bold = true })
    if not self.practice_round then
        Kit.line(bb, string.format(_("Round %d"), self.session.round), x, y + Draw.S(86), w, Draw.S(22), { color = Draw.DARK })
    else
        Kit.line(bb, _("Practice round"), x, y + Draw.S(86), w, Draw.S(22), { color = Draw.DARK })
    end
    local card_h = Draw.S(230)
    local gap = Draw.S(24)
    local cy = y + Draw.S(140)
    for i = 1, self.dealt do
        local sp = self:spectrumAt(self.choice[i])
        local by = cy + (i - 1) * (card_h + gap)
        Draw.box(bb, x + m, by, inner, card_h, { fill = Draw.WHITE, border = math.max(4, Draw.S(3)), r = Draw.S(12) })
        endWord(bb, sp.top, x + m + Draw.S(24), by + Draw.S(22), inner - Draw.S(48), Draw.S(50), "center")
        -- a small strip between the two ends
        local sx, sw = x + m + Draw.S(60), inner - Draw.S(120)
        Draw.rect(bb, sx, by + card_h / 2 - 3, sw, 6, Draw.BLACK)
        Draw.rect(bb, sx, by + card_h / 2 - Draw.S(14), 6, Draw.S(28), Draw.BLACK)
        Draw.rect(bb, sx + sw - 6, by + card_h / 2 - Draw.S(14), 6, Draw.S(28), Draw.BLACK)
        endWord(bb, sp.bottom, x + m + Draw.S(24), by + card_h - Draw.S(72), inner - Draw.S(48), Draw.S(50), "center")
        Kit.hit(self, x + m, by, inner, card_h, function() self:pickSpectrum(i) end, "pick" .. i)
    end
    local hint_y = cy + self.dealt * (card_h + gap)
    Kit.line(bb, self.dealt < 2 and _("One left in the deck") or _("Tap one to choose it"), x, hint_y, w, Draw.S(26), { color = Draw.DARK })
    Kit.line(bb, _("The other goes back in the deck."), x, hint_y + Draw.S(34), w, Draw.S(22), { color = Draw.DARK })
end

local function eye(bb, cx, cy, size)
    local r = size / 2
    Draw.circle(bb, cx, cy, r, math.max(5, size / 14), Draw.BLACK)
    Draw.disc(bb, cx, cy, r * 0.45, Draw.BLACK)
    Draw.disc(bb, cx - r * 0.15, cy - r * 0.15, r * 0.14, Draw.WHITE)
end

function Wavelength:paint_peek(bb, x, y, w, h)
    local m = Draw.S(24)
    local wordh = Draw.S(52)
    local pad_h = Draw.S(84)
    local foot_h = Draw.S(62)
    local foot_y = y + h - m - foot_h
    local pad_y = foot_y - Draw.S(10) - pad_h
    local bottom_word_y = pad_y - Draw.S(8) - wordh
    local sp = self:spectrumAt(self.spectrum)
    local top_word_y = y + m
    endWord(bb, sp.top, x + m, top_word_y, w - 2 * m, wordh)
    local g = layout(x, y, w, h, (top_word_y - y) + wordh + Draw.S(8), (bottom_word_y - y) - Draw.S(8))
    drawScale(bb, g)
    endWord(bb, sp.bottom, x + m, bottom_word_y, w - 2 * m, wordh)
    local rcx = g.right_x + g.right_w / 2
    if self.peeking then
        drawBand(bb, g, self.target)
        Draw.text(bb, string.format("%d", self.target), rcx, g.board_top + Draw.S(10), { size = Draw.px2size(Draw.S(150)), bold = true, align = "center" })
        Kit.line(bb, _("THE NUMBER"), g.right_x, g.board_top + Draw.S(190), g.right_w, Draw.S(24), { bold = true })
    else
        eye(bb, rcx, g.board_top + Draw.S(100), Draw.S(120))
    end
    local lines = { _("Say one thing"), _("that sits"), _("exactly there."), "", _("Two either side"), _("still scores."), "", _("Only one."), _("Do not add to it.") }
    local ty = g.board_top + Draw.S(250)
    for i, line in ipairs(lines) do
        if line ~= "" then Kit.line(bb, line, g.right_x, ty + (i - 1) * Draw.S(30), g.right_w, Draw.S(24)) end
    end
    local label = self.peeking and _("TAP TO HIDE THE NUMBER") or (self.has_peeked and _("TAP TO SEE IT AGAIN") or _("TAP TO SEE THE NUMBER"))
    Kit.button(self, bb, x + m, pad_y, w - 2 * m, pad_h, label, {
        style = self.peeking and "solid" or "outline", fn = function() self:togglePeek() end, tag = "pad" })
    if self.has_peeked and not self.peeking then
        bottomButton(self, bb, x + m, foot_y, w - 2 * m, foot_h, _("I HAVE MY CLUE"), function() self:go("clue") end, "clue")
    else
        Kit.line(bb, self.peeking and _("Hide it before you go on") or _("Look at the number first"), x + m, foot_y + (foot_h - Draw.S(24)) / 2, w - 2 * m, Draw.S(24), { color = Draw.DARK })
    end
end

--- Tap to see the target, tap to hide it again (hiding takes a full refresh so nothing lingers).
function Wavelength:togglePeek()
    if self.peeking then
        self.peeking = false
        self:refresh("full")
    else
        self.peeking = true
        self.has_peeked = true
        self:refreshBody()
    end
end

function Wavelength:paint_clue(bb, x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    local cy = y + Draw.S(30)
    Kit.fit(bb, _("SAY IT OUT LOUD"), x + m, cy, inner, Draw.S(60), { bold = true })
    Kit.line(bb, _("The number is hidden now."), x, cy + Draw.S(74), w, Draw.S(26))
    Kit.line(bb, _("Everyone can look."), x, cy + Draw.S(108), w, Draw.S(26))
    local ry = cy + Draw.S(156)
    Kit.rule(bb, x + Draw.S(60), ry, w - Draw.S(120))
    local sp = self:spectrumAt(self.spectrum)
    endWord(bb, sp.top, x + m, ry + Draw.S(30), inner, Draw.S(70), "center")
    Draw.rect(bb, x + w / 2 - 3, ry + Draw.S(120), 6, Draw.S(110), Draw.BLACK)
    endWord(bb, sp.bottom, x + m, ry + Draw.S(250), inner, Draw.S(70), "center")
    local ty = ry + Draw.S(350)
    Kit.rule(bb, x + Draw.S(60), ty, w - Draw.S(120))
    Kit.line(bb, _("One clue. Take your time."), x, ty + Draw.S(20), w, Draw.S(26))
    Kit.line(bb, _("Repeat it. Do not add to it."), x, ty + Draw.S(56), w, Draw.S(26))
    Kit.line(bb, _("Then hands off the device."), x, ty + Draw.S(92), w, Draw.S(28), { bold = true })
    bottomButton(self, bb, x + m, y + h - m - Draw.S(66), inner, Draw.S(66), _("PUT IT ON THE TABLE"), function() self:go("dial") end, "table")
end

function Wavelength:dialGeometry(x, y, w, h)
    local m = Draw.S(24)
    local wordh = Draw.S(52)
    local lock_h = Draw.S(70)
    local lock_y = y + h - m - lock_h
    local top_word_y = y + m
    local bottom_word_y = lock_y - Draw.S(14) - wordh
    local g = layout(x, y, w, h, (top_word_y - y) + wordh + Draw.S(8), (bottom_word_y - y) - Draw.S(8))
    g.top_word_y, g.bottom_word_y, g.lock_y, g.lock_h, g.wordh = top_word_y, bottom_word_y, lock_y, lock_h, wordh
    return g
end

function Wavelength:paint_dial(bb, x, y, w, h)
    local g = self:dialGeometry(x, y, w, h)
    local m = g.m
    local sp = self:spectrumAt(self.spectrum)
    endWord(bb, sp.top, x + m, g.top_word_y, w - 2 * m, g.wordh)
    endWord(bb, sp.bottom, x + m, g.bottom_word_y, w - 2 * m, g.wordh)
    drawScale(bb, g)
    drawMarker(bb, g, self.guess)
    -- The strip is the only thing tapping moves: its column plus half a slot past either end.
    local zx = g.board_x - Draw.S(40)
    local zw = g.board_w + Draw.S(60)
    Kit.hit(self, zx, g.board_top - g.slot, zw, g.slot * K + 2 * g.slot, function(_lx, ly)
        local row = math.floor((ly - (g.board_top - y)) / g.slot)
        self:setGuess(math.max(1, math.min(K, K - row)))
    end, "strip")
    -- Right column
    local rx, rw = g.right_x, g.right_w
    local cy = g.board_top + Draw.S(4)
    Kit.line(bb, _("ONE GUESS"), rx, cy, rw, Draw.S(28), { bold = true })
    Kit.line(bb, _("FOR THE TABLE"), rx, cy + Draw.S(34), rw, Draw.S(28), { bold = true })
    Draw.text(bb, tostring(self.guess), rx + rw / 2, cy + Draw.S(86), { size = Draw.px2size(Draw.S(150)), bold = true, align = "center" })
    local hints = { _("Tap the scale"), _("to move the bar."), "", _("Page buttons"), _("move it one."), "", _("Guessers only."), _("Back pauses.") }
    local hy = cy + Draw.S(290)
    for i, line in ipairs(hints) do
        if line ~= "" then Kit.line(bb, line, rx, hy + (i - 1) * Draw.S(30), rw, Draw.S(24)) end
    end
    Kit.button(self, bb, rx, g.lock_y, rw, g.lock_h, _("LOCK IT IN"), { style = "solid", px = Draw.S(30), fn = function() self:lockIn() end, tag = "lock" })
end

function Wavelength:paint_call(bb, x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    local sp = self:spectrumAt(self.spectrum)
    local cy = y + Draw.S(30)
    Kit.fit(bb, string.format(_("YOU LOCKED %d"), self.guess), x + m, cy, inner, Draw.S(64), { bold = true })
    Kit.line(bb, _("Side call: is the number nearer"), x, cy + Draw.S(78), w, Draw.S(28))
    local by = cy + Draw.S(130)
    local function endButton(text, call, tag, height)
        Kit.button(self, bb, x + m, by, inner, height, text, { style = "outline", px = height * 0.3, fn = function() self:makeCall(call) end, tag = tag })
        by = by + height
    end
    if self.guess <= 1 or self.guess >= K then
        local at_top = self.guess >= K
        Kit.line(bb, string.format(at_top and _("Nothing is above %d.") or _("Nothing is below %d."), self.guess), x, by, w, Draw.S(28))
        by = by + Draw.S(50)
        endButton(at_top and sp.bottom or sp.top, at_top and Core.BOTTOM or Core.TOP, at_top and "call_bottom" or "call_top", Draw.S(180))
        Kit.line(bb, _("The only way left."), x, by + Draw.S(20), w, Draw.S(26), { color = Draw.DARK })
    else
        endButton(sp.top, Core.TOP, "call_top", Draw.S(140))
        Kit.line(bb, tostring(self.guess), x, by + Draw.S(12), w, Draw.S(60), { bold = true })
        by = by + Draw.S(84)
        endButton(sp.bottom, Core.BOTTOM, "call_bottom", Draw.S(140))
    end
    Kit.line(bb, _("The clue-giver stays out of this."), x, by + Draw.S(28), w, Draw.S(26), { color = Draw.DARK })
    if self.practice_round then
        Kit.line(bb, _("Practice round. Nothing scores."), x, y + h - Draw.S(80), w, Draw.S(26), { color = Draw.DARK })
    end
end

function Wavelength:paint_reveal(bb, x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    local miss = math.abs(self.guess - self.target)
    local verdict = self.practice_round and _("NO SCORE") or Core.DISTANCE_WORDS[math.min(miss, K - 1) + 1]
    local cap_h = Draw.S(70)
    Draw.box(bb, x + m, y + m, inner, cap_h, { fill = Draw.BLACK, r = Draw.S(24) })
    Kit.fit(bb, verdict, x + m + Draw.S(20), y + m + (cap_h - Draw.S(40)) / 2, inner - Draw.S(40), Draw.S(40), { bold = true, color = Draw.WHITE })
    local sp = self:spectrumAt(self.spectrum)
    local wordh = Draw.S(44)
    local next_h = Draw.S(64)
    local next_y = y + h - m - next_h
    local top_word_y = y + m + cap_h + Draw.S(10)
    local bottom_word_y = next_y - Draw.S(12) - wordh
    local g = layout(x, y, w, h, (top_word_y - y) + wordh + Draw.S(6), (bottom_word_y - y) - Draw.S(6))
    endWord(bb, sp.top, x + m, top_word_y, inner, wordh)
    drawScale(bb, g)
    drawBand(bb, g, self.target)
    drawGuessFrame(bb, g, self.guess)
    endWord(bb, sp.bottom, x + m, bottom_word_y, inner, wordh)
    local rx, rw = g.right_x, g.right_w
    local cy = g.board_top
    Draw.text(bb, string.format("+%d", self.last_points), rx + rw / 2, cy, { size = Draw.px2size(Draw.S(110)), bold = true, align = "center" })
    Kit.line(bb, self.practice_round and _("PRACTICE ROUND") or _("THIS ROUND"), rx, cy + Draw.S(130), rw, Draw.S(22), { bold = true })
    local ry = cy + Draw.S(172)
    local rh = Draw.S(34)
    -- Legend: outline is the guess, solid is the number.
    Draw.frame(bb, rx + 6, ry + rh / 2 - 8, Draw.S(26), 16, 4, Draw.BLACK)
    Draw.text(bb, string.format(_("GUESS %d"), self.guess), rx + Draw.S(38), ry + rh / 2, { size = Draw.px2size(Draw.S(22)), align = "left", valign = "middle" })
    Draw.rect(bb, rx + 6, ry + rh + 6 + rh / 2 - 8, Draw.S(26), 16, Draw.BLACK)
    Draw.text(bb, string.format(_("NUMBER %d"), self.target), rx + Draw.S(38), ry + rh + 6 + rh / 2, { size = Draw.px2size(Draw.S(22)), align = "left", valign = "middle" })
    local ty = ry + 2 * (rh + 6) + Draw.S(6)
    if self.mode == Core.TEAMS then
        Kit.line(bb, _("SIDE CALL"), rx, ty, rw, Draw.S(22), { bold = true })
        local line = miss == 0 and _("Not needed") or (self.practice_round and (self.call_was_right and _("Right") or _("Wrong"))
            or (self.call_was_right and _("Right  +1") or _("Wrong  +0")))
        Kit.line(bb, line, rx, ty + Draw.S(28), rw, Draw.S(24))
        ty = ty + Draw.S(68)
    end
    ty = ty + Draw.S(6)
    if self.practice_round then
        Kit.line(bb, _("POINTS FOR THE ROUND"), rx, ty, rw, Draw.S(20), { bold = true })
        scoreTable(bb, rx, ty + Draw.S(30), rw, Draw.S(28), self.mode == Core.TEAMS)
    else
        local s = self.session
        Kit.line(bb, string.format(_("ROUND %d"), s.round - 1), rx, ty, rw, Draw.S(26))
        Kit.line(bb, string.format(_("%d point%s"), s.total, s.total == 1 and "" or "s"), rx, ty + Draw.S(34), rw, Draw.S(30), { bold = true })
    end
    bottomButton(self, bb, x + m, next_y, inner, next_h, _("NEXT ROUND"), function() self:nextRound() end, "next")
end

function Wavelength:paint_paused(bb, x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    local s = self.session
    local cy = y + Draw.S(24)
    Kit.fit(bb, _("PAUSED"), x + m, cy, inner, Draw.S(64), { bold = true })
    local line = self.practice_round and _("Practice round")
        or string.format(_("Round %d   %d point%s"), s.round, s.total, s.total == 1 and "" or "s")
    Kit.line(bb, line, x, cy + Draw.S(80), w, Draw.S(28))
    local ty = cy + Draw.S(140)
    Kit.rule(bb, x + m, ty, inner)
    Draw.text(bb, _("POINTS FOR THE ROUND"), x + m, ty + Draw.S(14), { size = Draw.px2size(Draw.S(24)), bold = true, align = "left" })
    local rows = scoreTable(bb, x + m, ty + Draw.S(56), inner, Draw.S(36), self.mode == Core.TEAMS)
    local by = ty + Draw.S(56) + rows * Draw.S(36) + Draw.S(20)
    bottomButton(self, bb, x + m, by, inner, Draw.S(70), _("RESUME THE ROUND"), function() self:go(self.paused_from) end, "resume")
    local ay = by + Draw.S(100)
    Kit.line(bb, _("Abandoning scraps this round. The next"), x + m, ay, inner, Draw.S(22), { align = "left" })
    Kit.line(bb, _("player gets a new number, and the pass"), x + m, ay + Draw.S(30), inner, Draw.S(22), { align = "left" })
    Kit.line(bb, _("screen says so."), x + m, ay + Draw.S(60), inner, Draw.S(22), { align = "left" })
    if self.abandoned_count > 0 then
        Kit.line(bb, string.format(_("%d abandoned so far"), self.abandoned_count), x + m, ay + Draw.S(100), inner, Draw.S(24), { align = "left", bold = true })
    end
    bottomButton(self, bb, x + m, y + h - m - Draw.S(62), inner, Draw.S(62), _("ABANDON THIS ROUND"), function() self:abandon() end, "abandon", "outline")
end

function Wavelength:paint_summary(bb, x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    local s = self.session
    local cy = y + Draw.S(10)
    Draw.text(bb, tostring(s.total), x + w / 2, cy, { size = Draw.px2size(Draw.S(120)), bold = true, align = "center" })
    Kit.line(bb, s.total == 1 and _("POINT") or _("POINTS"), x, cy + Draw.S(122), w, Draw.S(36), { bold = true })
    local detail = s.scored_rounds > 0 and string.format(_("in %d scored round%s"), s.scored_rounds, s.scored_rounds == 1 and "" or "s") or _("No scored rounds yet")
    if self.abandoned_count > 0 then detail = detail .. string.format(_(", %d abandoned"), self.abandoned_count) end
    Kit.line(bb, detail, x, cy + Draw.S(166), w, Draw.S(24))
    local by = cy + Draw.S(206)
    Kit.rule(bb, x + m, by, inner)
    by = by + Draw.S(12)
    if s.scored_rounds > 0 then
        local avg, good = s:averageTenths(), Core.GOOD_TABLE_TENTHS
        Draw.text(bb, _("POINTS PER ROUND"), x + m, by, { size = Draw.px2size(Draw.S(22)), align = "left" })
        Draw.text(bb, string.format("%d.%d", math.floor(avg / 10), avg % 10), x + w - m, by, { size = Draw.px2size(Draw.S(22)), bold = true, align = "right" })
        by = by + Draw.S(30)
        Draw.text(bb, _("A GOOD TABLE"), x + m, by, { size = Draw.px2size(Draw.S(22)), align = "left" })
        Draw.text(bb, string.format("%d.%d", math.floor(good / 10), good % 10), x + w - m, by, { size = Draw.px2size(Draw.S(22)), bold = true, align = "right" })
        by = by + Draw.S(38)
    else
        Kit.line(bb, _("Only the practice round so far, and it does not score."), x + m, by, inner, Draw.S(22), { align = "left" })
        Kit.line(bb, _("Play one that does and the average appears here."), x + m, by + Draw.S(28), inner, Draw.S(22), { align = "left" })
        by = by + Draw.S(66)
    end
    local bh = Draw.S(56)
    local end_y = y + h - m - bh
    local play_h = Draw.S(62)
    local play_y = end_y - Draw.S(36) - Draw.S(8) - play_h
    self:paintOrnament(bb, x + m, by, inner, play_y - Draw.S(10) - by, self:record())
    Kit.line(bb, _("Ending clears this score. The all-time record is kept."), x + m, end_y - Draw.S(32), inner, Draw.S(20), { align = "left", color = Draw.DARK })
    Kit.button(self, bb, x + m, end_y, inner, bh, _("END THE SESSION"), { style = "outline", fn = function()
        self:startNewSession()
        self:go("menu")
    end, tag = "end" })
    bottomButton(self, bb, x + m, play_y, inner, play_h, string.format(_("PLAY ROUND %d"), s.round), function() self:go("passleft") end, "keep")
end

function Wavelength:paint_resume(bb, x, y, w, h)
    local m = Draw.S(24)
    local inner = w - 2 * m
    local s = self.session
    local cy = y + Draw.S(20)
    Kit.fit(bb, "WAVELENGTH", x + m, cy, inner, Draw.S(56), { bold = true, align = "left" })
    Kit.line(bb, _("A game was left unfinished."), x + m, cy + Draw.S(66), inner, Draw.S(24), { align = "left" })
    local ry = cy + Draw.S(106)
    Kit.rule(bb, x + m, ry, inner)
    local ty = ry + Draw.S(16)
    local row = Draw.S(34)
    Draw.text(bb, _("THAT GAME"), x + m, ty, { size = Draw.px2size(Draw.S(22)), align = "left" })
    Draw.text(bb, string.format(_("%d point%s in %d round%s"), s.total, s.total == 1 and "" or "s", s.scored_rounds, s.scored_rounds == 1 and "" or "s"),
        x + w - m, ty, { size = Draw.px2size(Draw.S(22)), align = "right", bold = true })
    if self.resume_minutes_ago and self.resume_minutes_ago >= 0 then
        local minutes = self.resume_minutes_ago
        local ago
        if minutes < 60 then ago = string.format(_("%d minute%s ago"), minutes, minutes == 1 and "" or "s")
        elseif minutes < 60 * 24 then ago = string.format(_("%d hour%s ago"), math.floor(minutes / 60), math.floor(minutes / 60) == 1 and "" or "s")
        else ago = string.format(_("%d day%s ago"), math.floor(minutes / 1440), math.floor(minutes / 1440) == 1 and "" or "s") end
        Draw.text(bb, _("LEFT"), x + m, ty + row, { size = Draw.px2size(Draw.S(22)), align = "left" })
        Draw.text(bb, ago, x + w - m, ty + row, { size = Draw.px2size(Draw.S(22)), align = "right", bold = true })
    end
    if self.resume_in_flight then
        Draw.text(bb, _("A round was already in play."), x + m, ty + 2 * row, { size = Draw.px2size(Draw.S(22)), align = "left" })
    end
    local qy = ty + 3 * row + Draw.S(14)
    Kit.rule(bb, x + m, qy, inner)
    Kit.fit(bb, _("IS THIS THE"), x + m, qy + Draw.S(20), inner, Draw.S(56), { bold = true, align = "left" })
    Kit.fit(bb, _("SAME GROUP?"), x + m, qy + Draw.S(86), inner, Draw.S(56), { bold = true, align = "left" })
    Kit.line(bb, _("If it is, carry on. The round and the score are waiting."), x + m, qy + Draw.S(160), inner, Draw.S(22), { align = "left" })
    local play_r = doorRects(x, y, w, h)
    local py = play_r.y
    bottomButton(self, bb, play_r.x, play_r.y, play_r.w, play_r.h, string.format(_("CARRY ON ROUND %d"), s.round), function() self:go(self.pending_view) end, "carry")
    local tail = py + play_r.h + Draw.S(14)
    Kit.line(bb, _("If it is not, start a new game. That drops the score above."), x + m, tail, inner, Draw.S(20), { align = "left" })
    Kit.line(bb, _("The all-time record is kept."), x + m, tail + Draw.S(28), inner, Draw.S(20), { align = "left", color = Draw.DARK })
    Kit.button(self, bb, x + m, y + h - m - Draw.S(50), inner, Draw.S(50), _("START A NEW GAME"), { style = "outline", fn = function()
        self:startNewSession()
        self:go("menu")
    end, tag = "fresh" })
end

-- Input --------------------------------------------------------------------------------------------

function Wavelength:onBodyTap(lx, ly)
    -- A double tap crosses screens on a slow panel, so a tap this soon after a change is swallowed.
    local since = self.now() - (self.entered or 0)
    if since >= 0 and since < self.settle_secs then return false end
    Kit.tap(self, lx, ly)
    return false
end

--- Page buttons nudge the guess on the dial; elsewhere they do nothing that could lose a round.
function Wavelength:onKeyNext()
    if self.view == "dial" then self:step(1) end
end

function Wavelength:onKeyPrev()
    if self.view == "dial" then self:step(-1) end
end

--- Back: the safe direction everywhere. In a round it opens the pause, never abandons.
function Wavelength:onShelfClose()
    local v = self.view
    if v == "resume" then
        self:close()
    elseif v == "reveal" then
        self:go("menu")
    elseif v == "paused" then
        self:go(self.paused_from)
    elseif v == "peek" or v == "clue" or v == "dial" or v == "call" then
        self.paused_from = v
        self:go("paused")
    elseif v ~= "menu" then
        self:go("menu")
    else
        self:close()
    end
    return true
end

function Wavelength:getMenuItems()
    local items = {}
    local v = self.view
    if v == "peek" or v == "clue" or v == "dial" or v == "call" then
        table.insert(items, { text = _("Pause the round"), callback = function() self:onShelfClose() end })
    end
    if v ~= "menu" and v ~= "resume" then
        table.insert(items, { text = _("Back to the menu"), callback = function() self:go("menu") end })
    end
    return items
end

return Wavelength
