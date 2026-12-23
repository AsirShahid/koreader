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
        if not (s and s.state == "whole") then whole = false end
    end
    info("lecture rows: " .. table.concat(lines, "; "))
    check("... every lecture name is on its row whole, from 16 to 115 characters", whole, table.concat(lines, "; "))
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
end)

run(1)
