-- UI test for Pomodoro in headless KOReader, with an injected wall clock.
--   KO_HOME_DIR=$(mktemp -d ...) KO_DISPLAY=:971 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/pomodoro_ui_test.lua <shots dir> 240
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/pomodoro/core")
local SleepStatus = require("shelf/lib/sleepstatus")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen

Store.clear("pomodoro")
SleepStatus.reset()

-- The injected clock: epoch ms, only moves when the test moves it. Set on the class so setup() sees it too.
local Pomodoro = require("shelf/items/pomodoro/screen")
local clock = { ms = math.floor(os.time() / 60) * 60000 + 7000 }   -- a little past a whole minute
Pomodoro.now_fn = function() return clock.ms end
local function advance(seconds) clock.ms = clock.ms + seconds * 1000 end

-- Count preventStandby / allowStandby calls that come from the Pomodoro files (and still call through).
local counts = { prevent = 0, allow = 0 }
for _i, name in ipairs({ "preventStandby", "allowStandby" }) do
    local orig = UIManager[name]
    local key = name == "preventStandby" and "prevent" or "allow"
    UIManager[name] = function(self, ...)
        local src = debug.getinfo(2, "S").short_src or ""
        if src:find("pomodoro", 1, true) then counts[key] = counts[key] + 1 end
        return orig(self, ...)
    end
end
local function balanced(want_held)
    return counts.prevent - counts.allow == (want_held and 1 or 0)
end

local S
local function btn(act)
    local w, h = S:bodySize()
    for _i, b in ipairs((S:layout(w, h))) do if b.act == act then return b end end
end
local function tapAct(act)
    local b = btn(act)
    if not b then H.check("button for " .. act .. " exists", false) return end
    H.tapBody(b.x + b.w / 2, b.y + b.h / 2)
end
local function entry() return SleepStatus.entries.pomodoro end
local function twelve() return S:twelve() end
local function clockText(ms) return Core.timeOfDay(math.ceil(ms / 1000), twelve()) end
local function isOpen(w)
    for _i, e in ipairs(UIManager._window_stack) do if e.widget == w then return true end end
    return false
end
-- Grey value (0 black .. 255 white) of a body-local pixel, after a repaint.
local function pixel(lx, ly)
    UIManager:forceRePaint()
    local b = S.body_dimen
    return Screen.bb:getPixel(math.floor(b.x + lx), math.floor(b.y + ly)):getColor8().a
end
-- The middle of ring segment i (0 = just right of 12 o'clock), body-local.
local function segmentCentre(i)
    local w, h = S:bodySize()
    local cx, cy, outer, weight = S:ringGeometry(w, h)
    local a = (i + 0.5) * 30 * math.pi / 180
    local r = outer - weight / 2
    return cx + r * math.sin(a), cy - r * math.cos(a)
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found
        for _i, d in ipairs(shelf:items("apps")) do if d.id == "pomodoro" then found = d end end
        H.check("Pomodoro is listed under Apps", found ~= nil and found.title == "Pomodoro", found and found.title)
        shelf:showFolder("apps")
    end },
    { 1, function()
        H.shot("po-00-apps-shelf")
        H.closeDialogs()
        S = H.open("pomodoro")
        H.check("screen opened on Setup", S and S.item_id == "pomodoro" and S.page == "setup")
        H.check("default is 25 minutes", S.selected == 1500)
        H.check("Setup leaves no sleep status", entry() == nil)
        H.check("Setup does not hold the reader awake", balanced(false) and counts.prevent == 0)
        H.shot("po-01-setup")
        tapAct("p15")
        H.check("15 MIN preset picks 900 s", S.selected == 900)
        tapAct("p60"); H.check("60 MIN preset picks 3600 s", S.selected == 3600)
        tapAct("p15")
    end },
    { 0.5, function()
        -- Start the 15 minute preset.
        local start_ms = clock.ms
        tapAct("start")
        H.check("Start goes to Running", S.page == "running")
        H.check("shows 15:00 and a full ring", S.shown_seconds == 900 and Core.ringSegmentsLeft(S.shown_seconds, 900, 12) == 12, S.shown_seconds)
        local e = entry()
        local end_s = math.ceil((start_ms + 900000) / 1000)
        H.check("status text 'Focus ends <time>'", e and e.text == "Focus ends " .. Core.timeOfDay(end_s, twelve()), e and e.text)
        H.check("status until_time is the end epoch", e and e.until_time == end_s, e and e.until_time)
        H.check("status after_text 'Focus done at <time>'", e and e.after_text == "Focus done at " .. Core.timeOfDay(end_s, twelve()), e and e.after_text)
        H.check("status holds the reader awake", e and e.awake == true)
        H.check("Running called preventStandby once", counts.prevent == 1 and counts.allow == 0, counts.prevent .. "/" .. counts.allow)
        H.check("sleep registry says awake", SleepStatus.state(os.time()).awake == "pomodoro")
        H.check("a tick is scheduled", S.tick_fn ~= nil)
        local x, y = segmentCentre(11)
        H.check("segment 11 (last before 12) is lit", pixel(x, y) < 40, pixel(x, y))
        x, y = segmentCentre(0)
        H.check("segment 0 is lit at the start", pixel(x, y) < 40, pixel(x, y))
        H.shot("po-02-running-start")
    end },
    { 0.5, function()
        -- Five minutes in (clock moves, the tick recomputes from the clock).
        advance(300)
        S:tick()
        H.check("after 5 min: shows 10:00", S.shown_seconds == 600, S.shown_seconds)
        local lit = Core.ringSegmentsLeft(600, 900, 12)
        H.check("after 5 min: 8 segments lit", lit == 8, lit)
        local x, y = segmentCentre(0)
        H.check("segment 0 has gone out (inside is white)", pixel(x, y) > 215, pixel(x, y))
        x, y = segmentCentre(3)
        H.check("segment 3 has gone out", pixel(x, y) > 215, pixel(x, y))
        x, y = segmentCentre(4)
        H.check("segment 4 is still lit", pixel(x, y) < 40, pixel(x, y))
        x, y = segmentCentre(11)
        H.check("segment 11 is still lit", pixel(x, y) < 40, pixel(x, y))
        H.shot("po-03-running-mid")
        -- A late tick (standby): 2 s later by the clock, the display rounds up to the 5 s step.
        advance(2)
        S:tick()
        H.check("598 s left shows 600 (rounded up)", S.shown_seconds == 600, S.shown_seconds)
        advance(3)
        S:tick()
        H.check("595 s left shows 595", S.shown_seconds == 595, S.shown_seconds)
    end },
    { 0.5, function()
        -- Pause.
        tapAct("pause")
        H.check("Pause goes to Paused", S.page == "paused")
        local e = entry()
        H.check("paused status text", e and e.text == "Focus paused, 09:55 left", e and e.text)
        H.check("paused status has no awake and no until_time", e and e.awake == nil and e.until_time == nil)
        H.check("Pause allowed standby again (balanced)", balanced(false) and counts.prevent == 1, counts.prevent .. "/" .. counts.allow)
        H.check("sleep registry no longer awake", SleepStatus.state(os.time()).awake == nil)
        advance(600)    -- ten minutes pass while paused
        S:tick()
        S:refreshBody()
        H.check("paused time does not move with the clock", S.timer:remainingMs(clock.ms) == 595000)
        H.shot("po-04-paused")
        -- Resume.
        tapAct("resume")
        H.check("Resume goes to Running", S.page == "running")
        local end_ms = clock.ms + 595000
        e = entry()
        H.check("resumed status: new end", e and e.until_time == math.ceil(end_ms / 1000) and e.awake == true and e.text == "Focus ends " .. clockText(end_ms), e and e.text)
        H.check("Resume called preventStandby again", counts.prevent == 2 and counts.allow == 1, counts.prevent .. "/" .. counts.allow)
        S.end_ms_test = end_ms
    end },
    { 0.5, function()
        local end_ms = S.end_ms_test
        advance(595 - 3)
        S:tick()
        H.check("3 s before the end: still Running, shows 05", S.page == "running" and S.shown_seconds == 5, S.page .. " " .. tostring(S.shown_seconds))
        advance(4)
        S:tick()
        H.check("past the end: Alarm page", S.page == "alarm")
        local e = entry()
        H.check("alarm status: done at the end time", e and e.text == "Focus done at " .. clockText(end_ms), e and e.text)
        H.check("while it sounds the alarm holds off the idle lock (awake), no until_time", e and e.awake == true and e.until_time == nil)
        H.check("the alarm 'sounds' and holds the reader awake", S.sounding and counts.prevent - counts.allow == 1)
        H.check("registry shows the done line", SleepStatus.state(os.time()).lines[1] == e.text)
        H.shot("po-05-alarm")
        -- 60 s after the end the alarm stops sounding and the reader may sleep.
        advance(30)
        S:tick()
        H.check("30 s into the alarm: still sounding", S.sounding)
        advance(31)
        S:tick()
        H.check("past 60 s: alarm stops, standby allowed (balanced)", not S.sounding and balanced(false) and counts.prevent == 2, counts.prevent .. "/" .. counts.allow)
        H.check("... and the idle lock may come again (no awake)", entry() and entry().awake == nil and SleepStatus.state(os.time()).awake == nil)
        H.check("the Alarm page stays until dismissed", S.page == "alarm")
        tapAct("dismiss")
        H.check("Done returns to Setup", S.page == "setup" and S.selected == 900)
        H.check("Setup clears the sleep status", entry() == nil)
    end },
    { 0.5, function()
        -- A custom time through the keypad.
        tapAct("custom")
        H.check("Custom opens with the chosen time (00:15:00), minutes active", S.page == "custom" and S.entry:seconds() == 900 and S.entry.active == 2)
        H.check("Custom leaves no sleep status", entry() == nil)
        tapAct("digit4"); tapAct("digit5")
        H.check("typing 4 then 5 gives 45 minutes (first digit replaces)", S.entry.value[2] == 45, S.entry.value[2])
        tapAct("hours"); tapAct("digit1")
        tapAct("seconds"); tapAct("digit3"); tapAct("digit0")
        H.check("1 h 45 min 30 s", S.entry:seconds() == 3600 + 2700 + 30, S.entry:seconds())
        H.shot("po-06-custom")
        tapAct("delete"); tapAct("digit7")
        H.check("DEL then 7 completes the tens digit: 37 s", S.entry.value[3] == 37, S.entry.value[3])
        tapAct("minutes"); tapAct("digit9"); tapAct("digit9"); tapAct("digit9")
        H.check("a field holds two digits at most", S.entry.value[2] == 99, S.entry.value[2])
        tapAct("clear")
        H.check("CLR clears the active field", S.entry.value[2] == 0)
        tapAct("digit4"); tapAct("digit5")
        tapAct("use")
        H.check("USE THIS TIME returns to Setup with 1:45:37", S.page == "setup" and S.selected == 3600 + 2700 + 37, S.selected)
        H.shot("po-07-setup-custom")
    end },
    { 0.5, function()
        -- Back steps out one level.
        tapAct("custom")
        tapAct("digit1")
        H.key("Back")
        H.check("Back from the keypad returns to Setup", S.page == "setup" and isOpen(S))
        H.check("and discards what was typed", S.selected == 3600 + 2700 + 37)
        -- Zero time stays on the keypad.
        tapAct("custom")
        for _i, f in ipairs({ "hours", "minutes", "seconds" }) do tapAct(f); tapAct("clear") end
        tapAct("use")
        H.check("USE THIS TIME with 00:00:00 stays on the keypad", S.page == "custom")
        H.key("Back")
        -- Maximum.
        tapAct("custom")
        for _i, f in ipairs({ "hours", "minutes", "seconds" }) do tapAct(f); tapAct("digit9"); tapAct("digit9") end
        tapAct("use")
        H.check("99:99:99 is capped to 99:59:59", S.page == "setup" and S.selected == Core.MAX_SECONDS, S.selected)
        H.shot("po-08-setup-max")
        tapAct("p25")
        tapAct("start")
        H.check("Running 25 min", S.page == "running" and S.shown_seconds == 1500)
        H.check("standby held while running", counts.prevent - counts.allow == 1)
        H.key("Back")
        H.check("Back from Running ends the session, back to Setup", S.page == "setup" and isOpen(S))
        H.check("ending releases standby and clears the status", balanced(false) and entry() == nil, counts.prevent .. "/" .. counts.allow)
        tapAct("start")
        tapAct("pause")
        H.key("Back")
        H.check("Back from Paused returns to Setup", S.page == "setup" and entry() == nil)
        tapAct("start"); tapAct("pause"); tapAct("end")
        H.check("END from Paused returns to Setup", S.page == "setup" and entry() == nil)
    end },
    { 0.5, function()
        -- The end passes while nothing ticks (standby): the next paint finds it.
        tapAct("p15")
        tapAct("start")
        advance(901)
        S:refreshBody()
        UIManager:forceRePaint()
        H.check("a paint after the end switches to Alarm", S.page == "alarm")
        H.check("late by 1 s: sounding", S.sounding)
        H.key("Back")
        H.check("Back on the Alarm page dismisses it", S.page == "setup" and isOpen(S) and balanced(false))
        -- A tap that arrives after the end shows the Alarm instead of pausing.
        tapAct("start")
        advance(900 + 5)
        tapAct("pause")
        H.check("a tap after the end is not a Pause: Alarm shows", S.page == "alarm")
        advance(3600)
        S:tick()
        S:refreshBody()
        tapAct("dismiss")
        H.check("alarm left unseen for an hour: stale, never held awake", S.page == "setup" and balanced(false))
    end },
    { 0.5, function()
        -- Close while running, reopen: still running with the right time.
        tapAct("p15")
        tapAct("start")
        advance(100)
        S:tick()
        local end_ms = clock.ms + 800000
        S:close()
    end },
    { 0.5, function()
        H.check("closing cleared the sleep status", entry() == nil)
        H.check("closing released the standby hold (balanced)", balanced(false), counts.prevent .. "/" .. counts.allow)
        local saved = Store.load("pomodoro")
        H.check("saved: chosen time and a running session", saved and saved.seconds == 900 and saved.session and saved.session.state == "running"
            and saved.session.end_ms == clock.ms + 800000, saved and saved.session and tostring(saved.session.end_ms))
        advance(60)
        S = H.open("pomodoro")
        H.check("reopened: still Running", S.page == "running")
        H.check("with 740 s left (the closed time counted)", S.shown_seconds == 740, S.shown_seconds)
        H.check("status and standby are back", entry() and entry().awake == true and counts.prevent - counts.allow == 1)
        H.shot("po-09-reopened-running")
        tapAct("pause")
        S:close()
    end },
    { 0.5, function()
        advance(500)    -- paused sessions do not run down while closed
        S = H.open("pomodoro")
        H.check("reopened: a paused session stays Paused", S.page == "paused")
        H.check("with the same 740 s left", S.shown_seconds == 740 and S.timer:remainingMs(clock.ms) == 740000, S.shown_seconds)
        H.check("paused status restored, not awake", entry() and entry().text == "Focus paused, 12:20 left" and entry().awake == nil, entry() and entry().text)
        tapAct("resume")
        S:close()
    end },
    { 0.5, function()
        -- Ended while closed: opens on the Alarm page and says when it ended.
        local saved = Store.load("pomodoro")
        H.check("saved a running session again", saved.session and saved.session.state == "running")
        local ended = saved.session.end_ms
        advance(740 + 180)   -- three minutes after the end
        S = H.open("pomodoro")
        H.check("reopened after the end: Alarm page", S.page == "alarm")
        H.check("it says when it ended", S.ended_ms == ended)
        H.check("stale alarm (3 min): not sounding, reader not held", not S.sounding and balanced(false), counts.prevent .. "/" .. counts.allow)
        H.check("status: Focus done at <end time>", entry() and entry().text == "Focus done at " .. clockText(ended), entry() and entry().text)
        H.check("the length that ran is shown", S.alarm_seconds == 900)
        H.shot("po-10-ended-while-closed")
        S:close()
    end },
    { 0.5, function()
        H.check("closed on the Alarm page: status cleared", entry() == nil)
        S = H.open("pomodoro")
        H.check("the unseen alarm is still there next time", S.page == "alarm")
        tapAct("dismiss")
        S:close()
    end },
    { 0.5, function()
        S = H.open("pomodoro")
        H.check("after Done and close: opens on Setup with the last time", S.page == "setup" and S.selected == 900)
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("po-11-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("po-12-how-to")
        H.closeDialogs()
        -- Back on Setup leaves the app.
        H.key("Back")
    end },
    { 0.5, function()
        H.check("Back on Setup leaves the app", not isOpen(S))
        H.check("standby calls balanced at the end", counts.prevent == counts.allow, counts.prevent .. "/" .. counts.allow)
        H.check("no sleep status left behind", entry() == nil and #SleepStatus.state(os.time()).lines == 0)
        H.check("there were real holds to balance", counts.prevent >= 5, counts.prevent)
    end },
})
