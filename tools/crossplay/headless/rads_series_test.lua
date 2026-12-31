-- The Recent shelf stacks Rads lessons by block, as AMBOSS articles by course and unit (Asir, Dec 30: "I don't like how
-- all these rads articles show up separately"). One article of a series stays a book until a second one is opened.
local U = require("ui/uimanager")
local Screen = require("device").screen
local root = os.getenv("KO_HOME") .. "/books"
local cp = G_reader_settings:readSetting("crossplay") or {}
cp.books_dir = root
G_reader_settings:saveSetting("crossplay", cp)
local failures, checks = 0, 0
local function check(k, ok, got)
    checks = checks + 1
    io.stderr:write("CHECK " .. k .. (ok and " PASS" or (" FAIL " .. tostring(got))) .. "\n")
    if not ok then failures = failures + 1 end
end
local function shot(k)
    U:setDirty("all", "full"); U:forceRePaint()
    Screen:shot(os.getenv("KO_SHOTS") .. "/" .. k .. ".png")
end
local A = root .. "/AMBOSS/"
local P1, P2 = A .. "Radiology/Primer/01-RADP01--r1.epub", A .. "Radiology/Primer/02-RADP02--r1.epub"
local U1, U2 = A .. "Radiology/Ultrasound/01-RADU01--r1.epub", A .. "Radiology/Ultrasound/02-RADU02--r1.epub"
local function read(file, t)
    require("readhistory"):addItem(file, t)
    local ds = require("docsettings"):open(file)
    ds:saveSetting("percent_finished", 0.4); ds:saveSetting("summary", { status = "reading" }); ds:flush()
end
local shelf, Repo
local function recent()
    Repo.invalidateBookCache()
    shelf:_selectChip("recent"); shelf:_rebuild()
    local out, n = {}, 0
    for _i, it in ipairs(shelf:_fetchChipItems(50, true) or {}) do
        n = n + 1
        out[it._series_box and it.series_name or it.filepath] = it._series_box and #it.books or 0
    end
    return out, n
end
local function clear()
    for i = #U._window_stack, 1, -1 do
        local w = U._window_stack[i].widget
        if getmetatable(w) == require("ui/widget/infomessage") then U:close(w) end
    end
end
U:scheduleIn(5, function()
    clear()
    shelf = package.loaded["lib/bookshelf_widget"].live
    Repo = require("lib/bookshelf_book_repository")
    local TM = require("lib/bookshelf_tab_model")
    local tabs = TM.load()
    for _i, t in ipairs(tabs) do
        if t.id == "recent" then
            t.series_boxes, t.view_mode, t.list_rows, t.group_display = true, "covers", 2, "stack"
            t.sort_priority = { { key = "last_opened", reverse = true } }
            if t.filter then t.filter.folders = nil end
        end
    end
    TM.save(tabs)
    local now = os.time()
    for i, f in ipairs({ P1, U1, A .. "PHD/Unit 1/a.epub", A .. "PHD/Unit 1/b.epub", A .. "BMD/Unit 1/c.epub", U2, P2 }) do read(f, now - 100 + i) end
    recent()
    U:scheduleIn(12, function() -- the shelf reads the new files in the background
        clear()
        local got = recent()
        shot("recent")
        check("Rads Primer is one stack of its 2 lessons", got["Rads Primer"] == 2, got["Rads Primer"])
        check("Rads Ultrasound is one stack of its 2 lessons", got["Rads Ultrasound"] == 2, got["Rads Ultrasound"])
        check("no lesson stands by itself", not (got[P1] or got[P2] or got[U1] or got[U2]))
        check("PHD is a stack, as before", got["AMBOSS - PHD - Unit 1"] == 2, got["AMBOSS - PHD - Unit 1"])
        check("one BMD article is a book, not a stack of one", got[A .. "BMD/Unit 1/c.epub"] == 0 and not got["AMBOSS - BMD - Unit 1"])
        local full, light = Repo.buildBookMeta(P2), Repo.lightMetaFor(P2)
        check("both records name the series and lesson 2", full.series_name == "Rads Primer" and full.series_num == "2"
            and light and light.series_name == "Rads Primer" and light.series_num == "2",
            tostring(full.series_name) .. "/" .. tostring(full.series_num) .. " " .. tostring(light and light.series_name))
        check("the title stays the lesson's", full.title == "02 Lines and edges", full.title)
        local other = Repo.buildBookMeta(root .. "/Chapters Fixture.epub")
        check("an ordinary book gets no Rads series", other and not tostring(other.series_name):find("Rads", 1, true), other and other.series_name)
        local series = {}
        for _i, g in ipairs(Repo.getBySource({ kind = "series" }, nil, nil, 0, 50, {}) or {}) do series[g.series_name or ""] = g.books and #g.books end
        check("the Series shelf has them too", series["Rads Primer"] == 2 and series["Rads Ultrasound"] == 2)
        read(A .. "BMD/Unit 1/d.epub", os.time())
        U:scheduleIn(10, function()
            clear()
            got = recent()
            shot("recent-bmd")
            check("a second BMD article makes the BMD stack", got["AMBOSS - BMD - Unit 1"] == 2, got["AMBOSS - BMD - Unit 1"])
            io.stderr:write("RADSSERIES " .. (failures == 0 and "PASS" or "FAIL") .. " " .. checks .. " checks\n")
            U:quit()
        end)
        recent()
    end)
end)
