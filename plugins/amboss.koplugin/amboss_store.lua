--[[--
Storage, network sync, read-only sidecar inspection, one-time reader defaults,
and StarDict archive installer for the CrossPlay AMBOSS plugin.

Hard rules enforced here:
  * Never write to or delete KOReader .sdr sidecar directories (read-only inspection only).
  * Credentials come solely from KOReader's Progress sync (kosync.lua).
  * Never log article prose, highlight text, or query strings to crash.log.
]]

local Archiver = require("ffi/archiver")
local DataStorage = require("datastorage")
local Device = require("device")
local DocSettings = require("docsettings")
local LuaSettings = require("luasettings")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local rapidjson = require("rapidjson")
local util = require("util")

local Store = {}

function Store.stateDir()
    local d = DataStorage:getDataDir() .. "/amboss"
    if lfs.attributes(d, "mode") ~= "directory" then
        util.makePath(d)
    end
    return d
end

function Store.booksDir()
    local cp = G_reader_settings:readSetting("crossplay")
    if type(cp) == "table" and type(cp.books_dir) == "string" and cp.books_dir ~= "" then
        return cp.books_dir:gsub("/+$", "")
    end
    local ko_home = os.getenv("KO_HOME")
    if type(ko_home) == "string" and ko_home ~= "" then
        local g_home = G_reader_settings:readSetting("home_dir")
        if type(g_home) == "string" and g_home ~= "" then
            g_home = g_home:gsub("/+$", "")
            return g_home:lower():match("/books$") and g_home or (g_home .. "/Books")
        end
        return ko_home:gsub("/+$", "") .. "/books"
    end
    local home = (Device.home_dir or G_reader_settings:readSetting("home_dir") or DataStorage:getDataDir()):gsub("/+$", "")
    if home:lower():match("/books$") then
        return home
    end
    return home .. "/Books"
end

function Store.ambossDir()
    return Store.booksDir() .. "/AMBOSS"
end

function Store.isRadRel(rel)
    return type(rel) == "string" and rel:match("^AMBOSS/Radiology/") ~= nil
end

function Store.isAmbossPath(filepath)
    if type(filepath) ~= "string" or filepath == "" then return false end
    local base = Store.ambossDir()
    if filepath:sub(1, #base + 1) == (base .. "/") then return true end
    local real_f = ffiUtil.realpath(filepath)
    local real_b = ffiUtil.realpath(base)
    if real_f and real_b and real_f:sub(1, #real_b + 1) == (real_b .. "/") then
        return true
    end
    return false
end

function Store.settings()
    local s = G_reader_settings:readSetting("amboss_plugin")
    if type(s) ~= "table" then s = {} end
    if s.show_as_current_book == nil then
        -- Default: yes, keep last-read AMBOSS article as Bookshelf's hero Current Book for 1-tap resume,
        -- while folder-exclude filters still keep AMBOSS out of Home, Recent, Series, and Genres tabs.
        s.show_as_current_book = true
    end
    return s
end

function Store.saveSettings(s)
    G_reader_settings:saveSetting("amboss_plugin", s)
    G_reader_settings:flush()
end

function Store.getCredentials(ui)
    local s
    if ui and ui.kosync and ui.kosync.settings then
        s = ui.kosync.settings
    else
        s = LuaSettings:open(DataStorage:getSettingsDir() .. "/kosync.lua"):readSetting("settings") or {}
    end
    if not (s.custom_server and s.username and s.userkey) then
        return nil, "Sign in to your CrossPlay sync server first (Tools > Progress sync)."
    end
    return {
        server = s.custom_server:gsub("/+$", ""),
        username = s.username,
        userkey = s.userkey,
    }
end

function Store.authHeaders(creds)
    return {
        ["x-auth-user"] = creds.username,
        ["x-auth-key"] = creds.userkey,
    }
end

local function readJSON(path, fallback)
    local fh = io.open(path, "rb")
    if not fh then return fallback end
    local raw = fh:read("*a")
    fh:close()
    if not raw or raw == "" then return fallback end
    local ok, decoded = pcall(rapidjson.decode, raw)
    if not ok or type(decoded) ~= "table" then return fallback end
    return decoded
end

local function writeJSON(path, tbl)
    local ok, encoded = pcall(rapidjson.encode, tbl)
    if not ok or type(encoded) ~= "string" then
        logger.warn("AMBOSS: writeJSON encode failed for " .. tostring(path) .. ": " .. tostring(encoded))
        return false
    end
    local tmp = path .. ".tmp"
    local fh = io.open(tmp, "wb")
    if not fh then return false end
    fh:write(encoded)
    fh:close()
    os.remove(path)
    return os.rename(tmp, path) ~= nil
end

function Store.loadPlan()
    return readJSON(Store.stateDir() .. "/plan_cache.json", {
        v = 1,
        this_week = {},
        all_sessions = {},
        articles = {},
        review_books = {},
        pending_anki_proposals = {},
    })
end

-- Personal thumbnails stay in the plugin cache, never in the EPUB or its sidecar.
local function coverFile(dir, id)
    if type(id) ~= "string" or #id > 90 or not id:match("^[%w_-]+$") then return end
    -- The reader's FAT filesystem folds case, but article IDs are case-sensitive.
    return dir .. "/" .. id:gsub(".", function(c) return string.format("%02x",string.byte(c)) end) .. ".png"
end

function Store.studyCover(id)
    local path = coverFile(Store.stateDir() .. "/covers-v1", id)
    if path and lfs.attributes(path, "mode") == "file" then return path end
end

local function saveCovers(covers)
    local dir = Store.stateDir() .. "/covers-v1"
    util.makePath(dir)
    local mime = require("mime")
    for id, data in pairs(covers) do
        local path = coverFile(dir, id)
        if path and not lfs.attributes(path) and type(data) == "string" and #data < 32768 then
            local png = mime.unb64(data)
            if png and png:sub(1,8) == "\137PNG\r\n\26\n" then
                local f = io.open(path .. ".part", "wb")
                if f then
                    local ok = f:write(png)
                    if f:close() and ok then os.rename(path .. ".part", path) end
                end
            end
        end
    end
end

function Store.studyData()
    return readJSON(Store.stateDir() .. "/study.json", {})
end

function Store.savePlan(plan)
    if type(plan) == "table" then
        if type(plan.study) == "table" then
            if type(plan.study.covers) == "table" then
                local ok = pcall(saveCovers, plan.study.covers)
                if not ok then logger.warn("Study covers could not be cached") end
                plan.study.covers = nil
            end
            writeJSON(Store.stateDir() .. "/study.json", plan.study)
            plan.study = nil
        end
        writeJSON(Store.stateDir() .. "/plan_cache.json", plan)
    end
end

function Store.loadReturnQueue()
    return readJSON(Store.stateDir() .. "/return_queue.json", { books = {}, anki_clips = {} })
end

function Store.saveReturnQueue(q)
    return writeJSON(Store.stateDir() .. "/return_queue.json", q)
end

function Store.loadActionQueue()
    return readJSON(Store.stateDir() .. "/action_queue.json", { actions = {} })
end

function Store.saveActionQueue(q)
    return writeJSON(Store.stateDir() .. "/action_queue.json", q)
end

--- Apply one-time companion style tweaks, popup footnote setting, and directory_defaults for AMBOSS/.
function Store.applyOneTimeDefaults()
    local already_v1 = G_reader_settings:readSetting("amboss_defaults_v1")
    if not already_v1 then
        if G_reader_settings:readSetting("footnote_link_in_popup") == nil then
            G_reader_settings:saveSetting("footnote_link_in_popup", true)
        end
    end

    -- Idempotently ensure all companion style tweaks exist in <DataStorage>/styletweaks/AMBOSS/
    -- (Note: CREngine ignores CSS `visibility: hidden`; `color: transparent !important` + child overrides
    -- blanks Key Exam Info phrases in both light and dark mode while preserving exact inline box width.)
    local cloze_top_css = table.concat({
        ".kei-1 {",
        "    color: transparent !important;",
        "    background-color: #e8e8e8 !important;",
        "    border: 1px solid #333333 !important;",
        "    border-radius: 2px;",
        "    text-decoration: none !important;",
        "}",
        ".kei-1 * {",
        "    color: transparent !important;",
        "    background-color: transparent !important;",
        "    border-color: transparent !important;",
        "    text-decoration: none !important;",
        "}",
    }, "\n") .. "\n"

    local cloze_all_css = table.concat({
        ".kei-1, .kei-2, .kei-3 {",
        "    color: transparent !important;",
        "    background-color: #e8e8e8 !important;",
        "    border: 1px solid #333333 !important;",
        "    border-radius: 2px;",
        "    text-decoration: none !important;",
        "}",
        ".kei-1 *, .kei-2 *, .kei-3 * {",
        "    color: transparent !important;",
        "    background-color: transparent !important;",
        "    border-color: transparent !important;",
        "    text-decoration: none !important;",
        "}",
    }, "\n") .. "\n"

    local st_root = DataStorage:getDataDir() .. "/styletweaks"
    local st_dir = st_root .. "/AMBOSS"
    util.makePath(st_dir)
    local tweaks = {
        ["High_yield_only.css"] = {
            title = "AMBOSS: High-yield only",
            css = ".ly { display: none !important; }\n",
        },
        ["Clean_self_test.css"] = {
            title = "AMBOSS: Clean self-test",
            css = table.concat({
                ".kei-1 { font-weight: inherit !important; }",
                ".kei-2 { text-decoration: none !important; }",
                ".kei-3, .user-hl { background-color: transparent !important; border-bottom: none !important; }",
                ".missed-q { border-bottom: none !important; }",
                ".summary-first { display: none !important; }",
            }, "\n") .. "\n",
        },
        ["Hide_clinician_sections.css"] = {
            title = "AMBOSS: Hide clinician sections",
            css = ".clinician, .clinician-sec { display: none !important; }\n",
        },
        ["Cloze_top_level.css"] = {
            title = "AMBOSS: Cloze view (top level)",
            css = cloze_top_css,
        },
        ["Cloze_all_levels.css"] = {
            title = "AMBOSS: Cloze view (all levels)",
            css = cloze_all_css,
        },
        ["Hide_recall_stops.css"] = {
            title = "AMBOSS: Hide recall stops",
            css = ".recall-stop { display: none !important; }\n",
        },
    }
    local disp = G_reader_settings:readSetting("style_tweaks_in_dispatcher")
    if type(disp) ~= "table" then disp = {} end
    local changed = false
    for fname, info in pairs(tweaks) do
        local p = st_dir .. "/" .. fname
        if lfs.attributes(p, "mode") ~= "file" then
            local fh = io.open(p, "wb")
            if fh then fh:write(info.css); fh:close(); changed = true end
        end
        if disp[fname] == nil then
            disp[fname] = info.title
            changed = true
        end
    end
    if changed or not already_v1 then
        G_reader_settings:saveSetting("style_tweaks_in_dispatcher", disp)
    end

    -- Room for two-digit numbers in the Contents list of an AMBOSS book (Asir, Dec 23 and Dec 27: "10." and "11."
    -- lose their first digit at the left edge of the Verta). The book's own stylesheet gives every list 1.25em on
    -- the left, and crengine draws the number outside the list, in that room; "10." does not fit, and with a small
    -- page margin its first digit falls off the screen. A style tweak, so no book is rebuilt or sent again: its
    -- selector is the Contents heading of the AMBOSS builds (h2#visible-contents) and the list right after it, so a
    -- book from anywhere else is not touched even though the tweak is on for all books. Ours: written again when it
    -- differs. Switched on once; if it is switched off in the menu later, it stays off.
    local ok_ln, err_ln = pcall(function()
        local LIST_FIX = "List_numbers_room.css"
        local list_css = table.concat({
            "/* AMBOSS: room for two-digit numbers in the Contents list (the book's own 1.25em fits one digit). */",
            "h2#visible-contents + ol { margin-left: 2.2em !important; }",
        }, "\n") .. "\n"
        local lp = st_dir .. "/" .. LIST_FIX
        local cur = io.open(lp, "rb")
        local have = cur and cur:read("*a")
        if cur then cur:close() end
        if have ~= list_css then
            local fh = assert(io.open(lp, "wb"))
            fh:write(list_css)
            fh:close()
            changed = true
        end
        if not G_reader_settings:readSetting("amboss_defaults_v3") then
            local gt = G_reader_settings:readSetting("style_tweaks")
            if type(gt) ~= "table" then
                -- KOReader's own defaults stand in until a book has been closed once and saved its table.
                local okc, CssTweaks = pcall(require, "ui/data/css_tweaks")
                gt = util.tableDeepCopy(okc and type(CssTweaks) == "table" and CssTweaks.DEFAULT_GLOBAL_STYLE_TWEAKS or {})
            end
            if gt[LIST_FIX] == nil then gt[LIST_FIX] = true end
            G_reader_settings:saveSetting("style_tweaks", gt)
            G_reader_settings:saveSetting("amboss_defaults_v3", true)
            changed = true
        end
    end)
    if not ok_ln then
        require("logger").warn("AMBOSS: the Contents list tweak could not be set up:", tostring(err_ln))
    end

    if already_v1 and G_reader_settings:readSetting("amboss_defaults_v2") then
        if changed then G_reader_settings:flush() end
        return changed
    end

    -- Preset directory_defaults.lua for <books_dir>/AMBOSS:
    --   * copt_nightmode_images = 0 (CREngine key in creoptions.lua/readerconfig.lua) + kopt_nightmode_document = 0
    --     + nightmode_images = false so white-flattened medical diagrams and radiographs NEVER invert in Night Mode.
    --   * embedded CSS/fonts on, nonlinear flows hidden, partial_rerendering off, Kinda custom layout preserved.
    local amboss_dir = Store.ambossDir()
    util.makePath(amboss_dir)
    local dd_path = DataStorage:getSettingsDir() .. "/directory_defaults.lua"
    local dd = LuaSettings:open(dd_path)
    local cur_dd = dd:readSetting(amboss_dir)
    if type(cur_dd) ~= "table" then cur_dd = {} end
    if cur_dd.copt_embedded_css == nil then cur_dd.copt_embedded_css = 1 end
    if cur_dd.copt_embedded_fonts == nil then cur_dd.copt_embedded_fonts = 1 end
    if cur_dd.copt_nightmode_images == nil then cur_dd.copt_nightmode_images = 0 end
    if cur_dd.kopt_nightmode_document == nil then cur_dd.kopt_nightmode_document = 0 end
    if cur_dd.nightmode_images == nil then cur_dd.nightmode_images = false end
    if cur_dd.hide_nonlinear_flows == nil then cur_dd.hide_nonlinear_flows = true end
    if cur_dd.partial_rerendering == nil then cur_dd.partial_rerendering = false end
    if cur_dd.kinda_custom_layout == nil then cur_dd.kinda_custom_layout = true end
    dd:saveSetting(amboss_dir, cur_dd)
    dd:flush()

    G_reader_settings:saveSetting("amboss_defaults_v1", true)
    G_reader_settings:saveSetting("amboss_defaults_v2", true)
    G_reader_settings:flush()
    return true
end

--- Read-only sidecar inspection (NEVER calls saveSetting or flush on DocSettings).
function Store.inspectLocalBook(filepath)
    if type(filepath) ~= "string" or lfs.attributes(filepath, "mode") ~= "file" then
        return { exists = false, status = "unread", percent = 0 }
    end
    if not DocSettings:hasSidecarFile(filepath) then
        return { exists = true, status = "unread", percent = 0, annotations = {} }
    end
    local ok, ds = pcall(DocSettings.open, DocSettings, filepath)
    if not ok or not ds then
        return { exists = true, status = "unread", percent = 0, annotations = {} }
    end
    local summary = ds:readSetting("summary") or {}
    local pct = tonumber(ds:readSetting("percent_finished")) or 0
    local raw_st = tostring(summary.status or ""):lower()
    local status = "unread"
    -- A synced Rads completion can activate cards. Never infer it from position.
    if raw_st == "complete" or raw_st == "completed" or raw_st == "finished"
            or (pct >= 0.98 and not Store.isRadRel(Store.relPath(filepath))) then
        status = "finished"
    elseif raw_st == "reading" or pct > 0.01 then
        status = "reading"
    end
    local props = ds:readSetting("doc_props") or {}
    local book_id = nil
    local ident = tostring(props.identifiers or "")
    for tok in ident:gmatch("[^\r\n%s,;]+") do
        if tok:match("^amboss%-") then book_id = tok; break end
    end
    local anns = ds:readSetting("annotations")
    local clean_anns = {}
    if type(anns) == "table" then
        for _i, a in ipairs(anns) do
            if type(a) == "table" and (a.text or a.note) then
                clean_anns[#clean_anns + 1] = {
                    text = a.text,
                    note = a.note,
                    drawer = a.drawer,
                    color = a.color,
                    chapter = a.chapter,
                    pageno = a.pageno or a.page,
                    pos0 = a.pos0,
                    pos1 = a.pos1,
                    datetime = a.datetime,
                }
            end
        end
    end
    return {
        exists = true,
        book_id = book_id,
        status = status,
        raw_status = summary.status or status,
        percent = pct,
        annotations = clean_anns,
        md5 = ds:readSetting("partial_md5_checksum"),
    }
end

--- Resolve book_id for a local path using sidecar dc:identifier or cached plan.
function Store.resolveBookId(filepath, info)
    if info and info.book_id then return info.book_id end
    local plan = Store.loadPlan()
    local bdir = Store.booksDir() .. "/"
    local rel = filepath
    if filepath:sub(1, #bdir) == bdir then
        rel = filepath:sub(#bdir + 1)
    end
    for _eid, art in pairs(plan.articles or {}) do
        if type(art) == "table" and art.relpath == rel and art.book_id then
            return art.book_id
        elseif type(art) == "table" and art.legacy_path and art.legacy_path == rel then
            return art.legacy_id
        end
    end
    for _i, rb in ipairs(plan.review_books or {}) do
        if type(rb) == "table" and rb.relpath == rel and rb.book_id then
            return rb.book_id
        end
    end
    return nil
end

function Store.relPath(filepath)
    local bdir = Store.booksDir() .. "/"
    if type(filepath) == "string" and filepath:sub(1, #bdir) == bdir then
        return filepath:sub(#bdir + 1)
    end
    return filepath
end

--- Queue a closed AMBOSS book's status, progress, and annotations for upload on next library Wi-Fi.
function Store.queueClosedBook(filepath)
    if not Store.isAmbossPath(filepath) then return false end
    local info = Store.inspectLocalBook(filepath)
    if not info.exists then return false end
    local book_id = Store.resolveBookId(filepath, info)
    local rel = Store.relPath(filepath)
    local q = Store.loadReturnQueue()
    q.books = q.books or {}
    local key = book_id or rel
    -- Attach any pending Send-to-Anki clips for this book
    local clips = {}
    local remaining_clips = {}
    for _i, c in ipairs(q.anki_clips or {}) do
        if (book_id and c.book_id == book_id) or c.path == rel then
            clips[#clips + 1] = c
        else
            remaining_clips[#remaining_clips + 1] = c
        end
    end
    local existing = q.books[key]
    if type(existing) == "table" and type(existing.send_to_anki) == "table" then
        for _i, old_c in ipairs(existing.send_to_anki) do
            table.insert(clips, 1, old_c)
        end
    end
    -- Attach any pending committed self-check / figure answers for this book
    local commits = {}
    local remaining_commits = {}
    for _i, ca in ipairs(q.committed_answers or {}) do
        if (book_id and ca.book_id == book_id) or ca.path == rel then
            commits[#commits + 1] = ca
        else
            remaining_commits[#remaining_commits + 1] = ca
        end
    end
    if type(existing) == "table" and type(existing.committed_answers) == "table" then
        for _i, old_ca in ipairs(existing.committed_answers) do
            table.insert(commits, 1, old_ca)
        end
    end
    q.books[key] = {
        book_id = book_id or "",
        path = rel,
        status = info.status,
        percent_read = info.percent,
        annotations = info.annotations or {},
        send_to_anki = clips,
        committed_answers = commits,
        queued_at = os.time(),
    }
    q.anki_clips = remaining_clips
    q.committed_answers = remaining_commits
    Store.saveReturnQueue(q)
    return true
end

--- Queue a committed answer before reveal (works 100% offline and tracks local completion).
function Store.queueCommittedAnswer(filepath, ans)
    local info = Store.inspectLocalBook(filepath)
    local book_id = Store.resolveBookId(filepath, info) or ""
    local rel = Store.relPath(filepath)
    local q = Store.loadReturnQueue()
    local commits = {}
    for _i, old in ipairs(q.committed_answers or {}) do
        commits[#commits + 1] = old
    end
    local entry = {
        book_id = tostring(book_id),
        path = tostring(rel or ""),
        question_id = tostring(ans.question_id or ""),
        choice = tostring(ans.choice or ""),
        confidence = tostring(ans.confidence or "sure"),
        mechanism = tostring(ans.mechanism or "M1_1tap_anchor"),
        created_at = os.time(),
    }
    commits[#commits + 1] = entry
    q.committed_answers = commits
    local ok = Store.saveReturnQueue(q)

    -- Also persist local per-book committed question map for finished-count gating
    local cmap = readJSON(Store.stateDir() .. "/committed.json", {})
    local bkey = (book_id ~= "" and book_id) or tostring(rel or "")
    if bkey ~= "" and entry.question_id ~= "" then
        cmap[bkey] = cmap[bkey] or {}
        cmap[bkey][entry.question_id] = {
            choice = entry.choice,
            confidence = entry.confidence,
            created_at = entry.created_at,
        }
        writeJSON(Store.stateDir() .. "/committed.json", cmap)
    end
    return ok
end

--- Queue an immediate "Send to Anki" selection while reading (works 100% offline).
function Store.queueSendToAnki(filepath, clip)
    local info = Store.inspectLocalBook(filepath)
    local book_id = Store.resolveBookId(filepath, info) or ""
    local rel = Store.relPath(filepath)
    local q = Store.loadReturnQueue()
    local clips = {}
    for _i, old in ipairs(q.anki_clips or {}) do
        clips[#clips + 1] = old
    end
    clips[#clips + 1] = {
        book_id = tostring(book_id),
        path = tostring(rel or ""),
        text = tostring(clip.text or ""),
        note = tostring(clip.note or ""),
        chapter = tostring(clip.chapter or ""),
        pos0 = tostring(clip.pos0 or ""),
        pos1 = tostring(clip.pos1 or ""),
        page = tonumber(clip.page) or 0,
        created_at = os.time(),
    }
    q.anki_clips = clips
    return Store.saveReturnQueue(q)
end

function Store.queueAction(action, payload)
    local q = Store.loadActionQueue()
    local acts = {}
    for _i, old in ipairs(q.actions or {}) do
        acts[#acts + 1] = old
    end
    local item = { action = tostring(action) }
    for k, v in pairs(payload or {}) do item[k] = v end
    acts[#acts + 1] = item
    q.actions = acts
    -- Reflect drop_match immediately in cached plan so the shelf updates offline too
    if action == "drop_match" and payload and payload.lecture_id and payload.eid then
        local plan = Store.loadPlan()
        for _i, sk in ipairs({ "this_week", "all_sessions" }) do
            for _j, sess in ipairs(plan[sk] or {}) do
                if sess.lecture_id == payload.lecture_id and type(sess.matches) == "table" then
                    local kept = {}
                    for _k, m in ipairs(sess.matches) do
                        if m.eid ~= payload.eid then kept[#kept + 1] = m end
                    end
                    sess.matches = kept
                end
            end
        end
        Store.savePlan(plan)
    end
    Store.saveActionQueue(q)
    return true
end

--- Find a local EPUB for an AMBOSS article EID, if present on disk.
function Store.findLocalArticleByEid(eid)
    if type(eid) ~= "string" or eid == "" then return nil end
    local plan = Store.loadPlan()
    local art = (plan.articles or {})[eid]
    if type(art) == "table" and type(art.relpath) == "string" then
        local full = Store.booksDir() .. "/" .. art.relpath
        if lfs.attributes(full, "mode") == "file" then
            return full, art
        end
    end
    return nil, art
end

local function currentOpenFile()
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    local ui = ok and type(ReaderUI) == "table" and ReaderUI.instance or nil
    return ui and ui.document and ui.document.file or nil
end

-- The current edition of a withdrawn class cut (book id amboss-<eid>-cut-rN), as a path under the books folder;
-- nil for any other book. By id, not by path: a cut can move to the other course's folder.
local function currentCutRel(plan, book_id)
    local eid = tostring(book_id or ""):match("^amboss%-(.+%-cut)%-r%d+$")
    local art = eid and type(plan.articles) == "table" and plan.articles[eid]
    return type(art) == "table" and art.class_cut_of and type(art.relpath) == "string" and art.relpath or nil
end

-- An opened class cut gives way to its new edition (Asir, Dec 31: "We can replace the old copies that I opened with
-- the new ones"). The place and the finished mark go to the new copy unless it was opened already.
-- @treturn string|nil why the old copy has to stay; nil when it may be deleted
local function handOverCut(full, new_full)
    if not new_full or lfs.attributes(new_full, "mode") ~= "file" then
        return "opened, and the new edition is not on this reader yet"
    end
    local old = DocSettings:open(full)
    for _i, key in ipairs({ "annotations", "bookmarks", "highlight" }) do
        local v = old:readSetting(key)
        if type(v) == "table" and next(v) ~= nil then return "has highlights, notes or bookmarks" end
    end
    if not DocSettings:hasSidecarFile(new_full) then
        local new = DocSettings:open(new_full)
        for _i, key in ipairs({ "summary", "percent_finished", "last_xpointer" }) do
            local v = old:readSetting(key)
            if v ~= nil then new:saveSetting(key, v) end
        end
        new:flush()
        if not DocSettings:hasSidecarFile(new_full) then return "could not carry the place over" end
    end
    return nil
end

--- History and collections follow a replaced class cut to its new edition. For KOReader's own process: a sync runs
-- in a subprocess, whose copy of the history is lost.
function Store.followReplacedCuts()
    local plan = Store.loadPlan()
    if type(plan) ~= "table" or type(plan.withdrawn) ~= "table" then return end
    local ReadHistory, ReadCollection = require("readhistory"), require("readcollection")
    for _i, w in ipairs(plan.withdrawn) do
        local rel = type(w) == "table" and type(w.path) == "string" and currentCutRel(plan, w.book_id)
        if rel and rel ~= w.path then
            local old, new = Store.booksDir() .. "/" .. w.path, Store.booksDir() .. "/" .. rel
            if lfs.attributes(old, "mode") == nil and lfs.attributes(new, "mode") == "file" then
                local at = ReadHistory:getIndexByFile(old)
                if at and ReadHistory:getIndexByFile(new) then
                    ReadHistory:removeItem(ReadHistory.hist[at], at)
                elseif at then
                    ReadHistory:updateItem(old, new)
                end
                ReadCollection:updateItem(old, new)
                if G_reader_settings:readSetting("lastfile") == old then G_reader_settings:saveSetting("lastfile", new) end
            end
        end
    end
end

--- Removes AMBOSS copies the server has withdrawn (plan.withdrawn: { {book_id, path, sha256, bytes}, ... }),
-- e.g. a duplicate revision delivered by mistake. Of what was opened, only a class cut goes (handOverCut). A listed file is
-- deleted only when all hold:
--   * its path is a FAT-safe .epub under AMBOSS/ and the plan does not list that path as a current article or
--     review book;
--   * its size and SHA-256 are exactly the withdrawn copy's (a different file at that path is left alone);
--   * it is not the open book;
--   * KOReader has no sidecar for it (never opened: no highlights, notes, bookmarks or position). The .sdr rule
--     above stays: a copy that has a sidecar is kept and reported, never deleted. The exception is a class cut
--     without highlights, notes or bookmarks whose new edition is on the reader.
-- opts (optional): open_file (default ReaderUI's open book), hash_fn (default crossplay_booksync.fileSha256).
-- @treturn table { removed = { book_id, ... }, kept = { { book_id = , reason = } }, absent = n }
function Store.removeWithdrawnCopies(plan, opts)
    opts = opts or {}
    local out = { removed = {}, kept = {}, absent = 0 }
    local list = type(plan) == "table" and plan.withdrawn or nil
    if type(list) ~= "table" or #list == 0 then return out end
    local BookSync = require("crossplay_booksync")
    local hash_fn = type(opts.hash_fn) == "function" and opts.hash_fn or BookSync.fileSha256
    local open_file = opts.open_file
    if open_file == nil then open_file = currentOpenFile() end
    local open_real = open_file and (ffiUtil.realpath(open_file) or open_file) or nil

    local current = {}
    for _e, art in pairs(type(plan.articles) == "table" and plan.articles or {}) do
        if type(art) == "table" and type(art.relpath) == "string" then current[art.relpath] = true end
    end
    for _i, rb in ipairs(type(plan.review_books) == "table" and plan.review_books or {}) do
        if type(rb) == "table" and type(rb.relpath) == "string" then current[rb.relpath] = true end
    end

    local bdir = Store.booksDir()
    for _i, w in ipairs(list) do
        local entry = type(w) == "table" and w or {}
        local id = tostring(entry.book_id or entry.path or "?")
        local rel = BookSync.cardPath(entry.path)
        local want = BookSync.normalizeSha(entry.sha256)
        local reason
        if not rel or rel ~= entry.path or not rel:match("^AMBOSS/") or not rel:lower():match("%.epub$") or not want then
            reason = "not a valid withdrawn entry"
        elseif current[rel] then
            reason = "the plan lists this file as current"
        else
            local full = bdir .. "/" .. rel
            local attr = lfs.attributes(full)
            local new_rel = currentCutRel(plan, entry.book_id)
            local opened = DocSettings:hasSidecarFile(full)
            if not (attr and attr.mode == "file") then
                out.absent = out.absent + 1
            elseif open_real and (ffiUtil.realpath(full) or full) == open_real then
                reason = "open"
            elseif opened and not new_rel then
                reason = "has reading state (opened on this reader)"
            elseif tonumber(entry.bytes) and tonumber(entry.bytes) > 0 and attr.size ~= tonumber(entry.bytes) then
                reason = "a different file is at this path"
            elseif BookSync.normalizeSha(hash_fn(full)) ~= want then
                reason = "a different file is at this path"
            else
                local ok, err
                if opened then
                    local okh, why = pcall(handOverCut, full, new_rel and (bdir .. "/" .. new_rel))
                    if not okh then why = "could not carry the place over: " .. tostring(why) end
                    reason = why
                end
                if not reason then ok, err = os.remove(full) end
                if ok then
                    if opened then pcall(function() DocSettings:open(full):purge() end) end
                    out.removed[#out.removed + 1] = id
                    logger.info("AMBOSS: removed withdrawn copy " .. id)
                elseif not reason then
                    reason = "could not delete: " .. tostring(err)
                end
            end
        end
        if reason then
            out.kept[#out.kept + 1] = { book_id = id, reason = reason }
            logger.info("AMBOSS: kept withdrawn copy " .. id .. " (" .. reason .. ")")
        end
    end
    return out
end

--- Safe subprocess/inline sync of queued returns, actions, and latest plan.
function Store.syncWithServer(creds, net_override)
    local Net = net_override or require("crossplay_net")
    local headers = Store.authHeaders(creds)
    local sent_returns, sent_actions = 0, 0

    -- 1. Flush queued actions (article requests, tentative match drops, Anki decisions)
    local aq = Store.loadActionQueue()
    local rem_actions = {}
    for _i, act in ipairs(aq.actions or {}) do
        local body = rapidjson.encode(act)
        local res = Net.putJSON(creds.server .. "/inbox/amboss/request", body, headers, "AMBOSS-ACT")
        if res and res.ok then
            sent_actions = sent_actions + 1
        else
            rem_actions[#rem_actions + 1] = act
        end
    end
    aq.actions = rem_actions
    Store.saveActionQueue(aq)

    -- 2. Fold any standalone anki_clips into book return payloads and upload
    local rq = Store.loadReturnQueue()
    rq.books = rq.books or {}
    for _i, clip in ipairs(rq.anki_clips or {}) do
        local key = (clip.book_id ~= "" and clip.book_id) or clip.path
        if not rq.books[key] then
            local full = Store.booksDir() .. "/" .. tostring(clip.path or "")
            local info = Store.inspectLocalBook(full)
            rq.books[key] = {
                book_id = clip.book_id or "",
                path = clip.path or "",
                status = info.status or "reading",
                percent_read = info.percent or 0,
                annotations = info.annotations or {},
                send_to_anki = {},
            }
        end
        rq.books[key].send_to_anki = rq.books[key].send_to_anki or {}
        table.insert(rq.books[key].send_to_anki, clip)
    end
    rq.anki_clips = {}

    for _i, ca in ipairs(rq.committed_answers or {}) do
        local key = (ca.book_id ~= "" and ca.book_id) or ca.path
        if not rq.books[key] then
            local full = Store.booksDir() .. "/" .. tostring(ca.path or "")
            local info = Store.inspectLocalBook(full)
            rq.books[key] = {
                book_id = ca.book_id or "",
                path = ca.path or "",
                status = info.status or "reading",
                percent_read = info.percent or 0,
                annotations = info.annotations or {},
                send_to_anki = {},
                committed_answers = {},
            }
        end
        rq.books[key].committed_answers = rq.books[key].committed_answers or {}
        table.insert(rq.books[key].committed_answers, ca)
    end
    rq.committed_answers = {}

    local rem_books = {}
    for key, payload in pairs(rq.books) do
        local body = rapidjson.encode(payload)
        local res = Net.putJSON(creds.server .. "/inbox/amboss/annotations", body, headers, "AMBOSS-RET")
        if res and res.ok then
            sent_returns = sent_returns + 1
        else
            rem_books[key] = payload
        end
    end
    rq.books = rem_books
    Store.saveReturnQueue(rq)

    -- 3. Pull latest lecture plan. It has the long limits of a list a sync cannot do without (Net.SLOW_LIST), and
    -- one more try after a timeout, also after one that never got a connection: on Dec 22 the plan's request got
    -- none where the requests before it had, and the shelf went on showing the plan of the day before.
    headers["X-Study-Reader"] = "1"
    local plan_url = creds.server .. "/inbox/amboss/plan"
    local plan, err, why = Net.getJSON(plan_url, headers, "AMBOSS-PLAN", Net.SLOW_LIST)
    local plan_tries = 1
    if not plan and type(why) == "table" and why.timeout then
        plan_tries = 2
        logger.info("AMBOSS: the plan did not come in time (" .. tostring(err) .. "); asking once more")
        plan, err = Net.getJSON(plan_url, headers, "AMBOSS-PLAN", Net.SLOW_LIST)
    end
    local removed_n, kept_n = 0, 0
    local shown_at -- when the plan the shelf goes on showing was made, when no new one came
    if plan and type(plan) == "table" then
        Store.savePlan(plan)
        -- 4. Remove copies the server withdrew (never one with reading state; see removeWithdrawnCopies).
        local okc, cleanup = pcall(Store.removeWithdrawnCopies, plan)
        if okc and type(cleanup) == "table" then
            removed_n, kept_n = #cleanup.removed, #cleanup.kept
        else
            logger.warn("AMBOSS: withdrawn-copy cleanup failed: " .. tostring(cleanup))
        end
    else
        local okp, old = pcall(Store.loadPlan)
        shown_at = okp and type(old) == "table" and tonumber(old.generated_at) or nil
    end

    return {
        ok = plan ~= nil or (sent_returns + sent_actions > 0),
        sent_returns = sent_returns,
        sent_actions = sent_actions,
        plan_updated = plan ~= nil,
        plan_tries = plan_tries,
        plan_shown_at = shown_at,
        removed_withdrawn = removed_n,
        kept_withdrawn = kept_n,
        err = err,
    }
end

--- Download one missing AMBOSS EPUB to its permanent FAT-safe path under <books_dir>/AMBOSS/.
function Store.downloadBook(creds, book_id, relpath, expected_bytes, net_override)
    local BookSync = require("crossplay_booksync")
    local Net = net_override or require("crossplay_net")
    local safe_rel = BookSync.cardPath(relpath)
    if not safe_rel then return nil, "invalid target path" end
    local dest = Store.booksDir() .. "/" .. safe_rel
    local parent = dest:match("^(.*)/[^/]+$")
    if parent and lfs.attributes(parent, "mode") ~= "directory" then
        local ok, perr = util.makePath(parent)
        if not ok then return nil, "could not create folder: " .. tostring(perr) end
    end
    local url = creds.server .. "/inbox/amboss/book/" .. tostring(book_id)
    local ok, err = Net.download(url, dest, Store.authHeaders(creds), tonumber(expected_bytes) or 0, "AMBOSS-BOOK")
    if not ok then return nil, err end
    return dest
end

--- Download and unpack the authenticated StarDict archive into <DataStorage>/data/dict/.
function Store.updateDictionary(creds, net_override)
    local Net = net_override or require("crossplay_net")
    local headers = Store.authHeaders(creds)
    local meta, merr = Net.getJSON(creds.server .. "/inbox/amboss/dict/meta", headers, "AMBOSS-DMETA")
    local dict_root = G_defaults:readSetting("STARDICT_DATA_DIR")
        or os.getenv("STARDICT_DATA_DIR")
        or (DataStorage:getDataDir() .. "/data/dict")
    util.makePath(dict_root)

    local tmp_tar = Store.stateDir() .. "/amboss-terms.tar.gz"
    os.remove(tmp_tar)
    local expected = meta and tonumber(meta.archive_bytes or meta.bytes) or nil
    local ok, derr = Net.download(creds.server .. "/inbox/amboss/dict", tmp_tar, headers, expected, "AMBOSS-DICT")
    if not ok then
        os.remove(tmp_tar)
        return { ok = false, err = derr or merr or "download failed" }
    end

    local ok_u, uerr = Store.unpackDictionaryArchive(tmp_tar, dict_root)
    os.remove(tmp_tar)
    if not ok_u then
        return { ok = false, err = uerr }
    end
    -- Reset ReaderDictionary's cached `available_ifos` upvalue so new dictionaries work immediately without restart
    local RD = package.loaded["apps/reader/modules/readerdictionary"]
    if type(RD) == "table" and type(RD.init) == "function" and debug and debug.getupvalue then
        for i = 1, 30 do
            local uname = debug.getupvalue(RD.init, i)
            if not uname then break end
            if uname == "available_ifos" then
                debug.setupvalue(RD.init, i, nil)
                break
            end
        end
    end
    return {
        ok = true,
        term_count = meta and meta.term_count or nil,
        synonym_count = meta and meta.synonym_count or nil,
    }
end

function Store.unpackDictionaryArchive(archive_path, dict_root)
    util.makePath(dict_root)
    local arc = Archiver.Reader:new()
    if not arc:open(archive_path) then
        return false, "could not open dictionary archive"
    end
    for entry in arc:iterate() do
        local rel = tostring(entry.path or ""):gsub("^/+", "")
        if rel ~= "" and not rel:find("%.%.", 1, true) then
            local target = dict_root .. "/" .. rel
            local parent = target:match("^(.*)/[^/]+$")
            if parent then util.makePath(parent) end
            if not arc:extractToPath(entry.path, target) then
                local aerr = arc.err
                arc:close()
                return false, "extract failed: " .. tostring(aerr)
            end
        end
    end
    local aerr = arc.err
    arc:close()
    if aerr then return false, tostring(aerr) end
    if lfs.attributes(dict_root .. "/amboss-terms/amboss-terms.ifo", "mode") ~= "file" then
        return false, "amboss-terms.ifo missing after unpack"
    end
    logger.info("AMBOSS: updated StarDict medical dictionary in " .. dict_root)
    return true
end

--- Return absolute path on disk if `<books_dir>/<rel>` exists as a file, else nil.
function Store.resolveLocalPath(rel)
    if type(rel) ~= "string" or rel == "" then return nil end
    local bdir = Store.booksDir()
    local direct = bdir .. "/" .. rel:gsub("^/+", "")
    if lfs.attributes(direct, "mode") == "file" then
        return direct
    end
    local ok_bs, BookSync = pcall(require, "crossplay_booksync")
    if ok_bs and BookSync and BookSync.cardPath then
        local safe_rel = BookSync.cardPath(rel)
        if safe_rel then
            local p2 = bdir .. "/" .. safe_rel
            if lfs.attributes(p2, "mode") == "file" then
                return p2
            end
        end
    end
    return nil
end

--- List deduplicated planned/review AMBOSS items not yet downloaded locally.
-- @tparam[opt] table filter_ids_map Optional `{ [book_id] = true }` filter
function Store.listMissingPlannedItems(filter_ids_map)
    local plan = Store.loadPlan()
    local out, seen = {}, {}
    local function consider(m)
        if type(m) ~= "table" then return end
        local bid = m.book_id
        local rel = m.relpath
        if not (bid and rel and bid ~= "" and rel ~= "") then return end
        if seen[bid] then return end
        if not filter_ids_map and Store.isRadRel(rel) then return end
        if filter_ids_map and not filter_ids_map[bid] then return end
        if Store.resolveLocalPath(rel) then
            seen[bid] = true
            return
        end
        seen[bid] = true
        out[#out + 1] = {
            book_id = bid,
            relpath = rel,
            title = m.title or rel:match("([^/]+)%-%-r%d+%.epub$") or rel,
            eid = m.eid,
            bytes = tonumber(m.bytes) or 0,
        }
    end
    for _i, sk in ipairs({ "this_week", "completed_sessions", "all_sessions" }) do
        for _j, sess in ipairs(plan[sk] or {}) do
            for _k, m in ipairs(sess.matches or {}) do
                if m.delivered ~= false then consider(m) end
            end
        end
    end
    for _i, rb in ipairs(plan.review_books or {}) do
        consider(rb)
    end
    if type(plan.articles) == "table" then
        for eid, a in pairs(plan.articles) do
            if type(a) == "table" and a.delivered and a.book_id and a.relpath then
                consider({
                    book_id = a.book_id,
                    relpath = a.relpath,
                    title = a.title,
                    eid = eid,
                    bytes = a.bytes,
                })
            end
        end
    end
    table.sort(out, function(a, b) return tostring(a.title) < tostring(b.title) end)
    return out
end

--- Planned articles the server has not delivered yet: delivered == false in the plan. No ebook exists for
-- them on the server yet (they wait in its capture queue), so they are nothing to download.
-- @tparam[opt] table filter_ids_map Optional `{ [book_id] = true }` filter
function Store.listPendingPlannedItems(filter_ids_map)
    local plan = Store.loadPlan()
    local out, seen = {}, {}
    local function consider(m)
        if type(m) ~= "table" or m.delivered ~= false then return end
        local bid, rel = m.book_id, m.relpath
        if not (bid and bid ~= "") or seen[bid] then return end
        if filter_ids_map and not filter_ids_map[bid] then return end
        seen[bid] = true
        out[#out + 1] = { book_id = bid, relpath = rel, title = m.title or rel or bid }
    end
    for _i, sk in ipairs({ "this_week", "completed_sessions", "all_sessions" }) do
        for _j, sess in ipairs(plan[sk] or {}) do
            for _k, m in ipairs(sess.matches or {}) do consider(m) end
        end
    end
    if type(plan.articles) == "table" then
        for _eid, a in pairs(plan.articles) do consider(a) end
    end
    table.sort(out, function(a, b) return tostring(a.title) < tostring(b.title) end)
    return out
end

--- Query `/inbox/manifest?amboss=1` + local `plan_cache.json` and return all missing AMBOSS files.
function Store.listMissingFromManifest(creds, filter_ids_map, net_override)
    local BookSync = require("crossplay_booksync")
    local Net = net_override or require("crossplay_net")
    local headers = Store.authHeaders(creds)
    local out, seen = {}, {}
    local have_count = 0

    local man, merr = Net.getJSON(creds.server .. "/inbox/manifest?amboss=1", headers, "AMBOSS-MAN")
    if type(man) == "table" and type(man.books) == "table" then
        for _i, b in ipairs(man.books) do
            local rel = tostring(b.dest or b.path or "")
            local bid = tostring(b.id or "")
            if rel:sub(1, 7) == "AMBOSS/" and bid ~= "" then
                if (not filter_ids_map and not Store.isRadRel(rel)) or (filter_ids_map and filter_ids_map[bid]) then
                    seen[bid] = true
                    local safe_rel = BookSync.cardPath(rel)
                    local full = safe_rel and (Store.booksDir() .. "/" .. safe_rel) or nil
                    if full and lfs.attributes(full, "mode") == "file" then
                        have_count = have_count + 1
                    else
                        out[#out + 1] = {
                            book_id = bid,
                            relpath = rel,
                            title = b.title or rel:match("([^/]+)$") or bid,
                            eid = b.eid,
                            bytes = tonumber(b.bytes) or 0,
                        }
                    end
                end
            end
        end
    end

    for _i, item in ipairs(Store.listMissingPlannedItems(filter_ids_map)) do
        if not seen[item.book_id] then
            seen[item.book_id] = true
            out[#out + 1] = item
        end
    end

    return out, have_count, merr
end

--- Batch-download all missing AMBOSS books (optionally filtered to `opts.filter_ids_map`).
function Store.downloadMissingBooks(creds, opts, net_override)
    opts = opts or {}
    if opts.sync_plan ~= false then
        Store.syncWithServer(creds, net_override)
    end
    local missing, have_count, merr = Store.listMissingFromManifest(creds, opts.filter_ids_map, net_override)
    local downloaded, skipped, failed, got_bytes = 0, 0, 0, 0
    local last_err = merr
    for i, item in ipairs(missing) do
        if opts.should_stop and opts.should_stop() then
            break
        end
        if opts.should_skip and opts.should_skip(item) then
            skipped = skipped + 1
        else
            if opts.on_item then
                opts.on_item(i, #missing, item)
            end
            local dest, derr = Store.downloadBook(creds, item.book_id, item.relpath, item.bytes, net_override)
            if dest then
                downloaded = downloaded + 1
                got_bytes = got_bytes + (tonumber(item.bytes) or 0)
            else
                failed = failed + 1
                last_err = derr
            end
        end
    end
    return {
        ok = failed == 0,
        downloaded = downloaded,
        skipped = skipped,
        failed = failed,
        total = #missing,
        already_have = have_count,
        bytes = got_bytes,
        last_error = last_err,
    }
end

return Store
