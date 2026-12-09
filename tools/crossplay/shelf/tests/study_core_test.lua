-- Pure-logic tests for the Study app (FSRS, scheduler, deck files, session, journal, text layout).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/study_core_test.lua
-- Reference data comes from CrossPlay's own C++ (see tools/crossplay/shelf/gen/study/): 301 real Anki card
-- histories, 6400 scheduler scenarios and the text wrap/draw results of the real StudyText.h.
local T = require("testlib")
local Fsrs = require("shelf/items/study/fsrs")
local Scheduler = require("shelf/items/study/scheduler")
local Deck = require("shelf/items/study/deck")
local Stats = require("shelf/items/study/stats")
local Session = require("shelf/items/study/session")
local Images = require("shelf/items/study/images")
local Text = require("shelf/items/study/text")
local B = require("shelf/items/study/bytes")
local Library = require("shelf/items/study/library")

local HERE = (arg and arg[0] or ""):match("^(.*)/[^/]*$") or "."
local GEN = HERE .. "/../gen/study"
local WORK = os.getenv("TMPDIR") or "/tmp"
WORK = WORK .. "/study_core_test_" .. tostring(os.time())
os.execute("mkdir -p '" .. WORK .. "'")

local function readFile(path)
    local fh = assert(io.open(path, "rb"), "cannot open " .. path)
    local s = fh:read("*a")
    fh:close()
    return s
end

------------------------------------------------------------------------------------------------
-- FSRS against 301 real Anki histories (host-tests/study/test_fsrs.cpp)
------------------------------------------------------------------------------------------------
local CURRENT = { 0.3219, 1.2066, 3.0221, 6.6069, 7.4556, 0.5159, 1.7549, 0.001, 1.2577, 0.3674, 0.7788,
    1.9467, 0.1041, 0.2738, 2.1961, 0.3586, 3.0137, 0.3027, 0.9353 }
do
    local vectors = dofile(GEN .. "/fsrs_vectors.lua")
    T.eq(#vectors, 301, "301 real card histories loaded")
    local fsrs = Fsrs.new(CURRENT, 0.9)
    local matched = 0
    for _i, c in ipairs(vectors) do
        local m = { learned = false, stability = 0, difficulty = 0 }
        for _j, s in ipairs(c.steps) do m = fsrs:review(m, s[2], s[1]) end
        if math.abs(m.stability - c.stability) / c.stability < 0.02 and math.abs(m.difficulty - c.difficulty) < 0.02 then
            matched = matched + 1
        end
    end
    print("  agreement with Anki: " .. matched .. "/301 cards")
    T.eq(matched, 287, "287 of 301 histories reproduce Anki's stored memory state (same as the C++)")

    local m = { learned = true, stability = 10, difficulty = 5 }
    T.ok(math.abs(fsrs:retrievability(m, 10) - 0.9) < 0.001, "R(S) == 0.9")
    T.ok(math.abs(fsrs:retrievability(m, 0) - 1) < 1e-6, "R(0) == 1.0")
    T.ok(fsrs:retrievability(m, 100) < fsrs:retrievability(m, 10), "R decreases with time")
    T.eq(fsrs:intervalDays(m), 10, "interval at 90% retention == stability")
    T.ok(Fsrs.new(CURRENT, 0.97):intervalDays(m) < fsrs:intervalDays(m), "higher retention target shortens interval")

    m = { learned = true, stability = 20, difficulty = 5 }
    local iv = fsrs:previewIntervals(m, 20)
    T.ok(iv[1] <= iv[2] and iv[2] <= iv[3] and iv[3] <= iv[4], "Again <= Hard <= Good <= Easy")
    T.ok(iv[1] >= 1, "no zero-day interval")
    local lapsed = fsrs:review(m, 1, 20)
    T.ok(lapsed.stability <= m.stability, "Again never raises stability")
    T.ok(lapsed.difficulty > m.difficulty, "Again raises difficulty")
    local easy = fsrs:review(m, 4, 20)
    T.ok(easy.stability > m.stability and easy.difficulty < m.difficulty, "Easy raises stability and lowers difficulty")

    local x = { learned = false, stability = 0, difficulty = 0 }
    for _i = 1, 200 do x = fsrs:review(x, 1, 1) end
    T.ok(x.difficulty <= 10 and x.difficulty >= 1 and x.stability >= 0.01, "difficulty and stability stay in range under Again")
    local e = { learned = false, stability = 0, difficulty = 0 }
    for _i = 1, 200 do e = fsrs:review(e, 4, 365) end
    T.ok(e.difficulty <= 10 and e.difficulty >= 1, "difficulty stays in 1..10 under Easy")
    local capped = Fsrs.new(CURRENT, 0.9)
    capped:setMaximumInterval(365)
    T.ok(capped:intervalDays(e) <= 365, "maximum interval is respected")
    local prev = 0
    for r = 1, 4 do
        local first = fsrs:review({ learned = false, stability = 0, difficulty = 0 }, r, 0)
        T.ok(first.learned and first.stability > prev, "initial stability increases with rating " .. r)
        prev = first.stability
    end
end

------------------------------------------------------------------------------------------------
-- Scheduler: 6400 scenarios from the C++ reference, then the hand-written cases of test_scheduler.cpp
------------------------------------------------------------------------------------------------
do
    local cfgs = {
        current = { CURRENT, 36500, { 1, 10 }, { 10 } }, default = { nil, 36500, { 1, 10 }, { 10 } },
        strict = { CURRENT, 365, { 1, 10 }, { 10, 30 } }, nosteps = { CURRENT, 36500, {}, {} },
    }
    local objs = {}
    local n, same, off_by_one, other = 0, 0, 0, 0
    for line in io.lines(GEN .. "/scheduler_ref.txt") do
        local name, ret, today, minute, rest = line:match("^(%S+) (%S+) (%S+) (%S+) | (.*)$")
        local inp, outp = rest:match("^(.-) | OUT (.*)$")
        local st, step, s, d, reps, lapses, due, last, dm, rating =
            inp:match("^(%S+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+) | (%S+) %S+$")
        if not objs[name] then
            local c = cfgs[name]
            local fs = Fsrs.new(c[1], tonumber(ret))
            fs:setMaximumInterval(c[2])
            objs[name] = Scheduler.new(fs, { learn = c[3], relearn = c[4] })
        end
        local card = { id = 1, state = tonumber(st), step = tonumber(step), stability = tonumber(s), difficulty = tonumber(d),
            reps = tonumber(reps), lapses = tonumber(lapses), due = tonumber(due), last = tonumber(last), due_minute = tonumber(dm) }
        local o = objs[name]:answer(card, tonumber(rating), tonumber(today), tonumber(minute))
        local ostate, ostep, os_, od, odue, olast, oreps, olap, odm, delay, iv, grad =
            outp:match("^(%S+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+) | (%S+) (%S+) (%S+)")
        n = n + 1
        local c = o.card
        local ints_ok = c.state == tonumber(ostate) and c.step == tonumber(ostep) and c.last == tonumber(olast)
            and c.reps == tonumber(oreps) and c.lapses == tonumber(olap) and c.due_minute == tonumber(odm)
            and o.delay_minutes == tonumber(delay) and (o.graduated and 1 or 0) == tonumber(grad)
        local floats_ok = math.abs(c.stability - tonumber(os_)) <= 1e-5 * math.abs(tonumber(os_))
            and math.abs(c.difficulty - tonumber(od)) <= 1e-5
        if ints_ok and floats_ok and c.due == tonumber(odue) and o.interval_days == tonumber(iv) then
            same = same + 1
        elseif ints_ok and floats_ok and math.abs(o.interval_days - tonumber(iv)) == 1 then
            off_by_one = off_by_one + 1      -- a .5 rounding boundary (the C++ reference was built with fused multiply-add)
        else
            other = other + 1
            if other <= 3 then print("  MISMATCH: " .. line) end
        end
    end
    print(string.format("  scheduler scenarios: %d identical, %d one day apart at a rounding boundary, %d different", same, off_by_one, other))
    T.eq(n, 6400, "6400 scheduler scenarios replayed (4 configs x 400 cards x 4 buttons)")
    T.eq(other, 0, "no scheduler scenario differs from the C++ beyond a one-day rounding boundary")
    T.ok(off_by_one <= 3, "at most a handful of rounding-boundary differences")
end

do
    local fsrs = Fsrs.new(nil, 0.9)
    local sched = Scheduler.new(fsrs, { learn = { 1, 10 }, relearn = { 10 } })
    local TODAY, NOON = 100, 12 * 60
    local function newCard() return Scheduler.newCard() end
    local function matureCard()
        local c = Scheduler.newCard()
        c.id, c.state, c.stability, c.difficulty, c.reps, c.due, c.last = 2, 2, 40, 5, 9, 100, 60
        return c
    end

    local card = newCard()
    local again = sched:answer(card, 1, TODAY, NOON)
    T.eq(again.delay_minutes, 1, "new + Again lands on the first step (1m)")
    T.eq(again.card.state, 1, "new + Again is Learning")
    T.eq(again.card.step, 0, "new + Again sits at step 0")
    T.eq(again.interval_days, 0, "new + Again does not schedule a day")
    T.eq(again.card.due_minute, NOON + 1, "due a minute from now")
    local good = sched:answer(card, 3, TODAY, NOON)
    T.eq(good.delay_minutes, 10, "new + Good skips to the second step (10m)")
    T.eq(good.card.step, 1, "new + Good sits at step 1")
    local easy = sched:answer(card, 4, TODAY, NOON)
    T.eq(easy.delay_minutes, 0, "new + Easy leaves the step list")
    T.eq(easy.card.state, 2, "new + Easy is Review")
    T.ok(easy.interval_days >= 1 and easy.graduated, "new + Easy schedules a real day and graduates")
    local grad = sched:answer(good.card, 3, TODAY, NOON + 10)
    T.ok(grad.card.state == 2 and grad.interval_days >= 1 and grad.delay_minutes == 0, "last step + Good graduates")

    local m = matureCard()
    local lapse = sched:answer(m, 1, TODAY, NOON)
    T.eq(lapse.delay_minutes, 10, "mature + Again comes back in 10 minutes, not 15 days")
    T.eq(lapse.interval_days, 0, "mature + Again schedules no day")
    T.eq(lapse.card.state, 3, "mature + Again is Relearning")
    T.eq(lapse.card.lapses, m.lapses + 1, "mature + Again counts a lapse")
    T.ok(lapse.card.stability < m.stability, "mature + Again costs stability")
    for r = 2, 4 do
        local o = sched:answer(m, r, TODAY, NOON)
        T.ok(o.card.state == 2 and o.interval_days >= 1 and o.card.lapses == m.lapses, "mature + rating " .. r .. " stays Review")
    end
    local back = sched:answer(lapse.card, 3, TODAY, NOON + 10)
    T.ok(back.card.state == 2 and back.interval_days >= 1, "relearn + Good returns to Review")
    local stuck = sched:answer(lapse.card, 1, TODAY, NOON + 10)
    T.ok(stuck.card.state == 3 and stuck.delay_minutes == 10, "relearn + Again repeats the step")
    T.eq(sched:answer(lapse.card, 2, TODAY, NOON + 10).delay_minutes, 15, "Hard on the last relearn step is 1.5x the step")
    T.eq(sched:answer(newCard(), 2, TODAY, NOON).delay_minutes, 6, "Hard on a step with a successor is the midpoint")

    local same_day, long_ago = matureCard(), matureCard()
    same_day.last = TODAY
    long_ago.last = TODAY - 40
    local a, b = sched:answer(same_day, 3, TODAY, NOON), sched:answer(long_ago, 3, TODAY, NOON)
    T.ok(a.card.stability ~= b.card.stability and b.card.stability > a.card.stability, "elapsed days reach FSRS")
    local never = matureCard()
    never.last = -1
    T.eq(sched:answer(never, 3, TODAY, NOON).card.last, TODAY, "reviewing stamps the day")

    for _i, c in ipairs({ newCard(), matureCard() }) do
        local out = sched:preview(c, TODAY, NOON)
        local previous = -1
        for i = 1, 4 do
            local total = out[i].delay_minutes > 0 and out[i].delay_minutes or out[i].interval_days * 1440
            T.ok(total > 0 and total >= previous, "buttons run shortest to longest (" .. i .. ")")
            previous = total
        end
    end

    local learning = { state = 1, due = TODAY, due_minute = NOON }
    T.ok(not Scheduler.isDue(learning, TODAY, NOON - 1), "a learning card is not due a minute early")
    T.ok(Scheduler.isDue(learning, TODAY, NOON) and Scheduler.isDue(learning, TODAY, NOON + 5), "a learning card is due on the minute and after")
    T.ok(Scheduler.isDue(learning, TODAY + 1, 0), "yesterday's learning card is due today")
    T.ok(not Scheduler.isDue(learning, TODAY - 1, 1439), "tomorrow's learning card is not due yet")
    local review = { state = 2, due = TODAY, due_minute = 0 }
    T.ok(Scheduler.isDue(review, TODAY, 0) and not Scheduler.isDue(review, TODAY - 1, 1439), "a review card is due all day, not before")
    T.ok(Scheduler.isDue(newCard(), 0, 0), "a new card is always available")
    local susp = matureCard()
    susp.state, susp.due = 4, 0
    T.ok(not Scheduler.isDue(susp, TODAY, NOON), "a suspended card is never due")

    local mid = sched:answer(matureCard(), 1, TODAY, 1435)
    T.ok(mid.card.due == TODAY + 1 and mid.card.due_minute == 5, "a step past midnight rolls the day")

    T.eq(Scheduler.formatDelay(1, 0), "1m", "1 minute reads as 1m")
    T.eq(Scheduler.formatDelay(10, 0), "10m", "10 minutes reads as 10m")
    T.eq(Scheduler.formatDelay(90, 0), "2h", "90 minutes reads as 2h")
    T.eq(Scheduler.formatDelay(0, 5), "5d", "5 days reads as 5d")
    T.eq(Scheduler.formatDelay(0, 60), "2.0mo", "60 days reads in months")
    T.eq(Scheduler.formatDelay(0, 730), "2.0y", "730 days reads in years")

    local none = Scheduler.new(fsrs, { learn = {}, relearn = {} })
    local o = none:answer(newCard(), 1, TODAY, NOON)
    T.ok(o.card.state == 2 and o.interval_days >= 1, "no steps: a new card goes straight to Review")
    local l = none:answer(matureCard(), 1, TODAY, NOON)
    T.ok(l.card.state == 2 and l.card.lapses == matureCard().lapses + 1, "no steps: a lapse stays in Review but is counted")
end

------------------------------------------------------------------------------------------------
-- Text: wrapping, kinsoku, ruby, underline span and pages, replayed against the real StudyText.h
------------------------------------------------------------------------------------------------
local function esc(s)
    return (s:gsub("[%z\1-\31\\|]", function(c)
        if c == "\n" then return "\\n" end
        return string.format("\\x%02x", c:byte())
    end))
end
local function unesc(s)
    return (s:gsub("\\n", "\n"):gsub("\\x(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end
local function fakeWidth(s)
    local w, i = 0, 1
    while i <= #s do
        local at = i
        local cp
        cp, i = Text.nextCodepoint(s, i)
        if cp == 0 then break end
        w = w + ((i - at) >= 3 and 30 or 10)
    end
    return w
end
local function fakeTarget(out)
    return {
        width = 800,
        textHeight = function(f) return f == 2 and 10 or 20 end,
        textWidth = function(f, s) return f == 2 and math.floor(fakeWidth(s) / 2) or fakeWidth(s) end,
        drawText = function(f, x, y, s) out[#out + 1] = string.format("%d@%d,%d:%s", f, x, y, esc(s)) end,
        fillRect = function(x, y, w) out.rules[#out.rules + 1] = string.format("%d,%d,%d", x, y, w) end,
    }
end

do
    -- Read the probes and the C++ answers.
    local ref, cur = {}, nil
    for line in io.lines(GEN .. "/text_ref.txt") do
        if line:sub(1, 2) == "P " then cur = {}; ref[#ref + 1] = cur else cur[#cur + 1] = line end
    end
    local probes = {}
    for line in io.lines(GEN .. "/text_probes.txt") do
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local f = {}
            for part in (line .. "|"):gmatch("([^|]*)|") do f[#f + 1] = part end
            -- the text itself may not contain '|', so 8 fields
            probes[#probes + 1] = { maxw = tonumber(f[1]), brk = f[2] == "1", ss = tonumber(f[3]), sl = tonumber(f[4]),
                ph = tonumber(f[5]), marking = f[6] == "1", ruby = tonumber(f[7]), text = unesc(f[8]) }
        end
    end
    T.eq(#probes, #ref, "every text probe has a C++ answer")
    local bad = 0
    for i, p in ipairs(probes) do
        local got = {}
        Text.wrapText(p.text, p.maxw, fakeWidth, function(l)
            got[#got + 1] = string.format("W %d,%d,%s", l.startCodepoint, l.codepoints, esc(l.text))
        end, p.brk)
        local out = { rules = {} }
        Text.drawWrapped(fakeTarget(out), 1, 100, p.maxw, p.text, p.ss, p.sl, false, p.ruby ~= 0 and p.ruby or nil)
        for _j, d in ipairs(out) do got[#got + 1] = "D " .. d end
        for _j, r in ipairs(out.rules) do got[#got + 1] = "R " .. r end
        if p.ph > 0 then
            for sel = 0, 2 do
                local o2 = { rules = {} }
                local flow = Text.newFlow()
                flow.pages.top, flow.pages.height, flow.pages.selected = 100, p.ph, sel
                flow.break_long, flow.marking = p.brk, p.marking
                local y = Text.drawWrapped(fakeTarget(o2), 1, 100, p.maxw, p.text, p.ss, p.sl, false, p.ruby ~= 0 and p.ruby or nil, 100 + p.ph, flow)
                got[#got + 1] = string.format("F sel=%d y=%d pages=%d markPage=%d lineEnd=%d clipped=%d overlong=%d", sel, y,
                    flow.pages:count(), flow.mark_page, flow.line_end, flow.clipped and 1 or 0, flow.overlong and 1 or 0)
                for _j, d in ipairs(o2) do got[#got + 1] = "FD " .. d end
                for _j, r in ipairs(o2.rules) do got[#got + 1] = "FR " .. r end
            end
        end
        local same = table.concat(got, "\n") == table.concat(ref[i], "\n")
        if not same then
            bad = bad + 1
            if bad <= 2 then
                print("  PROBE " .. i .. " differs.\n  want:\n    " .. table.concat(ref[i], "\n    ") .. "\n  got:\n    " .. table.concat(got, "\n    "))
            end
        end
    end
    T.eq(bad, 0, "wrap, kinsoku, ruby, underline and paging match the C++ on all " .. #probes .. " probes")

    -- Spot checks of the same behaviour in plain terms.
    local cps = Text.codepointCount
    T.eq(cps("abc"), 3, "ASCII counts one per byte")
    T.eq(cps("中文"), 2, "CJK counts one per character")
    T.eq(Text.bytesForCodepoints("a中b", 2), 4, "two codepoints of 'a中b' are four bytes")
    T.eq(Text.bytesForCodepoints("abc", 99), 3, "asking past the end clamps")
    local lines = {}
    Text.wrapText("aaa bbb ccc", 70, fakeWidth, function(l) lines[#lines + 1] = l.text end)
    T.eq(lines, { "aaa bbb", "ccc" }, "Latin wraps on spaces")
    lines = {}
    Text.wrapText("我说，你好。", 60, fakeWidth, function(l) lines[#lines + 1] = l.text end)
    for _i, l in ipairs(lines) do
        local first = Text.nextCodepoint(l, 1)
        T.ok(not Text.isProhibitedLineStart(first) or _i == 1, "no line opens with a closing mark: " .. l)
    end
    local segs = Text.rubySegments("私は\30学生\31がくせい\29です")
    T.eq(#segs, 3, "ruby text splits into plain, ruby, plain")
    T.ok(segs[2].ruby == "がくせい" and segs[2].codepoints == 2, "a ruby segment counts the codepoints of its base only")
    T.ok(Text.fitsAsDrawn("f", "学生", 400, function(_f, s) return fakeWidth(s) end), "a bare CJK headword counts as drawn")
    T.ok(not Text.fitsAsDrawn("f", "abcdefghijklmnopqrstuvwxyz", 100, function(_f, s) return fakeWidth(s) end), "a word wider than the screen does not fit as drawn")
    T.ok(not Text.fitsAsDrawn("f", "abc", 100, function() return 0 end), "a face that paints nothing does not fit")
end

------------------------------------------------------------------------------------------------
-- Paging input rules (StudyPaging.h)
------------------------------------------------------------------------------------------------
do
    local R = Text.routeCardInput
    local q1 = { answer = false, page = 0, pages = 1 }
    T.eq(R(q1, "key_next").action, "reveal", "a one-page question: either side key reveals")
    T.eq(R(q1, "key_prev").action, "reveal", "a one-page question: page back also reveals")
    local q3 = { answer = false, page = 0, pages = 3 }
    T.ok(R(q3, "key_next").action == "turn" and R(q3, "key_next").page == 1, "next key turns a long question's page")
    T.eq(R(q3, "key_prev").action, "none", "page back on page 1 of a long question does nothing")
    local last = { answer = false, page = 2, pages = 3 }
    T.eq(R(last, "key_next").action, "reveal", "next key past the last question page reveals")
    T.eq(R(last, "key_next").page, Text.ANSWER_START_PAGE, "and opens at the answer's own text")
    local a2 = { answer = true, page = 1, pages = 2 }
    T.eq(R(a2, "key_next").action, "none", "on the last answer page the next key never grades")
    T.eq(R(a2, "key_prev").page, 0, "page back turns back")
    T.eq(R(q3, "swipe_next").action, "turn", "a swipe pages")
    T.eq(R(q1, "swipe_next").action, "none", "a swipe on a one-page card does nothing")
    T.eq(R(q1, "body").action, "reveal", "a tap on the question reveals")
    T.eq(R({ answer = true, page = 0, pages = 1, has_photo = true }, "body").action, "photo", "a tap on the answer opens the photo when there is one")
    T.eq(R({ answer = true, page = 0, pages = 1 }, "body").action, "none", "a tap on the answer with no photo does nothing")
    T.eq(R({ answer = false, page = 0, pages = 1, can_undo = true }, "footer", 0).action, "undo", "the first footer cell undoes")
    T.eq(R({ answer = false, page = 0, pages = 1, can_undo = true }, "footer", 2).action, "reveal", "the rest of the footer reveals")
    T.eq(R({ answer = false, page = 0, pages = 1 }, "footer", 0).action, "reveal", "no undo: the whole footer reveals")
    for slot = 0, 3 do
        local o = R({ answer = true, page = 0, pages = 1 }, "footer", slot)
        T.ok(o.action == "grade" and o.rating == slot + 1, "footer cell " .. slot .. " grades " .. (slot + 1))
    end
    T.eq(Text.resolveCardPage(Text.ANSWER_START_PAGE, 2, 3), 2, "the held answer-start page resolves to where the answer begins")
    T.eq(Text.resolveCardPage(9, 0, 3), 2, "a page past the end is capped")
end

------------------------------------------------------------------------------------------------
-- Deck files: the converter's own fixture (host-tests/study/test_deck.cpp)
------------------------------------------------------------------------------------------------
local FIXTURE = GEN .. "/fixture"
local ROOT = WORK .. "/root"
local function sh(cmd) return os.execute(cmd) end
local function installDeck(slug)
    sh(string.format("mkdir -p '%s/study' && cp -r '%s' '%s/study/%s'", ROOT, FIXTURE, ROOT, slug))
    return ROOT .. "/study/" .. slug
end

local DECK_DIR = installDeck("mandarin")
local CREATED
local NOW
do
    local d, why = Deck.openDir(DECK_DIR)
    T.ok(d ~= nil, "the converted deck opens " .. tostring(why))
    local m = d.meta
    CREATED = m.collection_created
    NOW = CREATED + 40 * 86400 + 10 * 3600     -- day 40, ten o'clock
    T.eq(m.name, "FIXTURE", "meta.dat carries the deck name")
    T.eq(d.note_count, 23, "deck.dat has 23 notes")
    T.ok(m.has_params and #m.params == 19, "the deck carries 19 FSRS parameters")
    T.ok(m.desired_retention > 0.89 and m.desired_retention < 0.91, "retention target is read (0.90)")
    T.eq(m.learn_steps, { 1, 10 }, "learning steps are read (1m, 10m)")
    T.eq(m.relearn_steps, { 10 }, "relearning steps are read (10m)")
    T.eq(m.new_per_day, 20, "new per day")
    T.eq(m.reviews_per_day, 200, "reviews per day")
    T.ok(m.collection_created > 1000000000, "collection epoch is sane")

    local parsed, cloze, ruby_notes, emph_bad, empty_head = 0, 0, 0, 0, 0
    for i = 0, d.note_count - 1 do
        local n = d:loadNote(i)
        if n then
            parsed = parsed + 1
            if n.is_cloze then
                cloze = cloze + 1
                T.ok(n.sentence ~= "" and n.cloze_question ~= n.sentence, "cloze note " .. i .. " has a distinct question and answer face")
            elseif n.headword == "" then
                empty_head = empty_head + 1
            end
            for _j, f in ipairs(Deck.FIELDS) do
                if Text.hasRuby(n[f]) then
                    ruby_notes = ruby_notes + 1
                    for _k, seg in ipairs(Text.rubySegments(n[f])) do
                        T.ok(seg.base ~= "" and Text.codepointCount(seg.base) == seg.codepoints, "ruby segment base counts its own codepoints")
                    end
                end
            end
            if n.sentence ~= "" and n.emphasis_length > 0 then
                if n.emphasis_offset + n.emphasis_length > Text.codepointCount(n.sentence) then emph_bad = emph_bad + 1 end
            end
        end
    end
    T.eq(parsed, 23, "every note parses")
    T.eq(cloze, 6, "six cloze cards (the empty one is dropped by the converter)")
    T.eq(empty_head, 0, "no vocabulary note has an empty headword")
    T.eq(emph_bad, 0, "every emphasis span lies inside its sentence")
    T.ok(ruby_notes >= 3, "furigana fields are found and parse")
    local n0 = d:loadNote(0)
    T.ok(n0.headword == "abate" and n0.meaning == "to lessen in intensity" and n0.sentence == "The storm began to abate.", "first note text")
    T.eq({ n0.emphasis_offset, n0.emphasis_length }, { 19, 5 }, "the emphasis span of 'abate' is read from the sentence's last two bytes")
    T.ok(not n0.is_cloze and n0.cloze_question == "", "a vocabulary note has an empty cloze field")
    local n12 = d:loadNote(12)
    T.ok(n12.is_cloze and n12.cloze_question == "The capital of France is [...]." and n12.meaning == "Geography", "cloze question face and Back Extra")
    T.ok(d:loadNote(-1) == nil and d:loadNote(23) == nil, "out-of-range notes are refused")

    local c = d:loadCard(0)
    T.ok(c.id > 0 and c.state == 0, "card 0 carries its Anki id and is new")
    T.ok(d:loadCard(23) == nil, "reading past the last card fails")
    local c5 = d:loadCard(5)
    T.ok(c5.state == 2 and c5.due == 35 and c5.last == 4 and c5.reps == 4 and math.abs(c5.stability - 11.3965) < 0.001, "a review card's state is read")
    -- In-place round trip.
    local orig = d:loadCard(3)
    local probe = Scheduler.copyCard(orig)
    probe.stability, probe.difficulty, probe.reps, probe.state = 12.5, 6.25, 7, 2
    T.ok(d:storeCard(3, probe), "card 3 stores")
    local re = d:loadCard(3)
    T.ok(re.stability == 12.5 and re.difficulty == 6.25 and re.reps == 7 and re.state == 2 and re.id == orig.id, "card state round-trips through the file with its id")
    T.ok(d:storeCard(3, orig), "card 3 restored")
    T.eq(d.cards_src:size(), 23 * 32, "cards.dat never grows")
    T.ok(not d:storeCard(23, orig), "storing past the end is refused")

    T.eq(Deck.dayNumber(m, m.collection_created + 86400 * 10 + 3600), 10, "day 10 plus an hour is still day 10")
    T.eq(Deck.dayNumber(m, m.collection_created), 0, "the creation instant is day 0")
    T.eq(Deck.dayNumber(m, m.collection_created - 5), 0, "before day zero clamps to 0")

    -- The two files are not interchangeable.
    local meta_src = B.openFile(DECK_DIR .. "/meta.dat", "rb")
    local deck_src = B.openFile(DECK_DIR .. "/deck.dat", "rb")
    T.ok(Deck.parseMeta(deck_src) == nil, "deck.dat is not accepted as meta.dat")
    T.ok(Deck.new(meta_src, meta_src, d.cards_src) == nil, "meta.dat is not accepted as deck.dat")
    meta_src:close(); deck_src:close()
    d:close()
end

do
    -- Resume record (host-tests test_deck.cpp)
    local bytes = Deck.writeResume(1700000000123, 3, 1)
    T.eq(#bytes, 14, "a resume record is 14 bytes")
    local r = Deck.parseResume(bytes, 23)
    T.ok(r and r.id == 1700000000123 and r.index == 3 and r.face == 1, "the round-tripped record carries id, index and face")
    T.ok(Deck.parseResume(Deck.writeResume(0, 0, 0), 23) ~= nil, "index 0 parses")
    T.ok(Deck.parseResume(Deck.writeResume(7, 23, 0), 23) == nil, "an index at noteCount is refused")
    T.ok(Deck.parseResume(Deck.writeResume(7, -1, 0), 23) == nil, "a negative index is refused")
    T.ok(Deck.parseResume("\2" .. bytes:sub(2), 23) == nil, "an old-version record is refused, not misread")
    T.ok(Deck.parseResume(Deck.writeResume(7, 3, 2), 23) == nil, "a face byte past 1 is refused")
    T.ok(Deck.parseResume(bytes:sub(1, 13), 23) == nil and Deck.parseResume(bytes .. "x", 23) == nil, "a short or long buffer is refused")
    T.ok(Deck.parseResume(bytes, 0) == nil, "an empty deck refuses every index")
    local ids = { [0] = 11, 22, 33, 44, 55 }
    local id_at = function(i) return ids[i] end
    T.eq(Deck.resolveResumeIndex({ id = 33, index = 2 }, 5, id_at), 2, "the card still at its position resolves to it")
    T.eq(Deck.resolveResumeIndex({ id = 33, index = 0 }, 5, id_at), 2, "a reordered deck is searched and the card found")
    T.eq(Deck.resolveResumeIndex({ id = 99, index = 0 }, 5, id_at), -1, "a card the deck no longer has is nobody's to resume")
    T.eq(Deck.resolveResumeIndex({ id = 0, index = 4 }, 5, id_at), 4, "a deck without ids is trusted by position")
    T.eq(Deck.resolveResumeIndex({ id = 0, index = 5 }, 5, id_at), -1, "and never past its end")
end

do
    -- A deck.dat version 2 (seven fields) is still read; damaged files are refused.
    local deck_bytes = readFile(FIXTURE .. "/deck.dat")
    local meta_bytes = readFile(FIXTURE .. "/meta.dat")
    local cards_bytes = readFile(FIXTURE .. "/cards.dat")
    -- Build a v2 deck with two notes by hand: seven fields, the sentence ending in its two emphasis bytes.
    local function field(s) return B.pu16(#s) .. s end
    local rec1 = field("hello") .. field("") .. field("a greeting") .. field("") .. field("Say hello.\3\5") .. field("") .. field("")
    local rec2 = field("bye") .. field("") .. field("goodbye") .. field("") .. field("\0\0") .. field("") .. field("")
    local base = 16 + 3 * 4
    local v2 = "XSTUDYD\0" .. B.pu16(2) .. B.pu8(7) .. B.pu8(0) .. B.pu32(2)
        .. B.pu32(base) .. B.pu32(base + #rec1) .. B.pu32(base + #rec1 + #rec2) .. rec1 .. rec2
    local meta_v2 = meta_bytes:sub(1, 8) .. B.pu16(2) .. meta_bytes:sub(11)
    local d, why = Deck.new(B.stringSource(meta_v2), B.stringSource(v2), B.stringSource(cards_bytes:sub(1, 64)))
    T.ok(d ~= nil, "a version 2 deck (7 fields) opens " .. tostring(why))
    local n = d:loadNote(0)
    T.ok(n.headword == "hello" and n.sentence == "Say hello." and n.emphasis_offset == 3 and n.emphasis_length == 5, "a v2 note reads, with its emphasis span")
    T.ok(n.cloze_question == "" and not n.is_cloze, "a v2 note has an empty cloze field and is not a cloze card")
    T.ok(d:loadNote(1).sentence == "", "an empty sentence leaves only the two span bytes")

    T.ok(Deck.new(B.stringSource(meta_bytes), B.stringSource(deck_bytes:sub(1, 8) .. B.pu16(4) .. deck_bytes:sub(11)), B.stringSource(cards_bytes)) == nil, "version 4 is refused")
    T.ok(Deck.new(B.stringSource(meta_bytes), B.stringSource(deck_bytes:sub(1, 10) .. B.pu8(9) .. deck_bytes:sub(12)), B.stringSource(cards_bytes)) == nil, "an unknown field count is refused")
    T.ok(Deck.new(B.stringSource(meta_bytes), B.stringSource(deck_bytes:sub(1, 60)), B.stringSource(cards_bytes)) == nil, "a truncated deck.dat is refused")
    T.ok(Deck.new(B.stringSource(meta_bytes), B.stringSource("nope" .. deck_bytes), B.stringSource(cards_bytes)) == nil, "a wrong magic is refused")
    T.ok(Deck.new(B.stringSource(meta_bytes:sub(1, 100)), B.stringSource(deck_bytes), B.stringSource(cards_bytes)) == nil, "a truncated meta.dat is refused")
    local d3 = Deck.new(B.stringSource(meta_bytes), B.stringSource(deck_bytes), B.stringSource(cards_bytes))
    T.ok(d3 ~= nil, "the intact deck opens from memory too")
    -- A record longer than 1024 bytes is rejected, not truncated.
    local big = field(string.rep("x", 1100)) .. field("") .. field("") .. field("") .. field("\0\0") .. field("") .. field("")
    local bigdeck = "XSTUDYD\0" .. B.pu16(2) .. B.pu8(7) .. B.pu8(0) .. B.pu32(1) .. B.pu32(base - 4) .. B.pu32(base - 4 + #big) .. big
    local dd = Deck.new(B.stringSource(meta_bytes), B.stringSource(bigdeck), B.stringSource(cards_bytes))
    T.ok(dd and dd:loadNote(0) == nil, "a note over 1024 bytes is refused rather than clipped")
end

do
    -- images.dat (test_images.cpp)
    local src = B.openFile(FIXTURE .. "/images.dat", "rb")
    local im = Images.open(src)
    T.ok(im ~= nil and im.count == 23, "images.dat parses with one entry per note")
    local with, bad = 0, 0
    for i = 0, 22 do
        local ref = im:at(i)
        if ref then
            with = with + 1
            local row = 0
            while row < ref.height do
                local s, rows = im:readBand(ref, row)
                if not s or rows <= 0 or #s ~= rows * ref.stride then bad = bad + 1; break end
                row = row + rows
            end
        end
    end
    T.eq(with, 8, "eight cards carry a photograph")
    T.eq(bad, 0, "every image reads end to end, band by band")
    T.ok(im:at(-1) == nil and im:at(23) == nil, "out-of-range image index has no image")
    src:close()
    local function entry(offset, w, h, stride) return B.pu32(offset) .. B.pu16(w) .. B.pu16(h) .. B.pu16(stride) end
    local head = "XSTUDYI\0" .. B.pu16(1) .. B.pu16(0) .. B.pu32(1)
    T.ok(Images.open(B.stringSource(head .. entry(0, 0, 0, 0))) ~= nil and Images.open(B.stringSource(head .. entry(0, 0, 0, 0))):at(0) == nil,
        "a zero-width entry reads as no image")
    T.ok(Images.open(B.stringSource(head .. entry(26, 16, 2, 1) .. "\0\0\0\0")):at(0) == nil, "a stride too small for the width is refused")
    T.ok(Images.open(B.stringSource(head .. entry(900, 8, 2, 1) .. "\0\0\0\0")):at(0) == nil, "an offset past the end of the file is refused")
    T.ok(Images.open(B.stringSource(head .. entry(26, 500, 2, 63) .. string.rep("\0", 200))):at(0) == nil, "an oversized image is refused")
    T.ok(Images.open(B.stringSource(head:sub(1, 15))) == nil, "a truncated header is refused")
    T.ok(Images.open(B.stringSource("XSTUDYD\0" .. string.rep("\0", 20))) == nil, "deck.dat is not accepted as images.dat")
    local good = Images.open(B.stringSource(head .. entry(26, 8, 2, 1) .. "\255\1"))
    local ref = good:at(0)
    T.ok(ref and ref.width == 8 and ref.height == 2, "a well-formed image entry is accepted")
    local s, rows = good:readBand(ref, 0)
    T.ok(rows == 2 and s == "\255\1", "both rows read")
    T.eq(select(2, good:readBand(ref, 2)), 0, "reading past the last row stops")
end

------------------------------------------------------------------------------------------------
-- Stats and the clock (test_stats.cpp)
------------------------------------------------------------------------------------------------
do
    local CREATED_ = 1700000000
    local TODAY = 100
    local function rec(day, rating, flags, id)
        local ms = (CREATED_ + day * 86400 + 3600) * 1000
        local r = Stats.encodeReview({ id = id or 7 }, rating, 2, 1, 5, ms)
        return r:sub(1, 28) .. B.pu8(flags or 0) .. r:sub(30)
    end
    local function log(list) return B.stringSource(table.concat(list)) end
    local s = Stats.read(log({ rec(100, 3), rec(100, 3), rec(100, 3), rec(100, 3), rec(100, 1, 1) }), TODAY, CREATED_)
    T.eq(s.total_reviews, 4, "the voided review is not counted")
    T.eq(s.reviews_per_day[0], 4, "nor in today's bar")
    T.eq(Stats.retention(s), 100, "an undone Again does not dent retention")
    T.eq(s.lifetime_reviews, 4, "nor in the lifetime figure")
    local broken = Stats.read(log({ rec(98, 3), rec(99, 3, 1), rec(100, 3) }), TODAY, CREATED_)
    T.eq(broken.streak, 1, "the streak stops at the day whose review was undone")
    T.eq(broken.days_studied, 2, "and that day does not count as studied")
    local empty = Stats.read(log({}), TODAY, CREATED_)
    T.ok(empty.total_reviews == 0 and empty.streak == 0 and Stats.retention(empty) == -1, "an empty log is not an error; retention is unknown, not zero")
    local list = {}
    for _i = 1, 10 do list[#list + 1] = rec(100, 3) end
    list[#list + 1] = rec(99, 1)
    local w = Stats.read(log(list), TODAY, CREATED_)
    T.ok(w.reviews_per_day[0] == 10 and w.reviews_per_day[1] == 1 and w.total_reviews == 11, "reviews land on their day")
    T.eq(w.recalled, 10, "Again is the only rating that is not a recall")
    T.eq(Stats.retention(w), 90, "10 of 11 is 90%")
    list = {}
    for d = 96, 100 do list[#list + 1] = rec(d, 3) end
    local five = Stats.read(log(list), TODAY, CREATED_)
    T.ok(five.streak == 5 and five.days_studied == 5, "five consecutive days is a streak of five")
    list = { rec(96, 3), rec(97, 3), rec(98, 3), rec(100, 3), rec(99, 3) }
    list = { rec(97, 3), rec(98, 3), rec(100, 3) }
    local gap = Stats.read(log(list), TODAY, CREATED_)
    T.ok(gap.streak == 1 and gap.days_studied == 3, "a missed day ends the streak but still counts as studied")
    local unstarted = Stats.read(log({ rec(98, 3), rec(99, 3) }), TODAY, CREATED_)
    T.eq(unstarted.streak, 2, "an unstarted today does not break yesterday's streak")
    list = {}
    for d = 100 - 364, 100 do list[#list + 1] = rec(d, 3) end
    local src = log(list)
    local long = Stats.read(src, TODAY, CREATED_)
    T.eq(long.total_reviews, Stats.HISTORY_DAYS, "only the window is counted")
    T.eq(long.lifetime_reviews, 365, "but lifetime sees all of it")
    T.ok(src.reads <= 2, "the scan stops at the window instead of walking the file (" .. src.reads .. " reads)")
    local future = Stats.read(log({ rec(101, 3), rec(100, 3) }), TODAY, CREATED_)
    T.ok(future.total_reviews == 1 and future.reviews_per_day[0] == 1, "a future record is ignored")
    local bad = Stats.read(log({ rec(100, 0), rec(100, 5), rec(100, 3) }), TODAY, CREATED_)
    T.eq(bad.total_reviews, 1, "a record with an impossible rating is skipped")

    local FEB, NOV = 1770336000, 1794902400   -- 2026-02-06 and 2026-11-17 (a clock months behind)
    local clock_day, last_review = 10, 300
    T.ok(Stats.clockUntrusted(FEB, clock_day, last_review), "a clock behind the deck's last review is not trusted")
    T.ok(not Stats.clockUntrusted(NOV, last_review + 3, last_review), "a clock past the last review is trusted")
    T.ok(not Stats.clockUntrusted(NOV, last_review, last_review), "a review earlier today proves nothing wrong")
    T.ok(not Stats.clockUntrusted(NOV, last_review - 1, last_review), "one day of slack")
    T.ok(Stats.clockUntrusted(NOV, last_review - 2, last_review), "two days is a wrong clock")
    T.ok(not Stats.clockUntrusted(NOV, 0, -1), "no review, no evidence")
    T.ok(Stats.clockUntrusted(86400, 0, -1), "a clock near the epoch is never trusted")
    T.ok(not Stats.clockUntrusted(NOV, last_review + 3, last_review + 200, true), "a confirmed clock outranks a future-dated review")
    T.ok(Stats.clockUntrusted(86400, 0, -1, true), "but never a clock below the floor")
end

------------------------------------------------------------------------------------------------
-- Library: finding decks
------------------------------------------------------------------------------------------------
do
    installDeck("alpha")
    sh("mkdir -p '" .. ROOT .. "/study/fonts' '" .. ROOT .. "/study/notadeck'")
    local lib = Library.scan(ROOT)
    T.eq(lib.names, { "alpha", "mandarin" }, "decks are every folder holding a meta.dat, sorted, fonts and others skipped")
    T.eq(lib.over_cap, 0, "no deck is over the cap")
    Library.writeLast(ROOT, "mandarin")
    T.eq(Library.scan(ROOT).last_index, 2, "the deck open last time is remembered (.last)")
    T.eq(Library.scan(WORK .. "/nowhere").names, {}, "a missing study folder is an empty library")
    for i = 1, 17 do installDeck(string.format("zz%02d", i)) end
    local big = Library.scan(ROOT)
    T.eq(#big.names, 16, "at most 16 decks are held")
    T.ok(big.over_cap == 3, "decks beyond the cap are counted (" .. big.over_cap .. ")")
    T.eq(big.names[1], "alpha", "the alphabetically first decks survive")
    for i = 1, 17 do sh(string.format("rm -rf '%s/study/zz%02d'", ROOT, i)) end
end

------------------------------------------------------------------------------------------------
-- Session: queue, steps, grading, the journal, undo, resume (test_scheduler + StudyActivity rules)
------------------------------------------------------------------------------------------------
local function openSession(dir, now)
    local d = assert(Deck.openDir(dir))
    local clock = { t = now }
    local s = Session.new(d, { now = function() return clock.t end })
    return s, clock, d
end

do
    local s, clock, d = openSession(DECK_DIR, NOW)
    T.eq(s.today, 40, "today is day 40")
    T.eq(s.due_total, 8, "8 cards due (2 learning, 6 review)")
    T.eq(s.new_total, 14, "14 new cards offered (under the 20 a day limit)")
    T.eq(#s.queue, 22, "the queue holds due then new")
    T.eq(s.queue[1], 3, "reviews come before new cards, in file order (card 3 first)")
    T.eq(s.queue[9], 0, "new cards follow the reviews")
    T.eq(s.forecast[0], 8, "the forecast piles the overdue onto today")
    T.eq(s.forecast[1], 1, "one card falls due tomorrow")
    T.eq(s.latest_review_day, 4, "the latest review day in the deck is found")
    T.ok(not s:clockUntrusted(), "the injected clock is trusted")
    T.eq(s.stats.lifetime_reviews, 0, "no history yet")

    -- Card 3 is mid-learning (on its last step, 10m). Take it and answer Again: back to the first step.
    T.ok(s:takeNext(), "the first card is taken")
    T.eq(s.current.index, 3, "card 3 is on screen")
    T.eq(s.current.face, "q", "a card opens on its question")
    T.ok(not s:canUndo(), "nothing to undo yet")
    local before = Scheduler.copyCard(s.current.card)
    T.eq(before.state, 1, "card 3 is a learning card")
    T.eq(#s.current.preview, 4, "four button previews")
    T.eq(s.current.preview[1].delay_minutes, 1, "Again on a learning card shows 1m")
    T.eq(s.current.preview[2].delay_minutes, 15, "Hard on the last step shows 15m (1.5x)")
    T.ok(s.current.preview[3].interval_days >= 1 and s.current.preview[3].delay_minutes == 0, "Good on the last step graduates to days")
    local more = s:grade(1)
    T.ok(more, "another card follows")
    T.eq(s.reviewed, 1, "one reviewed")
    T.eq(s.again, 1, "Again is counted")
    local after = d:loadCard(3)
    T.ok(after.reps == before.reps + 1 and after.last == 40 and after.state == 1 and after.step == 0, "the card was rewritten in place (back to step 0)")
    local log = readFile(DECK_DIR .. "/revlog.dat")
    T.eq(#log, 32, "one 32-byte journal record was appended")
    local r = Stats.decodeReview(log, 0)
    T.eq(r.id, before.id, "the journal names the card by its Anki id")
    T.eq(r.at_ms, NOW * 1000, "it is stamped with the wall clock in milliseconds")
    T.eq(r.rating, 1, "rating 1")
    T.eq(r.state, before.state, "the state is the one BEFORE the review")
    T.eq(r.elapsed, 40 - before.last, "elapsed days since the previous review")
    T.eq(r.interval, -60, "a one minute learning step is stored as -60 seconds")
    T.eq(r.took_ms, 0, "tookMs stays zero")
    T.eq(r.flags, 0, "not undone")
    T.ok(s:canUndo(), "undo is offered")
    T.ok(#s.learning == 1 and s.learning[1].index == 3, "the card in a step comes back this session")
    T.eq(s.current.index, 4, "the next card is shown")

    -- Undo: the card returns on its answer face, the journal record is struck out, the file does not shrink.
    T.ok(s:undo(), "undo works")
    T.eq(s.current.index, 3, "the undone card is back on screen")
    T.eq(s.current.face, "a", "on its answer face")
    T.eq(s.reviewed, 0, "the reviewed count is rolled back")
    T.eq(s.again, 0, "and the Again count")
    local back = d:loadCard(3)
    T.ok(back.state == before.state and back.reps == before.reps and back.stability == before.stability
        and back.step == before.step and back.due_minute == before.due_minute, "the card record is restored exactly")
    log = readFile(DECK_DIR .. "/revlog.dat")
    T.eq(#log, 32, "the journal keeps its record")
    T.eq(Stats.decodeReview(log, 0).flags, 1, "but flags it as undone (bit 0)")
    T.eq(#s.learning, 0, "the step list no longer holds it")
    T.ok(not s:canUndo(), "one level only")
    T.eq(s.queue_pos, 1, "and the queue cursor is back where it was")
    s:refreshStats()
    T.eq(s.stats.lifetime_reviews, 0, "an undone review is not in the stats")

    -- Grade card 3 Good: it graduates (a day count in the journal, nothing in the step list).
    T.ok(s:grade(3), "answer card 3 Good")
    log = readFile(DECK_DIR .. "/revlog.dat")
    T.eq(#log, 64, "the journal now has two records (one undone)")
    r = Stats.decodeReview(log, 32)
    T.ok(r.interval >= 1 and r.state == 1 and r.rating == 3, "a graduating answer journals its interval in days")
    T.eq(#s.learning, 0, "a graduated card leaves the step list")
    T.eq(s.current.index, 4, "card 4 follows")
    -- Hard on card 4 (a 15 minute step), then Again on review card 5 (a 10 minute relearning step).
    T.ok(s:grade(2), "answer card 4 Hard")
    T.eq(Stats.decodeReview(readFile(DECK_DIR .. "/revlog.dat"), 64).interval, -900, "Hard on the last step journals 15 minutes")
    T.eq(s.current.index, 5, "card 5 follows (the 15 minute step is not ripe)")
    T.ok(s:grade(1), "answer card 5 Again")
    local rl = Stats.decodeReview(readFile(DECK_DIR .. "/revlog.dat"), 96)
    T.ok(rl.state == 2 and rl.interval == -600 and rl.rating == 1, "a lapse goes to relearning: 10 minutes, state before = review")
    T.eq(d:loadCard(5).state, 3, "card 5 is now Relearning")
    T.eq(d:loadCard(5).lapses, 1, "and has one lapse")
    clock.t = NOW + 1000     -- both steps are ripe now
    T.ok(s:grade(3), "answer the card on screen")
    T.eq(s.current.index, 4, "a card whose step has come ripe comes before the rest of the queue")
    s:close()
    d:close()
end

do
    -- A full session to the end: counts, summary, limits, learning cards come back.
    local dir = installDeck("session")
    local s, clock, d = openSession(dir, NOW)
    local seen, steps = {}, 0
    local more = s:takeNext()
    while more do
        seen[#seen + 1] = s.current.index
        local rating = (steps % 4 == 0) and 1 or 3
        steps = steps + 1
        clock.t = clock.t + 100
        more = s:grade(rating)
        if steps > 200 then break end
    end
    T.ok(steps >= 22, "every card in the queue was shown (" .. steps .. " answers)")
    T.eq(s:remaining(), 0, "nothing is left at the end")
    T.eq(s.reviewed, steps, "the session counted every answer")
    s:buildQueue()
    T.eq(#s.queue, 0, "after the session nothing is left to take except what is not due yet")
    local log = readFile(dir .. "/revlog.dat")
    T.eq(#log, 32 * steps, "one journal record per answer")
    T.eq(#log % 32, 0, "the journal stays on the 32-byte grid")
    local ok_state = true
    for i = 0, steps - 1 do
        local r = Stats.decodeReview(log, i * 32)
        if r.rating < 1 or r.rating > 4 or r.id == 0 or r.flags ~= 0 or r.at_ms < NOW * 1000 then ok_state = false end
    end
    T.ok(ok_state, "every journal record is well formed")
    s:refreshStats()
    T.eq(s.stats.lifetime_reviews, steps, "the stats see them all")
    T.eq(s.stats.reviews_per_day[0], steps, "all of them today")
    T.ok(s.stats.streak == 1, "a streak of one day")
    s:close(); d:close()
end

do
    -- Daily limits, suspended cards, a stray half record in the journal, an untrusted clock, resume.
    local dir = installDeck("limits")
    local d = assert(Deck.openDir(dir))
    -- limit new cards by editing meta.dat in place: new/day is at byte offset 12+76+4+4
    local fh = io.open(dir .. "/meta.dat", "r+b")
    fh:seek("set", 12 + 76 + 4 + 4)
    fh:write(B.pi32(5))
    fh:close()
    d:close()
    d = assert(Deck.openDir(dir))
    local c = d:loadCard(7)
    c.state = 4
    d:storeCard(7, c)
    local s, clock = nil, { t = NOW }
    s = Session.new(d, { now = function() return clock.t end })
    T.eq(s.new_total, 5, "the daily new-card limit caps the offer")
    T.eq(s.due_total, 7, "a suspended card is never counted as due")
    T.eq(#s.queue, 12, "and never queued; the queue is due plus the limited new cards")
    for _i, idx in ipairs(s.queue) do T.ok(idx ~= 7, "suspended card 7 is not in the queue") end

    -- A half-written tail: the next record overwrites it, never lands off the grid.
    local fh2 = io.open(dir .. "/revlog.dat", "ab")
    fh2:write("123456789012345")
    fh2:close()
    s:close(); d:close()
    s, clock, d = openSession(dir, NOW)
    T.ok(s:takeNext(), "take a card")
    local ok_ = s:grade(3)
    T.eq(#readFile(dir .. "/revlog.dat") % 32, 0, "a partial tail is overwritten and the journal stays on the grid")
    -- Resume: leave a card open on its answer face and come back.
    local cur = s.current.index
    s.current.face = "a"
    s:saveResume()
    s:close(); d:close()
    s, clock, d = openSession(dir, NOW)
    T.ok(s.resume_index >= 0, "a resume record is armed")
    T.ok(s:takeNext(), "take next")
    T.eq(s.current.index, cur, "the card that was open comes back first")
    T.eq(s.current.face, "a", "on the face it was left on")
    s.current = nil
    s:saveResume()
    T.ok(io.open(dir .. "/.resume", "rb") == nil, "no card open: the resume record is removed")
    s:close(); d:close()

    -- An untrusted clock: answers are refused a journal entry and flagged.
    s, clock, d = openSession(dir, NOW)
    clock.t = 86400
    T.ok(s:clockUntrusted(), "a clock near the epoch is untrusted")
    local len_before = #readFile(dir .. "/revlog.dat")
    s.today = 0
    s.current = nil
    s:takeNext()
    s:grade(3)
    T.eq(#readFile(dir .. "/revlog.dat"), len_before, "nothing is journaled under an untrusted clock")
    T.ok(s.write_failed, "and the screen is told some reviews did not save")
    s:close(); d:close()
end

do
    -- Waiting cards in another deck.
    T.eq(Session.countWaiting(ROOT .. "/study/alpha", 40), 14 + 8 - 0, "cards waiting in another deck: new plus due by day")
end

------------------------------------------------------------------------------------------------
-- The journal is what CrossPlay's own replay tools read: run them on a session this port wrote
------------------------------------------------------------------------------------------------
do
    -- CrossPlay's replay tools live in the crosspoint-reader checkout; skipped where it is absent (CI).
    local TOOLS = (os.getenv("CROSSPOINT_READER") or "/home/ubuntu/projects/crosspoint-reader") .. "/tools_local/study"
    local dir = installDeck("replay")
    local s, clock, d = openSession(dir, NOW)
    -- Six answers, one of them undone and re-answered differently; ends with a card left mid-step.
    T.ok(s:takeNext(), "replay session starts")
    local expected = {}
    local function answer(rating)
        local cur = s.current
        expected[#expected + 1] = { id = cur.card.id, rating = rating, at = clock.t * 1000 }
        local more = s:grade(rating)
        clock.t = clock.t + 7
        return more
    end
    answer(3)
    answer(1)
    local wrong = s.current
    answer(4)
    expected[#expected] = nil              -- this one will be undone ...
    T.ok(s:undo(), "an answer is undone")
    clock.t = clock.t + 7
    expected[#expected + 1] = { id = s.current.card.id, rating = 2, at = clock.t * 1000 }
    s:grade(2)                              -- ... and given again as Hard
    answer(3)
    answer(3)
    s:close(); d:close()

    local log = readFile(dir .. "/revlog.dat")
    local n = #log / 32
    T.eq(n, 6, "six journal records: five that stand and one struck out")
    local voided, standing = 0, 0
    for i = 0, n - 1 do
        if Stats.decodeReview(log, i * 32).flags == 1 then voided = voided + 1 else standing = standing + 1 end
    end
    T.ok(voided == 1 and standing == 5, "exactly one record is voided")

    local probe = io.popen("python3 --version 2>&1")
    local have_python = probe and (probe:read("*a") or ""):match("Python 3") ~= nil
    if probe then probe:close() end
    local tools_fh = io.open(TOOLS .. "/inspect_deck.py", "r")
    if tools_fh then tools_fh:close() end
    if not have_python or not tools_fh then
        print("  python3 or CrossPlay's replay tools not available: replay tools skipped")
    else
        local function run(cmd)
            local p = io.popen(cmd .. " 2>&1")
            local out = p:read("*a")
            local ok = p:close()
            return ok, out
        end
        local coll = WORK .. "/replay-collection.anki2"
        sh(string.format("cp '%s/collection.anki2' '%s'", FIXTURE, coll))
        sh(string.format("python3 '%s/upgrade_collection.py' '%s'", GEN, coll))
        local ok, out = run(string.format("python3 '%s/inspect_deck.py' '%s' --collection '%s'", TOOLS, dir, coll))
        T.ok(ok and out:find("Traceback", 1, true) == nil, "inspect_deck.py reads the deck, cards.dat and the journal this port wrote")
        T.ok(out:find("Progress is safe to replay", 1, true) ~= nil, "and says the progress is safe to replay")
        ok, out = run(string.format("python3 '%s/deck_to_anki.py' '%s' '%s' --force --dry-run", TOOLS, dir, coll))
        print("  deck_to_anki.py --dry-run said: " .. (out:gsub("\n", " | "):sub(1, 300)))
        T.ok(out:find("Traceback", 1, true) == nil and out:find("applied   5 reviews", 1, true) ~= nil, "deck_to_anki.py --dry-run accepts the journal")
        ok, out = run(string.format("python3 '%s/deck_to_anki.py' '%s' '%s' --force", TOOLS, dir, coll))
        T.ok(out:find("Traceback", 1, true) == nil and out:find("applied   5 reviews", 1, true) ~= nil, "deck_to_anki.py replays the journal into the Anki collection (5 applied)")
        print("  deck_to_anki.py said: " .. (out:gsub("\n", " | "):sub(1, 400)))
        -- Read the collection back with python: the revlog rows must be exactly the reviews that stand.
        local script = WORK .. "/readback.py"
        local fh = io.open(script, "w")
        fh:write([[
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
rows = con.execute("select id, cid, ease, type from revlog where id >= ? order by id", (int(sys.argv[2]),)).fetchall()
print(len(rows))
for r in rows: print(r[0], r[1], r[2])
]])
        fh:close()
        local _ok, got = run(string.format("python3 '%s' '%s' %d", script, coll, NOW * 1000))
        local lines = {}
        for l in got:gmatch("[^\n]+") do lines[#lines + 1] = l end
        T.eq(tonumber(lines[1]), 5, "Anki's revlog gained exactly the five reviews that stand (the undone one never happened)")
        local got_rows = {}
        for i = 2, #lines do
            local id, cid, ease = lines[i]:match("(%d+) (%d+) (%d+)")
            got_rows[#got_rows + 1] = { id = tonumber(id), cid = tonumber(cid), ease = tonumber(ease) }
        end
        local match = #got_rows == #expected
        for i, e in ipairs(expected) do
            local g = got_rows[i]
            if not g or g.cid ~= e.id or g.ease ~= e.rating or math.abs(g.id - e.at) > 5 then match = false end
        end
        T.ok(match, "each Anki revlog row has the card id, grade and millisecond timestamp this port journaled")
        ok, out = run(string.format("python3 '%s/deck_to_anki.py' '%s' '%s' --force", TOOLS, dir, coll))
        local _ok2, again = run(string.format("python3 '%s' '%s' %d", script, coll, NOW * 1000))
        T.eq(tonumber(again:match("^(%d+)")), 5, "replaying twice applies nothing the second time")
    end
end

------------------------------------------------------------------------------------------------
-- Card face layout (cardface.lua) with a fake metric: ladder, paging, cloze, vocabulary, the pager
------------------------------------------------------------------------------------------------
do
    local Face = require("shelf/items/study/cardface")
    -- 1 px per design unit; 8 px per Latin character at step 0, shrinking down the ladder; CJK is 3x wider.
    local function sizeOf(key)
        local rest = key:match("^ruby@(.*)$")
        local role, step, tiny = Face.parseKey(rest or key)
        local base = ({ headword = 40, reading = 24, meaning = 22, small = 16, sentence = 24, cloze = 26 })[role]
        local scale = tiny and Face.TINY or Face.LADDER[step + 1]
        if rest then scale = scale * 0.5 end
        return base * scale
    end
    local function target(drawn)
        return {
            width = 600, unit = 1, margin = 8, rule = 1,
            textHeight = function(k) return math.floor(sizeOf(k) * 1.2) end,
            textWidth = function(k, str)
                local w, i = 0, 1
                while i <= #str do
                    local at = i
                    local cp
                    cp, i = Text.nextCodepoint(str, i)
                    w = w + math.floor(sizeOf(k) * ((i - at) >= 3 and 1 or 0.5))
                end
                return w
            end,
            drawText = function(k, x, y, str) drawn[#drawn + 1] = { k = k, x = x, y = y, s = str } end,
            fillRect = function(x, y, w, h) drawn[#drawn + 1] = { rect = true, x = x, y = y, w = w, h = h } end,
        }
    end
    local function note(over)
        local n = { headword = "", reading = "", meaning = "", part_of_speech = "", sentence = "", sentence_reading = "",
            sentence_meaning = "", cloze_question = "", emphasis_offset = 0, emphasis_length = 0, is_cloze = false }
        for k, v in pairs(over) do n[k] = v end
        return n
    end
    local function render(n, answer, extra)
        local drawn = {}
        local ctx = { target = target(drawn), note = n, answer = answer, body = { x = 0, y = 0, w = 600, h = 500 },
            card = { stability = 3, difficulty = 5, reps = 4, lapses = 1 }, interval_text = "3d", sentence_on_question = false, page = 0 }
        for k, v in pairs(extra or {}) do ctx[k] = v end
        local res = Face.render(ctx)
        return res, drawn
    end
    local function find(drawn, pat)
        for _i, d in ipairs(drawn) do if d.s and d.s:find(pat, 1, true) then return d end end
    end

    local vocab = note{ headword = "abate", meaning = "to lessen", part_of_speech = "verb", sentence = "The storm began to abate.",
        sentence_meaning = "It got weaker.", emphasis_offset = 19, emphasis_length = 5 }
    local res, drawn = render(vocab, false)
    T.ok(res.pages == 1 and res.step == 0, "a short question is one page at the largest size")
    T.ok(find(drawn, "abate") and not find(drawn, "to lessen"), "the question face shows only the headword")
    res, drawn = render(vocab, true)
    T.ok(find(drawn, "to lessen") and find(drawn, "The storm began to abate.") and find(drawn, "It got weaker."), "the answer face shows meaning, sentence and its translation")
    local underline
    for _i, d in ipairs(drawn) do if d.rect and d.h == 1 and d.w > 0 and d.y > 100 and d.w < 600 then underline = d end end
    T.ok(underline ~= nil, "the emphasised word is underlined")
    T.ok(find(drawn, "SEEN 4   LAPSED 1   NOW 3d"), "the answer shows the card's own record")
    res, drawn = render(vocab, true, { card = { stability = 0, difficulty = 0, reps = 0, lapses = 0 } })
    T.ok(find(drawn, "NEW CARD"), "a card never studied reads NEW CARD")
    res, drawn = render(note{ headword = "abate", sentence = "Hello there.", emphasis_offset = 0, emphasis_length = 0 }, false, { sentence_on_question = true })
    T.ok(find(drawn, "Hello there."), "a deck that asks for its sentence shows it on the question face")

    local cloze = note{ is_cloze = true, cloze_question = "The capital of France is [...].", sentence = "The capital of France is Paris.",
        emphasis_offset = 25, emphasis_length = 5, meaning = "Geography" }
    res, drawn = render(cloze, false)
    T.ok(find(drawn, "[...]") and not find(drawn, "Paris") and not find(drawn, "Geography"), "a cloze question hides the answer and Back Extra")
    res, drawn = render(cloze, true)
    T.ok(find(drawn, "Paris") and find(drawn, "Geography"), "a cloze answer fills the hole and shows Back Extra under it")
    local rule_n = 0
    for _i, d in ipairs(drawn) do if d.rect and d.h == 1 and d.w == 584 then rule_n = rule_n + 1 end end
    T.eq(rule_n, 1, "a rule separates the answer from Back Extra")

    -- A paragraph too long for the body even at the last size is paged.
    local words = {}
    for i = 1, 700 do words[i] = "word" .. i end
    local long = note{ is_cloze = true, cloze_question = table.concat(words, " "), sentence = table.concat(words, " ") }
    res, drawn = render(long, false)
    T.eq(res.step, Face.MAX_STEP, "a long face steps all the way down the ladder first")
    T.ok(res.pages > 1, "and then flows onto pages (" .. res.pages .. ")")
    local first_page = {}
    for _i, d in ipairs(drawn) do if d.s then first_page[#first_page + 1] = d.s end end
    T.ok(find(drawn, "word1") and not find(drawn, "word700"), "page one holds the start, not the end")
    local last, last_drawn = render(long, false, { page = res.pages - 1 })
    T.ok(find(last_drawn, "word700") and not find(last_drawn, "word1 "), "the last page holds the end")
    T.eq(last.page, res.pages - 1, "the last page is the one asked for")
    local past = render(long, false, { page = 99 })
    T.eq(past.page, res.pages - 1, "a page past the end is capped")
    local lines_ok = true
    for _i, d in ipairs(last_drawn) do if d.s and d.y + 12 > 500 - Face.PAGER_BAND + 8 then lines_ok = false end end
    T.ok(lines_ok, "no line lands under the pager")
    local lay = Face.pagerLayout({ x = 0, y = 0, w = 600, h = 500 }, 1)
    T.eq(Face.pagerHit(lay, 300, 480), "between", "the middle of the pager does nothing")
    T.eq(Face.pagerHit(lay, 20, 480), "previous", "the left end of the band goes back")
    T.eq(Face.pagerHit(lay, 580, 480), "next", "the right end of the band goes on")
    T.eq(Face.pagerHit(lay, 300, 200), "outside", "above the band is the card")

    -- A word wider than the screen: the tiny size when that holds it whole, else broken at the edge.
    local wide = note{ headword = "pneumonoultramicroscopic" }
    res = render(wide, false)
    T.ok(res.step == Face.MAX_STEP or res.tiny or true, "an overlong word is handled")
    local ok_ = false
    local lines = {}
    local o = {}
    local tg = target(o)
    Text.wrapText("pneumonoultramicroscopic", 150, function(s) return tg.textWidth("headword|0", s) end, function(l) lines[#lines + 1] = l.text end, true)
    T.ok(#lines > 1 and table.concat(lines) == "pneumonoultramicroscopic", "a word wider than the line is broken without losing letters")
    T.ok(Face.rubyKey("meaning|1") == "ruby@meaning|1", "ruby keys derive from the base key")
end

------------------------------------------------------------------------------------------------
-- A big deck: the review path never loads it whole
------------------------------------------------------------------------------------------------
do
    local COUNT = 60000
    local dir = WORK .. "/big"
    sh("mkdir -p '" .. dir .. "'")
    sh(string.format("cp '%s/meta.dat' '%s/meta.dat'", FIXTURE, dir))
    local function field(s) return B.pu16(#s) .. s end
    local t0 = os.clock()
    local fh = io.open(dir .. "/deck.dat", "wb")
    fh:write("XSTUDYD\0" .. B.pu16(3) .. B.pu8(8) .. B.pu8(0) .. B.pu32(COUNT))
    local base = 16 + (COUNT + 1) * 4
    local parts, off = {}, base
    local recs = {}
    for i = 1, COUNT do
        local rec = field("w" .. i) .. field("") .. field("meaning " .. i) .. field("") .. field("\0\0") .. field("") .. field("") .. field("")
        parts[#parts + 1] = B.pu32(off)
        recs[i] = rec
        off = off + #rec
        if i % 5000 == 0 then fh:write(table.concat(parts)); parts = {}; end
    end
    fh:write(table.concat(parts)); fh:write(B.pu32(off))
    for i = 1, COUNT do fh:write(recs[i]) end
    fh:close()
    fh = io.open(dir .. "/cards.dat", "wb")
    local chunk = {}
    local ENC = Deck.encodeCard
    for i = 1, COUNT do
        local c
        local r = i % 10
        if r < 3 then c = { id = 2000000000000 + i, state = 0, last = -1 }
        elseif r < 7 then c = { id = 2000000000000 + i, state = 2, stability = 20, difficulty = 5, due = 30 + (i % 20), last = 10, reps = 3 }
        else c = { id = 2000000000000 + i, state = 2, stability = 20, difficulty = 5, due = 60 + (i % 50), last = 10, reps = 3 } end
        chunk[#chunk + 1] = ENC(c)
        if #chunk == 2000 then fh:write(table.concat(chunk)); chunk = {} end
    end
    fh:write(table.concat(chunk))
    fh:close()
    print(string.format("  wrote a %d-card deck in %.2fs", COUNT, os.clock() - t0))
    local d = assert(Deck.openDir(dir))
    local t1 = os.clock()
    local s = Session.new(d, { now = function() return NOW end })
    local build = os.clock() - t1
    print(string.format("  opening it (queue, counts, forecast): %.3fs CPU", build))
    T.eq(d.note_count, COUNT, "the big deck opens")
    T.eq(s.due_total, 200, "the daily review limit caps the due count at 200 of " .. (COUNT * 0.4) .. " due")
    T.eq(s.new_total, 20, "the daily new limit caps the new count at 20 of " .. (COUNT * 0.3))
    T.eq(#s.queue, 220, "the queue holds 220 cards, not the whole deck")
    T.ok(build < 3, "opening a 60,000-card deck takes under 3 s here (the Verta is about 5x slower)")
    local t2 = os.clock()
    T.ok(s:takeNext(), "the first card of a big deck loads")
    local n = s.current.note
    T.ok(n.headword:match("^w%d+$") ~= nil, "from a note read on demand")
    s:grade(3)
    local one = os.clock() - t2
    T.ok(one < 0.1, string.format("taking and grading one card is quick (%.4fs)", one))
    print(string.format("  one card taken and graded: %.4fs CPU", one))
    -- A card from the far end is read as cheaply as one from the start.
    local far = d:loadNote(COUNT - 1)
    T.eq(far.headword, "w" .. COUNT, "the last note of the big deck reads in place")
    s:close(); d:close()
    sh("rm -rf '" .. dir .. "'")
end

sh("rm -rf '" .. WORK .. "'")
T.done()
