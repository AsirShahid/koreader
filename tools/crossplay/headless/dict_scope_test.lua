-- AMBOSS Medical Terms only in AMBOSS books and medically tagged books (crossplay_dict.lua), headless, with small
-- StarDict fixtures and fixture EPUBs, through KOReader's own ReaderDictionary and the real sdcv:
--   * a plain novel: the general dictionary answers, AMBOSS does not (a word only AMBOSS knows finds nothing, a word
--     both know shows the general definition only), even with AMBOSS among the book's preferred dictionaries;
--   * a novel tagged "Comedic Fantasy" is not a medical book ("comedic" holds "medic");
--   * a book with a medical dc:subject tag, and a book in <books>/AMBOSS: both dictionaries answer;
--   * nothing is written to the settings (global dicts_disabled, the book's disabled_dicts, enabled_dict_names);
--   * one log line per book open, saying why;
--   * sdcv is not even asked for AMBOSS (names filtered), a lookup with no names drops AMBOSS from the answer;
--   * the library (no book open) still shows every dictionary.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/dict_scope_test.lua SHOTS 150
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local FM = require("apps/filemanager/filemanager")
local ReaderUI = require("apps/reader/readerui")
local Event = require("ui/event")
local logger = require("logger")
local util = require("util")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-76s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "DICTSCOPE PASS\n" or ("DICTSCOPE FAIL " .. failed .. "\n"))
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
local Store = require("amboss_store")

local AMBOSS = "AMBOSS Medical Terms"
local GENERAL = "Test English Dictionary"

-- The log lines "CrossPlay DICT: ..." as they are written.
local dict_lines = {}
local orig_info = logger.info
logger.info = function(...)
    local first = ...
    if type(first) == "string" and first:find("CrossPlay DICT:", 1, true) == 1 then dict_lines[#dict_lines + 1] = first end
    return orig_info(...)
end

UIManager:scheduleIn(2, function()
    local fm = FM.instance
    local cp = fm and fm.crossplay
    check("CrossPlay is loaded in the library", cp ~= nil)
    if not cp then return finish() end

    -- Which tags are medical -------------------------------------------------------------------------------
    check("tag: Medical", Dict.medicalTag("Medical") == "Medical")
    check("tag: the first medical one of several (line breaks)", Dict.medicalTag("Fiction\nMedicine\nHumour") == "Medicine")
    check("tag: commas and semicolons", Dict.medicalTag("Pharmacology; Medical Imaging, Health") == "Medical Imaging")
    check("tag: Biomedical and Paramedic count", Dict.medicalTag("Biomedical Engineering") ~= nil and Dict.medicalTag("Paramedic") ~= nil)
    check("tag: Comedic Fantasy does not", Dict.medicalTag("Comedic Fantasy") == nil)
    check("tag: Fantasy, Science Fiction, nothing", Dict.medicalTag("Fantasy\nScience Fiction") == nil
        and Dict.medicalTag("") == nil and Dict.medicalTag(nil) == nil)

    -- Dictionaries: AMBOSS's and a general one, written where KOReader looks, and the list refreshed.
    local dict_root = Dict.dictRoot()
    F.stardict(dict_root .. "/amboss-terms", "amboss-terms", AMBOSS, {
        { "stenosis", "AMBOSS: narrowing of a vessel" }, { "ductus", "AMBOSS: a duct" } })
    F.stardict(dict_root .. "/test-english", "test-english", GENERAL, {
        { "stenosis", "GENERAL: a narrowing" }, { "lantern", "GENERAL: a lamp in a case" } })
    F.resetDictionaries()
    local names = {}
    for _i, d in ipairs(Dict.installed()) do names[d.bookname] = true end
    check("fixture dictionaries are installed", names[AMBOSS] and names[GENERAL])

    local function lookup(rui, word, dict_names)
        local rd = rui and rui.dictionary or fm.dictionary
        local res = rd:startSdcv(word, dict_names or rd.enabled_dict_names, false)
        local by = {}
        for _i, r in ipairs(res) do
            if not r.no_result then by[r.dict] = r.definition end
        end
        return by
    end

    -- The library: no book open, every dictionary answers.
    local lib = lookup(nil, "stenosis")
    check("library: both dictionaries answer (no book, nothing left out)", lib[AMBOSS] ~= nil and lib[GENERAL] ~= nil)

    -- Fixture books -------------------------------------------------------------------------------------------
    local books = DataStorage:getDataDir() .. "/books"
    cp.settings.books_dir = books
    cp:save()
    local amboss_dir = Store.ambossDir()
    check("the AMBOSS folder is <books>/AMBOSS", amboss_dir == books .. "/AMBOSS", amboss_dir)
    util.makePath(amboss_dir .. "/Unit 1")
    local plain = books .. "/Plain Novel.epub"
    local comedic = books .. "/Comedic Novel.epub"
    local medical = books .. "/Medical Novel.epub"
    local ambook = amboss_dir .. "/Unit 1/Heart Failure--r1.epub"
    F.epub(plain, { title = "Plain Novel", subjects = { "Fantasy", "Fiction" } })
    F.epub(comedic, { title = "Comedic Novel", subjects = { "Fantasy", "Comedic Fantasy" } })
    F.epub(medical, { title = "Medical Novel", subjects = { "Fiction", "Medicine" } })
    F.epub(ambook, { title = "Heart Failure", subjects = {} })

    local dicts_disabled_before = util.tableDeepCopy(G_reader_settings:readSetting("dicts_disabled") or {})

    local function openBook(path, cb)
        local lines_before = #dict_lines
        ReaderUI:showReader(path)
        waitFor(function() return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance.crossplay
            and #dict_lines > lines_before end, 30, function(opened)
            check("opened " .. path:match("[^/]+$"), opened)
            if not opened then return finish() end
            cb(ReaderUI.instance, dict_lines[#dict_lines], #dict_lines - lines_before)
        end)
    end
    local function closeBook(rui, next_step)
        rui:onClose()
        waitFor(function() return ReaderUI.instance == nil end, 20, function() UIManager:scheduleIn(0.5, next_step) end)
    end

    local function amboss_book(rui, label)
        local both = lookup(rui, "stenosis")
        check(label .. ": a word both know shows both definitions", both[AMBOSS] ~= nil and both[GENERAL] ~= nil)
        check(label .. ": a word only AMBOSS knows is answered", lookup(rui, "ductus")[AMBOSS] ~= nil)
        check(label .. ": the general dictionary answers a plain word", lookup(rui, "lantern")[GENERAL] ~= nil)
    end

    -- 1. The plain novel --------------------------------------------------------------------------------------
    openBook(plain, function(rui, line, nlines)
        check("plain: one log line for the open", nlines == 1, tostring(nlines))
        check("plain: log says AMBOSS off, no medical tag", line == "CrossPlay DICT: AMBOSS off (no medical tag)", line)
        io.stderr:write("plain keywords: " .. tostring(rui.doc_props and rui.doc_props.keywords) .. "\n")
        local rd = rui.dictionary
        local both = lookup(rui, "stenosis")
        check("plain: a word both know shows the general definition only", both[GENERAL] ~= nil and both[AMBOSS] == nil)
        check("plain: a word only AMBOSS knows finds nothing", next(lookup(rui, "ductus")) == nil)
        check("plain: the general dictionary answers a plain word", lookup(rui, "lantern")[GENERAL] ~= nil)
        check("plain: fuzzy lookup of an AMBOSS-only word finds nothing either",
            next((function()
                local by = {}
                for _i, r in ipairs(rd:startSdcv("ductu", rd.enabled_dict_names, true)) do if not r.no_result then by[r.dict] = true end end
                return by
            end)()) == nil)

        -- Nothing is changed in the settings: the decision is made at lookup time.
        local has_amboss = false
        for _i, n in ipairs(rd.enabled_dict_names) do if n == AMBOSS then has_amboss = true end end
        check("plain: enabled_dict_names is untouched (presets are built from it)", has_amboss)
        rui:handleEvent(Event:new("SaveSettings"))
        check("plain: the book's disabled_dicts is empty and nothing was saved to its sidecar",
            next(rd.doc_disabled_dicts or {}) == nil and rui.doc_settings:readSetting("disabled_dicts") == nil)
        local now_disabled = G_reader_settings:readSetting("dicts_disabled") or {}
        check("plain: the global dicts_disabled is unchanged", next(now_disabled) == next(dicts_disabled_before)
            and util.tableSize(now_disabled) == util.tableSize(dicts_disabled_before))

        -- AMBOSS starred for this book: still left out.
        rd.preferred_dictionaries = { AMBOSS }
        rd:updateSdcvDictNamesOptions()
        check("plain: with AMBOSS preferred it is first in the list ...", rd.enabled_dict_names[1] == AMBOSS)
        check("... and still finds nothing for its own word", next(lookup(rui, "ductus")) == nil)
        check("... and the general definition is the one shown", lookup(rui, "stenosis")[AMBOSS] == nil)
        rd.preferred_dictionaries = {}
        rd:updateSdcvDictNamesOptions()

        -- What sdcv is asked: the hook is put back on a spy.
        rd._cp_dict_hooked, rd.rawSdcv = nil, nil
        local asked, calls = nil, 0
        local class_raw = rd.rawSdcv
        rd.rawSdcv = function(self, words, dict_names, fuzzy, msg)
            calls = calls + 1
            asked = dict_names and table.concat(dict_names, "|") or "<all>"
            return class_raw(self, words, dict_names, fuzzy, msg)
        end
        Dict.install(rui)
        lookup(rui, "stenosis", { AMBOSS, GENERAL })
        check("plain: sdcv is asked for the general dictionary only", asked == GENERAL, tostring(asked))
        calls = 0
        local only = lookup(rui, "stenosis", { AMBOSS })
        check("plain: asked for AMBOSS alone, sdcv is not called and nothing is found", calls == 0 and next(only) == nil,
            "calls=" .. calls)
        local _c, raw = rd:rawSdcv({ "stenosis" }, nil, false)
        local seen = {}
        for _i, per_word in ipairs(raw or {}) do for _j, r in ipairs(per_word) do seen[r.dict] = true end end
        check("plain: a lookup with no names (every dictionary) drops AMBOSS from the answer",
            seen[GENERAL] and not seen[AMBOSS])

        -- The real path: a tap on a word, through onLookupWord, shows one result window with the general entry.
        rd.rawSdcv, rd._cp_dict_hooked = nil, nil
        Dict.install(rui)
        rd:onLookupWord("stenosis", true)
        waitFor(function() return rd.dict_window ~= nil end, 15, function(shown)
            check("plain: onLookupWord shows the result window", shown)
            local res = shown and rd.dict_window.results or {}
            local names_shown = {}
            for _i, r in ipairs(res) do names_shown[#names_shown + 1] = r.dict end
            check("plain: ... with the general dictionary's entry only", #res == 1 and res[1].dict == GENERAL,
                table.concat(names_shown, ", "))
            if shown then UIManager:close(rd.dict_window) end
            rd.dict_window = nil
            closeBook(rui, function()
                -- 2. A novel tagged Comedic Fantasy ---------------------------------------------------------------
                openBook(comedic, function(rui2, line2)
                    check("comedic: log says AMBOSS off", line2 == "CrossPlay DICT: AMBOSS off (no medical tag)", line2)
                    check("comedic: AMBOSS does not answer", next(lookup(rui2, "ductus")) == nil)
                    closeBook(rui2, function()
                        -- 3. A book with a medical tag ---------------------------------------------------------
                        openBook(medical, function(rui3, line3)
                            io.stderr:write("medical keywords: " .. tostring(rui3.doc_props and rui3.doc_props.keywords) .. "\n")
                            check("medical: log says AMBOSS on, with the tag", line3 == "CrossPlay DICT: AMBOSS on (tag Medicine)", line3)
                            amboss_book(rui3, "medical")
                            closeBook(rui3, function()
                                -- 4. An AMBOSS book ---------------------------------------------------------
                                openBook(ambook, function(rui4, line4)
                                    check("AMBOSS book: log says AMBOSS on, AMBOSS book",
                                        line4 == "CrossPlay DICT: AMBOSS on (AMBOSS book)", line4)
                                    amboss_book(rui4, "AMBOSS book")
                                    closeBook(rui4, function()
                                        local back = lookup(nil, "stenosis")
                                        check("back in the library: both dictionaries answer again",
                                            back[AMBOSS] ~= nil and back[GENERAL] ~= nil)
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
