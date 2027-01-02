--[[--
Bookshelf v6.9+ integration for AMBOSS:
  1. One-time setup (amboss_bookshelf_setup_v1, respecting Hard Rule 9):
     * Adds <books_dir>/AMBOSS to folder-exclude on existing non-AMBOSS book tabs
       so AMBOSS articles never mix into Home, Recent, Series, or Genres.
     * Adds one AMBOSS tab to the chip bar (source = { kind = "amboss" }).
     * Adds one AMBOSS entry near the top of Bookshelf's start menu.
     * Running setup twice is a no-op; anything Asir later edits or removes stays as he set it.
     * A second step, once (amboss_bookshelf_setup_v2): the tab's style is set to Bookshelf's Auto, tiles for
       its own folders and a list for everything opened from them, unless a style is stored already.
  2. Registered SOURCE_API v1 shelf source ("amboss", fetch mode, remote_prefix = "amboss-remote://"):
     * Top-level folders: Continue, This week ("read before lecture?" with finished/total badges),
       Courses & Blocks, Review, and All.
     * Planned but unsynced articles appear under amboss-remote://book/<book_id>; tapping downloads
       and opens them on the spot.
     * Opening a never-opened local or just-downloaded article clears ReaderUI.md5_checksum so
       its sidecar always gets its own partial_md5_checksum.
]]

local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local ReaderUI = require("apps/reader/readerui")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local Store = require("amboss_store")

-- Bookshelf's modules this file reaches into, reported to CrossPlay's hook registry (crossplay_hooks.lua) so a
-- Bookshelf release that renames one shows up in the start line and About instead of failing silently. Without
-- that plugin it is the plain lookup. Returns the module (nil when it is not usable) and a function that reports
-- the hook as working once the caller has used the module.
local function hookModule(id, modname, needs)
    local okh, Hooks = pcall(require, "crossplay_hooks")
    if okh and type(Hooks) == "table" and Hooks.SPECS[id] then
        return Hooks.target(id), function() Hooks.confirm(id) end
    end
    local noop = function() end
    local ok, m = pcall(require, modname)
    if not ok or type(m) ~= "table" then return nil, noop end
    for _i, name in ipairs(needs) do
        if not m[name] then return nil, noop end
    end
    return m, noop
end

local BS = {
    SOURCE_ID = "amboss",
    REMOTE_PREFIX = "amboss-remote://",
    ui = nil,
    bulkDownloadHandler = nil,
}

local function makeBulkDownloadItem(records, scope_key, min_missing, custom_title, allow_all_manifest)
    local ids_map = {}
    local count = 0
    local total_bytes = 0
    for _i, r in ipairs(records or {}) do
        local bid = r.book_id
        local rel = r.relpath
        local is_missing = (r.is_cloud == true) or (rel and not Store.resolveLocalPath(rel))
        -- A pending record (delivered == false) has no ebook on the server yet: it is not downloadable, so it
        -- is not counted here. The old count included it and the download then found nothing (Asir, Dec 15).
        if not r.is_bulk_download and not r.pending and is_missing and bid and rel and not ids_map[bid] then
            ids_map[bid] = true
            count = count + 1
            total_bytes = total_bytes + (tonumber(r.bytes) or 0)
        end
    end
    if count < (min_missing or 2) then
        return nil
    end
    return {
        filepath = BS.REMOTE_PREFIX .. "bulk/" .. tostring(scope_key or "all"),
        title = custom_title or T(_("Download all %1 missing here"), count),
        author = _("AMBOSS Bulk Download"),
        -- No series_name: Bookshelf draws it as a SERIES pill that opens a series view. It held the hint "Tap
        -- once to save offline" until Dec 15 and made a pill that opened a meaningless series; the title says
        -- what the row does.
        status = "new",
        percent_finished = 0,
        book_pct = 0,
        is_cloud = true,
        is_bulk_download = true,
        bulk_ids_map = (not allow_all_manifest) and ids_map or nil,
        bulk_count = count,
        bytes = total_bytes,
    }
end

local function withBulkTile(records, scope_key, min_missing, custom_title)
    local tile = makeBulkDownloadItem(records, scope_key, min_missing, custom_title, false)
    if not tile then
        return records
    end
    local out = { tile }
    for _i, r in ipairs(records) do
        out[#out + 1] = r
    end
    return out
end

--- One-time Bookshelf tab, folder-exclude, and start-menu setup.
function BS.applyOneTimeSetup()
    if G_reader_settings:readSetting("amboss_bookshelf_setup_v1") then
        -- Done at an earlier start: the hook registry only looks at what Bookshelf has loaded already.
        local okh, Hooks = pcall(require, "crossplay_hooks")
        if okh and type(Hooks) == "table" then
            for _i, id in ipairs({ "amboss.tab_model", "amboss.start_menu" }) do
                pcall(Hooks.probe, id, { noload = true, idle = { "n/a", "already applied" } })
            end
        end
        return false
    end
    local TabModel, tabOk = hookModule("amboss.tab_model", "lib/bookshelf_tab_model", { "load", "save" })
    if not TabModel then
        return false
    end
    tabOk()

    local amboss_dir = Store.ambossDir():gsub("/+$", "")
    local tabs = TabModel.load()
    local have_amboss = false
    for _i, tab in ipairs(tabs) do
        local sk = type(tab.source) == "table" and tab.source.kind or ""
        if tab.id == "amboss" or sk == BS.SOURCE_ID then
            have_amboss = true
        else
            tab.filter = type(tab.filter) == "table" and tab.filter or {}
            tab.filter.folders = type(tab.filter.folders) == "table" and tab.filter.folders or {}
            tab.filter.folders.exclude = type(tab.filter.folders.exclude) == "table" and tab.filter.folders.exclude or {}
            tab.filter.folders.exclude[amboss_dir] = true
        end
    end

    if not have_amboss then
        tabs[#tabs + 1] = {
            id = "amboss",
            label = _("AMBOSS"),
            source = { kind = BS.SOURCE_ID },
            filter = {},
            enabled = true,
        }
    end
    TabModel.save(tabs)

    -- Add AMBOSS right below Games, Apps, CrossPlay in Bookshelf's Start Menu once
    pcall(function() require("crossplay_home").addBookshelfShortcuts() end)
    local StartModel, startOk = hookModule("amboss.start_menu", "lib/bookshelf_start_menu_model", { "load", "save" })
    if StartModel then
        startOk()
        local items = StartModel.load()
        local have_sm = false
        local function walk(list)
            for _i, it in ipairs(list or {}) do
                if it.id == "cp_amboss" then have_sm = true end
                if it.type == "folder" then walk(it.children) end
            end
        end
        walk(items)
        if not have_sm then
            local pos = 1
            if items[1] and items[1].type == "module" then pos = 2 end
            for idx, it in ipairs(items) do
                if it.id == "cp_games" or it.id == "cp_apps" or it.id == "cp_crossplay" then
                    pos = idx + 1
                end
            end
            table.insert(items, pos, {
                id = "cp_amboss",
                type = "action",
                label = _("AMBOSS"),
                icon = "\xEF\x83\xB1", -- U+F0F1 stethoscope
                menu_path = { { id = "tools" }, { id = "amboss_menu" } },
                menu_page = true,
            })
            StartModel.save(items)
        end
    end

    G_reader_settings:saveSetting("amboss_bookshelf_setup_v1", true)
    G_reader_settings:flush()
    logger.info("AMBOSS: applied one-time Bookshelf tab, folder-exclude, and start-menu setup")
    return true
end

--- Once (amboss_bookshelf_setup_v2): what is opened from the AMBOSS tab is shown as a list.
-- Bookshelf draws a folder of this source as a text tile in the cover grid, six across on the Verta, which leaves
-- a name about nine characters a line: "BMD · Unit 1" and "BMD · Unit 1 class cut" read the same, and a
-- lecture reads "12-16 · Cellular..." (Asir, Dec 23, two photos: "I can't read the names properly"). The tab is
-- set to Bookshelf's Auto style, whose levels are tiles for the top (the tab's five folders, short names, all in
-- sight at once) and a list for everything opened from them, where a folder is a row with its whole name.
-- Only a tab with no style stored is touched: one he picked himself (a long press on the page counter, or Shelf
-- style) stays, and so does a tab he removed. The key and the value are Bookshelf's own (lib/bookshelf_view_mode).
-- Returns true when the tab was changed.
function BS.applyViewDefault()
    local KEY = "amboss_bookshelf_setup_v2"
    if G_reader_settings:readSetting(KEY) then
        local okh, Hooks = pcall(require, "crossplay_hooks")
        if okh and type(Hooks) == "table" then
            pcall(Hooks.probe, "amboss.view_mode", { noload = true, idle = { "n/a", "already applied" } })
        end
        return false
    end
    local ViewMode, viewOk = hookModule("amboss.view_mode", "lib/bookshelf_view_mode", { "CHIP_KEY", "AUTO", "chipOverride" })
    if not ViewMode then return false end
    local TabModel = hookModule("amboss.tab_model", "lib/bookshelf_tab_model", { "load", "save" })
    if not TabModel then return false end
    viewOk()
    local tabs = TabModel.load()
    local changed = false
    for _i, tab in ipairs(tabs) do
        local sk = type(tab.source) == "table" and tab.source.kind or ""
        if (tab.id == "amboss" or sk == BS.SOURCE_ID) and tab[ViewMode.CHIP_KEY] == nil then
            tab[ViewMode.CHIP_KEY] = ViewMode.AUTO
            changed = true
        end
    end
    if changed then TabModel.save(tabs) end
    G_reader_settings:saveSetting(KEY, true)
    G_reader_settings:flush()
    logger.info("AMBOSS: Bookshelf tab style: " .. (changed and "set to Auto (tiles on top, a list inside)"
        or "left as it is (a style is stored, or there is no AMBOSS tab)"))
    return changed
end

--- Rows a page in what is opened from the AMBOSS tab (the list of lectures a group holds, of groups a course holds).
BS.LIST_ROWS = 5

--- Once (amboss_bookshelf_setup_v3): the AMBOSS tab's list shows BS.LIST_ROWS rows a page.
-- Bookshelf sizes a list row from the number of rows asked for: the count is chosen and the height follows, so a
-- tab set to 2 rows shows two cards a page, each a third of the screen, with the lecture name in the middle of a
-- lot of white (Asir, Dec 28, photo of PHD Unit 1 class cut, 16 pages for 30 lectures: "So much wasted space. I
-- could have like 4-6 different days showing in the same spot"). His tab had been set to 2 that night (the start
-- line "SHELF 5/6 AMBOSS" has "rows 2" from Dec 28, 01:42 on, none before). Five is the middle of what he asked for:
-- in landscape it still leaves room for a lecture name of up to about 75 characters on a row, a longer one is cut
-- with an ellipsis (two of the 30 PHD names, 109 characters). A tab with 4 rows or more stays as it is, so does
-- one he sets after this; only an unset count (Bookshelf's Auto, three rows in landscape) or 1 to 3 is raised.
-- The key comes from Bookshelf's own module (ViewMode.densityKeys), not written as a literal.
-- Returns true when the tab was changed.
function BS.applyRowsDefault()
    local KEY = "amboss_bookshelf_setup_v3"
    if G_reader_settings:readSetting(KEY) then
        local okh, Hooks = pcall(require, "crossplay_hooks")
        if okh and type(Hooks) == "table" then
            pcall(Hooks.probe, "amboss.view_mode", { noload = true, idle = { "n/a", "already applied" } })
        end
        return false
    end
    local ViewMode, viewOk = hookModule("amboss.view_mode", "lib/bookshelf_view_mode",
        { "CHIP_KEY", "AUTO", "chipOverride", "densityKeys" })
    if not ViewMode then return false end
    local TabModel = hookModule("amboss.tab_model", "lib/bookshelf_tab_model", { "load", "save" })
    if not TabModel then return false end
    viewOk()
    local tabs = TabModel.load()
    local changed = false
    for _i, tab in ipairs(tabs) do
        local sk = type(tab.source) == "table" and tab.source.kind or ""
        if tab.id == "amboss" or sk == BS.SOURCE_ID then
            local key = ViewMode.densityKeys(tab, "list_rows", 1)
            local cur = tab[key]
            if type(key) == "string" and (cur == nil or (type(cur) == "number" and cur < 4)) then
                tab[key] = BS.LIST_ROWS
                changed = true
            end
        end
    end
    if changed then TabModel.save(tabs) end
    G_reader_settings:saveSetting(KEY, true)
    G_reader_settings:flush()
    logger.info("AMBOSS: Bookshelf tab rows: " .. (changed and ("set to " .. BS.LIST_ROWS .. " a page")
        or "left as they are (4 or more chosen, or there is no AMBOSS tab)"))
    return changed
end

--- Once (amboss_bookshelf_setup_v4): the Rads tab shows what the AMBOSS tab shows, a list of BS.LIST_ROWS rows a page
-- inside its folders, tiles for its own level (Asir, Dec 28: "make the same default view for rads"). The tab was made
-- with Bookshelf's Auto style and no row count, so Bookshelf's Auto, three tall cards a page in landscape. Same
-- rule as applyRowsDefault: a count of 4 or more, or one he sets after this, stays; an unset count or 1 to 3 is
-- raised; a tab with no style stored gets Auto; a tab he removed is not put back.
-- Returns true when the tab was changed.
function BS.applyRadsRowsDefault()
    local KEY = "amboss_bookshelf_setup_v4"
    if G_reader_settings:readSetting(KEY) then
        local okh, Hooks = pcall(require, "crossplay_hooks")
        if okh and type(Hooks) == "table" then
            pcall(Hooks.probe, "amboss.view_mode", { noload = true, idle = { "n/a", "already applied" } })
        end
        return false
    end
    local ViewMode, viewOk = hookModule("amboss.view_mode", "lib/bookshelf_view_mode",
        { "CHIP_KEY", "AUTO", "chipOverride", "densityKeys" })
    if not ViewMode then return false end
    local TabModel = hookModule("amboss.tab_model", "lib/bookshelf_tab_model", { "load", "save" })
    if not TabModel then return false end
    viewOk()
    local tabs = TabModel.load()
    local changed, found = false, false
    for _i, tab in ipairs(tabs) do
        local sk = type(tab.source) == "table" and tab.source.kind or ""
        if tab.id == "rads" or sk == "rads" then
            found = true
            if tab[ViewMode.CHIP_KEY] == nil then
                tab[ViewMode.CHIP_KEY] = ViewMode.AUTO
                changed = true
            end
            local key = ViewMode.densityKeys(tab, "list_rows", 1)
            local cur = tab[key]
            if type(key) == "string" and (cur == nil or (type(cur) == "number" and cur < 4)) then
                tab[key] = BS.LIST_ROWS
                changed = true
            end
        end
    end
    if changed then TabModel.save(tabs) end
    -- Not marked done while the tab is not there yet: it is made later in this start, and the next start looks again.
    if found then
        G_reader_settings:saveSetting(KEY, true)
        G_reader_settings:flush()
    end
    logger.info("AMBOSS: Rads tab view: " .. (changed and ("Auto, " .. BS.LIST_ROWS .. " rows a page")
        or "left as it is (4 or more rows chosen, or there is no Rads tab)"))
    return changed
end

local function makeBookRecord(meta, lecture_ctx)
    local bdir = Store.booksDir()
    local rel = meta.relpath
    local local_path = (type(rel) == "string" and rel ~= "") and (bdir .. "/" .. rel) or nil
    local on_disk = local_path and lfs.attributes(local_path, "mode") == "file"
    local info = on_disk and Store.inspectLocalBook(local_path) or nil

    local status = (info and info.status) or meta.read_status or "unread"
    local pct = (info and info.percent) or tonumber(meta.percent_read) or 0
    -- A class cut whose full article is finished counts as read; the cut's own file is left alone.
    local by_full = meta.full_finished and status ~= "finished"
    if by_full then status, pct = "finished", 1 end
    local fp = on_disk and local_path or (BS.REMOTE_PREFIX .. "book/" .. tostring(meta.book_id or meta.eid or meta.title))

    local cover = meta.book_id and Store.studyCover(meta.book_id)
    local display_t = meta.title or "Untitled"
    if lecture_ctx and lecture_ctx.tentative then
        display_t = display_t .. " [tentative]"
    end
    -- delivered == false: a planned article the server has not captured and built into an ebook yet (it sits
    -- in the capture queue there). Nothing to download for it until it is delivered, so it must not read as
    -- "tap to download" nor be counted in a bulk download.
    local pending = meta.delivered == false and not on_disk
    if not on_disk then
        display_t = display_t .. (pending and " [not ready yet]" or " [tap to download]")
    end

    return {
        filepath = fp,
        cover_image_path = cover,
        has_cover = cover and true or nil,
        local_path = on_disk and local_path or nil,
        relpath = rel,
        book_id = meta.book_id,
        eid = meta.eid,
        pending = pending,
        lecture_id = lecture_ctx and lecture_ctx.lecture_id or nil,
        tentative = lecture_ctx and lecture_ctx.tentative or false,
        exam_weight = lecture_ctx and tonumber(lecture_ctx.exam_weight) or 0,
        bytes = tonumber(meta.bytes) or 0,
        title = meta.title or "Untitled",
        display_title = display_t,
        author = "AMBOSS",
        authors = { "AMBOSS" },
        series_name = meta.course and meta.block and ("AMBOSS · " .. meta.course .. " · " .. meta.block) or "AMBOSS",
        series_num = tostring(meta.revision or 1),
        book_pct = pct,
        percent_finished = pct,
        status = status,
        raw_status = not by_full and info and info.raw_status or nil,
        read_status = status,
        format = "EPUB",
        pose_key = meta.book_id or meta.eid or fp,
    }
end

local function walkLocalAmbossEpubs()
    local root = Store.ambossDir()
    local out = {}
    local function walk(dir)
        if lfs.attributes(dir, "mode") ~= "directory" then return end
        for entry in lfs.dir(dir) do
            if entry ~= "." and entry ~= ".." and not entry:match("%.sdr$") then
                local full = dir .. "/" .. entry
                local mode = lfs.attributes(full, "mode")
                if mode == "directory" then
                    walk(full)
                elseif mode == "file" and entry:lower():match("%.epub$") then
                    out[#out + 1] = full
                end
            end
        end
    end
    walk(root)
    table.sort(out)
    return out
end

-- Continue is a queue of unfinished editions, not a title-sorted slice of All.
-- A local position can survive a finish (or a later lookup). The server puts
-- read_status on lecture matches, not the article catalog. Never match by title.
local function continueReading(plan, records, order)
    local finished = {}
    local function done(status)
        return status == "finished" or status == "completed" or status == "complete"
    end
    for _, group in ipairs({ "all_sessions", "this_week", "completed_sessions" }) do
        for _, session in ipairs(plan[group] or {}) do
            for _, m in ipairs(session.matches or {}) do
                if m.book_id and m.book_id ~= "" and done(m.read_status) then finished[m.book_id] = true end
            end
        end
    end
    local queue = Store.loadReturnQueue().books or {}
    local ui = ReaderUI.instance
    local active = ui and ui.document and ui.document.file
    local summary = active and ui.doc_settings and ui.doc_settings:readSetting("summary") or {}
    local out, seen = {}, {}
    for _, r in ipairs(records) do
        local path = r.local_path
        local status = path and path == active and summary.status or r.raw_status
        local q = queue[r.book_id] or queue[r.relpath]
        local art = plan.articles and plan.articles[r.eid]
        if path and not seen[path] and r.status == "reading" and status ~= "abandoned" and status ~= "on_hold"
                and not done(status) and not (q and done(q.status)) and not finished[r.book_id]
                and not (art and done(art.read_status)) then
            seen[path] = true
            out[#out + 1] = r
        end
    end
    if not order or #out < 2 then return out end
    -- KOReader records when the reader used the file. A download or sync can change
    -- the EPUB's own mtime, so never sort by that. Resolve ties in history order.
    local history, rank = {}, {}
    local hist = require("readhistory").hist or {}
    for i, item in ipairs(hist) do
        if item.file and not rank[item.file] then
            history[item.file], rank[item.file] = tonumber(item.time), i
        end
    end
    local DocSettings = require("docsettings")
    local realpath = require("ffi/util").realpath
    for _, r in ipairs(out) do
        local path = r.local_path
        local key = rank[path] and path or realpath(path) or path
        local q = queue[r.book_id] or queue[r.relpath]
        local ts = history[key] or (q and tonumber(q.queued_at))
        if not ts then
            local sidecar = DocSettings:findSidecarFile(path)
            ts = sidecar and lfs.attributes(sidecar, "modification")
        end
        r.last_opened, r.history_rank = ts or 0, rank[key] or (#hist + 1)
    end
    table.sort(out, function(a, b)
        if a.last_opened ~= b.last_opened then return a.last_opened > b.last_opened end
        if a.history_rank ~= b.history_rank then return a.history_rank < b.history_rank end
        if a.title ~= b.title then return a.title < b.title end
        return a.local_path < b.local_path
    end)
    return out
end

-- Which class cuts are read because the full article is finished (Asir, Dec 30: "If I read an uncut document but
-- not the cut one, the cut one should still be marked read"). Never the other way round: the cut leaves text out.
-- Finished on this reader, or on the other one (the plan). Answers for a plan entry, or for a cut's path: an
-- earlier edition kept on the reader is no longer in the plan.
local function fullFinishedLookup(plan)
    local articles = plan.articles or {}
    local in_plan, cut_of_path, known = {}, {}, {}
    for _, group in ipairs({ "all_sessions", "this_week" }) do
        for _, session in ipairs(plan[group] or {}) do
            for _, m in ipairs(session.matches or {}) do
                if m.eid and not m.class_cut_of and m.read_status == "finished" then in_plan[m.eid] = true end
            end
        end
    end
    local function base(rel) return type(rel) == "string" and rel:gsub("%-%-r%d+%.epub$", "") or nil end
    for _, art in pairs(articles) do
        if type(art) == "table" and art.class_cut_of and art.relpath then
            cut_of_path[base(art.relpath)] = art.class_cut_of
        end
    end
    return function(cut_of, rel)
        local eid = cut_of or cut_of_path[base(rel) or ""]
        if not eid then return false end
        if known[eid] == nil then
            local rel_full = type(articles[eid]) == "table" and articles[eid].relpath
            known[eid] = in_plan[eid] or (type(rel_full) == "string" and rel_full ~= ""
                and Store.inspectLocalBook(Store.booksDir() .. "/" .. rel_full).status == "finished") or false
        end
        return known[eid]
    end
end

local function buildLevelItems(drill)
    local plan = Store.loadPlan()
    local articles = plan.articles or {}
    local fullFinished = fullFinishedLookup(plan)

    -- Build a combined view of plan articles + any local EPUBs on disk
    local all_records_by_rel = {}
    local all_records = {}
    for eid, art in pairs(articles) do
        if type(art) == "table" and not Store.isRadRel(art.relpath) and (art.book_id or art.relpath) then
            local rec = makeBookRecord({
                eid = eid,
                title = art.title or eid,
                course = art.course,
                block = art.block,
                book_id = art.book_id,
                relpath = art.relpath,
                bytes = art.bytes,
                revision = art.revision,
                delivered = art.delivered,
                full_finished = art.class_cut_of and fullFinished(art.class_cut_of),
            })
            all_records[#all_records + 1] = rec
            if art.relpath then all_records_by_rel[art.relpath] = rec end
        end
    end
    for _i, full in ipairs(walkLocalAmbossEpubs()) do
        local rel = Store.relPath(full)
        if not rel:match("^AMBOSS/Review/") and not Store.isRadRel(rel) and not all_records_by_rel[rel] then
            local title = (full:match("([^/]+)%-%-r%d+%.epub$") or full:match("([^/]+)%.epub$") or full)
            local rec = makeBookRecord({ title = title, relpath = rel, full_finished = fullFinished(nil, rel) })
            all_records[#all_records + 1] = rec
            all_records_by_rel[rel] = rec
        end
    end
    if drill and drill.kind == "continue" then return continueReading(plan, all_records, true) end
    table.sort(all_records, function(a, b) return tostring(a.title) < tostring(b.title) end)

    local function sessionRecords(sess)
        local list = {}
        local fin = 0
        for _i, m in ipairs(sess.matches or {}) do
            local art = articles[m.eid] or {}
            local rel = m.relpath or art.relpath
            local bid = m.book_id or art.book_id
            if bid or (rel and lfs.attributes(Store.booksDir() .. "/" .. rel, "mode") == "file") then
                local rec = makeBookRecord({
                    eid = m.eid,
                    title = m.title or art.title or m.eid,
                    course = sess.course,
                    block = sess.block,
                    book_id = bid,
                    relpath = rel,
                    bytes = m.bytes or art.bytes,
                    delivered = (m.delivered ~= nil) and m.delivered or art.delivered,
                    read_status = m.read_status,
                    percent_read = m.percent_read,
                    full_finished = m.class_cut_of and fullFinished(m.class_cut_of),
                }, {
                    lecture_id = sess.lecture_id,
                    tentative = m.tentative,
                    exam_weight = m.exam_weight,
                })
                if rec.status == "finished" then fin = fin + 1 end
                list[#list + 1] = rec
            end
        end
        -- Exam-weight descending order inside each lecture
        table.sort(list, function(a, b)
            if (a.exam_weight or 0) ~= (b.exam_weight or 0) then
                return (a.exam_weight or 0) > (b.exam_weight or 0)
            end
            return tostring(a.title) < tostring(b.title)
        end)
        return list, fin
    end

    if not drill then
        local cont_n = #continueReading(plan, all_records, false)
        -- Count This week totals
        local tw_total, tw_fin = 0, 0
        local seen_tw = {}
        for _i, sess in ipairs(plan.this_week or {}) do
            local recs = sessionRecords(sess)
            for _j, r in ipairs(recs) do
                local k = r.book_id or r.filepath
                if not seen_tw[k] then
                    seen_tw[k] = true
                    tw_total = tw_total + 1
                    if r.status == "finished" then tw_fin = tw_fin + 1 end
                end
            end
        end
        -- Count Courses & Blocks
        local cb_total, cb_fin = #all_records, 0
        for _i, r in ipairs(all_records) do
            if r.status == "finished" then cb_fin = cb_fin + 1 end
        end
        -- Count Review books
        local rev_list = plan.review_books or {}
        local rev_fin = 0
        for _i, rb in ipairs(rev_list) do
            local r = makeBookRecord(rb)
            if r.status == "finished" then rev_fin = rev_fin + 1 end
        end

        local top_items = {
            {
                is_folder = true,
                title = _("This week (Read before lecture)"),
                book_count = tw_total,
                finished_count = tw_fin,
                drill = { kind = "this_week", label = _("This week") },
            },
            {
                is_folder = true,
                title = _("Continue reading"),
                book_count = cont_n,
                finished_count = 0,
                drill = { kind = "continue", label = _("Continue") },
            },
            {
                is_folder = true,
                title = _("Courses & blocks"),
                book_count = cb_total,
                finished_count = cb_fin,
                drill = { kind = "courses", label = _("Courses & blocks") },
            },
            {
                is_folder = true,
                title = _("Review books"),
                book_count = #rev_list,
                finished_count = rev_fin,
                drill = { kind = "review", label = _("Review") },
            },
            {
                is_folder = true,
                title = _("All AMBOSS articles"),
                book_count = cb_total,
                finished_count = cb_fin,
                drill = { kind = "all", label = _("All") },
            },
        }
        local missing_planned = Store.listMissingPlannedItems(nil)
        if #missing_planned > 0 then
            table.insert(top_items, 1, {
                filepath = BS.REMOTE_PREFIX .. "bulk/all",
                title = T(_("Download all missing (%1)"), #missing_planned),
                author = _("AMBOSS Bulk Download"),
                status = "new",
                percent_finished = 0,
                book_pct = 0,
                is_cloud = true,
                is_bulk_download = true,
                bulk_ids_map = nil,
                bulk_count = #missing_planned,
            })
        end
        return top_items
    end

    if drill.kind == "this_week" then
        local folders = {}
        for _i, sess in ipairs(plan.this_week or {}) do
            local recs, fin = sessionRecords(sess)
            local lbl = string.format("%s · %s", tostring(sess.date or ""):sub(6), tostring(sess.title or "Lecture"))
            if #recs == 0 and sess.gap_note then
                lbl = lbl .. " [thin AMBOSS coverage]"
            end
            folders[#folders + 1] = {
                is_folder = true,
                title = lbl,
                book_count = #recs,
                finished_count = fin,
                drill = {
                    kind = "lecture",
                    lecture_id = sess.lecture_id,
                    label = lbl,
                    gap_note = sess.gap_note,
                },
            }
        end
        return folders
    end

    if drill.kind == "lecture" then
        for _i, sk in ipairs({ "this_week", "all_sessions" }) do
            for _j, sess in ipairs(plan[sk] or {}) do
                if sess.lecture_id == drill.lecture_id then
                    local recs = sessionRecords(sess)
                    return withBulkTile(recs, "lecture/" .. tostring(drill.lecture_id), 2)
                end
            end
        end
        return {}
    end

    if drill.kind == "courses" then
        local groups = {}
        local order = {}
        for _i, r in ipairs(all_records) do
            local g = r.series_name or "AMBOSS"
            if not groups[g] then
                groups[g] = { total = 0, fin = 0 }
                order[#order + 1] = g
            end
            groups[g].total = groups[g].total + 1
            if r.status == "finished" then groups[g].fin = groups[g].fin + 1 end
        end
        table.sort(order)
        local out = {}
        for _i, g in ipairs(order) do
            out[#out + 1] = {
                is_folder = true,
                title = g:gsub("^AMBOSS · ", ""),
                book_count = groups[g].total,
                finished_count = groups[g].fin,
                drill = { kind = "course_group", group = g, label = g:gsub("^AMBOSS · ", "") },
            }
        end
        return out
    end

    if drill.kind == "course_group" then
        local group_label = tostring(drill.group or ""):gsub("^AMBOSS · ", "")
        local out = {}
        local flat_articles, flat_fin = {}, 0
        for _i, r in ipairs(all_records) do
            if (r.series_name or "AMBOSS") == drill.group then
                flat_articles[#flat_articles + 1] = r
                if r.status == "finished" then flat_fin = flat_fin + 1 end
            end
        end
        -- List every lecture (completed so far + upcoming) in chronological date order for this course/block
        local lec_folders = {}
        for _i, sess in ipairs(plan.all_sessions or {}) do
            local sb = (sess.course and sess.block) and ("AMBOSS · " .. sess.course .. " · " .. sess.block) or ""
            if sb == drill.group and type(sess.matches) == "table" and #sess.matches > 0 then
                local recs, fin = sessionRecords(sess)
                local lbl = string.format("%s · %s", tostring(sess.date or ""):sub(6), tostring(sess.title or "Lecture"))
                lec_folders[#lec_folders + 1] = {
                    is_folder = true,
                    title = lbl,
                    book_count = #recs,
                    finished_count = fin,
                    drill = {
                        kind = "lecture",
                        lecture_id = sess.lecture_id,
                        label = lbl,
                    },
                }
            end
        end
        if #lec_folders == 0 then
            return withBulkTile(flat_articles, "group/" .. tostring(drill.group), 2)
        end
        local group_bulk = makeBulkDownloadItem(
            flat_articles,
            "group/" .. tostring(drill.group),
            2,
            nil,
            false
        )
        if group_bulk then
            group_bulk.title = T(_("Download all %1 missing %2 articles"), group_bulk.bulk_count, group_label)
            out[#out + 1] = group_bulk
        end
        out[#out + 1] = {
            is_folder = true,
            title = T(_("All %1 articles"), group_label),
            book_count = #flat_articles,
            finished_count = flat_fin,
            drill = { kind = "course_group_all", group = drill.group, label = group_label },
        }
        for _i, lf in ipairs(lec_folders) do
            out[#out + 1] = lf
        end
        return out
    end

    if drill.kind == "course_group_all" then
        local out = {}
        for _i, r in ipairs(all_records) do
            if (r.series_name or "AMBOSS") == drill.group then
                out[#out + 1] = r
            end
        end
        return withBulkTile(out, "group_all/" .. tostring(drill.group), 2)
    end

    if drill.kind == "review" then
        local out = {}
        local seen_rel = {}
        for _i, rb in ipairs(plan.review_books or {}) do
            out[#out + 1] = makeBookRecord(rb)
            if rb.relpath then seen_rel[rb.relpath] = true end
        end
        for _i, full in ipairs(walkLocalAmbossEpubs()) do
            local rel = Store.relPath(full)
            if rel:match("^AMBOSS/Review/") and not seen_rel[rel] then
                local title = (full:match("([^/]+)%-%-r%d+%.epub$") or full:match("([^/]+)%.epub$") or full)
                out[#out + 1] = makeBookRecord({ title = title, relpath = rel, course = "Review", block = "Exam" })
            end
        end
        return withBulkTile(out, "review", 2)
    end

    return withBulkTile(all_records, "all", 2)
end
BS.levelItems = buildLevelItems -- for the tests

--- Summary string for the Bookshelf micro-module card ("3 of 5 read for Dec 14 · Gouty Arthritis").
function BS.nextDueSummary()
    local plan = Store.loadPlan()
    for _i, sess in ipairs(plan.this_week or {}) do
        local items = buildLevelItems({ kind = "lecture", lecture_id = sess.lecture_id })
        local real_items = {}
        for _j, r in ipairs(items) do
            -- Pending (not yet built by the server) articles cannot be read, so they do not count as unread.
            if not r.is_bulk_download and not r.pending then real_items[#real_items + 1] = r end
        end
        if #real_items > 0 then
            local fin = 0
            for _j, r in ipairs(real_items) do
                if r.status == "finished" then fin = fin + 1 end
            end
            if fin < #real_items then
                return {
                    read = fin,
                    total = #real_items,
                    lecture = string.format("%s · %s", tostring(sess.date or ""):sub(6), tostring(sess.title or "")),
                }
            end
        end
    end
    local tw
    for _i, it in ipairs(buildLevelItems(nil)) do
        if it.drill and it.drill.kind == "this_week" then
            tw = it
            break
        end
    end
    return {
        read = tw and tw.finished_count or 0,
        total = tw and tw.book_count or 0,
        lecture = _("All mapped lectures caught up"),
    }
end

function BS.notifyChanged(ui)
    local okf, errf = pcall(Store.followReplacedCuts)
    if not okf then logger.warn("AMBOSS: history of replaced cuts: " .. tostring(errf)) end
    local u = ui or BS.ui
    if u and u.bookshelf and u.bookshelf.sourceChanged then
        pcall(u.bookshelf.sourceChanged, u.bookshelf, BS.SOURCE_ID)
        pcall(u.bookshelf.sourceChanged, u.bookshelf, "rads")
        pcall(u.bookshelf.sourceChanged, u.bookshelf, "school")
    end
end

BS.Spec = {
    api = 1,
    label = function() return _("AMBOSS") end,
    available = function() return true end,
    remote_prefix = BS.REMOTE_PREFIX,
    spines = true,

    fetch = function(_source, drill, offset, limit)
        local items = buildLevelItems(drill)
        local out = {}
        local start_i = (tonumber(offset) or 0) + 1
        local end_i = math.min(#items, (tonumber(offset) or 0) + (tonumber(limit) or #items))
        for i = start_i, end_i do
            out[#out + 1] = items[i]
        end
        return out, #items
    end,

    open_folder = function(folder)
        return folder.drill
    end,

    empty = function(_source, drill)
        if drill and drill.kind == "continue" then
            return _("No articles in progress"), _("Start an article in Courses & blocks or All AMBOSS articles.")
        end
        if drill and drill.gap_note and drill.gap_note ~= "" then
            return _("No high-confidence AMBOSS article"), tostring(drill.gap_note)
        end
        return _("Nothing here yet"), _("Swipe down or run Tools > AMBOSS > Sync plan & highlights.")
    end,

    open = function(book, ctx)
        -- Always clear any stale md5_checksum on ReaderUI so a never-opened book gets its own partialMD5
        ReaderUI.md5_checksum = nil
        if book.is_bulk_download then
            if BS.bulkDownloadHandler then
                BS.bulkDownloadHandler(book.bulk_ids_map, book.title)
            end
            return true
        end
        if book.local_path and lfs.attributes(book.local_path, "mode") == "file" then
            return book.local_path
        end
        if book.pending then
            -- delivered == false in the plan: the server has not captured this article or built its ebook yet.
            UIManager:show(InfoMessage:new{
                text = T(_("%1 is not ready yet.\n\nAMBOSS ebooks are prepared on the server first; this planned article is still waiting there, so there is nothing to download until it is."), tostring(book.title)),
                timeout = 5,
            })
            return true
        end
        if not (book.book_id and book.relpath) then
            UIManager:show(InfoMessage:new{ text = _("This planned article has not been captured on the server yet.") })
            return true
        end
        local creds, cerr = Store.getCredentials(BS.ui)
        if not creds then
            UIManager:show(InfoMessage:new{ text = cerr })
            return true
        end
        local function doDownload()
            Trapper:wrap(function()
                local ok_m, MeterUI = pcall(require, "crossplay_meterui")
                local dest, derr
                if ok_m and MeterUI and MeterUI.run and os.getenv("AMBOSS_HEADLESS_DIRECT") ~= "1" then
                    local completed, _choice, res = MeterUI.run(function()
                        local p, e = Store.downloadBook(creds, book.book_id, book.relpath, book.bytes)
                        return { path = p, err = e }
                    end, { title = Store.isRadRel(book.relpath) and _("Radiology") or _("AMBOSS"), detail = book.title or book.relpath })
                    if not completed then Trapper:reset(); return end
                    dest, derr = res and res.path, res and res.err
                else
                    dest, derr = Store.downloadBook(creds, book.book_id, book.relpath, book.bytes)
                end
                if not dest then
                    UIManager:show(InfoMessage:new{ text = T(_("Download failed:\n%1"), tostring(derr)) })
                    return
                end
                BS.notifyChanged()
                local DocSettings = require("docsettings")
                local ds = DocSettings:open(dest)
                if ds and ds:readSetting("copt_nightmode_images") ~= 0 then
                    ds:saveSetting("copt_nightmode_images", 0)
                    ds:flush()
                end
                ReaderUI.md5_checksum = nil
                if ctx and type(ctx.open) == "function" then
                    ctx.open(dest)
                else
                    ReaderUI:showReader(dest)
                end
            end)
        end
        if os.getenv("AMBOSS_HEADLESS_DIRECT") == "1" then
            doDownload()
        else
            local ok_nw, NW = pcall(require, "crossplay_nativewifi")
            if ok_nw and type(NW) == "table" and type(NW.runManual) == "function" then
                NW.runManual(doDownload, "AMBOSS article download")
            else
                NetworkMgr:runWhenOnline(doDownload)
            end
        end
        return true
    end,

    info = function(book, ctx)
        if book.tentative and book.lecture_id and book.eid then
            UIManager:show(ConfirmBox:new{
                text = T(_("%1\n\nThis article is marked as a tentative match for this lecture. Drop it from this lecture's list?"),
                    tostring(book.title)),
                ok_text = _("Drop match"),
                ok_callback = function()
                    Store.queueAction("drop_match", { lecture_id = book.lecture_id, eid = book.eid })
                    BS.notifyChanged()
                end,
            })
            return
        end
        UIManager:show(InfoMessage:new{
            text = string.format("%s\nStatus: %s (%.0f%%)\nPath: %s",
                tostring(book.title),
                tostring(book.status),
                (tonumber(book.book_pct) or 0) * 100,
                tostring(book.relpath or book.filepath)),
        })
    end,

    refresh = function(_source, _drill, done)
        local creds = Store.getCredentials(BS.ui)
        if not creds or not NetworkMgr:isOnline() then
            if done then done() end
            return
        end
        Trapper:wrap(function()
            Trapper:dismissableRunInSubprocess(function()
                return Store.syncWithServer(creds)
            end, true)
            if done then done() end
            BS.notifyChanged()
            if BS.bulkDownloadHandler and #Store.listMissingPlannedItems(nil) > 0 then
                UIManager:nextTick(function()
                    BS.bulkDownloadHandler(nil, _("AMBOSS Bulk Download"))
                end)
            end
        end)
    end,
}

-- Radiology keeps existing file paths and sidecars but has its own source and
-- its own bulk-download scope. Never add the tab back after a user removes it.
local R_PREFIX = "rads-remote://"

-- The groups of the Rads tab (Asir, Dec 28: "Why aren't the rads articles in groups/series the way PhD/bmd articles
-- are"). PHD and BMD articles come in groups because the plan gives each a course and a block ("BMD", "Unit 1") and
-- the AMBOSS tab lists those as folders; a radiology lesson has the course Radiology and the block Primer or
-- Ultrasound and nothing finer (the lessons are built without series data), so the tab had two folders of 38 and
-- 46 lessons each. The groups are made here, from the number in the lesson's id (RADP07 is Primer lesson 7, RADU21
-- Ultrasound lesson 21), which is the book's own order: no lesson is built or sent again and no file, sidecar or
-- reading statistic changes. A lesson whose number is in no group (a new one) goes to "More lessons" at the end.
-- Edit the lists to move a lesson; the tests check that each lesson is in exactly one group.
local function numbers(from, to, extra)
    local t = {}
    for n = from, to do t[#t + 1] = n end
    for _i, n in ipairs(extra or {}) do t[#t + 1] = n end
    return t
end
BS.RADS_GROUPS = {
    Primer = {
        { id = "foundations", label = "Foundations and safety", nums = { 1, 10, 11, 12, 29 } },
        { id = "msk", label = "Musculoskeletal", nums = numbers(2, 5, numbers(30, 34)) },
        { id = "chest", label = "Chest", nums = { 6, 7, 8, 9, 13, 26 } },
        { id = "abdomen", label = "Abdomen and pelvis", nums = { 14, 15, 16, 17, 18, 27 } },
        { id = "neuro", label = "Neuro and spine", nums = { 19, 20, 21, 22, 28 } },
        { id = "trauma", label = "Trauma, vascular and IR", nums = { 23, 24, 25 } },
        { id = "special", label = "Special topics", nums = numbers(35, 38) },
    },
    Ultrasound = {
        { id = "physics", label = "Physics and technique", nums = numbers(1, 6) },
        { id = "abdomen", label = "Abdomen", nums = numbers(7, 18) },
        { id = "pelvis", label = "Pelvis and pregnancy", nums = numbers(19, 22) },
        { id = "neck", label = "Neck, breast and scrotum", nums = numbers(23, 28) },
        { id = "chest", label = "Chest, heart and FAST", nums = numbers(29, 33) },
        { id = "msk", label = "Musculoskeletal", nums = numbers(34, 42, { 44 }) },
        { id = "other", label = "Vascular, pediatric and procedures", nums = { 43, 45, 46 } },
    },
}
BS.RADS_MORE = { id = "more", label = "More lessons", nums = {} }

--- The group a lesson belongs to: { id, label, nums }, BS.RADS_MORE when its number is in none.
function BS.radsGroupFor(block, num)
    for _i, g in ipairs(BS.RADS_GROUPS[block] or {}) do
        for _j, n in ipairs(g.nums) do
            if n == num then return g end
        end
    end
    return BS.RADS_MORE
end

local function radioItems(drill)
    local sections = { Primer = {}, Ultrasound = {} }
    local grouped = { Primer = {}, Ultrasound = {} } -- block -> group id -> records
    local all, ongoing, known = {}, {}, {}
    local function add(a, eid)
        local rel = a.relpath
        if not Store.isRadRel(rel) then return end
        local block = rel:match("^AMBOSS/Radiology/([^/]+)/")
        if not sections[block] then return end
        local rec = makeBookRecord(a)
        rec.eid, rec.author, rec.authors, rec.series_name = eid, _("Radiology"), { _("Radiology") }, nil
        -- The group, as a course and block are for an AMBOSS article ("Rads · Primer · Chest", lesson 7).
        local num = tonumber(tostring(eid):match("^RAD[PU](%d+)$"))
        local g = BS.radsGroupFor(block, num)
        rec.series_name = string.format("%s · %s · %s", _("Rads"), block, _(g.label))
        rec.series_num = num and tostring(num) or nil
        rec.rads_group = g.id
        if not rec.local_path then rec.filepath = R_PREFIX .. "book/" .. tostring(rec.book_id) end
        if a.legacy_path and Store.isRadRel(a.legacy_path) and a.legacy_path ~= rel then
            local old = Store.booksDir() .. "/" .. a.legacy_path
            local info = Store.inspectLocalBook(old)
            if info.status == "reading" or info.status == "finished" or #(info.annotations or {}) > 0 then
                local prev = makeBookRecord({ title = a.title .. _(" (earlier edition)"), relpath = a.legacy_path })
                prev.author, prev.authors, prev.series_name = rec.author, rec.authors, nil
                if prev.local_path then ongoing[#ongoing+1] = prev end
            end
        end
        all[#all+1] = rec
        table.insert(sections[block], rec)
        grouped[block][g.id] = grouped[block][g.id] or {}
        table.insert(grouped[block][g.id], rec)
        if rec.status == "reading" then ongoing[#ongoing+1] = rec end
    end
    for eid, a in pairs(Store.loadPlan().articles or {}) do
        if Store.isRadRel(a.relpath) then
            known[eid] = true
            add(a, eid)
        end
    end
    for _, file in ipairs(walkLocalAmbossEpubs()) do
        local rel = Store.relPath(file)
        local id = rel:match("^AMBOSS/Radiology/[^/]+/%d+%-(RAD[PU]%d+)%-%-r%d+%.epub$")
        if id and not known[id] then add({ title = id, relpath = rel }, id); known[id] = true end
    end
    local function byTitle(a,b) return a.title < b.title end
    local key = drill and drill.kind
    if key == "resume" then table.sort(ongoing, byTitle); return ongoing end
    -- The download tile of a level: what is missing in the lessons it lists, under a scope of its own.
    local function scopedTile(list, scope)
        local tile = makeBulkDownloadItem(list, "rads", 1)
        if tile then
            tile.author, tile.filepath = _("Radiology"), R_PREFIX .. "bulk/" .. scope
            tile.title = T(_("Download %1 missing"), tile.bulk_count)
        end
        return tile
    end
    local function withTile(list, scope)
        table.sort(list, byTitle)
        local tile = scopedTile(list, scope)
        if tile then table.insert(list, 1, tile) end
        return list
    end
    local function folderRec(title, folder_drill, list)
        local finished = 0
        for _, r in ipairs(list) do if r.status == "finished" then finished = finished + 1 end end
        return { is_folder = true, title = title, book_count = #list, finished_count = finished, drill = folder_drill }
    end
    -- The lessons of one group, or of a whole block (the flat list the tab had before the groups).
    if key == "rads_group" then
        return withTile((grouped[drill.block] or {})[drill.group] or {}, tostring(drill.block) .. "/" .. tostring(drill.group))
    end
    if key == "rads_all" then
        return withTile(sections[drill.block] or {}, tostring(drill.block))
    end
    -- Primer or Ultrasound: the download tile, all of its lessons, then its groups (as a course holds its blocks).
    if sections[key] then
        local out = {}
        local tile = scopedTile(sections[key], tostring(key))
        if tile then out[#out + 1] = tile end
        out[#out + 1] = folderRec(T(_("All %1 lessons"), #sections[key]), { kind = "rads_all", block = key, label = _("All lessons") }, sections[key])
        local order = {}
        for _i, g in ipairs(BS.RADS_GROUPS[key] or {}) do order[#order + 1] = g end
        order[#order + 1] = BS.RADS_MORE
        for _i, g in ipairs(order) do
            local list = grouped[key][g.id]
            if list and #list > 0 then
                out[#out + 1] = folderRec(_(g.label), { kind = "rads_group", block = key, group = g.id, label = _(g.label) }, list)
            end
        end
        return out
    end
    local tile = scopedTile(all, "all")
    local folders = {}
    local function folder(title, id, list)
        folders[#folders + 1] = folderRec(title, { kind = id, label = title }, list)
    end
    folder(_("Primer"), "Primer", sections.Primer)
    folder(_("Ultrasound"), "Ultrasound", sections.Ultrasound)
    if #ongoing>0 then folder(_("Continue & earlier editions"), "resume", ongoing) end
    if tile then folders[#folders+1] = tile end
    return folders
end

BS.Rads = {
    api=1, label=function() return _("Rads") end, available=BS.Spec.available,
    remote_prefix=R_PREFIX, open_folder=BS.Spec.open_folder, open=BS.Spec.open, info=BS.Spec.info,
    empty=function() return _("No radiology lessons here yet"), _("Sync & update to get the catalog.") end,
    fetch=function(_, drill, offset, limit)
        local items, result = radioItems(drill), {}
        local start = tonumber(offset) or 0
        for i=start+1, math.min(#items,start+(tonumber(limit) or #items)) do result[#result+1]=items[i] end
        return result, #items
    end,
    refresh=function(_, drill, done)
        local creds = Store.getCredentials(BS.ui)
        if not creds or not NetworkMgr:isOnline() then if done then done() end; return end
        Trapper:wrap(function()
            Trapper:dismissableRunInSubprocess(function() return Store.syncWithServer(creds) end, true)
            if done then done() end
            BS.notifyChanged()
        end)
    end,
}

local function addRadsTab(bs)
    local ok = bs:registerSource("rads", BS.Rads)
    if not ok or G_reader_settings:isTrue("crossplay_rads_tab_1") then return end
    local model = require("lib/bookshelf_tab_model")
    local tabs = model.load()
    local index, exists = #tabs+1, false
    for i, tab in ipairs(tabs) do
        local kind = tab.source and tab.source.kind
        if tab.id == "rads" or kind == "rads" then exists = true end
        if kind == BS.SOURCE_ID then index = i+1 end
    end
    if not exists then
        local view = require("lib/bookshelf_view_mode")
        table.insert(tabs, index, { id="rads", label=_("Rads"), source={kind="rads"}, filter={},
            enabled=true, [view.CHIP_KEY]=view.AUTO })
        model.save(tabs)
    end
    G_reader_settings:saveSetting("crossplay_rads_tab_1", true)
    G_reader_settings:flush()
end

-- A class cut's minutes describe the edition, not how much the reader has read.
-- Bookshelf drops its optional progress line on short rows, so reserve a separate
-- column. Only article rows get one; never change the page layout shared by rows.
local function installArticleStatus()
    local LR, confirm = hookModule("amboss.list_status", "lib/bookshelf_list_row", { "new" })
    if not LR then return end
    confirm()
    if LR.amboss_status then return end
    local Screen = require("device").screen
    local Font = require("ui/font")
    local Text = require("ui/widget/textwidget")
    local Center = require("ui/widget/container/centercontainer")
    local Frame = require("ui/widget/container/framecontainer")
    local Geom = require("ui/geometry")
    local function copy(src)
        local dst = {}
        for k, v in pairs(src) do dst[k] = v end
        return dst
    end
    local function statusOf(item)
        if item.source_kind == "amboss" or item.source_kind == "rads" then
            return item.raw_status or item.status, item.book_pct
        end
        local fp = type(item.filepath) == "string" and item.filepath or ""
        if not item.source_kind and fp:find("/AMBOSS/", 1, true)
                and lfs.attributes(fp, "mode") == "file" then
            -- A single-row refresh replaces source fields with Bookshelf's generic
            -- record. Read its own sidecar just as makeBookRecord does.
            local info = Store.inspectLocalBook(fp)
            return info.raw_status, info.percent
        end
    end
    local function label(item)
        local status, pct = statusOf(item)
        pct = tonumber(pct) or 0
        if item.status == "finished" or status == "complete" or status == "completed" or status == "finished" then return _("Finished"), "done" end
        if item.status == "abandoned" or status == "abandoned" or status == "on_hold" then return _("On hold"), "hold" end
        if item.status == "reading" or status == "reading" or pct > 0.01 then
            return string.format(_("Reading %d%%"), math.min(99, math.max(0, math.floor(100 * pct + 0.5)))), "reading"
        end
        return _("Unread"), "unread"
    end
    local original = LR.new
    LR.new = function(opts, ...)
        local item, layout = opts and opts.item, opts and opts.layout
        if not (item and layout and layout.text_w and item.filepath) or item.is_folder or item.is_bulk_download then
            return original(opts, ...)
        end
        -- Only the two article collections. Bookshelf refreshes just one row on
        -- Home; its generic record drops source_kind, so recognize that article
        -- by its path as well, for AMBOSS and Rads lessons alike.
        local source_kind = item.source_kind
        if source_kind ~= "amboss" and source_kind ~= "rads" and not (not source_kind
                and item.filepath:find("/AMBOSS/", 1, true)
                and lfs.attributes(item.filepath, "mode") == "file") then
            return original(opts, ...)
        end
        local text, kind = label(item)
        -- The author line is short and has free space at its right edge. Put
        -- the status there, so long titles keep the full width they had before.
        local source_lines = layout.lines or opts.lines
        local second = type(source_lines) == "table" and source_lines[2]
        local second_template = type(second) == "table" and second.template
        if type(second_template) == "string" and second_template ~= ""
                and not second_template:find("%spacer", 1, true) and not second_template:find("%bar", 1, true) then
            local o = copy(opts)
            o.layout = copy(layout)
            local lines = copy(source_lines)
            lines[2] = copy(second)
            lines[2].template = second_template .. " %spacer [b]" .. text .. "[/b]"
            o.layout.lines, o.lines = lines, lines
            return original(o, ...)
        end
        local max_width = math.min(Screen:scaleBySize(94), math.floor(layout.text_w * 0.40))
        local height = math.min(Screen:scaleBySize(21), layout.content_h)
        local border = kind == "done" and math.max(1, Screen:scaleBySize(1)) or 0
        local active = kind == "reading"
        local ink, paper = LR.ROW_FG, LR.ROW_BG
        if active then ink, paper = paper, ink end
        local word
        for size = 13, 8, -1 do
            word = Text:new{ text = text, face = Font:getFace("cfont", size), bold = kind ~= "unread",
                padding = 0, fgcolor = ink }
            local d = word:getSize()
            if d.w <= max_width - 2 * border - Screen:scaleBySize(8) and d.h <= height - 2 * border then break end
            word:free(); word = nil
        end
        if not word then return original(opts, ...) end
        -- Take only the room the words need: long class titles stay whole on the Verta.
        local width = math.min(max_width, word:getSize().w + 2 * border + Screen:scaleBySize(10))
        local o = copy(opts)
        o.layout = copy(layout)
        o.layout.text_w = layout.text_w - width
        local row = original(o, ...)
        local group = row[1] and row[1][1] and row[1][1][1]
        if not group then word:free(); return row end
        group[#group + 1] = Frame:new{
            margin = 0, padding = 0, bordersize = border, color = ink, background = paper,
            radius = Screen:scaleBySize(4),
            Center:new{ dimen = Geom:new{ w = width - 2 * border, h = height - 2 * border }, word },
        }
        return row
    end
    LR.amboss_status = true
end

--- The series a Rads lesson's file belongs to: "Rads Primer" or "Rads Ultrasound", and the lesson's number.
function BS.radsSeries(filepath)
    if type(filepath) ~= "string" then return nil end
    local block, num = filepath:match("/AMBOSS/Radiology/([^/]+)/(%d*)[^/]*%.epub$")
    if not block then return nil end
    return "Rads " .. block, tonumber(num)
end

-- Bookshelf stacks books by the series in their files. AMBOSS articles carry one ("AMBOSS - PHD - Unit 1"), the Rads
-- lessons none, so Recent showed every lesson by itself (Asir, Dec 30). The files stay as they are (a new file would
-- be a new book to his reading places): the series is given where Bookshelf reads a book's details, for both kinds of
-- record it makes. A series the file has, or one set in KOReader's book details, still comes first.
local function installRadsSeries()
    local Repo, confirm = hookModule("amboss.rads_series", "lib/bookshelf_book_repository", { "_withComicInfo" })
    if not Repo then return end
    if Repo.amboss_rads_series then return confirm() end
    local original = Repo._withComicInfo
    Repo._withComicInfo = function(fp, info, ...)
        local out = original(fp, info, ...)
        local series, num = BS.radsSeries(fp)
        if not series or (type(out) == "table" and out.series and out.series ~= "") then return out end
        local with = {}
        for k, v in pairs(out or {}) do with[k] = v end
        with.series, with.series_index = series, num
        return with
    end
    Repo.amboss_rads_series = true
    -- What the shelf read before this was in place.
    if Repo.invalidateLightMeta then pcall(Repo.invalidateLightMeta) end
    if Repo.invalidateBookCache then pcall(Repo.invalidateBookCache) end
    confirm()
end

function BS.register(ui)
    BS.ui = ui or BS.ui
    local bs = ui and ui.bookshelf
    local okh, Hooks = pcall(require, "crossplay_hooks")
    local function report(state, detail)
        if okh and type(Hooks) == "table" then Hooks.note("amboss.source_api", state, detail) end
    end
    if not (bs and bs.registerSource and (bs.SOURCE_API or 0) >= 1) then
        if not bs then
            -- No Bookshelf object yet: not installed, or it starts after this (the caller tries again next tick).
            local inUse = okh and type(Hooks) == "table" and Hooks.inUse("bookshelf")
            report(inUse and "waiting" or "n/a", inUse and "Bookshelf has not started yet" or "Bookshelf is not loaded")
        elseif not bs.registerSource then
            report("skipped", "bookshelf.registerSource missing")
        else
            report("skipped", "bookshelf.SOURCE_API is " .. tostring(bs.SOURCE_API) .. ", needs 1 or more")
        end
        return false
    end
    local ok, why = bs:registerSource(BS.SOURCE_ID, BS.Spec)
    if not ok then
        logger.warn("AMBOSS: Bookshelf registerSource refused:", why)
        report("skipped", "bookshelf.registerSource refused: " .. tostring(why):sub(1, 80))
        return false
    end
    report("ok")
    installArticleStatus()
    local series_ok, series_err = pcall(installRadsSeries)
    if not series_ok then logger.warn("Radiology series:", series_err) end
    BS.applyOneTimeSetup()
    BS.applyViewDefault()
    BS.applyRowsDefault()
    local added, err = pcall(addRadsTab, bs)
    if not added then logger.warn("Radiology tab setup:", err) end
    local rows_ok, rows_err = pcall(BS.applyRadsRowsDefault)
    if not rows_ok then logger.warn("Radiology tab view:", rows_err) end
    -- After those: one School shelf takes the place of both (school_shelf.lua).
    local school_ok, school_err = pcall(function() require("school_shelf").install(BS, bs) end)
    if not school_ok then logger.warn("AMBOSS: School shelf:", school_err) end
    return true
end

return BS