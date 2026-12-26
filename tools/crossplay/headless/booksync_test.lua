-- Headless end-to-end test of hash-aware Sync Books with real Bookshelf + CoverBrowser + .sdr progress.
-- Driven by tools/crossplay/booksync/run_e2e.sh against booksync_server.py.
-- Prints CHECK lines and "BOOKSYNC PASS" / "BOOKSYNC FAIL N".
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local FM = require("apps/filemanager/filemanager")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local BookSync = require("crossplay_booksync")
local Bg = require("crossplay_bg")
local Net = require("crossplay_net")

local server = os.getenv("BOOKSYNC_SERVER")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-68s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function closeDialogs()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i] and UIManager._window_stack[i].widget
        if w and (getmetatable(w) == InfoMessage or getmetatable(w) == ConfirmBox) then
            UIManager:close(w)
        end
    end
end
local function topMessage()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i] and UIManager._window_stack[i].widget
        if w and getmetatable(w) == InfoMessage then return tostring(w.text or "") end
    end
    return ""
end
local function setPhase(name)
    local res, err = Net.getJSONUntracked(server .. "/ctl/phase?name=" .. name)
    assert(res and res.phase == name, "setPhase failed: " .. tostring(err))
end
local function counts()
    local res = assert(Net.getJSONUntracked(server .. "/ctl/counts"))
    return res.downloads or {}
end
local function waitFor(cond, timeout_s, cb)
    local t0 = os.time()
    local function poll()
        if cond() then return cb(true) end
        if os.time() - t0 > timeout_s then return cb(false) end
        UIManager:scheduleIn(0.3, poll)
    end
    poll()
end

local fm = FM.instance
local cp = fm.crossplay
local books_dir = G_reader_settings:readSetting("home_dir") or (DataStorage:getDataDir() .. "/books")
cp.settings.books_dir = books_dir
cp.settings.on_wifi = "off"
cp.settings.send_log = false
-- Sync Books also fetches the one-time English dictionary: 22 MB from GitHub, inside step 1's 30 s. Under the
-- release gates on Dec 26 that download took 31 s and two checks went red. It has its own test with the network
-- stubbed (dict_fetch_test.lua); here it counts as done.
local DICT_DONE = { id = "booksync-test", at = os.time() }
cp.settings.dict_general = DICT_DONE
local login = { custom_server = server, username = "tester", userkey = "x" }
if fm.kosync then
    fm.kosync.settings = fm.kosync.settings or {}
    for k, v in pairs(login) do fm.kosync.settings[k] = v end
else
    local LuaSettings = require("luasettings")
    local s = LuaSettings:open(DataStorage:getSettingsDir() .. "/kosync.lua")
    s:saveSetting("settings", login)
    s:flush()
end

local function syncing() return rawget(getmetatable(cp) or {}, "syncing") or cp.syncing end
local colour_path = books_dir .. "/Terry Pratchett/The Colour of Magic.epub"
local hero_path = books_dir .. "/Terry Pratchett/The Last Hero.epub"
local equal_path = books_dir .. "/Terry Pratchett/Equal Rites.epub"

local BIM = require("bookinfomanager")
local Repo = require("lib/bookshelf_book_repository")

local function seriesMap(force_refresh)
    if force_refresh then
        Repo.invalidateWalkCache()
        if Repo.reloadLightMeta then Repo.reloadLightMeta() end
        Repo.invalidateLightMeta()
        Repo.invalidateBookCache("test")
    end
    local groups = Repo.getSeriesGroups() or {}
    local map = {}
    for _i, g in ipairs(groups) do
        local name = g.series_name or g.name or g.title
        map[name] = g.count or g.book_count or #(g.books or {})
    end
    return map, #groups
end

local steps = {}
local function nextStep(delay)
    local s = table.remove(steps, 1)
    if s then
        UIManager:scheduleIn(delay or 0.4, function()
            local ok, err = pcall(s)
            if not ok then
                check("step ran without error", false, tostring(err))
                io.stderr:write("BOOKSYNC FAIL " .. failed .. "\n")
                UIManager:quit()
            end
        end)
    else
        io.stderr:write(failed == 0 and "BOOKSYNC PASS\n" or ("BOOKSYNC FAIL " .. failed .. "\n"))
        UIManager:quit()
    end
end

local hero_v1_sha, colour_v1_sha

-- Step 1: Initial Sync Books downloads both v1 books and populates BIM + .sdr progress.
table.insert(steps, function()
    closeDialogs()
    setPhase("v1")
    cp:syncBooks(false)
    waitFor(function() return not syncing() end, 30, function(done)
        check("step 1: initial Sync Books finished", done)
        check("step 1: both v1 books exist on disk",
            lfs.attributes(colour_path, "mode") == "file" and lfs.attributes(hero_path, "mode") == "file")
        hero_v1_sha = BookSync.fileSha256(hero_path)
        colour_v1_sha = BookSync.fileSha256(colour_path)
        local h = cp:loadBookHashes()
        check("step 1: hash cache saved both downloaded books",
            h[colour_path] and h[colour_path].sha256 == colour_v1_sha
            and h[hero_path] and h[hero_path].sha256 == hero_v1_sha)
        -- Extract BIM metadata synchronously for both v1 books (simulates already-indexed Verta library).
        BIM:extractBookInfo(colour_path)
        BIM:extractBookInfo(hero_path)
        local bi_hero = BIM:getBookInfo(hero_path, false)
        check("step 1: BIM indexed v1 Last Hero with split series tag",
            bi_hero and bi_hero.series == "Discworld (Rincewind Series)", tostring(bi_hero and bi_hero.series))
        local smap, ng = seriesMap(true)
        check("step 1: Bookshelf initially shows 2 split Discworld series stacks",
            ng == 2 and smap["Discworld"] == 1 and smap["Discworld (Rincewind Series)"] == 1,
            string.format("groups=%d D=%s R=%s", ng, tostring(smap["Discworld"]), tostring(smap["Discworld (Rincewind Series)"])))
        -- Write realistic KOReader reading progress (.sdr sidecar) on The Last Hero.
        local ds = DocSettings:open(hero_path)
        ds:saveSetting("last_xpointer", "/body/DocFragment[1]/body/p[12]/text().0")
        ds:saveSetting("percent_finished", 0.42)
        ds:saveSetting("partial_md5_checksum", "deadbeef0123456789abcdef01234567")
        ds:flush()
        closeDialogs()
        nextStep(0.3)
    end)
end)

-- Step 2: Re-run Sync Books with nothing changed -> 0 downloads!
table.insert(steps, function()
    local before = counts()
    cp:syncBooks(false)
    waitFor(function() return not syncing() end, 20, function(done)
        local after = counts()
        local msg = topMessage()
        check("step 2: repeat Sync Books downloads 0 files",
            done and (after.colour or 0) == (before.colour or 0) and (after.hero or 0) == (before.hero or 0))
        check("step 2: says all books are already up to date", msg:find("already up to date", 1, true) ~= nil, msg)
        closeDialogs()
        nextStep(0.3)
    end)
end)

-- Step 3: Server retags Last Hero to v2, but sends corrupted bytes (same size) -> MUST reject and keep v1 intact!
table.insert(steps, function()
    setPhase("v2_corrupt")
    cp:syncBooks(false)
    waitFor(function() return not syncing() end, 25, function(done)
        local msg = topMessage()
        check("step 3: corrupt update rejected with checksum error",
            done and msg:find("checksum", 1, true) ~= nil, msg:gsub("\n", " | "))
        check("step 3: existing Last Hero v1 left untouched on disk", BookSync.fileSha256(hero_path) == hero_v1_sha)
        check("step 3: no .part file left behind", lfs.attributes(hero_path .. ".part", "mode") == nil)
        closeDialogs()
        nextStep(0.3)
    end)
end)

-- Step 4: Server has clean v2, but Last Hero is currently open -> MUST skip overwriting it while open!
table.insert(steps, function()
    setPhase("v2")
    ReaderUI:showReader(hero_path)
    waitFor(function() return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance.document.file == hero_path end, 15, function(opened)
        check("step 4: opened Last Hero in ReaderUI", opened)
        local before = counts()
        cp:syncBooks(false)
        waitFor(function() return not syncing() end, 25, function(done)
            local after = counts()
            local msg = topMessage()
            check("step 4: open book was not downloaded/clobbered",
                done and (after.hero or 0) == (before.hero or 0) and BookSync.fileSha256(hero_path) == hero_v1_sha)
            check("step 4: notice tells user to close the open book",
                msg:find("open book", 1, true) ~= nil, msg:gsub("\n", " | "))
            closeDialogs()
            local ds_before = DocSettings:open(hero_path)
            ds_before:saveSetting("last_xpointer", "/body/DocFragment[1]/body/p[12]/text().0")
            ds_before:saveSetting("percent_finished", 0.42)
            ds_before:saveSetting("partial_md5_checksum", "deadbeef0123456789abcdef01234567")
            ds_before:flush()
            ReaderUI.instance:onClose()
            FM:showFiles(books_dir)
            waitFor(function() return ReaderUI.instance == nil and FM.instance ~= nil and FM.instance.crossplay ~= nil end, 10, function()
                fm = FM.instance
                cp = fm.crossplay
                cp.settings.books_dir = books_dir
                cp.settings.on_wifi = "off"
                cp.settings.send_log = false
                cp.settings.dict_general = cp.settings.dict_general or DICT_DONE
                if fm.kosync then
                    fm.kosync.settings = fm.kosync.settings or {}
                    for k, v in pairs(login) do fm.kosync.settings[k] = v end
                end
                -- Re-stamp .sdr after ReaderUI's onClose flush so step 5 tests exact pre-replacement values.
                local ds_post = DocSettings:open(hero_path)
                ds_post:saveSetting("last_xpointer", "/body/DocFragment[1]/body/p[12]/text().0")
                ds_post:saveSetting("percent_finished", 0.42)
                ds_post:saveSetting("partial_md5_checksum", "deadbeef0123456789abcdef01234567")
                ds_post:flush()
                nextStep(0.5)
            end)
        end)
    end)
end)

-- Step 5: With Last Hero closed, manual Sync Books updates ONLY Last Hero, preserves .sdr progress, and
-- collapses Bookshelf's 2 series stacks into 1 without restarting KOReader!
table.insert(steps, function()
    local before = counts()
    cp:syncBooks(false)
    waitFor(function() return not syncing() end, 30, function(done)
        local after = counts()
        local msg = topMessage()
        local hero_v2_sha = BookSync.fileSha256(hero_path)
        check("step 5: updated ONLY Last Hero (Colour of Magic untouched)",
            done and (after.hero or 0) == (before.hero or 0) + 1 and (after.colour or 0) == (before.colour or 0))
        check("step 5: Last Hero bytes changed to v2", hero_v2_sha ~= hero_v1_sha)
        check("step 5: summary reports 1 updated book", msg:find("Updated 1 of 1 changed book", 1, true) ~= nil, msg:gsub("\n", " | "))
        -- Progress preservation!
        local ds = DocSettings:open(hero_path)
        check("step 5: .sdr reading progress (xpointer, percent, md5) preserved across replacement",
            ds:readSetting("last_xpointer") == "/body/DocFragment[1]/body/p[12]/text().0"
            and math.abs((ds:readSetting("percent_finished") or 0) - 0.42) < 0.001
            and ds:readSetting("partial_md5_checksum") == "deadbeef0123456789abcdef01234567")
        -- Wait for BIM background re-extraction AND CrossPlay's post-extraction cache reload to settle!
        local Reindex = require("crossplay_reindex")
        waitFor(function()
            local bi = BIM:getBookInfo(hero_path, false)
            return bi and bi.series == "Discworld" and Reindex.idle()
        end, 20, function(extracted)
            local bi = BIM:getBookInfo(hero_path, false)
            check("step 5: BIM re-extracted updated series='Discworld' index=27 without restart",
                extracted and bi and bi.series == "Discworld" and tonumber(bi.series_index) == 27,
                string.format("series=%s idx=%s", tostring(bi and bi.series), tostring(bi and bi.series_index)))
            -- Query Bookshelf directly WITHOUT manual cache invalidation: CrossPlay must have refreshed it!
            local smap, ng = seriesMap(false)
            check("step 5: Bookshelf collapsed into 1 Discworld stack with both books",
                ng == 1 and smap["Discworld"] == 2 and smap["Discworld (Rincewind Series)"] == nil,
                string.format("groups=%d D=%s", ng, tostring(smap["Discworld"])))
            closeDialogs()
            nextStep(0.3)
        end)
    end)
end)

-- Step 6: Background Wi-Fi sync ("ask") catches 1 new book (Equal Rites) + 1 updated book (Colour of Magic v2).
table.insert(steps, function()
    setPhase("v3")
    cp.settings.on_wifi = "ask"
    local before = counts()
    local saw_ask_text = nil
    local orig_show = UIManager.show
    UIManager.show = function(self, w, ...)
        if getmetatable(w) == ConfirmBox and tostring(w.text or ""):find("on your server", 1, true) then
            saw_ask_text = tostring(w.text)
            UIManager:scheduleIn(0.2, function()
                w.ok_callback()
                UIManager:close(w)
            end)
        end
        return orig_show(self, w, ...)
    end
    local bg_done = false
    cp:syncBooksBackground(function() bg_done = true end)
    waitFor(function() return bg_done and not Bg.running("books") and not Bg.running("books-check") end, 35, function(done)
        UIManager.show = orig_show
        local after = counts()
        check("step 6: background ask prompt names 1 new and 1 updated book",
            saw_ask_text ~= nil and saw_ask_text:find("1 new and 1 updated books", 1, true) ~= nil,
            tostring(saw_ask_text))
        check("step 6: background sync downloaded Equal Rites + Colour v2 (Last Hero untouched)",
            done
            and (after.equal or 0) == (before.equal or 0) + 1
            and (after.colour or 0) == (before.colour or 0) + 1
            and (after.hero or 0) == (before.hero or 0))
        check("step 6: Equal Rites exists and Colour of Magic updated to v2",
            lfs.attributes(equal_path, "mode") == "file" and BookSync.fileSha256(colour_path) ~= colour_v1_sha)
        local h = cp:loadBookHashes()
        check("step 6: hash cache updated after background sync",
            h[equal_path] and h[equal_path].sha256 == BookSync.fileSha256(equal_path)
            and h[colour_path] and h[colour_path].sha256 == BookSync.fileSha256(colour_path))
        check("step 6: last_result notes background and updated",
            tostring(cp.settings.last_result):find("1 updated", 1, true) ~= nil
            and tostring(cp.settings.last_result):find("background", 1, true) ~= nil,
            tostring(cp.settings.last_result))
        nextStep(0.3)
    end)
end)

nextStep(0.5)
