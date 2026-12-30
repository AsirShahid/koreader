-- What is opened from the AMBOSS tab is shown as a list (amboss_bookshelf.lua applyViewDefault), headless, with
-- the pinned Bookshelf at the Verta's size (Asir, Dec 23, two photos of the shelf: "I can't read the names
-- properly": group and lecture folders were text tiles six across, about nine characters a line).
--   * a start sets the AMBOSS tab to Bookshelf's Auto style once: tiles for the tab's own five folders, a list
--     for everything opened from them;
--   * a second call changes nothing; a style he picked (covers, list) stays; a tab he removed is not put back;
--   * the key and the value come from Bookshelf's own module, through the hook registry;
--   * on the shelf: the tab's own level is tiles, Courses & blocks and a group's lectures are list rows, and every
--     lecture name is on its row whole, from 16 to 115 characters (a long one on two lines), also in landscape.
-- Screenshots: amboss-list-01-top.png, -02-courses.png, -03-lectures.png, -04-lectures-page2.png,
-- -05-lectures-landscape.png (the INFO lines say how each name is drawn).
-- Driven by tools/crossplay/ambosslist/run_e2e.sh after phase a of the hybrid test (same KO_HOME).
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local Screen = require("device").screen
local shots = os.getenv("KO_SHOTS")

local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-78s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function info(text) io.stderr:write("INFO " .. text .. "\n") end
local function clearNotices()
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
end
local function top()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        local w = st[i].widget
        if getmetatable(w) ~= InfoMessage and not w.toast then return w end
    end
end
local function shot(name)
    UIManager:setDirty("all", "full"); UIManager:forceRePaint()
    Screen:shot(shots .. "/amboss-list-" .. name .. ".png")
end
local function walk(w, fn, seen, depth)
    seen = seen or {}; depth = depth or 0
    if type(w) ~= "table" or seen[w] or depth > 80 then return end
    seen[w] = true
    fn(w)
    for i = 1, #w do walk(w[i], fn, seen, depth + 1) end
end
-- Every text on the shelf: the string a widget holds, and whether the widget shows all of it. A one-line text
-- says so itself (isTruncated); a text box does when it has no more lines than fit its height.
local function texts(shelf)
    local out = {}
    walk(shelf, function(t)
        if type(t.text) == "string" and #t.text > 0 then
            local cut = nil
            local lines, per = type(t.vertical_string_list) == "table" and #t.vertical_string_list or nil, tonumber(t.lines_per_page)
            if lines and per then
                cut = lines > per
            elseif type(t.isTruncated) == "function" then
                local ok, v = pcall(t.isTruncated, t)
                if ok then cut = v and true or false end
            end
            out[#out + 1] = { text = t.text, cut = cut, lines = lines,
                size = type(t.face) == "table" and (t.face.orig_size or t.face.size) or nil }
        end
    end)
    return out
end
-- "whole", "cut" or nil when the shelf does not hold the name; with how it is drawn (lines, font size). A long
-- name is drawn on two lines, so the name is looked for in everything the shelf says, spaces and line breaks
-- alike, and then its pieces (texts that are part of it) are asked whether they had to be cut.
local function squeeze(s) return (tostring(s):gsub("%s+", " ")) end
local function shown(shelf, name)
    local ts, all = texts(shelf), {}
    for _i, t in ipairs(ts) do all[#all + 1] = squeeze(t.text) end
    local want = squeeze(name)
    if not table.concat(all, " "):find(want, 1, true) then return nil end
    local cut, lines, size = false, 0, nil
    for _i, t in ipairs(ts) do
        local piece = squeeze(t.text)
        if want:find(piece, 1, true) and (#piece >= 8 or piece == want) then
            lines = lines + (t.lines or 1)
            size = t.size or size
            if t.cut then cut = true end
        end
    end
    return cut and "cut" or "whole", string.format("%d line(s), size %s", lines, tostring(size or "?"))
end
local function nameOf(rec) return tostring(rec.label or rec.display_title or rec.title or "") end
local function itemNamed(shelf, name)
    for _i, key in ipairs({ "_page_items", "_items", "items" }) do
        for _j, rec in ipairs(type(shelf[key]) == "table" and shelf[key] or {}) do
            if type(rec) == "table" and nameOf(rec):find(name, 1, true) then return rec end
        end
    end
end
local function depth(shelf) return #(shelf._drilldown_path or {}) end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then
        io.stderr:write(string.format("AMBOSSLIST %s (%d checks)\n", failed == 0 and checks > 0 and "PASS" or ("FAIL " .. failed), checks))
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran", false, tostring(err)) end
        run(i + 1)
    end)
end

local KEY = "amboss_bookshelf_setup_v2"
local GROUP = "BMD · Unit 1"
-- Lecture names as the plan makes them ("MM-DD · title"); the first three are of the usual length (the plan
-- of Dec 23: 20 to 109 characters, half of them under 46 for PHD and under 52 for BMD).
local LECTURES = {
    { "L1", "2026-12-14", "Introduction to General Pathology" },
    { "L2", "2026-12-15", "Inflammation and Tissue Repair, Part One" },
    { "L3", "2026-12-16", "Cell Injury, Adaptation and Cell Death" },
    { "L4", "2026-12-17", "Hemodynamic Disorders, Thrombosis and Shock: Clinical Correlations" },
    { "L5", "2026-12-18", "Neoplasia: Nomenclature, Epidemiology, Molecular Basis, Carcinogenesis, Tumor Immunity and Clinical Aspects" },
    { "L6", "2026-12-19", "Genetics" },
}
local function label(l) return l[2]:sub(6) .. " · " .. l[3] end
-- Characters, not bytes (the dot between date and title is two bytes).
local function chars(s) local _s, n = s:gsub("[^\128-\191]", "") return n end

local BS, TabModel, ViewMode, Store, shelf
local function ambossTab()
    for _i, t in ipairs(TabModel.load()) do
        if t.id == "amboss" or (type(t.source) == "table" and t.source.kind == "amboss") then return t end
    end
end
local function setStyle(value)
    local tabs = TabModel.load()
    for _i, t in ipairs(tabs) do
        if t.id == "amboss" then t[ViewMode.CHIP_KEY] = value end
    end
    TabModel.save(tabs)
end

-- 1. The setup, against the real Bookshelf's tabs.
step(5, function()
    clearNotices()
    BS = require("amboss_bookshelf")
    Store = require("amboss_store")
    TabModel = require("lib/bookshelf_tab_model")
    ViewMode = require("lib/bookshelf_view_mode")
    local Hooks = require("crossplay_hooks")
    shelf = top()
    check("Bookshelf on top", shelf and shelf.name == "bookshelf", tostring(shelf and shelf.name))
    local tab = ambossTab()
    check("this start: the AMBOSS tab is there", tab ~= nil)
    check("... and its style was set to Auto, once", tab ~= nil and tab[ViewMode.CHIP_KEY] == ViewMode.AUTO
        and G_reader_settings:readSetting(KEY) == true, tostring(tab and tab[ViewMode.CHIP_KEY]))
    check("... Auto as Bookshelf has it: tiles on the tab's own level, a list inside",
        tab ~= nil and ViewMode.auto(tab, false) == ViewMode.COVERS and ViewMode.auto(tab, true) == ViewMode.LIST)
    check("... the hook is reported as working", Hooks.state["amboss.view_mode"] ~= nil
        and Hooks.state["amboss.view_mode"].state == "ok", tostring(Hooks.state["amboss.view_mode"] and Hooks.state["amboss.view_mode"].state))
    check("a second call changes nothing", BS.applyViewDefault() == false and ambossTab()[ViewMode.CHIP_KEY] == ViewMode.AUTO)

    -- A style he picked himself stays (a long press on the page counter, or Shelf style).
    for _i, picked in ipairs({ ViewMode.COVERS, ViewMode.LIST }) do
        setStyle(picked)
        G_reader_settings:saveSetting(KEY, nil)
        local r = BS.applyViewDefault()
        check("a tab he set to " .. picked .. " stays " .. picked, r == false and ambossTab()[ViewMode.CHIP_KEY] == picked
            and G_reader_settings:readSetting(KEY) == true, tostring(ambossTab()[ViewMode.CHIP_KEY]))
    end
    -- No style stored: set.
    setStyle(nil)
    G_reader_settings:saveSetting(KEY, nil)
    check("a tab with no style stored gets Auto", BS.applyViewDefault() == true and ambossTab()[ViewMode.CHIP_KEY] == ViewMode.AUTO)
    -- A tab he removed is not put back, and nothing else is touched.
    local tabs, kept, others = TabModel.load(), nil, {}
    for i = #tabs, 1, -1 do
        if tabs[i].id == "amboss" then kept = table.remove(tabs, i) else others[tabs[i].id] = tabs[i][ViewMode.CHIP_KEY] end
    end
    TabModel.save(tabs)
    G_reader_settings:saveSetting(KEY, nil)
    local r = BS.applyViewDefault()
    local same = true
    for _i, t in ipairs(TabModel.load()) do
        if others[t.id] ~= t[ViewMode.CHIP_KEY] then same = false end
    end
    check("a tab he removed is not put back, and no other tab is touched", r == false and ambossTab() == nil and same
        and G_reader_settings:readSetting(KEY) == true)
    tabs = TabModel.load()
    tabs[#tabs + 1] = kept
    TabModel.save(tabs)
    check("(the tab is back for the shelf part, with Auto)", ambossTab() ~= nil and ambossTab()[ViewMode.CHIP_KEY] == ViewMode.AUTO)

    -- Rows a page (amboss_bookshelf.lua applyRowsDefault, once): his tab was at 2, two cards a page.
    local RK = "amboss_bookshelf_setup_v3"
    local function setRows(v)
        local ts = TabModel.load()
        for _i, t in ipairs(ts) do if t.id == "amboss" then t.list_rows = v end end
        TabModel.save(ts)
    end
    local function rowsNow() return ambossTab().list_rows end
    G_reader_settings:saveSetting(RK, nil); setRows(2)
    check("rows: a tab at 2 rows a page gets 5, once", BS.applyRowsDefault() == true and rowsNow() == 5
        and G_reader_settings:readSetting(RK) == true, tostring(rowsNow()))
    check("... a second call changes nothing", BS.applyRowsDefault() == false and rowsNow() == 5)
    setRows(2)
    check("... and 2 chosen after that stays", BS.applyRowsDefault() == false and rowsNow() == 2, tostring(rowsNow()))
    G_reader_settings:saveSetting(RK, nil); setRows(4)
    check("rows: 4 chosen by him is left", BS.applyRowsDefault() == false and rowsNow() == 4
        and G_reader_settings:readSetting(RK) == true, tostring(rowsNow()))
    G_reader_settings:saveSetting(RK, nil); setRows(8)
    check("... so is 8", BS.applyRowsDefault() == false and rowsNow() == 8, tostring(rowsNow()))
    G_reader_settings:saveSetting(RK, nil); setRows(nil)
    check("rows: none stored (Bookshelf's Auto) gets 5", BS.applyRowsDefault() == true and rowsNow() == 5, tostring(rowsNow()))
    local others_before = {}
    for _i, t in ipairs(TabModel.load()) do if t.id ~= "amboss" then others_before[t.id] = t.list_rows end end
    G_reader_settings:saveSetting(RK, nil); setRows(1)
    local r1 = BS.applyRowsDefault()
    local others_same = true
    for _i, t in ipairs(TabModel.load()) do
        if t.id ~= "amboss" and others_before[t.id] ~= t.list_rows then others_same = false end
    end
    check("... 1 is raised too, and no other tab is touched", r1 == true and rowsNow() == 5 and others_same, tostring(rowsNow()))
    setRows(nil)
    G_reader_settings:saveSetting(RK, nil)
    check("(the tab is at 5 for the shelf part, as shipped)", BS.applyRowsDefault() == true and rowsNow() == 5)

    -- The plan: two groups whose names start alike, six lectures in the first.
    local articles, sessions = {}, {}
    local function article(eid, title, course, block)
        articles[eid] = { title = title, course = course, block = block, book_id = "amboss-" .. eid .. "-r1",
            relpath = "AMBOSS/" .. course .. "/" .. block .. "/" .. title .. "--r1.epub", revision = 1, delivered = true }
    end
    for i, l in ipairs(LECTURES) do
        local eid = "A" .. i
        article(eid, "Fixture article " .. i, "BMD", "Unit 1")
        sessions[#sessions + 1] = { lecture_id = l[1], course = "BMD", block = "Unit 1", title = l[3], date = l[2],
            matches = { { eid = eid, title = "Fixture article " .. i, book_id = "amboss-" .. eid .. "-r1",
                relpath = articles[eid].relpath, delivered = true, exam_weight = 1, read_status = "unread", percent_read = 0 } } }
    end
    article("C1", "Fixture class cut one", "BMD", "Unit 1 class cuts")
    article("P1", "Fixture article of another course", "PHD", "Unit 1")
    Store.savePlan({ v = 1, generated_at = os.time(), this_week = {}, completed_sessions = {}, all_sessions = sessions,
        articles = articles, review_books = {} })
    shelf:_selectChip("amboss")
    shelf:_rebuild()
    UIManager:setDirty(shelf, "ui"); UIManager:forceRePaint()
end)

-- 2. The tab's own level: tiles.
step(2, function()
    clearNotices()
    shelf = top()
    shot("01-top")
    check("the AMBOSS tab is on screen, at its own level", shelf and shelf.chip == "amboss" and depth(shelf) == 0,
        tostring(shelf and shelf.chip) .. " depth " .. tostring(shelf and depth(shelf)))
    check("... shown as tiles", shelf:_isListMode() == false)
    local rec = itemNamed(shelf, "Courses & blocks")
    check("... with the Courses & blocks folder", rec ~= nil)
    if rec then shelf:_expandOpdsNav(rec) end
end)

-- 3. Courses & blocks: a list, the two groups told apart.
step(2.5, function()
    clearNotices()
    shelf = top()
    shot("02-courses")
    check("inside Courses & blocks", depth(shelf) == 1, tostring(depth(shelf)))
    check("... shown as a list", shelf:_isListMode() == true)
    local a, b = shown(shelf, GROUP), shown(shelf, GROUP .. " class cuts")
    info("group rows: '" .. GROUP .. "' " .. tostring(a) .. ", '" .. GROUP .. " class cuts' " .. tostring(b))
    check("... both groups are named in full, so they can be told apart", a == "whole" and b == "whole",
        tostring(a) .. " / " .. tostring(b))
    local rec
    for _i, key in ipairs({ "_page_items", "_items", "items" }) do
        for _j, r in ipairs(type(shelf[key]) == "table" and shelf[key] or {}) do
            if type(r) == "table" and nameOf(r) == GROUP then rec = r end
        end
        if rec then break end
    end
    check("... the group " .. GROUP .. " is a row", rec ~= nil)
    if rec then shelf:_expandOpdsNav(rec) end
end)

-- 4. A group's lectures: a list, over as many pages as it takes; every name is read off the page it is on.
local seen = {}
local function readPage(page)
    for _i, l in ipairs(LECTURES) do
        local name = label(l)
        local state, how = shown(shelf, name)
        if state and seen[name] == nil then seen[name] = { state = state, how = how, page = page } end
    end
end
step(2.5, function()
    clearNotices()
    shelf = top()
    shot("03-lectures")
    check("inside the group", depth(shelf) == 2, tostring(depth(shelf)))
    check("... shown as a list", shelf:_isListMode() == true)
    local okp, plan = pcall(shelf._listBandPlan, shelf, false, shelf._chip_bar_hidden)
    check("... five rows a page", okp and type(plan) == "table" and plan.rows == 5, okp and tostring(plan and plan.rows) or tostring(plan))
    readPage(1)
    shelf:_paginateNext()
end)
step(2, function()
    clearNotices()
    shelf = top()
    shot("04-lectures-page2")
    readPage(2)
    local whole, lines = true, {}
    for _i, l in ipairs(LECTURES) do
        local name = label(l)
        local s = seen[name]
        lines[#lines + 1] = string.format("%d chars: %s%s", chars(name), s and s.state or "not on a page",
            s and (" (page " .. s.page .. ", " .. s.how .. ")") or "")
        -- Five rows a page leave room for a name of about 75 characters on a row; a longer one is cut with an ellipsis.
        if not (s and (s.state == "whole" or (chars(name) > 50 and s.state == "cut"))) then whole = false end
    end
    info("lecture rows: " .. table.concat(lines, "; "))
    check("... every lecture is on a row, whole up to 50 characters (a longer one whole or cut)", whole, table.concat(lines, "; "))
end)

-- 5. Turned on its side, the way the Verta is often held: still a list.
step(1, function()
    require("crossplay_corner").rotateLibrary(shelf, 1)
    UIManager:setDirty("all", "full"); UIManager:forceRePaint()
end)
step(2.5, function()
    clearNotices()
    shelf = top()
    shot("05-lectures-landscape")
    check("in landscape: still inside the group, as a list", shelf and shelf.name == "bookshelf" and depth(shelf) == 2
        and shelf:_isListMode() == true, tostring(shelf and shelf.name) .. " depth " .. tostring(shelf and depth(shelf)))
    local okl, planl = pcall(shelf._listBandPlan, shelf, false, shelf._chip_bar_hidden)
    check("... still five rows a page", okl and type(planl) == "table" and planl.rows == 5, okl and tostring(planl and planl.rows) or tostring(planl))
end)


-- 6. The Rads tab (item 185; Asir, Dec 28: "Why aren't the rads articles in groups/series the way PhD/bmd articles
-- are ... And also make the same default view for rads"): its lessons in groups, as courses hold blocks, and the
-- AMBOSS tab's list view. Logic first (the source's own fetch), then the shelf.
local function radsTab()
    for _i, t in ipairs(TabModel.load()) do
        if t.id == "rads" or (type(t.source) == "table" and t.source.kind == "rads") then return t end
    end
end
local function radsRows() local t = radsTab() return t and t.list_rows end
local function setRadsRows(v)
    local ts = TabModel.load()
    for _i, t in ipairs(ts) do if t.id == "rads" then t.list_rows = v end end
    TabModel.save(ts)
end
local function setRadsStyle(v)
    local ts = TabModel.load()
    for _i, t in ipairs(ts) do if t.id == "rads" then t[ViewMode.CHIP_KEY] = v end end
    TabModel.save(ts)
end
local function exact(shelf, name)
    for _i, key in ipairs({ "_page_items", "_items", "items" }) do
        for _j, r in ipairs(type(shelf[key]) == "table" and shelf[key] or {}) do
            if type(r) == "table" and nameOf(r) == name then return r end
        end
    end
end
local function titlesOf(list)
    local t = {}
    for _i, r in ipairs(list) do t[#t + 1] = tostring(r.title) end
    return t
end
local function folderNamed(list, name)
    for _i, r in ipairs(list) do if r.is_folder and r.title == name then return r end end
end

step(1, function()
    clearNotices()
    shelf = top()
    BS = require("amboss_bookshelf")
    local RK = "amboss_bookshelf_setup_v4"
    local tab = radsTab()
    check("Rads: the tab is there, in Bookshelf's Auto style", tab ~= nil and tab[ViewMode.CHIP_KEY] == ViewMode.AUTO,
        tostring(tab and tab[ViewMode.CHIP_KEY]))
    check("... and this start gave it 5 rows a page, once, as the AMBOSS tab has", radsRows() == 5
        and G_reader_settings:readSetting(RK) == true, tostring(radsRows()))
    check("... a second call changes nothing", BS.applyRadsRowsDefault() == false and radsRows() == 5)
    for _i, v in ipairs({ 1, 2, 3 }) do
        G_reader_settings:saveSetting(RK, nil); setRadsRows(v)
        check("rows: " .. v .. " is raised to 5", BS.applyRadsRowsDefault() == true and radsRows() == 5, tostring(radsRows()))
    end
    setRadsRows(2)
    check("... and 2 chosen after that stays", BS.applyRadsRowsDefault() == false and radsRows() == 2, tostring(radsRows()))
    for _i, v in ipairs({ 4, 8 }) do
        G_reader_settings:saveSetting(RK, nil); setRadsRows(v)
        check("rows: " .. v .. " chosen by him is left", BS.applyRadsRowsDefault() == false and radsRows() == v
            and G_reader_settings:readSetting(RK) == true, tostring(radsRows()))
    end
    G_reader_settings:saveSetting(RK, nil); setRadsRows(nil)
    check("rows: none stored (Bookshelf's Auto) gets 5", BS.applyRadsRowsDefault() == true and radsRows() == 5, tostring(radsRows()))
    -- The style: none stored gets Auto; one he picked stays.
    G_reader_settings:saveSetting(RK, nil); setRadsRows(nil); setRadsStyle(nil)
    check("style: none stored gets Auto", BS.applyRadsRowsDefault() == true and radsTab()[ViewMode.CHIP_KEY] == ViewMode.AUTO)
    G_reader_settings:saveSetting(RK, nil); setRadsRows(nil); setRadsStyle(ViewMode.COVERS)
    check("... covers chosen by him stay covers (the rows are still raised)", BS.applyRadsRowsDefault() == true
        and radsTab()[ViewMode.CHIP_KEY] == ViewMode.COVERS and radsRows() == 5, tostring(radsTab()[ViewMode.CHIP_KEY]))
    setRadsStyle(ViewMode.AUTO)
    -- No other tab is touched, and a tab he removed is not put back.
    local before = {}
    for _i, t in ipairs(TabModel.load()) do if t.id ~= "rads" then before[t.id] = tostring(t.list_rows) .. "/" .. tostring(t[ViewMode.CHIP_KEY]) end end
    G_reader_settings:saveSetting(RK, nil); setRadsRows(1)
    local r1 = BS.applyRadsRowsDefault()
    local same = true
    for _i, t in ipairs(TabModel.load()) do
        if t.id ~= "rads" and before[t.id] ~= tostring(t.list_rows) .. "/" .. tostring(t[ViewMode.CHIP_KEY]) then same = false end
    end
    check("no other tab is touched", r1 == true and same)
    local tabs, kept = TabModel.load(), nil
    for i = #tabs, 1, -1 do if tabs[i].id == "rads" then kept = table.remove(tabs, i) end end
    TabModel.save(tabs)
    G_reader_settings:saveSetting(RK, nil)
    check("a tab he removed is not put back", BS.applyRadsRowsDefault() == false and radsTab() == nil)
    tabs = TabModel.load()
    tabs[#tabs + 1] = kept
    TabModel.save(tabs)
    check("(the tab is back for the shelf part, at 5 rows)", radsRows() == 5 and radsTab()[ViewMode.CHIP_KEY] == ViewMode.AUTO)

    -- The groups table: every lesson of the catalog (Primer 1 to 38, Ultrasound 1 to 46) in exactly one group.
    for block, count in pairs({ Primer = 38, Ultrasound = 46 }) do
        local seen, dup = {}, {}
        for _i, g in ipairs(BS.RADS_GROUPS[block]) do
            for _j, n in ipairs(g.nums) do
                if seen[n] then dup[#dup + 1] = n end
                seen[n] = true
            end
        end
        local missing = {}
        for n = 1, count do if not seen[n] then missing[#missing + 1] = n end end
        local extra = {}
        for n in pairs(seen) do if n < 1 or n > count then extra[#extra + 1] = n end end
        check(block .. ": each of the " .. count .. " lessons is in exactly one group", #dup == 0 and #missing == 0 and #extra == 0,
            "twice: " .. table.concat(dup, ",") .. "; none: " .. table.concat(missing, ",") .. "; beyond: " .. table.concat(extra, ","))
    end

    -- The plan: the whole catalog and one lesson no group holds (a new one).
    local articles = {}
    local function lesson(letter, block, n, title)
        local eid = string.format("RAD%s%02d", letter, n)
        articles[eid] = { title = string.format("%02d %s", n, title), course = "Radiology", block = block, book_id = "amboss-" .. eid .. "-r1",
            relpath = string.format("AMBOSS/Radiology/%s/%02d-%s--r1.epub", block, n, eid), revision = 1, delivered = true }
    end
    for n = 1, 38 do lesson("P", "Primer", n, "Fixture primer lesson") end
    for n = 1, 46 do lesson("U", "Ultrasound", n, "Fixture ultrasound lesson") end
    lesson("P", "Primer", 39, "Fixture lesson no group holds")
    Store.savePlan({ v = 1, generated_at = os.time(), this_week = {}, all_sessions = {},
        articles = articles, review_books = {} })
    -- Four real Rads sidecars in the last Primer group: a completed lesson,
    -- one at 42%, an untouched one, and one at 99% without a completion flag.
    do
        local Doc = require("docsettings")
        local root = Store.booksDir() .. "/"
        local fixtures = {
            { summary = { status = "complete" }, pct = 1 },
            { summary = { status = "reading" }, pct = 0.42 },
            { pct = 0 },
            { pct = 0.99 },
        }
        for n, fx in ipairs(fixtures) do
            local rel = articles[string.format("RADP%02d", 34 + n)].relpath
            local path = root .. rel
            require("util").makePath(path:match("^(.*)/[^/]+$"))
            local f = assert(io.open(path, "wb")); f:write("Rads fixture " .. n); f:close()
            if fx.summary or fx.pct > 0 then
                local ds = Doc:open(path)
                if fx.summary then ds:saveSetting("summary", fx.summary) end
                ds:saveSetting("percent_finished", fx.pct)
                ds:flush()
            end
        end
    end
    local function fetch(drill)
        local items = BS.Rads.fetch(nil, drill, 0, 1000)
        return items
    end

    local top_items = fetch(nil)
    local primer, ultra = folderNamed(top_items, "Primer"), folderNamed(top_items, "Ultrasound")
    check("Rads top: Primer (39 lessons here) and Ultrasound (46) are the folders",
        primer ~= nil and ultra ~= nil and primer.book_count == 39 and ultra.book_count == 46,
        primer and tostring(primer.book_count) or "no Primer")
    local plevel = fetch(primer.drill)
    local names = {}
    for _i, r in ipairs(plevel) do names[#names + 1] = tostring(r.title) end
    info("Primer level: " .. table.concat(names, " | "))
    check("Primer: the download tile, All 39 lessons, then seven groups, then the one no group holds",
        #plevel == 10 and plevel[1].is_bulk_download == true and plevel[2].title == "All 39 lessons"
        and plevel[3].title == "Foundations and safety" and plevel[#plevel].title == "More lessons", table.concat(names, " | "))
    local sum, ids = 0, {}
    for _i, r in ipairs(plevel) do
        if r.is_folder and r.drill.kind == "rads_group" then
            sum = sum + r.book_count
            for _j, rec in ipairs(fetch(r.drill)) do
                if not rec.is_bulk_download then ids[rec.eid] = (ids[rec.eid] or 0) + 1 end
            end
        end
    end
    local once = true
    for _eid, n in pairs(ids) do if n ~= 1 then once = false end end
    check("... the groups hold the 39 lessons between them, each once", sum == 39 and once, tostring(sum))
    local more = folderNamed(plevel, "More lessons")
    local more_items = more and fetch(more.drill) or {}
    check("... More lessons holds the lesson with no group, alone", more ~= nil and more.book_count == 1 and more_items[#more_items].eid == "RADP39")
    local ulevel = fetch(ultra.drill)
    local usum = 0
    for _i, r in ipairs(ulevel) do if r.is_folder and r.drill.kind == "rads_group" then usum = usum + r.book_count end end
    check("Ultrasound: seven groups hold its 46 lessons, and no More lessons", usum == 46 and folderNamed(ulevel, "More lessons") == nil
        and #ulevel == 9, tostring(usum) .. " in " .. tostring(#ulevel) .. " rows")
    local chest = folderNamed(plevel, "Chest")
    local citems = fetch(chest.drill)
    local lessons = {}
    for _i, r in ipairs(citems) do if not r.is_bulk_download then lessons[#lessons + 1] = r end end
    local nums = {}
    for _i, r in ipairs(lessons) do nums[#nums + 1] = tostring(r.series_num) end
    check("Chest: lessons 6, 7, 8, 9, 13 and 26, in that order, under a download tile",
        citems[1].is_bulk_download == true and table.concat(nums, ",") == "6,7,8,9,13,26", table.concat(nums, ","))
    check("... each named for its group, as an AMBOSS article is for its course and block",
        lessons[2].series_name == "Rads · Primer · Chest" and lessons[2].series_num == "7" and lessons[2].rads_group == "chest",
        tostring(lessons[2].series_name))
    check("... and the flat list is still there: All 39 lessons holds all of them", #fetch(plevel[2].drill) == 40) -- 39 and the tile

    -- The shelf: the Rads tab at its own level.
    shelf:_selectChip("rads")
    shelf:_rebuild()
    UIManager:setDirty(shelf, "ui"); UIManager:forceRePaint()
end)

step(2.5, function()
    clearNotices()
    shelf = top()
    shot("06-rads-top")
    check("the Rads tab is on screen, at its own level, as tiles", shelf and shelf.chip == "rads" and depth(shelf) == 0 and shelf:_isListMode() == false,
        tostring(shelf and shelf.chip) .. " depth " .. tostring(shelf and depth(shelf)))
    local rec = exact(shelf, "Primer")
    check("... with the Primer folder", rec ~= nil)
    if rec then shelf:_expandOpdsNav(rec) end
end)

step(2.5, function()
    clearNotices()
    shelf = top()
    shot("07-rads-primer")
    check("inside Primer", depth(shelf) == 1, tostring(depth(shelf)))
    check("... shown as a list", shelf:_isListMode() == true)
    local okp, plan = pcall(shelf._listBandPlan, shelf, false, shelf._chip_bar_hidden)
    check("... five rows a page", okp and type(plan) == "table" and plan.rows == 5, okp and tostring(plan and plan.rows) or tostring(plan))
    local lines = {}
    for _i, name in ipairs({ "All 39 lessons", "Foundations and safety", "Musculoskeletal", "Chest" }) do
        local state, how = shown(shelf, name)
        lines[#lines + 1] = name .. ": " .. tostring(state) .. " (" .. tostring(how) .. ")"
    end
    info("Primer rows: " .. table.concat(lines, "; "))
    local ok = true
    for _i, name in ipairs({ "All 39 lessons", "Foundations and safety", "Musculoskeletal", "Chest" }) do
        if shown(shelf, name) ~= "whole" then ok = false end
    end
    check("... the download row and the first groups are on their rows whole", ok, table.concat(lines, "; "))
    shelf:_paginateNext()
end)

step(2, function()
    clearNotices()
    shelf = top()
    shot("08-rads-primer-page2")
    local ok = true
    for _i, name in ipairs({ "Abdomen and pelvis", "Neuro and spine", "Trauma, vascular and IR", "Special topics", "More lessons" }) do
        if shown(shelf, name) ~= "whole" then ok = false end
    end
    check("page 2 of Primer: the other groups are on their rows whole", ok)
    local rec = exact(shelf, "Special topics")
    check("... and a group can be opened from here", rec ~= nil)
    if rec then shelf:_expandOpdsNav(rec) end
end)

step(2.5, function()
    clearNotices()
    shelf = top()
    shot("09-rads-group")
    check("inside a group: a list of its lessons", depth(shelf) == 2 and shelf:_isListMode() == true, tostring(depth(shelf)))
    local state = shown(shelf, "35 Fixture primer lesson")
    check("... each lesson of it is on its row, whole", state == "whole", tostring(state))
    local found = {}
    for _i, t in ipairs(texts(shelf)) do
        local s = squeeze(t.text):gsub("^%s+", ""):gsub("%s+$", "")
        if s == "Finished" or s == "Reading 42%" or s == "Reading 99%" or s == "Unread" then
            found[s] = (found[s] or 0) + 1
        end
    end
    check("Rads list: a completed lesson says Finished", found.Finished == 1, tostring(found.Finished))
    check("Rads list: a lesson at 42% says Reading 42%", found["Reading 42%"] == 1, tostring(found["Reading 42%"]))
    check("Rads list: an untouched lesson says Unread", found.Unread == 1, tostring(found.Unread))
    check("Rads list: 99% with no completion status stays Reading 99%, never Finished",
        found["Reading 99%"] == 1 and found.Finished == 1, tostring(found["Reading 99%"]))
    for _i, n in ipairs({35, 36, 37, 38}) do
        local title = n .. " Fixture primer lesson"
        check("Rads list: full lesson title " .. n, shown(shelf, title) == "whole", tostring(shown(shelf, title)))
    end
end)

-- Continue is a reading queue, not the alphabetical All articles folder. Include a stale
-- local position for a finished edition and a different edition that is still underway.
local resumed = { kind = "continue" }
step(0.5, function()
    local doc, history = require("docsettings"), require("readhistory")
    local root = Store.booksDir() .. "/"
    require("util").makePath(root .. "AMBOSS/Fixture")
    local articles, matches = {}, {}
    local function add(id, title, status, ago)
        local rel = "AMBOSS/Fixture/" .. title .. "--r1.epub"
        local path = root .. rel
        local f = assert(io.open(path, "wb")); f:write(title); f:close()
        articles[id] = { book_id = id, relpath = rel, title = title, delivered = true }
        local ds = doc:open(path)
        ds:saveSetting("summary", { status = status })
        ds:saveSetting("percent_finished", 0.42)
        ds:flush()
        if ago then history:addItem(path, os.time() - ago, true) end
    end
    add("A", "Alpha", "reading", 900)
    add("Z", "Zebra", "reading", 20)
    add("B", "Bravo", "complete", 5)
    add("C", "Charlie", "reading", 6)
    add("D", "Delta", "reading", 7)
    add("E", "Echo", "abandoned", 10)
    add("F2", "Foxtrot", "reading", 120)
    matches[1] = { book_id = "C", read_status = "finished" }
    matches[2] = { book_id = "F1", read_status = "finished" }
    Store.savePlan({ articles = articles, all_sessions = { { matches = matches } }, this_week = {}, completed_sessions = {} })
    Store.saveReturnQueue({books={D={status="finished", path=articles.D.relpath, queued_at=os.time()}}})
    local list, n = BS.Spec.fetch(nil, resumed, 0, 100)
    local names = table.concat(titlesOf(list), ",")
    check("Continue: newest first, only in progress, exact editions", n == 3 and names == "Zebra,Foxtrot,Alpha", names)
    local page, count = BS.Spec.fetch(nil, resumed, 1, 1)
    check("Continue: sort and filter before paging", count == 3 and #page == 1 and page[1].title == "Foxtrot")
    shelf:_selectChip("amboss")
    shelf:_rebuild()
end)
step(1, function()
    clearNotices(); shelf = top()
    local folder = exact(shelf, "Continue reading")
    check("Continue: badge agrees with rows", folder and folder.book_count == 3, tostring(folder and folder.book_count))
    if folder then shelf:_expandOpdsNav(folder) end
end)
step(1, function()
    clearNotices(); shelf = top()
    shot("10-continue")
    local names = table.concat(titlesOf(shelf._page_items or {}), ",")
    check("Continue: Bookshelf displays the ordered unfinished rows", names == "Zebra,Foxtrot,Alpha", names)
end)

-- The Verta's compact rows can show only a title. The minutes in a class
-- cut are not progress. Verify the three states in the actual lecture list.
local function checkStates(orientation)
    clearNotices(); shelf = top()
    shot("11-status-" .. orientation)
    for _, label in ipairs({ "Unread", "Reading 42%", "Finished" }) do
        check(orientation .. ": visible, uncut status " .. label, shown(shelf, label) == "whole")
    end
    for _, title in ipairs({ "Hypersensitivity reactions (class cut, 12 of 13 min)",
            "Asthma (class cut, 12 of 28 min)", "Contact dermatitis (class cut, 4 of 11 min)" }) do
        check(orientation .. ": full title " .. title, shown(shelf, title) == "whole", tostring(shown(shelf, title)))
    end
    for _i, bookmark in ipairs(shelf._page_items or {}) do
        if bookmark.title and bookmark.title:find("Asthma", 1, true) then check(orientation .. ": reading data agrees with label", bookmark.status == "reading" and math.abs(bookmark.book_pct - 0.42) < 0.01) end
    end
end
step(0.6, function()
    local plan = Store.loadPlan()
    local matches = {}
    for i, name in ipairs({ "Hypersensitivity reactions (class cut, 12 of 13 min)",
            "Asthma (class cut, 12 of 28 min)", "Contact dermatitis (class cut, 4 of 11 min)" }) do
        local id = ({ "B", "A", "U" })[i]
        local art = plan.articles[id] or {book_id=id, relpath="AMBOSS/Fixture/Unread.epub", delivered=true}
        if i == 3 then assert(io.open(Store.booksDir() .. "/" .. art.relpath, "wb")):close() end
        art.title, art.course, art.block = name, "BMD", "Unit 1"
        plan.articles[id] = art
        matches[i] = {eid=id, book_id=id, title=name, relpath=art.relpath, delivered=true, tentative=i==3, exam_weight=4-i}
    end
    plan.all_sessions = {{lecture_id="allergy", date="2026-12-11", title="Allergy and Allergic Diseases",
        course="BMD", block="Unit 1", matches=matches}}
    plan.this_week = plan.all_sessions
    Store.savePlan(plan)
    shelf:_selectChip("amboss"); shelf:_rebuild()
end)
step(1, function() shelf:_expandOpdsNav(itemNamed(shelf, "This week")) end)
step(1, function() shelf:_expandOpdsNav(itemNamed(shelf, "Allergy and Allergic Diseases")) end)
step(1, function()
    checkStates("landscape")
    require("crossplay_corner").rotateLibrary(shelf, -1)
    UIManager:setDirty("all", "full"); UIManager:forceRePaint()
end)
step(1.5, function() checkStates("portrait") end)

run(1)
