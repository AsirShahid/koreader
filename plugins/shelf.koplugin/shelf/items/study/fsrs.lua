--[[--
FSRS-5, the scheduler Anki runs when FSRS is on. Port of CrossPlay's StudyFsrs.cpp.

Pure Lua (LuaJIT, ffi only). The C++ computes in 32-bit floats, so every step here is rounded to
float32 the same way; that keeps the stored stability and difficulty, and so the intervals shown on
the buttons, identical to what the X4 and Anki produce.

Semantics recovered by replaying a real collection (see docs): filtered-deck reviews never reach
review(); same-day reviews take the short-term path for every kind of review; a lapse never raises
stability.
]]

local ffi = require("ffi")

local Fsrs = {}
Fsrs.__index = Fsrs

local buf = ffi.new("float[1]")
local function f(x) buf[0] = x; return buf[0] end
Fsrs.f32 = f

Fsrs.NUM_PARAMS = 19
Fsrs.DEFAULT_PARAMS = {
    0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604,
    0.0046, 1.54575, 0.1192, 1.01925, 1.9395, 0.11, 0.29605,
    2.2698, 0.2315, 2.9898, 0.51655, 0.6621,
}
Fsrs.AGAIN, Fsrs.HARD, Fsrs.GOOD, Fsrs.EASY = 1, 2, 3, 4

local DECAY = -0.5
local FACTOR = f(f(0.9 ^ f(1 / DECAY)) - 1)   -- 19/81
local MIN_STABILITY, MAX_STABILITY = f(0.01), 36500

local function clamp(v, lo, hi) if v < lo then return lo elseif v > hi then return hi end return v end

--- params: array of 19 numbers (nil: Anki's defaults); desired_retention default 0.9.
function Fsrs.new(params, desired_retention)
    local self = setmetatable({}, Fsrs)
    local w = {}
    for i = 1, Fsrs.NUM_PARAMS do w[i] = f((params or Fsrs.DEFAULT_PARAMS)[i]) end
    self.w = w
    self.desired = f(desired_retention or 0.9)
    self.max_interval = 36500
    return self
end

function Fsrs:setMaximumInterval(days) self.max_interval = days end

function Fsrs:initialStability(r)
    return clamp(self.w[r], MIN_STABILITY, MAX_STABILITY)
end

function Fsrs:initialDifficulty(r)
    local w = self.w
    return clamp(f(f(w[5] - f(math.exp(f(w[6] * (r - 1))))) + 1), 1, 10)
end

function Fsrs:nextDifficulty(d, r)
    local w = self.w
    local delta = f(-w[7] * (r - 3))
    local damped = f(d + f(delta * f(f(10 - d) / 9)))
    local reverted = f(f(w[8] * self:initialDifficulty(4)) + f(f(1 - w[8]) * damped))
    return clamp(reverted, 1, 10)
end

function Fsrs:shortTermStability(s, r)
    local w = self.w
    local inc = f(math.exp(f(w[18] * f(f(r - 3) + w[19]))))
    if r >= 3 then
        if inc < 1 then inc = 1 end
    else
        if inc > 1 then inc = 1 end
    end
    return f(s * inc)
end

function Fsrs:recallStability(d, s, retr, r)
    local w = self.w
    local hard = (r == 2) and w[16] or 1
    local easy = (r == 4) and w[17] or 1
    local growth = f(math.exp(w[9]))
    growth = f(growth * f(11 - d))
    growth = f(growth * f(s ^ -w[10]))
    growth = f(growth * f(f(math.exp(f(f(1 - retr) * w[11]))) - 1))
    growth = f(growth * hard)
    growth = f(growth * easy)
    return f(s * f(1 + growth))
end

function Fsrs:forgetStability(d, s, retr)
    local w = self.w
    local v = f(w[12] * f(d ^ -w[13]))
    v = f(v * f(f((s + 1) ^ w[14]) - 1))
    return f(v * f(math.exp(f(f(1 - retr) * w[15]))))
end

--- Probability the card is still recallable elapsed_days after its last review.
function Fsrs:retrievability(m, elapsed_days)
    if not m.learned or m.stability <= 0 then return 1 end
    local t = elapsed_days < 0 and 0 or elapsed_days
    return f(f(1 + f(f(FACTOR * t) / m.stability)) ^ DECAY)
end

--- Applies a review. m = { stability, difficulty, learned }. Returns a new memory table.
function Fsrs:review(m, rating, elapsed_days)
    local out = { learned = true }
    if not m.learned then
        out.stability = self:initialStability(rating)
        out.difficulty = self:initialDifficulty(rating)
        return out
    end
    if elapsed_days <= 0 then
        out.stability = self:shortTermStability(m.stability, rating)
    else
        local retr = self:retrievability(m, elapsed_days)
        if rating == 1 then
            local forgotten = self:forgetStability(m.difficulty, m.stability, retr)
            out.stability = forgotten < m.stability and forgotten or m.stability
        else
            out.stability = self:recallStability(m.difficulty, m.stability, retr, rating)
        end
    end
    out.stability = clamp(out.stability, MIN_STABILITY, MAX_STABILITY)
    out.difficulty = self:nextDifficulty(m.difficulty, rating)
    return out
end

--- Days until the card falls to the desired retention (the number on a button).
function Fsrs:intervalDays(m)
    if not m.learned or m.stability <= 0 then return 1 end
    local days = f(f(m.stability / FACTOR) * f(f(self.desired ^ f(1 / DECAY)) - 1))
    local rounded = math.floor(f(days + 0.5))
    if rounded < 1 then return 1 end
    return rounded > self.max_interval and self.max_interval or rounded
end

--- Intervals for Again, Hard, Good, Easy.
function Fsrs:previewIntervals(m, elapsed_days)
    local out = {}
    for r = 1, 4 do out[r] = self:intervalDays(self:review(m, r, elapsed_days)) end
    return out
end

return Fsrs
