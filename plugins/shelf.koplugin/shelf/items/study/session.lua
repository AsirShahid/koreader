--[[--
A study session over one open deck: the queue, learning steps, grading, undo, the review journal and
the resume record. Port of the non-drawing half of CrossPlay's StudyActivity.cpp.

Pure LuaJIT, no KOReader modules: the clock is injected (opts.now, default os.time) so tests can
drive days and minutes, and the files are plain io. Never loads a whole deck: cards.dat is scanned in
64-record chunks and one note is read per card shown.

Key rules carried over from the C++:
  * Reviews come before new cards, each up to the deck's daily limit, in file order; the queue holds
    at most 256 cards (a bigger backlog is reached by finishing and starting again).
  * A card answered into a learning step comes back this session when its minute arrives.
  * Every answer is written at once: the card in cards.dat in place, one 32-byte record appended to
    revlog.dat (the file deck_to_anki.py replays into Anki). Undo restores the card and strikes the
    journal record out in place (flag bit 0); the file never shrinks.
  * Answers are not journaled while the clock is untrusted (never set, or behind the deck).
]]

local B = require("shelf/items/study/bytes")
local Deck = require("shelf/items/study/deck")
local Fsrs = require("shelf/items/study/fsrs")
local Images = require("shelf/items/study/images")
local Scheduler = require("shelf/items/study/scheduler")
local Stats = require("shelf/items/study/stats")
local ffi = require("ffi")

local Session = {}
Session.__index = Session

Session.MAX_QUEUE = 256
Session.MAX_LEARNING = 32
Session.FORECAST_DAYS = 14
local CHUNK = 64

local SUSPENDED, NEW = Scheduler.SUSPENDED, Scheduler.NEW

--- deck: an open Deck (Deck.openDir). opts: { now = function() -> epoch seconds }.
function Session.new(deck, opts)
    opts = opts or {}
    local self = setmetatable({}, Session)
    self.deck = deck
    self.now = opts.now or os.time
    self.dir = deck.dir
    self.clock_confirmed = opts.clock_confirmed or false
    self:begin()
    return self
end

local function clamp(n, lo, hi) return n < lo and lo or (n > hi and hi or n) end

function Session:nowMinute()
    local day_start = self.deck.meta.collection_created + self.today * 86400
    local seconds = self.now() - day_start
    if seconds < 0 then return 0 end
    return clamp(math.floor(seconds / 60), 0, 1439)
end

--- Everything that starts over when a deck opens.
function Session:begin()
    local meta = self.deck.meta
    self.today = Deck.dayNumber(meta, self.now())
    self.fsrs = Fsrs.new(meta.has_params and meta.params or nil, meta.desired_retention)
    self.fsrs:setMaximumInterval(meta.maximum_interval)
    local steps = { learn = meta.learn_steps, relearn = meta.relearn_steps }
    if #steps.learn == 0 and #steps.relearn == 0 then steps = Scheduler.defaultSteps() end
    self.scheduler = Scheduler.new(self.fsrs, steps)
    self.write_failed = false
    self.reviewed = 0
    self.again = 0
    self.learning = {}
    self.undo_state = nil
    self.current = nil
    self.took = "nothing"
    self.queue, self.queue_pos = {}, 0
    -- The revlog is created if missing (the one file that has to be created, not opened).
    if self.dir then
        if self.revlog_w then self.revlog_w:close() end
        self.revlog_w = B.openFile(self.dir .. "/revlog.dat", "create")
        local img = B.openFile(self.dir .. "/images.dat", "rb")
        self.images = img and Images.open(img) or nil
    end
    self:buildQueue()
    self:refreshStats()
    self:armResume()
end

function Session:close()
    self.deck.cards_src:flush()
    if self.revlog_w then self.revlog_w:flush(); self.revlog_w:close(); self.revlog_w = nil end
    if self.images and self.images.src.close then self.images.src:close() end
    self.images = nil
end

function Session:clockUntrusted()
    return Stats.clockUntrusted(self.now(), self.today, self.latest_review_day, self.clock_confirmed)
end

-- The queue ---------------------------------------------------------------------------

local recs = ffi.new("study_card_rec[?]", CHUNK)

local function readChunk(src, base, total)
    local count = (total - base) < CHUNK and (total - base) or CHUNK
    local s = src:read(base * 32, count * 32)
    if not s then return nil end
    ffi.copy(recs, s, count * 32)
    return count
end

function Session:buildQueue()
    local deck = self.deck
    local total, minute, today = deck.note_count, self:nowMinute(), self.today
    local src = deck.cards_src
    self.queue, self.queue_pos = {}, 0
    self.due_total, self.new_total, self.latest_review_day = 0, 0, -1
    self.forecast = {}
    for i = 0, Session.FORECAST_DAYS - 1 do self.forecast[i] = 0 end

    local probe = { state = 0, due = 0, due_minute = 0 }
    local due_seen, new_seen = 0, 0
    for base = 0, total - 1, CHUNK do
        local count = readChunk(src, base, total)
        if not count then break end
        for i = 0, count - 1 do
            local r = recs[i]
            -- Every card, suspended ones included: the latest review anywhere is the floor under today.
            if r.last > self.latest_review_day then self.latest_review_day = r.last end
            local state = r.state
            if state ~= SUSPENDED then
                if state == NEW then
                    new_seen = new_seen + 1
                else
                    -- Anything overdue piles onto today.
                    local offset = r.due - today
                    if offset < Session.FORECAST_DAYS then
                        local k = offset < 0 and 0 or offset
                        self.forecast[k] = self.forecast[k] + 1
                    end
                    probe.state, probe.due, probe.due_minute = state, r.due, r.due_minute
                    if Scheduler.isDue(probe, today, minute) then due_seen = due_seen + 1 end
                end
            end
        end
    end
    -- What the deck screen promises is what a session will give: the same daily limits the queue enforces.
    local meta = deck.meta
    local due_total = due_seen < meta.reviews_per_day and due_seen or meta.reviews_per_day
    local new_total = new_seen < meta.new_per_day and new_seen or meta.new_per_day
    if due_total > Session.MAX_QUEUE then due_total = Session.MAX_QUEUE end
    if due_total + new_total > Session.MAX_QUEUE then new_total = Session.MAX_QUEUE - due_total end
    self.due_total, self.new_total = due_total, new_total

    -- Reviews first (Anki's order), then new.
    local queue = self.queue
    for pass = 0, 1 do
        local limit = pass == 0 and meta.reviews_per_day or meta.new_per_day
        local taken = 0
        local base = 0
        while base < total and #queue < Session.MAX_QUEUE and taken < limit do
            local count = readChunk(src, base, total)
            if not count then break end
            local i = 0
            while i < count and #queue < Session.MAX_QUEUE and taken < limit do
                local r = recs[i]
                local state = r.state
                if state ~= SUSPENDED then
                    local is_new = state == NEW
                    local skip
                    if pass == 0 then
                        probe.state, probe.due, probe.due_minute = state, r.due, r.due_minute
                        skip = is_new or not Scheduler.isDue(probe, today, minute)
                    else
                        skip = not is_new
                    end
                    if not skip then
                        queue[#queue + 1] = base + i
                        taken = taken + 1
                    end
                end
                i = i + 1
            end
            base = base + CHUNK
        end
    end
end

--- Cards waiting in a deck this reader holds but does not have open (for "waiting in your other decks").
function Session.countWaiting(dir, today)
    local src = B.openFile(dir .. "/cards.dat", "rb")
    if not src then return 0 end
    local records = math.floor(src:size() / 32)
    local waiting = 0
    for base = 0, records - 1, CHUNK do
        local count = readChunk(src, base, records)
        if not count then break end
        for i = 0, count - 1 do
            local r = recs[i]
            if r.state ~= SUSPENDED then
                if r.state == NEW or r.due <= today then waiting = waiting + 1 end
            end
        end
    end
    src:close()
    return waiting
end

--- Cards still to answer: queue left plus cards in a step, not counting the one on screen.
function Session:remaining()
    return (#self.queue - self.queue_pos) + #self.learning
end

function Session:refreshStats()
    self.stats = nil
    if not self.dir then
        self.stats = Stats.read(B.stringSource(""), self.today, self.deck.meta.collection_created)
        return
    end
    local src = B.openFile(self.dir .. "/revlog.dat", "rb")
    if src then
        self.stats = Stats.read(src, self.today, self.deck.meta.collection_created)
        src:close()
    end
    if not self.stats then self.stats = Stats.read(B.stringSource(""), self.today, self.deck.meta.collection_created) end
end

-- Taking the next card ----------------------------------------------------------------

--- Picks the next card: a learning card whose minute has come, else the queue, else the learning card
--- closest to due. Returns true when a card is now current (self.current).
function Session:takeNext()
    local minute = self:nowMinute()
    local best
    local probe = { state = Scheduler.LEARNING }
    for i, l in ipairs(self.learning) do
        probe.due, probe.due_minute = l.due, l.due_minute
        if Scheduler.isDue(probe, self.today, minute) then best = i; break end
    end

    if not best and self.queue_pos < #self.queue then
        if self.resume_index and self.resume_index >= 0 then
            for i = self.queue_pos + 1, #self.queue do
                if self.queue[i] == self.resume_index then
                    self.queue[i] = self.queue[self.queue_pos + 1]
                    self.queue[self.queue_pos + 1] = self.resume_index
                    break
                end
            end
        end
        self.queue_pos = self.queue_pos + 1
        local index = self.queue[self.queue_pos]
        self.took = "queue"
        local ok = self:loadCurrent(index)
        if ok and index == self.resume_index then self.current.face = self.resume_face or "q" end
        self.resume_index = nil
        return ok
    end

    -- Queue empty and something still in a step: the one closest to due.
    if not best and #self.learning > 0 then
        best = 1
        for i = 2, #self.learning do
            local a, b = self.learning[i], self.learning[best]
            if a.due < b.due or (a.due == b.due and a.due_minute < b.due_minute) then best = i end
        end
    end
    if not best then
        self.took = "nothing"
        return false
    end
    local entry = self.learning[best]
    self.learning[best] = self.learning[#self.learning]
    self.learning[#self.learning] = nil
    self.took = "learning"
    return self:loadCurrent(entry.index)
end

function Session:loadCurrent(index)
    if not index or index < 0 then return false end
    local note = self.deck:loadNote(index)
    local card = self.deck:loadCard(index)
    if not note or not card then return false end
    local cur = { index = index, note = note, card = card, face = "q", page = 0, pages = 1, start_page = 0 }
    if self.images then cur.image = self.images:at(index) end
    cur.preview = self.scheduler:preview(card, self.today, self:nowMinute())
    self.current = cur
    return true
end

-- Answering ---------------------------------------------------------------------------

--- Writes the answered card and appends the journal record. Returns ok, revlog_offset (or nil).
function Session:persist(index, card, rating, outcome)
    local ok = self.deck:storeCard(index, outcome.card)
    local rv = self.revlog_w
    if not rv then return false, nil end   -- refuse to answer a card into nothing
    if self:clockUntrusted() then return false, nil end
    local now_ms = self.now() * 1000
    local elapsed = card.last < 0 and 0 or self.today - card.last
    local interval = outcome.interval_days > 0 and outcome.interval_days or -outcome.delay_minutes * 60
    -- Append on the record grid, never after a half-written tail.
    local at = rv:size()
    local stray = at % Stats.RECORD
    if stray ~= 0 then at = at - stray end
    local rec = Stats.encodeReview(card, rating, card.state, elapsed, interval, now_ms)
    if not rv:write(at, rec) then return false, nil end
    return ok, at
end

function Session:flush()
    self.deck.cards_src:flush()
    if self.revlog_w then self.revlog_w:flush() end
end

--- Grades the current card (rating 1..4). Returns true while another card is up, false when the session
--- has run out (the queue is then rebuilt so the counts are fresh).
function Session:grade(rating)
    local cur = self.current
    local outcome = self.scheduler:answer(cur.card, rating, self.today, self:nowMinute())
    local undo = { index = cur.index, before = Scheduler.copyCard(cur.card), reviewed = self.reviewed,
        again = self.again, entered_learning = false }
    local ok, offset = self:persist(cur.index, cur.card, rating, outcome)
    undo.revlog_offset = offset
    if not ok then self.write_failed = true end
    self.reviewed = self.reviewed + 1
    if rating == 1 then self.again = self.again + 1 end
    self.last_rating = rating

    if outcome.delay_minutes > 0 and #self.learning < Session.MAX_LEARNING then
        self.learning[#self.learning + 1] = { index = cur.index, due = outcome.card.due, due_minute = outcome.card.due_minute }
        undo.entered_learning = true
    end
    self:flush()

    local more = self:takeNext()
    undo.took = self.took
    undo.valid = more
    self.undo_state = more and undo or nil
    if not more then
        self.current = nil
        self:buildQueue()
        self:refreshStats()
    end
    return more
end

function Session:canUndo() return self.undo_state ~= nil and self.undo_state.valid end

--- Takes back the last answer (one level). The card is shown again on its answer face.
function Session:undo()
    local u = self.undo_state
    if not u or not u.valid then return false end
    local cur = self.current

    -- Put the card on screen back where takeNext() found it.
    if u.took == "queue" then
        if self.queue_pos > 0 then self.queue_pos = self.queue_pos - 1 end
    elseif u.took == "learning" then
        if #self.learning < Session.MAX_LEARNING then
            self.learning[#self.learning + 1] = { index = cur.index, due = cur.card.due, due_minute = cur.card.due_minute }
        end
    end
    -- If grading pushed the undone card into a step, take it out again (search: positions move).
    if u.entered_learning then
        for i, l in ipairs(self.learning) do
            if l.index == u.index then
                self.learning[i] = self.learning[#self.learning]
                self.learning[#self.learning] = nil
                break
            end
        end
    end

    if not self.deck:storeCard(u.index, u.before) then self.write_failed = true end
    -- The review is struck out, not removed: the journal is append-only.
    if u.revlog_offset and self.revlog_w then
        if not self.revlog_w:write(u.revlog_offset + Stats.FLAGS_OFFSET, B.pu8(Stats.VOIDED)) then
            self.write_failed = true
        end
    end
    self.reviewed, self.again = u.reviewed, u.again
    local loaded = self:loadCurrent(u.index)
    if loaded then
        self.current.face = "a"      -- the user is here to change a grade
        self.current.page = -1       -- opens where the answer's own text begins
    else
        self.current = nil
        self:refreshStats()
    end
    self.undo_state = nil
    self:flush()
    return loaded
end

-- Resume ------------------------------------------------------------------------------

--- Remembers the card on screen (and its face) by Anki id, or forgets when none is up. Pass false when the
--- card view is not what is showing (the deck screen, the photograph): a stale record would outlive its card.
function Session:saveResume(on_card)
    if not self.dir then return end
    local path = self.dir .. "/.resume"
    local cur = self.current
    if not cur or on_card == false then os.remove(path); return end
    local fh = io.open(path, "wb")
    if not fh then return end
    fh:write(Deck.writeResume(cur.card.id, cur.index, cur.face == "a" and 1 or 0))
    fh:close()
end

function Session:armResume()
    self.resume_index = -1
    if not self.dir then return end
    local fh = io.open(self.dir .. "/.resume", "rb")
    if not fh then return end
    local s = fh:read(Deck.RESUME_BYTES + 1)
    fh:close()
    local rec = Deck.parseResume(s, self.deck.note_count)
    if not rec then return end
    self.resume_index = Deck.resolveResumeIndex(rec, self.deck.note_count, function(i) return self.deck:cardIdAt(i) end)
    self.resume_face = rec.face == 1 and "a" or "q"
end

return Session
