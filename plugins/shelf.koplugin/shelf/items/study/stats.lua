--[[--
What the review log says about how study has been going, plus the revlog.dat record format and the
clock-trust rules. Port of CrossPlay's StudyStats.cpp / StudyStats.h.

revlog.dat is append-only, 32 bytes per review, and is exactly what tools_local/study/deck_to_anki.py
replays into Anki:

    0  ankiCardId   int64
    8  reviewedAtMs int64   wall-clock ms: Anki's revlog primary key
    16 rating       uint8   1..4
    17 state        uint8   the state the card was in BEFORE the review
    18 elapsedDays  int16
    20 intervalDays int32   days ahead, or negative seconds for a learning step
    24 tookMs       uint32  always zero (nothing here times the user)
    28 flags        uint8   bit 0: the user undid this review (struck out in place)
    29 reserved     3 bytes

Reading goes backwards from the end and stops as soon as it is past the window, so the stats screen
does not get slower the longer someone has studied.
]]

local B = require("shelf/items/study/bytes")

local Stats = {}

Stats.RECORD = 32
Stats.FLAGS_OFFSET = 28
Stats.VOIDED = 1
Stats.CLOCK_FLOOR = 1700000000      -- any clock below this (2023-11-14) has never been set
Stats.CLOCK_SLACK_DAYS = 1
Stats.HISTORY_DAYS = 14
local CHUNK = 64

--- The deck is the witness: a card last reviewed on day N means today is at least day N.
function Stats.clockBehindDeck(today_day, latest_review_day)
    return latest_review_day >= 0 and latest_review_day > today_day + Stats.CLOCK_SLACK_DAYS
end

--- May a review be dated by this clock? No below the floor, and no when the deck holds a review from a day
--- the clock has not reached, unless the clock was just confirmed.
function Stats.clockUntrusted(now, today_day, latest_review_day, confirmed)
    return now < Stats.CLOCK_FLOOR or (not confirmed and Stats.clockBehindDeck(today_day, latest_review_day))
end

--- One 32-byte journal record. card is the card BEFORE the answer; outcome from Scheduler:answer.
function Stats.encodeReview(card, rating, state_before, elapsed_days, interval, now_ms)
    return B.pi64(card.id) .. B.pi64(now_ms) .. B.pu8(rating) .. B.pu8(state_before)
        .. B.pi16(elapsed_days) .. B.pi32(interval) .. B.pu32(0) .. B.pu8(0) .. string.rep("\0", 3)
end

--- Decodes one record (string of 32 bytes).
function Stats.decodeReview(s, o)
    o = o or 0
    return {
        id = B.i64(s, o), at_ms = B.i64(s, o + 8), rating = B.u8(s, o + 16), state = B.u8(s, o + 17),
        elapsed = B.i16(s, o + 18), interval = B.i32(s, o + 20), took_ms = B.u32(s, o + 24),
        flags = B.u8(s, o + 28),
    }
end

function Stats.retention(s)
    if s.total_reviews <= 0 then return -1 end
    return math.floor(s.recalled * 100 / s.total_reviews)
end

--- Summarises a revlog source. today_day is the deck's day number and created its epoch.
--- Returns { reviews_per_day = {[0..13]}, total_reviews, recalled, days_studied, streak, lifetime_reviews }.
function Stats.read(src, today_day, created)
    local out = { reviews_per_day = {}, total_reviews = 0, recalled = 0, days_studied = 0, streak = 0,
        lifetime_reviews = 0 }
    for i = 0, Stats.HISTORY_DAYS - 1 do out.reviews_per_day[i] = 0 end
    local size = src:size()
    if size < Stats.RECORD then return out end
    local records = math.floor(size / Stats.RECORD)
    out.lifetime_reviews = records

    local remaining = records
    local passed = false
    while remaining > 0 and not passed do
        local count = remaining < CHUNK and remaining or CHUNK
        local first = remaining - count
        local chunk = src:read(first * Stats.RECORD, count * Stats.RECORD)
        if not chunk then return nil end
        for i = count - 1, 0, -1 do
            local o = i * Stats.RECORD
            local id = B.i64(chunk, o)
            local at_ms = B.i64(chunk, o + 8)
            local rating = B.u8(chunk, o + 16)
            if not (id == 0 or rating < 1 or rating > 4) then
                if B.u8(chunk, o + Stats.FLAGS_OFFSET) % 2 == Stats.VOIDED then
                    if out.lifetime_reviews > 0 then out.lifetime_reviews = out.lifetime_reviews - 1 end
                else
                    local secs = math.floor(at_ms / 1000) - created
                    local day = secs >= 0 and math.floor(secs / 86400) or -math.floor(-secs / 86400)   -- C++ integer division
                    local age = today_day - day
                    if age >= 0 then
                        if age >= Stats.HISTORY_DAYS then passed = true; break end
                        out.reviews_per_day[age] = out.reviews_per_day[age] + 1
                        out.total_reviews = out.total_reviews + 1
                        if rating ~= 1 then out.recalled = out.recalled + 1 end
                    end
                end
            end
        end
        remaining = first
    end
    for d = 0, Stats.HISTORY_DAYS - 1 do
        if out.reviews_per_day[d] > 0 then out.days_studied = out.days_studied + 1 end
    end
    for d = 0, Stats.HISTORY_DAYS - 1 do
        if out.reviews_per_day[d] > 0 then out.streak = out.streak + 1 elseif d > 0 then break end
    end
    return out
end

return Stats
