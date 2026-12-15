-- AMBOSS plan bookkeeping for articles the server has not built yet (delivered == false in the plan, Asir,
-- Dec 15: the shelf said "Download all 12 missing here" and tapping said there was nothing to download):
--   * a pending match is marked pending on its record and titled " [not ready yet]", never " [tap to download]";
--   * a bulk tile counts only downloadable (delivered) missing records, so it never promises an undelivered one;
--   * the bulk tile carries no series_name (the "Tap once to save offline" hint made a SERIES pill);
--   * tapping a pending record explains instead of trying the server;
--   * Store.listPendingPlannedItems lists those pending articles, filtered, deduplicated.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/amboss_pending_test.lua SHOTS 90
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local util = require("util")
local lfs = require("libs/libkoreader-lfs")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-76s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "AMBOSS PENDING PASS\n" or ("AMBOSS PENDING FAIL " .. failed .. "\n"))
    UIManager:quit()
end

local root = os.getenv("CROSSPLAY_ROOT") or "/home/ubuntu/projects/koreader"
local okS, Store = pcall(require, "amboss_store")
if not okS then
    package.path = root .. "/plugins/amboss.koplugin/?.lua;" .. package.path
    Store = require("amboss_store")
end
local okB, BS = pcall(require, "amboss_bookshelf")
if not okB then
    package.path = root .. "/plugins/amboss.koplugin/?.lua;" .. package.path
    BS = require("amboss_bookshelf")
end

-- What UIManager:show was asked to put up.
local shown = {}
local orig_show = UIManager.show
UIManager.show = function(self, widget, ...)
    shown[#shown + 1] = widget
    return orig_show(self, widget, ...)
end
local function lastText()
    for i = #shown, 1, -1 do
        local w = shown[i]
        if type(w) == "table" and type(w.text) == "string" then return w.text end
    end
end

UIManager:scheduleIn(2, function()
    local data = DataStorage:getDataDir()
    local amboss_dir = data .. "/amboss"
    local books = data .. "/books"
    util.makePath(amboss_dir)
    util.makePath(books)
    G_reader_settings:saveSetting("crossplay", { books_dir = books })

    -- Two delivered-but-missing articles, two pending ones (the server has not built them), one duplicate
    -- pending id in a second session (as the real plan has one), all in one lecture.
    local rel = "AMBOSS/PHD/Unit 1/"
    local function m(eid, title, delivered, w)
        return { eid = eid, title = title, book_id = "amboss-" .. eid .. "-r1", relpath = rel .. title .. "--r1.epub",
                 delivered = delivered, exam_weight = w, read_status = "unread", percent_read = 0 }
    end
    local plan = {
        v = 1,
        this_week = { { lecture_id = "L1", course = "PHD", block = "Unit 1", title = "Lecture", date = "2026-12-16",
            matches = { m("R1", "Ready one", true, 3), m("R2", "Ready two", true, 2),
                        m("P1", "Pending one", false, 1), m("P2", "Pending two", false, 0) } } },
        completed_sessions = { { lecture_id = "L0", course = "PHD", block = "Unit 1", title = "Old", date = "2026-12-01",
            matches = { m("P2", "Pending two", false, 0) } } },
        all_sessions = {},
        articles = {
            ["R1"] = { title = "Ready one", course = "PHD", block = "Unit 1", relpath = rel .. "Ready one--r1.epub",
                       book_id = "amboss-R1-r1", revision = 1, delivered = true },
            ["R2"] = { title = "Ready two", course = "PHD", block = "Unit 1", relpath = rel .. "Ready two--r1.epub",
                       book_id = "amboss-R2-r1", revision = 1, delivered = true },
            ["P1"] = { title = "Pending one", course = "PHD", block = "Unit 1", relpath = rel .. "Pending one--r1.epub",
                       book_id = "amboss-P1-r1", revision = 1, delivered = false },
            ["P2"] = { title = "Pending two", course = "PHD", block = "Unit 1", relpath = rel .. "Pending two--r1.epub",
                       book_id = "amboss-P2-r1", revision = 1, delivered = false },
        },
        review_books = {},
    }
    local f = io.open(amboss_dir .. "/plan_cache.json", "w")
    f:write(require("rapidjson").encode(plan))
    f:close()

    -- Store: pending list, deduplicated and filtered.
    local pending = Store.listPendingPlannedItems(nil)
    check("pending planned items: the 2 undelivered ones, once each (duplicate id collapsed)", #pending == 2,
        tostring(#pending))
    local by_id = {}
    for _i, p in ipairs(pending) do by_id[p.book_id] = true end
    check("... the pending ids are P1 and P2 only", by_id["amboss-P1-r1"] and by_id["amboss-P2-r1"]
        and not by_id["amboss-R1-r1"], table.concat((function() local t = {} for k in pairs(by_id) do t[#t + 1] = k end return t end)(), ","))
    check("... filtered to the ready ones: none", #Store.listPendingPlannedItems({ ["amboss-R1-r1"] = true }) == 0)
    check("... filtered to a pending one: that one", #Store.listPendingPlannedItems({ ["amboss-P1-r1"] = true }) == 1)
    check("listMissingPlannedItems still skips the pending ones", #Store.listMissingPlannedItems(nil) == 2,
        tostring(#Store.listMissingPlannedItems(nil)))

    -- The lecture listing: a tile for the two ready articles only, pending records marked.
    local items = BS.Spec.fetch(nil, { kind = "lecture", lecture_id = "L1" }, 0, 50)
    local tile, pend_n, ready_n, series_bad = nil, 0, 0, 0
    for _i, it in ipairs(items) do
        if it.is_bulk_download then
            tile = it
        elseif it.pending then
            pend_n = pend_n + 1
            if not tostring(it.display_title):find("%[not ready yet%]") then series_bad = series_bad + 1 end
        else
            ready_n = ready_n + 1
            if not tostring(it.display_title):find("%[tap to download%]") then series_bad = series_bad + 1 end
        end
        if it.series_name == "Tap once to save offline" then series_bad = series_bad + 1 end
    end
    check("a bulk tile counts only the downloadable missing ones (2, not 4)", tile ~= nil
        and tile.bulk_count == 2 and tile.title == "Download all 2 missing here",
        tile and (tostring(tile.bulk_count) .. " " .. tostring(tile.title)) or "no tile")
    check("... and its filter holds the two ready ids only", tile ~= nil and tile.bulk_ids_map ~= nil
        and tile.bulk_ids_map["amboss-R1-r1"] and tile.bulk_ids_map["amboss-R2-r1"]
        and not tile.bulk_ids_map["amboss-P1-r1"] and not tile.bulk_ids_map["amboss-P2-r1"])
    check("the pending records say [not ready yet], the ready ones [tap to download]", pend_n == 2 and ready_n == 2
        and series_bad == 0, string.format("pending %d ready %d bad %d", pend_n, ready_n, series_bad))
    check("no record carries the old 'Tap once to save offline' series_name", series_bad == 0)

    -- The "All AMBOSS articles" level: its tile (from listMissingPlannedItems) also counts 2, not 4.
    local all = BS.Spec.fetch(nil, { kind = "all" }, 0, 50)
    local all_tile
    for _i, it in ipairs(all) do if it.is_bulk_download then all_tile = it break end end
    check("the all-articles tile counts the two ready missing ones", all_tile ~= nil and all_tile.bulk_count == 2,
        all_tile and tostring(all_tile.bulk_count) or "no tile")

    -- Tapping a pending record explains; nothing is downloaded or requested.
    local prec
    for _i, it in ipairs(items) do if it.pending and it.title == "Pending one" then prec = it break end end
    shown = {}
    local handled = prec and BS.Spec.open(prec, {})
    local text = lastText() or ""
    check("tapping a pending record explains it is not ready yet", handled == true
        and text:find("not ready yet", 1, true) ~= nil and text:find("Pending one", 1, true) ~= nil, text:sub(1, 90))

    -- Multi-page FootnoteWidget PgFwd scroll (dialog = ui must be passed, no dialog = nil crash).
    local FootnoteWidget = require("ui/widget/footnotewidget")
    local Screen = require("device").screen
    local long_html = "<p>" .. string.rep("Clinical synopsis paragraph for scroll check. ", 120) .. "</p>"
    local fw = FootnoteWidget:new{
        html = long_html,
        dialog = { onMenuHold = function() end },
        doc_margins = { left = 20, right = 20, top = 20, bottom = 20 },
        doc_font_size = Screen:scaleBySize(20),
    }
    UIManager:show(fw)
    local ok_scroll, err_scroll = pcall(function()
        if fw.onGotoNextPage then fw:onGotoNextPage() end
    end)
    check("FootnoteWidget PgFwd scroll does not crash when dialog is set", ok_scroll, tostring(err_scroll))
    UIManager:close(fw)
    finish()
end)
