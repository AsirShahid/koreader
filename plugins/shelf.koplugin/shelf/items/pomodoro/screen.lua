--[[--
Pomodoro screen. Port of CrossPlay's PomodoroActivity: a focus timer for 15, 25 or 60 minutes or your own
time, counting down inside a 12-segment ring.

Pages: Setup (the presets and Custom), Custom (an H:M:S keypad), Running, Paused, Alarm. Back steps out one
level: a session screen or the keypad returns to Setup, Setup leaves the app.

KOReader differences from the firmware:
  * Time is the wall clock, never a tick count. A running session stores when it ends, a paused one how much is
    left, and everything on screen is computed from the clock when it is painted: the reader's CPU can be in
    standby for minutes and scheduled ticks then fire late. `self.now_fn` (epoch ms) is injectable for tests.
  * Running holds the reader awake (UIManager:preventStandby, balanced with allowStandby), and so does the alarm
    while it "sounds". The Verta has no buzzer, so the alarm is the Alarm page with a full refresh, for 60 s at
    most. Paused and Setup let the reader sleep.
  * What the sleep screen should say ("Focus ends 3:25 PM", and that the reader stays awake while it runs) goes to
    shelf/lib/sleepstatus.lua. The lock only reads it.
  * save(): the chosen time and an unfinished session. A running session reopens running, a paused one paused,
    and one that ended while the app was closed opens on the Alarm page and says when it ended.
]]

local Core = require("shelf/items/pomodoro/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local SleepStatus = require("shelf/lib/sleepstatus")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local Pomodoro = GameScreen:extend{
    item_id = "pomodoro",
    title = _("Pomodoro"),
    rules = _([[A focus timer. Pick 15, 25 or 60 minutes, or Custom for your own time, then tap Start.

The time counts down inside a ring that empties clockwise, one segment for each twelfth of the session. The number changes every 5 seconds, rounded up, so it never reads 00:00 early.

Custom: tap Hours, Minutes or Seconds, then type digits. The first digit replaces the field, the next ones shift in like a calculator. DEL steps back one digit, CLR clears the field. The longest time is 99:59:59.

Pause keeps the time that is left; Resume carries on. End drops the session.

When the time is up the Alarm page shows. There is no beeper on this reader, so look for the page. Tap Done to go back to the start.

Back steps out one level: a session or the keypad goes back to the start, and the start screen leaves the app.

The timer keeps the reader awake while it runs, and the sleep screen shows when it ends. Closing the app does not stop it: open Pomodoro again and it carries on, or says when it ended.]]),
}

local PAGE_SETUP, PAGE_CUSTOM, PAGE_RUNNING, PAGE_PAUSED, PAGE_ALARM = "setup", "custom", "running", "paused", "alarm"

--- The wall clock in epoch milliseconds.
local function realClockMs()
    local time = require("ui/time")
    return math.floor(time.to_ms(time.realtime()))
end

-- State ---------------------------------------------------------------------------------------------

function Pomodoro:now()
    return (self.now_fn or realClockMs)()
end

function Pomodoro:twelve()
    return G_reader_settings ~= nil and G_reader_settings:isTrue("twelve_hour_clock") or false
end

function Pomodoro:setup()
    local saved = Store.load(self.item_id) or {}
    local sec = tonumber(saved.seconds)
    self.selected = (sec and sec >= 1 and sec <= Core.MAX_SECONDS) and math.floor(sec) or Core.DEFAULT_SECONDS
    self.entry = Core.Entry.new()
    self.timer = Core.Timer.new()
    self.page = PAGE_SETUP
    self.sounding = false
    self.standby_held = false
    self.ticks = 0
    self.shown_seconds = nil
    local now = self:now()
    local s = saved.session
    if type(s) == "table" then
        if s.state == "done" then
            local total, end_ms = tonumber(s.total_ms), tonumber(s.end_ms)
            if total and total > 0 and end_ms then
                self.alarm_seconds = math.floor(total / 1000)
                self.ended_ms = end_ms
                self.sounding = (now - end_ms) < Core.ALARM_MAX_MS
                self.page = PAGE_ALARM
            end
        else
            local t = Core.Timer.restore(s, now)
            if t then
                self.timer = t
                if t.running and t:finished(now) then
                    self:toAlarm(now)
                else
                    self.page = t.running and PAGE_RUNNING or PAGE_PAUSED
                    self.shown_seconds = t:shownSeconds(now)
                end
            end
        end
    end
    self:syncState()
end

function Pomodoro:save()
    self:checkEnd(self:now())
    local session
    if self.page == PAGE_RUNNING or self.page == PAGE_PAUSED then
        session = self.timer:snapshot()
        if session then session.state = self.page end
    elseif self.page == PAGE_ALARM and self.ended_ms then
        session = { state = "done", total_ms = (self.alarm_seconds or 0) * 1000, end_ms = self.ended_ms }
    end
    Store.save(self.item_id, { seconds = self.selected, session = session })
end

--- Holds the reader awake while wanted; calls stay balanced however often this is told the same thing.
function Pomodoro:holdStandby(want)
    if want and not self.standby_held then
        UIManager:preventStandby()
        self.standby_held = true
    elseif not want and self.standby_held then
        UIManager:allowStandby()
        self.standby_held = false
    end
end

--- Brings the sleep status, the standby hold and the tick timer in line with the current page.
function Pomodoro:syncState()
    local page = self.page
    if page == PAGE_RUNNING then
        SleepStatus.set(self.item_id, Core.statusSpec("running", {
            end_ms = self.timer:endMs(), twelve = self:twelve(),
            ends_fmt = _("Focus ends %s"), done_fmt = _("Focus done at %s"),
        }))
        self:holdStandby(true)
    elseif page == PAGE_PAUSED then
        SleepStatus.set(self.item_id, Core.statusSpec("paused", {
            left_seconds = self.timer:shownSeconds(self:now()), paused_fmt = _("Focus paused, %s left"),
        }))
        self:holdStandby(false)
    elseif page == PAGE_ALARM then
        SleepStatus.set(self.item_id, Core.statusSpec("alarm", {
            end_ms = self.ended_ms, twelve = self:twelve(), done_fmt = _("Focus done at %s"), sounding = self.sounding,
        }))
        self:holdStandby(self.sounding)
    else
        SleepStatus.clear(self.item_id)
        self:holdStandby(false)
    end
    self:schedule()
end

--- The alarm begins: the timer's end passed at `ended_ms` (its own end, not "now", so a late wake knows).
function Pomodoro:toAlarm(now)
    local ended = self.timer:endMs() or now
    self.alarm_seconds = math.floor(self.timer.totalMs / 1000)
    self.ended_ms = ended
    self.sounding = (now - ended) < Core.ALARM_MAX_MS
    self.timer = Core.Timer.new()
    self.page = PAGE_ALARM
    self:syncState()
end

--- When the running timer's end has passed, switches to the Alarm page. Returns true if it did.
function Pomodoro:checkEnd(now)
    if self.page == PAGE_RUNNING and self.timer:finished(now) then
        self:toAlarm(now)
        return true
    end
    return false
end

function Pomodoro:setPage(page)
    self.page = page
    self:syncState()
end

-- Ticks ---------------------------------------------------------------------------------------------

--- Schedules the next tick: when the shown number next changes while running, or when the alarm stops
-- "sounding". The delay comes from the clock; the tick itself recomputes everything from the clock again.
function Pomodoro:schedule()
    if self.tick_fn then
        self:cancel(self.tick_fn)
        self.tick_fn = nil
    end
    local now = self:now()
    local ms
    if self.page == PAGE_RUNNING then
        ms = Core.msToNextStep(self.timer:remainingMs(now))
    elseif self.page == PAGE_ALARM and self.sounding then
        ms = Core.ALARM_MAX_MS - (now - self.ended_ms)
    else
        return
    end
    self.tick_fn = self:later(math.max(0.2, ms / 1000) + 0.05, function()
        self.tick_fn = nil
        self:tick()
    end)
end

function Pomodoro:tick()
    local now = self:now()
    local asleep = SleepStatus.isAsleep()
    if self.page == PAGE_RUNNING then
        if self:checkEnd(now) then
            if not asleep then self:refresh("full") end
        else
            local shown = self.timer:shownSeconds(now)
            -- Asleep: nothing is looked at, so skip the repaint; it is recomputed when the reader wakes.
            if shown ~= self.shown_seconds and not asleep then
                self.shown_seconds = shown
                self.ticks = self.ticks + 1
                self:refreshBody(self.ticks % Core.DEEP_CLEAN_EVERY_TICKS == 0 and "partial" or "fast")
            end
        end
    elseif self.page == PAGE_ALARM and self.sounding and now - self.ended_ms >= Core.ALARM_MAX_MS then
        self.sounding = false
        self:syncState()   -- lets the reader sleep again
    end
    self:schedule()
end

--- After the reader wakes: the page may be out of date (a tick skipped while asleep, the alarm came and went).
function Pomodoro:onResume()
    if self.page == PAGE_RUNNING or self.page == PAGE_ALARM or self.page == PAGE_PAUSED then
        self:checkEnd(self:now())
        self.shown_seconds = nil
        self:syncState()
        self:refresh("ui")
    end
end

function Pomodoro:onCloseWidget()
    self:holdStandby(false)
    SleepStatus.clear(self.item_id)
    GameScreen.onCloseWidget(self)
end

-- Actions -------------------------------------------------------------------------------------------

function Pomodoro:press(act)
    local now = self:now()
    local digit = act:match("^digit(%d)$")
    if digit then
        self.entry:digit(tonumber(digit))
    elseif act == "p15" then self.selected = 15 * 60
    elseif act == "p25" then self.selected = 25 * 60
    elseif act == "p60" then self.selected = 60 * 60
    elseif act == "custom" then
        self.entry:setSeconds(self.selected)
        self.entry:select(Core.MINUTES)
        self:setPage(PAGE_CUSTOM)
    elseif act == "start" then
        self.timer = Core.Timer.new()
        self.timer:start(self.selected, now)
        self.shown_seconds = self.timer:shownSeconds(now)
        self.ticks = 0
        self:setPage(PAGE_RUNNING)
    elseif act == "hours" then self.entry:select(Core.HOURS)
    elseif act == "minutes" then self.entry:select(Core.MINUTES)
    elseif act == "seconds" then self.entry:select(Core.SECONDS)
    elseif act == "clear" then self.entry:clear()
    elseif act == "delete" then self.entry:backspace()
    elseif act == "use" then
        local s = self.entry:seconds()
        if s == 0 then return end              -- nothing to count down: stay on the keypad
        self.selected = s
        self:setPage(PAGE_SETUP)
    elseif act == "pause" then
        self.timer:pause(now)
        self.shown_seconds = self.timer:shownSeconds(now)
        self:setPage(PAGE_PAUSED)
    elseif act == "resume" then
        self.timer:resume(now)
        self:setPage(PAGE_RUNNING)
    elseif act == "end" then
        self.timer = Core.Timer.new()
        self:setPage(PAGE_SETUP)
    elseif act == "dismiss" then
        self.sounding = false
        self:setPage(PAGE_SETUP)
    end
end

--- Back steps out one level. Returns true if it did; false on Setup, which leaves the app.
function Pomodoro:back()
    if self:checkEnd(self:now()) then
        self:refresh("full")
        return true
    end
    if self.page == PAGE_SETUP then return false end
    if self.page == PAGE_CUSTOM then
        self:setPage(PAGE_SETUP)      -- discards the typing rather than applying it
    else
        self:press(self.page == PAGE_ALARM and "dismiss" or "end")
    end
    self:refreshBody()
    return true
end

function Pomodoro:onShelfClose()
    if not self:back() then self:close() end
    return true
end

-- Layout --------------------------------------------------------------------------------------------

local function dims(w, h)
    local d = {
        margin = Draw.S(12), gap = Draw.S(8), bar = Draw.S(62), stroke = math.max(3, Draw.S(1.6)),
        label_h = Draw.S(20), time_h = Draw.S(62), rule = math.max(3, Draw.S(2)),
    }
    d.bar_y = h - d.margin - d.bar
    d.full = w - 2 * d.margin
    d.area_bottom = d.bar_y - d.gap     -- above the button bar
    return d
end

--- The buttons of the current page, body-local: { x, y, w, h, label, act, filled, field }.
function Pomodoro:layout(w, h)
    local d = dims(w, h)
    local btns = {}
    local function add(x, y, bw, bh, label, act, filled, extra)
        local b = { x = x, y = y, w = bw, h = bh, label = label, act = act, filled = filled or false }
        for k, v in pairs(extra or {}) do b[k] = v end
        btns[#btns + 1] = b
    end
    local page = self.page
    if page == PAGE_SETUP then
        d.rule_y = d.margin + d.label_h + d.gap * 2 + d.time_h + d.gap * 2
        local rows_top = d.rule_y + d.rule + d.gap * 2
        local row_h = math.floor((d.bar_y - d.gap - rows_top - 3 * d.gap) / 4)
        local s = self.selected
        local labels = { _("15 MIN"), _("25 MIN"), _("60 MIN"), _("CUSTOM") }
        local acts = { "p15", "p25", "p60", "custom" }
        for i = 1, 4 do
            local filled = (i == 1 and s == 900) or (i == 2 and s == 1500) or (i == 3 and s == 3600)
                or (i == 4 and s ~= 900 and s ~= 1500 and s ~= 3600)
            add(d.margin, rows_top + (i - 1) * (row_h + d.gap), d.full, row_h, labels[i], acts[i], filled,
                { px = math.min(row_h * 0.4, Draw.S(26)) })
        end
        add(d.margin, d.bar_y, d.full, d.bar, _("START"), "start", true)
    elseif page == PAGE_CUSTOM then
        local third = math.floor((d.full - 2 * d.gap) / 3)
        d.third = third
        d.field_h = Draw.S(55)
        d.cap_h = Draw.S(20)
        local accts = { "hours", "minutes", "seconds" }
        for i = 1, 3 do
            add(d.margin + (i - 1) * (third + d.gap), d.margin, third, d.field_h,
                string.format("%02d", self.entry.value[i]), accts[i], self.entry.active == i,
                { px = d.field_h * 0.6, field = i })
        end
        local key_top = d.margin + d.field_h + d.cap_h + d.gap
        local key_h = math.floor((d.bar_y - d.gap - key_top - 3 * d.gap) / 4)
        local keys = { "1", "2", "3", "4", "5", "6", "7", "8", "9", _("CLR"), "0", _("DEL") }
        for i = 1, 12 do
            local act = i == 10 and "clear" or i == 12 and "delete" or ("digit" .. keys[i])
            add(d.margin + ((i - 1) % 3) * (third + d.gap), key_top + math.floor((i - 1) / 3) * (key_h + d.gap),
                third, key_h, keys[i], act, false, { px = math.min(key_h * 0.45, Draw.S(30)) })
        end
        add(d.margin, d.bar_y, d.full, d.bar, _("USE THIS TIME"), "use", true)
    elseif page == PAGE_RUNNING then
        add(d.margin, d.bar_y, d.full, d.bar, _("PAUSE"), "pause", true)
    elseif page == PAGE_PAUSED then
        local half = math.floor((d.full - d.gap) / 2)
        add(d.margin, d.bar_y, half, d.bar, _("END"), "end", false)
        add(d.margin + half + d.gap, d.bar_y, half, d.bar, _("RESUME"), "resume", true)
    else
        add(d.margin, d.bar_y, d.full, d.bar, _("DONE"), "dismiss", true)
    end
    return btns, d
end

-- Drawing -------------------------------------------------------------------------------------------

local function fillPolygon(bb, xs, ys)
    local n = #xs
    local ymin, ymax = math.huge, -math.huge
    for i = 1, n do
        if ys[i] < ymin then ymin = ys[i] end
        if ys[i] > ymax then ymax = ys[i] end
    end
    for y = math.ceil(ymin - 0.5), math.floor(ymax - 0.5) do
        local yc = y + 0.5
        local cross = {}
        for i = 1, n do
            local j = i % n + 1
            local y0, y1 = ys[i], ys[j]
            if (y0 <= yc and y1 > yc) or (y1 <= yc and y0 > yc) then
                cross[#cross + 1] = xs[i] + (yc - y0) * (xs[j] - xs[i]) / (y1 - y0)
            end
        end
        table.sort(cross)
        for k = 1, #cross - 1, 2 do
            local xa, xb = math.floor(cross[k] + 0.5), math.floor(cross[k + 1] + 0.5)
            if xb > xa then Draw.rect(bb, xa, y, xb - xa, 1, Draw.BLACK) end
        end
    end
end

local function outlinePolygon(bb, xs, ys, t)
    local n = #xs
    for i = 1, n do
        local j = i % n + 1
        Draw.line(bb, xs[i], ys[i], xs[j], ys[j], t, Draw.BLACK)
    end
end

--- The 12-segment ring, a lit segment solid and a spent one an outline. It empties clockwise from 12 o'clock.
function Pomodoro:drawRing(bb, cx, cy, outer, weight, lit)
    local n = Core.RING_SEGMENTS
    local span = 360 / n
    local gap_deg = 3
    local t = math.max(4, Draw.S(2))
    for i = 0, n - 1 do
        local xs, ys = Core.ringPolygon(cx, cy, outer, outer - weight, i * span + gap_deg / 2, (i + 1) * span - gap_deg / 2, 6)
        if i >= n - lit then fillPolygon(bb, xs, ys) else outlinePolygon(bb, xs, ys, t) end
    end
end

local function drawButton(bb, x, y, b, d)
    if b.filled then
        Draw.rect(bb, x + b.x, y + b.y, b.w, b.h, Draw.BLACK)
    else
        Draw.frame(bb, x + b.x, y + b.y, b.w, b.h, d.stroke, Draw.BLACK)
    end
    local px = b.px or math.min(b.h * 0.42, Draw.S(30))
    Draw.text(bb, b.label, x + b.x + b.w / 2, y + b.y + b.h / 2, {
        size = Draw.px2size(px), bold = true, align = "center", valign = "middle",
        color = b.filled and Draw.WHITE or Draw.BLACK,
    })
end

local function drawTime(bb, seconds, x, y, boxw, boxh, align)
    local text = Core.formatClock(seconds)
    local size = Draw.fitSize(text, boxw, boxh, { bold = true, max = Draw.px2size(boxh) })
    local tx = align == "center" and x + boxw / 2 or x
    Draw.text(bb, text, tx, y + boxh / 2, { size = size, bold = true, align = align or "left", valign = "middle" })
end

local function endedText(ended_ms, twelve)
    local s = math.ceil(ended_ms / 1000)
    local clock = Core.timeOfDay(s, twelve)
    if os.date("%Y%m%d", s) ~= os.date("%Y%m%d") then
        return string.format(_("Ended %s, %s"), os.date("%b %d", s), clock)
    end
    return string.format(_("Ended %s"), clock)
end

--- The ring's centre (body-local), outer radius and thickness: centred between the top and the button bar.
function Pomodoro:ringGeometry(w, h)
    local d = dims(w, h)
    local top = d.margin
    local outer = math.floor(math.min(w / 2 - d.margin, (d.area_bottom - top) / 2 - d.margin))
    return w / 2, top + (d.area_bottom - top) / 2, outer, math.floor(outer * 0.19)
end

function Pomodoro:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    local now = self:now()
    if self:checkEnd(now) then
        -- The end passed while nothing was ticking (standby): this paint shows the Alarm page, then a full refresh.
        self:later(0, function() self:refresh("full") end)
    end
    local btns, d = self:layout(w, h)
    local page = self.page
    local small = Draw.px2size(d.label_h)

    if page == PAGE_SETUP then
        Draw.text(bb, _("FOCUS FOR"), x + d.margin, y + d.margin, { size = small, bold = true })
        drawTime(bb, self.selected, x + d.margin, y + d.margin + d.label_h + d.gap * 2, d.full, d.time_h, "left")
        Draw.rect(bb, x + d.margin, y + d.rule_y, d.full, d.rule, Draw.BLACK)
    elseif page == PAGE_CUSTOM then
        for i = 1, 3 do
            local names = { _("HRS"), _("MIN"), _("SEC") }
            Draw.text(bb, names[i], x + d.margin + (i - 1) * (d.third + d.gap) + d.third / 2,
                y + d.margin + d.field_h + d.gap / 2, { size = Draw.px2size(d.cap_h * 0.85), bold = true, align = "center" })
        end
    elseif page == PAGE_RUNNING or page == PAGE_PAUSED then
        local gcx, gcy, outer, weight = self:ringGeometry(w, h)
        local cx, cy = x + gcx, y + gcy
        local inner = outer - weight
        local shown = self.timer:shownSeconds(now)
        self.shown_seconds = shown
        local lit = Core.ringSegmentsLeft(shown, math.floor(self.timer.totalMs / 1000), Core.RING_SEGMENTS)
        self:drawRing(bb, cx, cy, outer, weight, lit)
        local time_h = math.floor(inner * 0.46)
        local label_h = math.floor(inner * 0.16)
        local label = page == PAGE_PAUSED and _("PAUSED") or _("FOCUS")
        Draw.text(bb, label, cx, cy - time_h / 2 - d.gap, { size = Draw.px2size(label_h), bold = true, align = "center", valign = "bottom" })
        drawTime(bb, shown, cx - inner * 0.78, cy - time_h / 2, inner * 1.56, time_h, "center")
        if page == PAGE_RUNNING then
            local ends = string.format(_("Ends %s"), Core.timeOfDay(math.ceil(self.timer:endMs() / 1000), self:twelve()))
            Draw.text(bb, ends, cx, cy + time_h / 2 + d.gap, { size = Draw.px2size(label_h * 0.9), align = "center" })
        end
    else
        -- Alarm: a heavy frame, the label, the length that ran, a rule and when it ended (bigger than elsewhere).
        Draw.frame(bb, x + d.margin, y + d.margin, d.full, d.area_bottom - d.margin, Draw.S(5), Draw.BLACK)
        local label_h, time_h, note_h = Draw.S(30), Draw.S(92), Draw.S(26)
        local block_h = label_h + d.gap * 3 + time_h + d.gap * 3 + d.rule + d.gap * 3 + note_h
        local ty = y + d.margin + (d.area_bottom - d.margin - block_h) / 2
        local cx = x + w / 2
        Draw.text(bb, _("TIME'S UP"), cx, ty, { size = Draw.px2size(label_h), bold = true, align = "center" })
        ty = ty + label_h + d.gap * 3
        drawTime(bb, self.alarm_seconds or 0, x + d.margin * 3, ty, d.full - d.margin * 4, time_h, "center")
        ty = ty + time_h + d.gap * 3
        Draw.rect(bb, x + d.margin * 3, ty, d.full - d.margin * 4, d.rule, Draw.BLACK)
        ty = ty + d.rule + d.gap * 3
        Draw.text(bb, endedText(self.ended_ms or now, self:twelve()), cx, ty, { size = Draw.px2size(note_h), align = "center" })
    end
    for _i, b in ipairs(btns) do drawButton(bb, x, y, b, d) end
end

-- Input ---------------------------------------------------------------------------------------------

function Pomodoro:onBodyTap(lx, ly, w, h)
    if self:checkEnd(self:now()) then
        self:refresh("full")          -- the end passed under the finger: show the Alarm page, ignore the tap
        return false
    end
    local btns = self:layout(w, h)
    for _i, b in ipairs(btns) do
        if lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h then
            local before = self.page
            self:press(b.act)
            if self.page == PAGE_ALARM and before ~= PAGE_ALARM then self:refresh("full") return false end
            return true
        end
    end
    return false
end

return Pomodoro
