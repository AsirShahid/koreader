--[[--
Learning steps on top of FSRS, port of CrossPlay's StudyScheduler.cpp.

FSRS says how many days until a card returns. The steps say what happens in the next ten minutes:
a new card walks a short list (often 1m then 10m) before graduating to day-scale intervals, and a
lapsed card walks the relearning list. Card states match Anki and cards.dat: 0 new, 1 learning,
2 review, 3 relearning, 4 suspended.

A card is a table { id, stability, difficulty, due, last, reps, lapses, state, step, due_minute }
(see deck.lua). answer() returns an outcome and never changes its input.
]]

local Fsrs = require("shelf/items/study/fsrs")

local Scheduler = {}
Scheduler.__index = Scheduler

local NEW, LEARNING, REVIEW, RELEARNING, SUSPENDED = 0, 1, 2, 3, 4
Scheduler.NEW, Scheduler.LEARNING, Scheduler.REVIEW, Scheduler.RELEARNING, Scheduler.SUSPENDED =
    NEW, LEARNING, REVIEW, RELEARNING, SUSPENDED
Scheduler.MAX_STEPS = 6

local function round(x) return math.floor(Fsrs.f32(x) + 0.5) end

local function stepMinutes(steps, count, index)
    if count == 0 then return 0 end
    local i = index < 0 and 0 or (index >= count and count - 1 or index)
    local minutes = round(steps[i + 1])
    return minutes < 1 and 1 or minutes
end

-- Hard inside a step list: halfway to the next step, or 1.5x the step when there is none.
local function hardStepMinutes(steps, count, index)
    if count == 0 then return 0 end
    local i = index < 0 and 0 or (index >= count and count - 1 or index)
    local cur = steps[i + 1]
    local delay
    if i + 1 < count then delay = Fsrs.f32(Fsrs.f32(cur + steps[i + 2]) / 2) else delay = Fsrs.f32(cur * 1.5) end
    local minutes = round(delay)
    return minutes < 1 and 1 or minutes
end

--- Anki's out-of-the-box steps. { learn = {1, 10}, relearn = {10} } in minutes.
function Scheduler.defaultSteps() return { learn = { 1, 10 }, relearn = { 10 } } end

function Scheduler.new(fsrs, steps)
    steps = steps or Scheduler.defaultSteps()
    return setmetatable({ fsrs = fsrs, steps = {
        learn = steps.learn or {}, relearn = steps.relearn or {},
    } }, Scheduler)
end

function Scheduler.newCard()
    return { id = 0, stability = 0, difficulty = 0, due = 0, last = -1, reps = 0, lapses = 0,
        state = NEW, step = 0, due_minute = 0 }
end

function Scheduler.copyCard(c)
    local n = {}
    for k, v in pairs(c) do n[k] = v end
    return n
end

--- Is this card due at this instant? today = day number, now_minute = minutes since the day began.
function Scheduler.isDue(card, today, now_minute)
    local state = card.state
    if state == SUSPENDED then return false end
    if state == NEW then return true end
    if state == LEARNING or state == RELEARNING then
        if card.due ~= today then return card.due < today end
        return card.due_minute <= now_minute
    end
    return card.due <= today
end

local function memoryOf(card)
    return { stability = card.stability, difficulty = card.difficulty,
        learned = card.stability > 0 and card.difficulty > 0 }
end

--- Applies a rating. Returns { card = <new state>, delay_minutes, interval_days, graduated }.
function Scheduler:answer(card, rating, today, now_minute)
    local out = { card = Scheduler.copyCard(card), delay_minutes = 0, interval_days = 0, graduated = false }
    local c = out.card

    local elapsed = card.last < 0 and 0 or today - card.last
    local after = self.fsrs:review(memoryOf(card), rating, elapsed)
    c.stability, c.difficulty = after.stability, after.difficulty
    c.last = today
    if c.reps < 0xFFFF then c.reps = c.reps + 1 end

    local state = card.state
    local was_review = state == REVIEW
    local in_relearn = state == RELEARNING
    local in_learn = state == LEARNING or state == NEW

    local use_relearn = in_relearn or (was_review and rating == 1)
    local list = use_relearn and self.steps.relearn or self.steps.learn
    local count = #list
    if count > Scheduler.MAX_STEPS then count = Scheduler.MAX_STEPS end

    local next_step = -1   -- -1: graduate to day-scale review
    if was_review then
        if rating == 1 then
            if c.lapses < 0xFFFF then c.lapses = c.lapses + 1 end
            next_step = count > 0 and 0 or -1
        end
    elseif in_relearn or in_learn then
        if rating == 1 then
            next_step = count > 0 and 0 or -1
        elseif rating == 2 then
            if count > 0 then next_step = (state == NEW) and 0 or card.step else next_step = -1 end
        elseif rating == 3 then
            if state == NEW then
                next_step = count > 1 and 1 or -1
            else
                next_step = (card.step + 1 < count) and card.step + 1 or -1
            end
        else
            next_step = -1
        end
    end

    if next_step < 0 then
        c.state = REVIEW
        c.step = 0
        out.interval_days = self.fsrs:intervalDays(after)
        c.due = today + out.interval_days
        c.due_minute = 0
        out.graduated = not was_review
        return out
    end

    c.state = (was_review or in_relearn) and RELEARNING or LEARNING
    c.step = next_step
    out.delay_minutes = rating == 2 and hardStepMinutes(list, count, next_step) or stepMinutes(list, count, next_step)
    local due_at = now_minute + out.delay_minutes
    c.due = today + math.floor(due_at / 1440)
    c.due_minute = due_at % 1440
    return out
end

--- The four outcomes (Again, Hard, Good, Easy) for the button labels.
function Scheduler:preview(card, today, now_minute)
    local out = {}
    for r = 1, 4 do out[r] = self:answer(card, r, today, now_minute) end
    return out
end

--- Renders a delay as Anki does on a button: 10m, 2h, 5d, 2.0mo, 1.5y.
function Scheduler.formatDelay(minutes, days)
    if minutes > 0 then
        if minutes < 60 then return string.format("%dm", minutes) end
        return string.format("%dh", math.floor((minutes + 30) / 60))
    end
    if days < 1 then return "1d" end
    if days < 31 then return string.format("%dd", days) end
    if days < 365 then return string.format("%.1fmo", days / 30.4) end
    return string.format("%.1fy", days / 365.0)
end

return Scheduler
