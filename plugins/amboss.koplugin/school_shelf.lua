--[[--
One School shelf in Bookshelf, in place of the AMBOSS shelf and the Rads shelf (Asir, Jan 1: "instead of amboss, rads,
and now like different categories for PhD or bmd or whatever they should all be subcategories under one school
category").

    School
      This week          the coming lectures; each holds its guide section, its questions and its AMBOSS articles
      PHD, BMD, ...      a course: its exams (School's guide and questions) and its AMBOSS units
      AMBOSS             what the AMBOSS shelf had
      Radiology          what the Rads shelf had

Nothing is stored here: the AMBOSS and Radiology levels are those sources' own (amboss_bookshelf.lua), and the exams
are the School app's (shelf.koplugin, shelf/items/school). The sources "amboss" and "rads" stay registered, so a shelf
of his own made with one of them goes on working.
]]

local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local SS = { ID = "school", PREFIX = "school://", TAB_KEY = "crossplay_school_tab_1", SERIES_KEY = "crossplay_series_shelf_1" }

local RADS_KINDS = { Primer = true, Ultrasound = true, resume = true, rads_group = true, rads_all = true }

--- The School app's data, or nil when the shelf plugin is off.
local function data()
    local ok, Data = pcall(require, "shelf/items/school/data")
    return ok and type(Data) == "table" and Data or nil
end

local function exams()
    local Data = data()
    return Data and Data.manifest().packs or {}
end

--- "PHD" from a plan's course; what was asked for by hand and the tests are no course.
local function isCourse(c) return type(c) == "string" and c ~= "" and c ~= "Requested" and c ~= "Test" and c ~= "Review" end

--- The courses there are: those with an exam first, in the server's order, then the plan's others.
function SS.courses(plan)
    local out, seen = {}, {}
    local function add(c)
        if isCourse(c) and not seen[c] then seen[c] = true; out[#out + 1] = c end
    end
    for _i, p in ipairs(exams()) do add(p.course) end
    local more = {}
    for _eid, a in pairs(plan.articles or {}) do
        if type(a) == "table" and not tostring(a.relpath or ""):match("^AMBOSS/Radiology/") and isCourse(a.course) then more[#more + 1] = a.course end
    end
    table.sort(more)
    for _i, c in ipairs(more) do add(c) end
    return out
end

-- No comma in `author`: Bookshelf turns "Tue Jan 5, in 4 days" round as it does "Last, First". `here`: no cloud on it.
local COVERS = (debug.getinfo(1, "S").source:match("^@(.*)/[^/]+$") or ".") .. "/covers/"
local function tile(path, cover, here, title, author, done, n)
    local pct = n and n > 0 and done / n or 0
    return { filepath = SS.PREFIX .. path, title = title, display_title = title, author = author, authors = { author },
        book_pct = pct, percent_finished = pct, status = pct >= 1 and "finished" or pct > 0 and "reading" or "unread",
        read_status = pct >= 1 and "finished" or pct > 0 and "reading" or "unread",
        cover_image_path = COVERS .. cover .. ".png", has_cover = true, downloaded = here, downloaded_mark_off = true }
end

--- An exam as a tile that opens the School app there.
function SS.examTile(p)
    local Data = data()
    local have = Data.have(p.id)
    local s = have and Data.state(p.id).summary or nil
    local when = Data.countdown(p.date, nil, " \u{00B7} ")
    local t = tile(p.id, "exam", have, T(_("Exam %1: guide and questions"), p.exam),
        (when and (when .. " \u{00B7} ") or "") .. (have and T(_("%1 of %2 answered"), s and s.done or 0, p.questions) or _("tap to download")),
        s and s.done or 0, p.questions)
    t.school = { exam = p.id }
    return t
end

--- The guide section and the questions of a lecture, when an exam that is here has one.
function SS.lectureTiles(lecture_id)
    local Data = data()
    local out = {}
    if not Data or type(lecture_id) ~= "string" then return out end
    local base = lecture_id:gsub("__cut$", "")
    for _i, p in ipairs(exams()) do
        if Data.have(p.id) then
            for _j, s in ipairs(p.index or {}) do
                if s.l == base then
                    local at = p.title .. " \u{00B7} \u{00A7}" .. s.n
                    local g = tile(p.id .. "/" .. s.n .. "/guide", "guide", true, T(_("Study guide: %1"), s.t), at)
                    g.school = { exam = p.id, sec = s.n, open = "guide" }
                    out[#out + 1] = g
                    if s.q > 0 then
                        local sum = Data.state(p.id).summary
                        local done = sum and sum.sec and sum.sec[s.n] or 0
                        local q = tile(p.id .. "/" .. s.n .. "/questions", "questions", true, T(_("Questions: %1"), s.t), at .. " \u{00B7} " .. T(_("%1 of %2 answered"), done, s.q), done, s.q)
                        q.school = { exam = p.id, sec = s.n, open = "questions" }
                        out[#out + 1] = q
                    end
                end
            end
        end
    end
    return out
end

local function all(spec, drill) return (spec.fetch(nil, drill, 0, nil)) end

--- The records of a level. BS: amboss_bookshelf.lua's module.
function SS.items(BS, drill)
    local kind = drill and drill.kind
    if kind and RADS_KINDS[kind] then return all(BS.Rads, drill) end
    if kind == "school_rads" then return all(BS.Rads, nil) end
    local plan = require("amboss_store").loadPlan()
    if kind == "school_amboss" then
        local out = {}
        for _i, r in ipairs(all(BS.Spec, nil)) do
            if not (r.drill and r.drill.kind == "this_week") then out[#out + 1] = r end -- This week is one level up
        end
        return out
    end
    if kind == "lecture" then
        local out = SS.lectureTiles(drill.lecture_id)
        for _i, r in ipairs(all(BS.Spec, drill)) do out[#out + 1] = r end
        return out
    end
    if kind == "this_week" then
        local out = all(BS.Spec, drill)
        for _i, r in ipairs(out) do r.book_count = (r.book_count or 0) + #SS.lectureTiles(r.drill and r.drill.lecture_id) end
        return out
    end
    if kind == "school_course" then
        local out = {}
        for _i, p in ipairs(exams()) do if p.course == drill.course then out[#out + 1] = SS.examTile(p) end end
        for _i, r in ipairs(all(BS.Spec, { kind = "courses" })) do
            local unit = tostring(r.title):match("^" .. drill.course:gsub("%p", "%%%0") .. " \u{00B7} (.+)$")
            if unit then
                r.title = T(_("AMBOSS: %1"), unit)
                out[#out + 1] = r
            end
        end
        return out
    end
    if kind then return all(BS.Spec, drill) end

    -- The shelf itself.
    local out, week, rest, bulk = {}, nil, { total = 0, fin = 0 }, nil
    local units = {}
    for _i, r in ipairs(all(BS.Spec, nil)) do
        local k = r.drill and r.drill.kind
        if k == "this_week" then week = r elseif k == "all" then rest = { total = r.book_count, fin = r.finished_count }
        elseif r.is_bulk_download then bulk = r end
    end
    for _i, r in ipairs(all(BS.Spec, { kind = "courses" })) do
        local c = tostring(r.title):match("^(.-) \u{00B7} ")
        if c then
            local u = units[c] or { total = 0, fin = 0 }
            u.total, u.fin = u.total + (r.book_count or 0), u.fin + (r.finished_count or 0)
            units[c] = u
        end
    end
    if week then
        week.title = _("This week")
        out[1] = week
    end
    for _i, c in ipairs(SS.courses(plan)) do
        local u, n = units[c] or { total = 0, fin = 0 }, 0
        for _j, p in ipairs(exams()) do if p.course == c then n = n + 1 end end
        out[#out + 1] = { is_folder = true, title = c, book_count = u.total + n, finished_count = u.fin,
            drill = { kind = "school_course", course = c, label = c } }
    end
    out[#out + 1] = { is_folder = true, title = _("AMBOSS"), book_count = rest.total, finished_count = rest.fin,
        drill = { kind = "school_amboss", label = _("AMBOSS") } }
    local lessons, finished = 0, 0
    for _i, r in ipairs(all(BS.Rads, nil)) do
        if r.is_folder and (r.drill.kind == "Primer" or r.drill.kind == "Ultrasound") then
            lessons, finished = lessons + (r.book_count or 0), finished + (r.finished_count or 0)
        end
    end
    if lessons > 0 then
        out[#out + 1] = { is_folder = true, title = _("Radiology"), book_count = lessons, finished_count = finished,
            drill = { kind = "school_rads", label = _("Radiology") } }
    end
    if bulk then out[#out + 1] = bulk end
    return out
end

--- Opens the School app at an exam, a section, its guide or its questions.
function SS.openApp(BS, start)
    local FM, RUI = require("apps/filemanager/filemanager"), require("apps/reader/readerui")
    local ui = (FM.instance and FM.instance.shelf and FM.instance) or (RUI.instance and RUI.instance.shelf and RUI.instance) or BS.ui
    if ui and ui.shelf and ui.shelf.openSchool then return ui.shelf:openSchool(start) end
    UIManager:show(InfoMessage:new{ text = _("The Games and Apps plugin is turned off, and School is one of its apps.") })
end

function SS.spec(BS)
    return {
        api = 1, label = function() return _("School") end, available = BS.Spec.available, spines = true,
        -- The exams' own records only: an article that is not here keeps the prefix of the source that lists it.
        remote_prefix = SS.PREFIX,
        fetch = function(_source, drill, offset, limit)
            local items, out = SS.items(BS, drill), {}
            local from = tonumber(offset) or 0
            for i = from + 1, math.min(#items, from + (tonumber(limit) or #items)) do out[#out + 1] = items[i] end
            return out, #items
        end,
        open_folder = BS.Spec.open_folder,
        open = function(book, ctx)
            if book.school then
                SS.openApp(BS, book.school)
                return true
            end
            return BS.Spec.open(book, ctx)
        end,
        info = function(book, ctx)
            if book.school then return SS.openApp(BS, { exam = book.school.exam, sec = book.school.sec }) end
            return BS.Spec.info(book, ctx)
        end,
        empty = BS.Spec.empty,
        refresh = function(source, drill, done)
            -- Answers and exams first, in the background: AMBOSS's own refresh ends in its download question.
            local ok, Sync = pcall(require, "shelf/items/school/sync")
            if ok and type(Sync) == "table" then
                pcall(Sync.all, BS.ui, function() BS.notifyChanged() end)
            end
            return BS.Spec.refresh(source, drill, done)
        end,
    }
end

--- Once: the School shelf where the AMBOSS shelf was, with its look, and no AMBOSS or Rads shelf beside it. Only the
-- two shelves made by this plugin go; whatever he changes after this stays.
function SS.applyTab(BS)
    if G_reader_settings:isTrue(SS.TAB_KEY) then return false end
    local TabModel, ViewMode = require("lib/bookshelf_tab_model"), require("lib/bookshelf_view_mode")
    local tabs, out, school = TabModel.load(), {}, nil
    for _i, tab in ipairs(tabs) do
        local kind = type(tab.source) == "table" and tab.source.kind
        local ours = (tab.id == "amboss" and kind == BS.SOURCE_ID) or (tab.id == "rads" and kind == "rads")
        if kind == SS.ID then school = tab end
        if ours then
            if not school then
                school = {}
                for k, v in pairs(tab) do school[k] = v end
                school.id, school.label, school.source, school.enabled = SS.ID, _("School"), { kind = SS.ID }, true
                out[#out + 1] = school
            end
        else
            out[#out + 1] = tab
        end
    end
    if not school then
        school = { id = SS.ID, label = _("School"), source = { kind = SS.ID }, filter = {}, enabled = true, [ViewMode.CHIP_KEY] = ViewMode.AUTO }
        out[#out + 1] = school
    end
    TabModel.save(out)
    -- The shelf it was left on is one of those two: School, not the first shelf.
    local oks, Settings = pcall(require, "lib/bookshelf_settings_store")
    if oks and type(Settings) == "table" and Settings.read and Settings.save then
        local active = Settings.read("active_chip")
        if active == "amboss" or active == "rads" then
            Settings.save("active_chip", SS.ID)
            Settings.save("drill_path", nil)
        end
    end
    G_reader_settings:saveSetting(SS.TAB_KEY, true)
    G_reader_settings:flush()
    logger.info("AMBOSS: one School shelf in place of the AMBOSS and Rads shelves")
    return true
end

--- Once: AMBOSS articles and Radiology lessons are left out of every shelf of series (Asir, Jan 1: "I don't think we
-- should have like rads/amboss showing up in 'series'"). Recent keeps them, one box a unit, as he asked on Dec 30.
function SS.applySeries()
    if G_reader_settings:isTrue(SS.SERIES_KEY) then return 0 end
    local TabModel = require("lib/bookshelf_tab_model")
    local dir = require("amboss_store").ambossDir():gsub("/+$", "")
    local tabs, n = TabModel.load(), 0
    for _i, tab in ipairs(tabs) do
        if type(tab.source) == "table" and tab.source.kind == "series" then
            tab.filter = type(tab.filter) == "table" and tab.filter or {}
            local f = type(tab.filter.folders) == "table" and tab.filter.folders or {}
            f.exclude = type(f.exclude) == "table" and f.exclude or {}
            if not f.exclude[dir] then
                f.exclude[dir] = true
                n = n + 1
            end
            tab.filter.folders = f
        end
    end
    if n > 0 then TabModel.save(tabs) end
    G_reader_settings:saveSetting(SS.SERIES_KEY, true)
    G_reader_settings:flush()
    logger.info("AMBOSS: left out of " .. n .. " shelf/shelves of series")
    return n
end

--- After amboss_bookshelf.lua has registered its own sources and made its first-start shelves.
function SS.install(BS, bs)
    local ok, why = bs:registerSource(SS.ID, SS.spec(BS))
    if not ok then return logger.warn("AMBOSS: the School shelf was refused:", why) end
    for _i, step in ipairs({ SS.applyTab, SS.applySeries }) do
        local oks, err = pcall(step, BS)
        if not oks then logger.warn("AMBOSS: School shelf:", err) end
    end
end

return SS
