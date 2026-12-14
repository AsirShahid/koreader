-- The one-time English dictionary (crossplay_dict.lua), headless, against a stubbed network:
--   * never on its own: Wi-Fi connecting, an automatic Sync books and the library idling download nothing; the
--     manual Verta asks its one Wi-Fi question first and nothing moves until it is answered;
--   * Sync books (by hand) and Sync just one > Get the English dictionary fetch it: from the dictionary's own
--     address with no login headers, the pinned size and sha256, into data/dict, and it answers at once in the
--     library AND in the open book, without a restart (the cached list is rebuilt), the book's AMBOSS hook intact;
--   * once: later syncs and the row do not download again; a reader that already has a dictionary is left alone;
--   * a failed download, a refused download, a wrong or damaged archive install nothing and are not recorded;
--   * the address is still the one in KOReader's own dictionary list.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/dict_fetch_test.lua SHOTS 150
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local Device = require("device")
local Event = require("ui/event")
local FM = require("apps/filemanager/filemanager")
local ReaderUI = require("apps/reader/readerui")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-76s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "DICTFETCH PASS\n" or ("DICTFETCH FAIL " .. failed .. "\n"))
    UIManager:quit()
end
local function waitFor(cond, timeout_s, cb)
    local t0 = os.time()
    local function poll()
        if cond() then return cb(true) end
        if os.time() - t0 > timeout_s then return cb(false) end
        UIManager:scheduleIn(0.2, poll)
    end
    poll()
end

local root = os.getenv("CROSSPLAY_ROOT") or "/home/ubuntu/projects/koreader"
local F = dofile(root .. "/tools/crossplay/dict/fixtures.lua")
local Dict = require("crossplay_dict")
local shots = os.getenv("KO_SHOTS") or "."

local AMBOSS = "AMBOSS Medical Terms"
local OWN = "My Own Dictionary"
local calls_path = shots .. "/dictfetch-calls.txt"
os.remove(calls_path)
local function record(line)
    local fh = io.open(calls_path, "a")
    if fh then fh:write(line, "\n") fh:close() end
end
local function calls()
    local out = {}
    local fh = io.open(calls_path, "r")
    if fh then for l in fh:lines() do out[#out + 1] = l end fh:close() end
    return out
end
local function dictDownloads()
    local n = 0
    for _i, l in ipairs(calls()) do if l:find("DOWNLOAD DICT", 1, true) then n = n + 1 end end
    return n
end

-- Fixture archives: the right one, one with another dictionary's name, and a damaged one.
local good_tar, wrong_tar, bad_tar = shots .. "/dict-good.tar.gz", shots .. "/dict-wrong.tar.gz", shots .. "/dict-bad.tar.gz"
F.generalTarball(good_tar, Dict.GENERAL.bookname, { { "lantern", "GENERAL: a lamp in a case" }, { "stenosis", "GENERAL: a narrowing" } })
F.generalTarball(wrong_tar, "Some Other Dictionary", { { "lantern", "OTHER" } })
do
    local fh = io.open(bad_tar, "wb")
    fh:write("this is not an archive")
    fh:close()
end
local function copy(from, to)
    local a = assert(io.open(from, "rb"))
    local b = assert(io.open(to, "wb"))
    b:write(a:read("*a"))
    a:close()
    b:close()
end

local mode = "ok"
local Net = require("crossplay_net")
Net.download = function(target, dest, headers, expected, tag, sha)
    local has_headers = headers ~= nil and next(headers) ~= nil
    record(string.format("DOWNLOAD %s %s headers=%s bytes=%s sha=%s", tostring(tag), target, tostring(has_headers),
        tostring(expected), tostring(sha)))
    if tag ~= "DICT" then
        local fh = io.open(dest, "wb")
        fh:write("book")
        fh:close()
        return true
    end
    if mode == "fail" then return false, "HTTP 503" end
    copy(({ ok = good_tar, wrong = wrong_tar, bad = bad_tar })[mode] or good_tar, dest)
    return true
end
Net.getJSON = function(target, _h, tag)
    record("GET " .. tostring(tag) .. " " .. target)
    if target:find("/inbox/manifest", 1, true) then return { books = {} } end
    return nil, "HTTP 404"
end
Net.putJSON = function(target, _b, _h, tag) record("PUT " .. tostring(tag) .. " " .. target) return { ok = true } end

-- Wi-Fi: off at first.
local NetworkMgr = require("ui/network/manager")
local net = { online = false, enabled = 0 }
NetworkMgr.isOnline = function() return net.online end
NetworkMgr.isConnected = function() return net.online end
NetworkMgr.isWifiOn = function() return net.online end
NetworkMgr.enableWifi = function(_self, cb)
    net.enabled = net.enabled + 1
    net.online = true
    UIManager:broadcastEvent(Event:new("NetworkConnected"))
    if cb then UIManager:nextTick(cb) end
end
NetworkMgr.disableWifi = function(_self, cb) net.online = false if cb then cb() end end
NetworkMgr.runWhenOnline = function(_self, cb) if net.online then return cb() end end

-- The sync server's login (Progress sync's account), as the real syncs read it.
do
    local ks = require("luasettings"):open(DataStorage:getSettingsDir() .. "/kosync.lua")
    ks:saveSetting("settings", { custom_server = "http://stub.invalid", username = "t", userkey = "k" })
    ks:flush()
end

local shown = {}
local orig_show = UIManager.show
UIManager.show = function(self, widget, ...)
    shown[#shown + 1] = widget
    return orig_show(self, widget, ...)
end
local function shownText(pattern)
    for i = #shown, 1, -1 do
        local w = shown[i]
        if type(w.text) == "string" and w.text:find(pattern, 1, true) then return w.text end
    end
end
local function closeBoxes()
    local InfoMessage = require("ui/widget/infomessage")
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
end

UIManager:scheduleIn(2, function()
    closeBoxes()
    local fm = FM.instance
    local cp = fm and fm.crossplay
    check("CrossPlay is loaded in the library", cp ~= nil)
    if not cp then return finish() end
    local CP = getmetatable(cp)
    Device.model = "PB635" -- the Verta: Wi-Fi only on a tap
    local dict_root = Dict.dictRoot()
    local books = DataStorage:getDataDir() .. "/books"
    cp.settings.books_dir = books
    cp.settings.dict_general = nil
    cp:save()

    -- Only AMBOSS's dictionary is on the reader, as on the Verta.
    F.stardict(dict_root .. "/amboss-terms", "amboss-terms", AMBOSS, { { "stenosis", "AMBOSS: narrowing of a vessel" }, { "ductus", "AMBOSS: a duct" } })
    F.resetDictionaries()
    check("the library's list holds AMBOSS's dictionary alone", #fm.dictionary.enabled_dict_names == 1
        and fm.dictionary.enabled_dict_names[1] == AMBOSS, table.concat(fm.dictionary.enabled_dict_names, " | "))

    local function lookup(rd, word)
        local by = {}
        for _i, r in ipairs(rd:startSdcv(word, rd.enabled_dict_names, false)) do
            if not r.no_result then by[r.dict] = r.definition end
        end
        return by
    end
    local GENERAL = Dict.GENERAL.bookname
    local installed_dir = dict_root .. "/" .. Dict.GENERAL.name

    check("the address is the one in KOReader's own dictionary list", (function()
        for _i, d in ipairs(require("ui/data/dictionaries")) do
            if d.url == Dict.GENERAL.url and d.name == Dict.GENERAL.name then return true end
        end
        return false
    end)())
    check("a fetch is due: only AMBOSS's dictionary is here", Dict.due(cp.settings) and not Dict.hasGeneral() and not Dict.hasSpec())
    check("no English word is answered yet", next(lookup(fm.dictionary, "lantern")) == nil)

    -- Never on its own -------------------------------------------------------------------------------------
    pcall(cp.onNetworkConnected, cp)
    UIManager:broadcastEvent(Event:new("NetworkConnected"))
    net.online = true
    cp:syncBooks(true) -- the automatic one (Wi-Fi connected while in the library)
    net.online = false
    UIManager:scheduleIn(1.5, function()
        check("Wi-Fi connecting and an automatic Sync books download no dictionary", dictDownloads() == 0, tostring(dictDownloads()))

        -- The row in Sync just one.
        local items = {}
        cp:addToMainMenu(items)
        local row
        for _i, top in ipairs(items.crossplay.sub_item_table) do
            if top.text == "Sync just one" then
                for _j, it in ipairs(top.sub_item_table) do
                    if it.text == "Get the English dictionary" then row = it end
                end
            end
        end
        check("Sync just one has the row Get the English dictionary", row ~= nil)
        local inc
        for _i, top in ipairs(items.crossplay.sub_item_table) do
            if top.text == "Sync everything includes" then
                for _j, it in ipairs(top.sub_item_table) do
                    if tostring(it.text):find("English dictionary", 1, true) then inc = it end
                end
            end
        end
        check("Sync everything includes lists the dictionary, on by default", inc ~= nil and inc.checked_func() == true)

        -- The manual Verta: the tap asks one Wi-Fi question; nothing moves until it is answered.
        shown = {}
        cp:getDictionary()
        UIManager:scheduleIn(0.5, function()
            check("the tap asks to turn Wi-Fi on", shownText("Turn on Wi-Fi") ~= nil)
            check("... and nothing is downloaded before the answer", dictDownloads() == 0 and net.enabled == 0)
            local ask
            for _i, w in ipairs(shown) do if type(w.text) == "string" and w.text:find("Turn on Wi-Fi", 1, true) then ask = w end end
            if ask then UIManager:close(ask) if ask.cancel_callback then ask.cancel_callback() end end
            check("... declined: still nothing", dictDownloads() == 0 and net.enabled == 0)
            net.online = true

            -- Failures install nothing and are not recorded.
            local function attempt(m, label, cb)
                mode = m
                shown = {}
                cp:getDictionary()
                waitFor(function() return not CP.syncing and shownText("English dictionary") ~= nil end, 30, function(done)
                    check(label .. ": the dialog says what happened", done, tostring(shownText("English dictionary") or ""))
                    check(label .. ": nothing installed, nothing recorded", not Dict.hasSpec() and lfs.attributes(installed_dir) == nil
                        and cp.settings.dict_general == nil and Dict.due(cp.settings), tostring(cp.settings.dict_general))
                    check(label .. ": the work folder is gone", lfs.attributes(require("crossplay_tmp").dir() .. "/dict-" .. Dict.GENERAL.id) == nil)
                    closeBoxes()
                    cb(shownText("English dictionary"))
                end)
            end
            attempt("fail", "download refused", function(text1)
                check("download refused: the reason is shown", text1 and text1:find("HTTP 503", 1, true) ~= nil, text1)
                attempt("wrong", "wrong dictionary in the archive", function(text2)
                    check("wrong archive: refused by name", text2 and text2:find("unexpected dictionary", 1, true) ~= nil, text2)
                    attempt("bad", "damaged archive", function()

                        -- Sync books by hand, in the library, fetches it: the user started that sync.
                        mode = "ok"
                        local purge = require("ffi/util").purgeDir
                        local WifiSaver = require("crossplay_wifisaver")
                        shown = {}
                        local base = dictDownloads() -- the three refused attempts above
                        cp:syncBooks(false)
                        waitFor(function() return not CP.syncing and dictDownloads() == base + 1 and cp.settings.dict_general ~= nil end, 40, function(fetched)
                            check("Sync books by hand fetched it (one download)", fetched, tostring(dictDownloads() - base))
                            local dl = {}
                            for _i, l in ipairs(calls()) do if l:find("DOWNLOAD DICT", 1, true) then dl[#dl + 1] = l end end
                            local last = dl[#dl] or ""
                            check("from the dictionary's own address", last:find(Dict.GENERAL.url, 1, true) ~= nil, last)
                            check("with no login headers (a third party's server)", last:find("headers=false", 1, true) ~= nil, last)
                            check("with the pinned size and sha256", last:find("bytes=" .. Dict.GENERAL.bytes, 1, true) ~= nil
                                and last:find("sha=" .. Dict.GENERAL.sha256, 1, true) ~= nil, last)
                            check("installed beside the others in data/dict", lfs.attributes(installed_dir, "mode") == "directory"
                                and lfs.attributes(installed_dir .. "/General Dictionary.ifo", "mode") == "file")
                            check("the work folder is gone", lfs.attributes(require("crossplay_tmp").dir() .. "/dict-" .. Dict.GENERAL.id) == nil)
                            check("recorded: not due any more", cp.settings.dict_general ~= nil and cp.settings.dict_general.id == Dict.GENERAL.id
                                and not Dict.due(cp.settings))
                            local function listed(rd)
                                for _i, n in ipairs(rd.enabled_dict_names) do if n == GENERAL then return true end end
                                return false
                            end
                            check("the library answers at once, without a restart", lookup(fm.dictionary, "lantern")[GENERAL] ~= nil
                                and listed(fm.dictionary), table.concat(fm.dictionary.enabled_dict_names, " | "))
                            check("AMBOSS's dictionary is still there too", lookup(fm.dictionary, "ductus")[AMBOSS] ~= nil)
                            check("no Wi-Fi hold is left", WifiSaver.holds.dictionary == nil and WifiSaver.holds.sync == nil)

                            -- Once: nothing is fetched again.
                            closeBoxes()
                            shown = {}
                            cp:getDictionary()
                            check("the row again: says it is already here, no download", dictDownloads() == base + 1
                                and shownText("already on this reader") ~= nil)
                            cp:syncBooks(false)
                            UIManager:scheduleIn(0.5, waitFor, function() return not CP.syncing end, 30, function()
                                check("Sync books by hand again: no second download", dictDownloads() == base + 1, tostring(dictDownloads() - base))

                                -- Deleted on purpose: no sync brings it back (the row would).
                                purge(installed_dir)
                                F.resetDictionaries()
                                check("deleted by the user: not due (it was fetched once), and gone from the list",
                                    not Dict.due(cp.settings) and not Dict.hasSpec() and not listed(fm.dictionary))
                                local gone = dictDownloads()
                                cp:syncBooks(false)
                                UIManager:scheduleIn(0.5, waitFor, function() return not CP.syncing end, 30, function()
                                    check("... and Sync books by hand does not fetch it again", dictDownloads() == gone, tostring(dictDownloads() - gone))

                                -- The row, from inside an open book, with the dictionary taken away first.
                                cp.settings.dict_general = nil
                                cp:save()
                                check("record cleared: due again", Dict.due(cp.settings) and next(lookup(fm.dictionary, "lantern")) == nil)
                                local plain = books .. "/Plain Novel.epub"
                                F.epub(plain, { title = "Plain Novel", subjects = { "Fantasy" } })
                                ReaderUI:showReader(plain)
                                waitFor(function() return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance.crossplay
                                    and ReaderUI.instance.dictionary end, 30, function(opened)
                                    check("a book is open", opened)
                                    if not opened then return finish() end
                                    local rui = ReaderUI.instance
                                    local rd = rui.dictionary
                                    rd:addToDictButtons({ id = "dict_fetch_test_button" })
                                    check("in the book: no English word yet", next(lookup(rd, "lantern")) == nil)
                                    shown = {}
                                    rui.crossplay:getDictionary()
                                    waitFor(function() return not CP.syncing and shownText("added") ~= nil end, 30, function(done)
                                        check("the row fetched it and said so", done, tostring(shownText("English dictionary") or ""))
                                        check("one more download", dictDownloads() == base + 2, tostring(dictDownloads() - base))
                                        check("answers in the open book at once, without a restart", lookup(rd, "lantern")[GENERAL] ~= nil)
                                        check("... and AMBOSS still does not answer there", lookup(rd, "ductus")[AMBOSS] == nil
                                            and lookup(rd, "stenosis")[AMBOSS] == nil and lookup(rd, "stenosis")[GENERAL] ~= nil)
                                        check("... the plugin buttons of the dictionary survived the rebuild", rd._dict_buttons.dict_fetch_test_button ~= nil)

                                        -- A reader that already has a dictionary of its own is left alone.
                                        purge(installed_dir)
                                        rui.crossplay.settings.dict_general = nil
                                        F.stardict(dict_root .. "/own", "own", OWN, { { "lantern", "OWN: a lamp" } })
                                        F.resetDictionaries()
                                        check("a dictionary of the user's own counts as one: not due", Dict.hasGeneral() and not Dict.hasSpec()
                                            and not Dict.due(rui.crossplay.settings))
                                        local state, text = Dict.stage(rui.crossplay)
                                        check("the stage leaves it alone, says so, downloads nothing", state == "ok"
                                            and text:find("Already", 1, true) ~= nil and dictDownloads() == base + 2, tostring(state) .. " " .. tostring(text))
                                        check("... and is not asked again", rui.crossplay.settings.dict_general
                                            and rui.crossplay.settings.dict_general.id == "present")
                                        purge(dict_root .. "/own")
                                        rui:onClose()
                                        finish()
                                    end)
                                end)
                                end)
                            end)
                        end)
                    end)
                end)
            end)
        end)
    end)
end)
