--[[--
School's data: the exam packs on this reader, and the answers given.

A pack is one exam of a practice site (phd.asir.dev, bmd.asir.dev) as reader-inbox's school_pack.py makes it: its
questions with their explanations, its study guide, its pictures. It lies in <data dir>/school/<id>.json with the
pictures in school/files/. Ids, answer letters, order and sections are the site's.

Answers are kept per exam in settings/shelf/school_<id>.lua:
    answers[id] = { a = "B", at = epoch }        a row of a table question has an id of its own
    flags[id] = true, crossed[id] = "BD"
    pending = { flags, crossed, cleared }        what was changed here since the last sync (answers always go whole)
    summary = { n, done, right, sec = { [n] = done } }   for lists that do not load the pack
    place = { last = { set, id }, guide = { [n] = share read } }
The server merges them into the site's own (school.py there) and sends back the merged ones: Data.applyMerged.
]]

local DataStorage = require("datastorage")
local Store = require("shelf/lib/store")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local rapidjson = require("rapidjson")
local _ = require("gettext")
local T = require("ffi/util").template

local Data = { AUTO_DAYS = 35, KEEP_DAYS = 3 }
local states, manifest, loaded = {}, nil, nil

function Data.dir() return Data.root or (DataStorage:getDataDir() .. "/school") end
function Data.filesDir() return Data.dir() .. "/files" end
function Data.packPath(id) return Data.dir() .. "/" .. id .. ".json" end
function Data.have(id) return lfs.attributes(Data.packPath(id), "mode") == "file" end

function Data.makeDirs()
    for _i, d in ipairs({ Data.dir(), Data.filesDir() }) do
        if lfs.attributes(d, "mode") ~= "directory" then lfs.mkdir(d) end
    end
end

function Data.readJSON(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    local ok, v = pcall(rapidjson.decode, s)
    return ok and type(v) == "table" and v or nil
end

function Data.writeFile(path, s)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then return false end
    local ok = f:write(s)
    f:close()
    if ok and os.rename(tmp, path) then return true end
    os.remove(tmp)
    return false
end

--- Drops what was read from disk, after a sync wrote there.
function Data.forget() manifest, loaded = nil, nil end

--- The exams the server has (as of the last sync): { packs = { { id, course, exam, title, date, sha256, ... } } }.
function Data.manifest()
    manifest = manifest or Data.readJSON(Data.dir() .. "/manifest.json") or { packs = {} }
    if type(manifest.packs) ~= "table" then manifest.packs = {} end
    return manifest
end

function Data.info(id)
    for _i, p in ipairs(Data.manifest().packs) do
        if p.id == id then return p end
    end
end

-- "2027-01-05" to the epoch of that day's noon, so a time zone or a clock change moves no day.
function Data.dayTime(date)
    local y, m, d = tostring(date or ""):match("^(%d+)-(%d+)-(%d+)$")
    return y and os.time{ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 } or nil
end

--- Whole days from today to a date; negative when it is past.
function Data.daysTo(date, now)
    local t = Data.dayTime(date)
    if not t then return nil end
    local n = os.date("*t", now or os.time())
    local today = os.time{ year = n.year, month = n.month, day = n.day, hour = 12 }
    return math.floor((t - today) / 86400 + 0.5)
end

--- "Tue Jan 5", and the same with how far off it is.
function Data.day(date)
    local t = Data.dayTime(date)
    return t and os.date("%a %b ", t) .. tonumber(os.date("%d", t)) or nil
end

function Data.countdown(date, now, sep)
    local n = Data.daysTo(date, now)
    if not n then return nil end
    local off = n == 0 and _("today") or n == 1 and _("tomorrow") or n > 1 and T(_("in %1 days"), n)
    return Data.day(date) .. (off and (sep or ", ") .. off or "")
end

--- Does a sync bring this exam by itself? One here already stays up to date; others come five weeks before their day.
function Data.wanted(p, now)
    if Data.have(p.id) then return true end
    local d = Data.daysTo(p.date, now)
    return d ~= nil and d >= -Data.KEEP_DAYS and d <= Data.AUTO_DAYS
end

--- The pack, with its look-ups. One is kept in memory: an exam's is 1 to 2 MB of text.
function Data.pack(id)
    if loaded and loaded.id == id then return loaded end
    local p = Data.readJSON(Data.packPath(id))
    if not p or p.schema ~= 1 or type(p.questions) ~= "table" then return nil end
    p.byId, p.inSec, p.secs, p.bankName = {}, {}, {}, {}
    for _i, b in ipairs(p.banks or {}) do p.bankName[b.id] = b.name end
    for _i, s in ipairs(p.sections or {}) do p.secs[s.n], p.inSec[s.n] = s, {} end
    for _i, q in ipairs(p.questions) do
        p.byId[q.id] = q
        for _j, n in ipairs(q.sec or {}) do
            if p.inSec[n] then table.insert(p.inSec[n], q.id) end
        end
    end
    loaded = p
    return p
end

-- Answers ---------------------------------------------------------------------------------------------------

function Data.state(id)
    if not states[id] then
        local s = Store.load("school_" .. id) or {}
        for _i, k in ipairs({ "answers", "flags", "crossed", "pending", "place" }) do
            if type(s[k]) ~= "table" then s[k] = {} end
        end
        for _i, k in ipairs({ "flags", "crossed", "cleared" }) do
            if type(s.pending[k]) ~= "table" then s.pending[k] = {} end
        end
        states[id] = s
    end
    return states[id]
end

function Data.save(id)
    local s = Data.state(id)
    local p = loaded and loaded.id == id and loaded
    if p then
        s.summary = Data.count(p, s, p.questions)
        s.summary.sec = {}
        for n, ids in pairs(p.inSec) do s.summary.sec[n] = Data.count(p, s, ids).done end
    end
    Store.save("school_" .. id, s)
end

function Data.dropStates() states = {} end -- for the tests

--- "new", "part" (some rows of a table question), "right" or "wrong"; for a table also its rows right and in all.
function Data.status(q, s)
    if not q.rows then
        local a = s.answers[q.id]
        return not a and "new" or a.a == q.key and "right" or "wrong"
    end
    local done, right = 0, 0
    for _i, r in ipairs(q.rows) do
        local a = s.answers[r.id]
        if a then done = done + 1 end
        if a and a.a == r.key then right = right + 1 end
    end
    local st = done == 0 and "new" or done < #q.rows and "part" or right == #q.rows and "right" or "wrong"
    return st, right, #q.rows
end

function Data.isDone(q, s)
    local st = Data.status(q, s)
    return st == "right" or st == "wrong"
end

--- Counts over questions, or over ids with the pack: { n, done, right, wrong, flagged }.
function Data.count(p, s, list)
    local c = { n = 0, done = 0, right = 0, wrong = 0, flagged = 0 }
    for _i, q in ipairs(list) do
        if type(q) == "string" then q = p.byId[q] end
        if q then
            local st = Data.status(q, s)
            c.n = c.n + 1
            if st == "right" then c.right = c.right + 1 elseif st == "wrong" then c.wrong = c.wrong + 1 end
            if s.flags[q.id] then c.flagged = c.flagged + 1 end
        end
    end
    c.done = c.right + c.wrong
    return c
end

--- Gives the answer of a question: a letter, or for a table { [row id] = letters }. Rows left blank stay unanswered.
function Data.answer(id, q, given, now)
    local s = Data.state(id)
    now = now or os.time()
    if q.rows then
        for _i, r in ipairs(q.rows) do
            if given[r.id] and given[r.id] ~= "" then s.answers[r.id] = { a = given[r.id], at = now } end
        end
    else
        s.answers[q.id] = { a = given, at = now }
    end
    Data.save(id)
    return Data.status(q, s)
end

--- Takes the answer back, here and at the next sync on the site.
function Data.clear(id, q, now)
    local s = Data.state(id)
    for _i, r in ipairs(q.rows or { q }) do
        local a = s.answers[r.id]
        if a then
            -- What the server has is the first answer taken back since the last sync, not one given and cleared after.
            if not s.pending.cleared[r.id] then s.pending.cleared[r.id] = { was = a.a, at = now or os.time() } end
            s.answers[r.id] = nil
        end
    end
    Data.save(id)
end

function Data.flag(id, q, on, now)
    local s = Data.state(id)
    s.flags[q.id] = on and true or nil
    s.pending.flags[q.id] = { on = on and true or false, at = now or os.time() }
    Data.save(id)
end

--- `letters` with one more or one less, in the order of the choices.
function Data.toggled(q, letters, letter)
    local out = {}
    for _i, c in ipairs(q.choices) do
        local on = (letters or ""):find(c.l, 1, true) ~= nil
        if c.l == letter then on = not on end
        if on then out[#out + 1] = c.l end
    end
    return table.concat(out)
end

--- Crosses a choice out, or brings it back.
function Data.cross(id, q, letter, now)
    local s = Data.state(id)
    local x = Data.toggled(q, s.crossed[q.id], letter)
    s.crossed[q.id] = x ~= "" and x or nil
    s.pending.crossed[q.id] = { x = x, at = now or os.time() }
    Data.save(id)
end

--- What goes up for an exam, as JSON, and the time it was written down.
function Data.body(id, now)
    local s = Data.state(id)
    local function object(t) return next(t) and t or rapidjson.object({}) end
    now = now or os.time()
    return rapidjson.encode({ v = 1, answers = object(s.answers), flags = object(s.pending.flags),
        crossed = object(s.pending.crossed), cleared = object(s.pending.cleared) }), now
end

--- Takes the merged answers in. What was done here after `sent_at`, when the request was written, stays.
-- Returns how many answers are new here, and how many went away.
function Data.applyMerged(id, res, sent_at)
    if type(res) ~= "table" or type(res.answers) ~= "table" then return 0, 0 end
    local s, new, came, went = Data.state(id), {}, 0, 0
    local pend = s.pending
    for k, t in pairs(pend) do
        for qid, v in pairs(t) do
            if (v.at or 0) < sent_at then pend[k][qid] = nil end
        end
    end
    for qid, a in pairs(res.answers) do
        local old = s.answers[qid]
        if old and old.at >= sent_at then new[qid] = old
        elseif not pend.cleared[qid] then
            new[qid] = old and old.a == a and old or { a = a, at = sent_at }
            if not old then came = came + 1 end
        end
    end
    for qid, old in pairs(s.answers) do
        if not new[qid] then
            if old.at >= sent_at then new[qid] = old else went = went + 1 end
        end
    end
    s.answers = new
    local flags, crossed = {}, {}
    for qid in pairs(type(res.flags) == "table" and res.flags or {}) do flags[qid] = true end
    for qid, v in pairs(pend.flags) do flags[qid] = v.on or nil end
    for qid, x in pairs(type(res.crossed) == "table" and res.crossed or {}) do crossed[qid] = x end
    for qid, v in pairs(pend.crossed) do crossed[qid] = v.x ~= "" and v.x or nil end
    s.flags, s.crossed, s.synced_at = flags, crossed, sent_at
    if came > 0 or went > 0 or not s.summary then Data.pack(id) end -- read for the counts
    Data.save(id)
    return came, went
end

--- Is there anything the server has not seen?
function Data.unsent(id)
    local s = Data.state(id)
    for _i, t in pairs(s.pending) do if next(t) then return true end end
    for _i, a in pairs(s.answers) do
        if a.at >= (s.synced_at or 0) then return true end
    end
    return false
end

-- Sets of questions -----------------------------------------------------------------------------------------

local function shuffle(t)
    for i = #t, 2, -1 do
        local j = math.random(i)
        t[i], t[j] = t[j], t[i]
    end
    return t
end

--- The ids a set holds now. set = { kind = "all" | "missed" | "flagged" | "mixed", sec = n, bank = id, n = most }.
-- "missed" and "flagged" are what they are when the set is opened: answering one does not take it out of the set.
function Data.ids(p, s, set)
    local out = {}
    local function fits(q)
        if set.bank and q.bank ~= set.bank then return false end
        if set.kind == "missed" then return Data.status(q, s) == "wrong" end
        if set.kind == "flagged" then return s.flags[q.id] == true end
        if set.kind == "mixed" then return not Data.isDone(q, s) end
        return true
    end
    if set.sec then
        for _i, id in ipairs(p.inSec[set.sec] or {}) do
            if fits(p.byId[id]) then out[#out + 1] = id end
        end
    else
        for _i, q in ipairs(p.questions) do
            if fits(q) then out[#out + 1] = q.id end
        end
    end
    if set.kind == "mixed" then
        shuffle(out)
        for i = #out, (set.n or 20) + 1, -1 do out[i] = nil end
    end
    return out
end

--- A section's questions by where they come from: { { id, name, n, done, right, ... }, ... }, only banks that have some.
function Data.bySource(p, s, sec)
    local out = {}
    for _i, b in ipairs(p.banks) do
        local c = Data.count(p, s, Data.ids(p, s, { sec = sec, bank = b.id }))
        if c.n > 0 then
            c.id, c.name = b.id, b.name
            out[#out + 1] = c
        end
    end
    return out
end

--- Where a set starts: its first unanswered question, else its first.
function Data.firstOpen(p, s, ids)
    for i, id in ipairs(ids) do
        if not Data.isDone(p.byId[id], s) then return i end
    end
    return 1
end

function Data.log(...) logger.info("School:", ...) end

return Data
