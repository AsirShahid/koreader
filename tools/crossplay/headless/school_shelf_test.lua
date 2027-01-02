-- One School shelf in Bookshelf in place of AMBOSS and Rads, AMBOSS out of the Series shelf, the School app opened from
-- it (amboss.koplugin/school_shelf.lua). Started by tools/crossplay/school/run_e2e.sh. Made-up articles and exams only.
-- SCHOOL_PLAN=<device_plan.json> SCHOOL_PACKS=<folder>: a look at the shelf with real ones, no checks of names.
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local root = os.getenv("CROSSPLAY_ROOT")
local real = os.getenv("SCHOOL_PLAN")
local checks, failed = 0, 0
local function check(name, ok, got)
    checks = checks + 1
    if not ok then failed = failed + 1 end
    io.stderr:write(string.format("CHECK %-66s %s%s\n", name, ok and "PASS" or "FAIL", ok and "" or ("  " .. tostring(got))))
end
local function shot(k)
    UIManager:setDirty("all", "full"); UIManager:forceRePaint()
    Screen:shot(os.getenv("KO_SHOTS") .. "/" .. k .. ".png")
end
local function clear()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if getmetatable(w) == require("ui/widget/infomessage") then UIManager:close(w) end
    end
end
local function top() return UIManager:getTopmostVisibleWidget() end
local cp = G_reader_settings:readSetting("crossplay") or {}
cp.books_dir = os.getenv("KO_HOME") .. "/books"
G_reader_settings:saveSetting("crossplay", cp)

local Store, SS, BS, Data, shelf, TabModel
local function items(drill) return SS.items(BS, drill) end
-- As Bookshelf lists them: marked with where they come from.
local function listed(drill) return (require("lib/bookshelf_sources").fetch("school", { kind = "school" }, drill, 0, 200)) end
local function names(list)
    local t = {}
    for _i, r in ipairs(list) do t[#t + 1] = r.title end
    return table.concat(t, " | ")
end
local function named(list, name)
    for _i, r in ipairs(list) do if r.title == name then return r end end
end
local steps = {}
local function step(s, fn) steps[#steps + 1] = { s, fn } end

step(5, function()
    clear()
    Store, SS, BS = require("amboss_store"), require("school_shelf"), require("amboss_bookshelf")
    TabModel = require("lib/bookshelf_tab_model")
    Data = require("shelf/items/school/data")
    shelf = package.loaded["lib/bookshelf_widget"].live
    local ids, series = {}, nil
    for _i, t in ipairs(TabModel.load()) do
        ids[#ids + 1] = t.id
        if t.id == "series" then series = t end
    end
    local all = " " .. table.concat(ids, " ") .. " "
    check("there is a School shelf", all:find(" school ", 1, true) ~= nil, all)
    check("and no AMBOSS or Rads shelf", not all:find(" amboss ", 1, true) and not all:find(" rads ", 1, true), all)
    check("the Series shelf leaves the AMBOSS folder out", series and (next(series.filter.folders.exclude) or ""):find("/AMBOSS$") ~= nil)
    check("done once: what he changes after stays", SS.applyTab(BS) == false and SS.applySeries() == 0)
    if real then
        Data.root = os.getenv("SCHOOL_PACKS")
        Store.savePlan(Data.readJSON(real))
    else
        Data.root = os.getenv("KO_HOME") .. "/school"
        dofile(root .. "/tools/crossplay/school/fixture.lua").write(Data.root)
        local arts = {}
        local function art(eid, course, block, extra)
            local a = { title = "Article " .. eid, course = course, block = block, book_id = "amboss-" .. eid .. "-r1",
                relpath = (course == "Radiology" and "AMBOSS/Radiology/Primer/" or "AMBOSS/" .. course .. "/") .. eid .. "--r1.epub", bytes = 1000, revision = 1, delivered = true }
            for k, v in pairs(extra or {}) do a[k] = v end
            arts[eid] = a
        end
        art("P1", "PHD", "Unit 1"); art("P2", "PHD", "Unit 1 class cut"); art("B1", "BMD", "Unit 1"); art("C1", "CPR", "Unit 1"); art("X1", "Requested", "On Demand")
        art("RADP01", "Radiology", "Primer", { relpath = "AMBOSS/Radiology/Primer/01-RADP01--r1.epub" })
        local function match(eid) return { { eid = eid, title = "Article " .. eid, book_id = arts[eid].book_id, relpath = arts[eid].relpath, delivered = true, exam_weight = 1 } } end
        local s1 = { lecture_id = "L1", course = "PHD", block = "Unit 1", title = "Stones", date = "2026-12-14", matches = match("P1") }
        local s2 = { lecture_id = "L1__cut", course = "PHD", block = "Unit 1 class cut", title = "Stones", date = "2026-12-14", matches = match("P2") }
        local s3 = { lecture_id = "L9", course = "BMD", block = "Unit 1", title = "Other", date = "2026-12-16", matches = match("B1") }
        Store.savePlan({ v = 1, generated_at = os.time(), this_week = { s1, s3 }, completed_sessions = {}, all_sessions = { s1, s2, s3 }, articles = arts, review_books = {} })
    end
    Data.forget()
    shelf:_selectChip("school")
    shelf:_rebuild()
end)
step(2, function()
    clear()
    shelf = top()
    check("the School shelf is on screen", shelf and shelf.chip == "school", shelf and shelf.chip)
    shot("01-school")
    local l = items(nil)
    io.stderr:write("INFO top: " .. names(l) .. "\n")
    if real then return end
    check("its folders: This week, the courses, AMBOSS, Radiology", names(l):find("^This week | PHD | BMD | CPR | AMBOSS | Radiology") ~= nil, names(l))
    check("what was asked for by hand is no course", not names(l):find("Requested"))
    local phd = items(named(l, "PHD").drill)
    check("PHD: its exam, then its AMBOSS units", names(phd) == "Exam 1: guide and questions | AMBOSS: Unit 1 | AMBOSS: Unit 1 class cut", names(phd))
    check("an exam says when it is", phd[1].author:find("in 4 days") ~= nil and phd[1].author:find("0 of 6 answered") ~= nil, phd[1].author)
    check("a unit opens its own lectures", names(items(phd[2].drill)):find("12-14 \u{00B7} Stones", 1, true) ~= nil, names(items(phd[2].drill)))
    local lec = items({ kind = "lecture", lecture_id = "L1" })
    check("a lecture: guide, questions, then its articles", names(lec) == "Study guide: Stones | Questions: Stones | Article P1", names(lec))
    local cut = items({ kind = "lecture", lecture_id = "L1__cut" })
    check("so does its class cut", names(cut) == "Study guide: Stones | Questions: Stones | Article P2", names(cut))
    check("a lecture without a section: its articles", names(items({ kind = "lecture", lecture_id = "L9" })) == "Article B1")
    local week = items({ kind = "this_week" })
    check("This week counts the guide and the questions in", week[1].book_count == 3 and week[2].book_count == 1, week[1].book_count)
    local amb = names(items({ kind = "school_amboss" }))
    check("AMBOSS has what its shelf had", amb:find("Continue reading", 1, true) and amb:find("Courses & blocks", 1, true) and amb:find("All AMBOSS articles", 1, true) and not amb:find("This week", 1, true), amb)
    check("Radiology has what the Rads shelf had", names(items({ kind = "school_rads" })):find("Primer") ~= nil, names(items({ kind = "school_rads" })))
    check("... and goes on down", names(items({ kind = "Primer" })):find("All 1 lessons") ~= nil, names(items({ kind = "Primer" })))
    Data.answer("phd1", Data.pack("phd1").byId["phd1-1"], "B")
    phd = items({ kind = "school_course", course = "PHD" })
    check("an answer shows on the exam", phd[1].author:find("1 of 6 answered") ~= nil and phd[1].book_pct > 0.1, phd[1].author)
end)
step(1, function()
    shelf:_expandOpdsNav(named(listed(nil), "PHD"))
end)
step(2, function()
    clear()
    shot("02-phd")
    check("a course opens as a level of the shelf", #(top()._drilldown_path or {}) == 1, #(top()._drilldown_path or {}))
end)
step(0.5, function()
    local week = listed({ kind = "this_week" })
    top():_drillBackTo(0)
    top():_expandOpdsNav(week[1])
end)
step(2, function()
    clear()
    shot("03-lecture")
    local open = BS and SS.spec(BS).open
    local exam = items({ kind = "school_course", course = "PHD" })[1]
    check("a tile of an exam is taken by the School app", open(exam, {}) == true)
end)
step(1, function()
    clear()
    shot("04-app")
    local app = top()
    check("the School app is open at that exam", app.item_id == "school" and app.title == "PHD Exam 1", app.title)
    app:close()
    check("its close button goes back to the shelf", top().chip == "school", top().chip)
    SS.openApp(BS, { exam = "phd1", sec = 1, open = "questions" })
end)
step(1, function()
    clear()
    check("Questions opens at the lecture's questions", top().title:find("^Question %d+ of %d+") ~= nil, top().title)
    top():leave()
    SS.openApp(BS, { exam = "phd1", sec = 1, open = "guide" })
end)
step(1, function()
    clear()
    check("Study guide opens at the lecture's section", top().title:find("^\u{00A7}1 ") ~= nil, top().title)
    top():leave()
    -- A shelf of series made before this, with AMBOSS in it, as on his readers on Dec 31.
    G_reader_settings:saveSetting(SS.SERIES_KEY, nil)
    G_reader_settings:saveSetting(SS.TAB_KEY, nil)
    local tabs = TabModel.load()
    for i = #tabs, 1, -1 do
        if tabs[i].id == "school" then table.remove(tabs, i) elseif tabs[i].id == "series" then tabs[i].filter = {} end
    end
    table.insert(tabs, 2, { id = "amboss", label = "AMBOSS", source = { kind = "amboss" }, filter = {}, enabled = true, view_mode = "auto", list_rows = 7 })
    tabs[#tabs + 1] = { id = "mine", label = "My lessons", source = { kind = "rads" }, filter = {}, enabled = true }
    tabs[#tabs + 1] = { id = "rads", label = "Rads", source = { kind = "rads" }, filter = {}, enabled = true }
    TabModel.save(tabs)
    local Settings = require("lib/bookshelf_settings_store")
    Settings.save("active_chip", "rads")
    check("an older reader's shelves are changed over", SS.applyTab(BS) == true and SS.applySeries() == 1)
    local t = TabModel.load()
    check("School stands where AMBOSS stood, with its rows", t[2].id == "school" and t[2].list_rows == 7 and t[2].source.kind == "school", t[2].id)
    local ids = {}
    for _i, x in ipairs(t) do ids[x.id] = true end
    check("a shelf he made himself stays", ids.mine and not ids.rads and not ids.amboss)
    check("the shelf it was left on is School", Settings.read("active_chip") == "school", Settings.read("active_chip"))
end)
step(0.5, function()
    io.stderr:write(string.format("SCHOOLSHELF %s (%d checks)\n", failed == 0 and checks > 0 and "PASS" or ("FAIL " .. failed), checks))
    UIManager:quit()
end)
local function run(i)
    if not steps[i] then return end
    UIManager:scheduleIn(steps[i][1], function()
        local ok, err = pcall(steps[i][2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run(i + 1)
    end)
end
run(1)
