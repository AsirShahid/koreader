-- A held word opens the dictionary, headless, through KOReader's own ReaderHighlight (its real hold timer, the
-- real crengine word under the finger and the real sdcv) with an invented book and dictionary.
--
-- 1. The settings step (crossplay_reader_ux.lua rev 2): the rev 1 default highlight_long_hold_threshold_s = 1.3 is
--    taken back, a threshold the reader chose is left alone, a fresh install never gets 1.3, it runs once.
-- 2. The hold timer: with 1.3 s a word held 1.7 s gets the highlight menu (the control); after the step the same
--    hold looks the word up; KOReader's own very long press (3 s) still gives the menu.
-- 3. Hyphenated terms (crossplay_wordhold.lua). Stock KOReader as the control: a hold on "QRS-B7" selects "QRS",
--    and a drag from QRS to B7 gets the menu. With the hook: a hold on either half or on the hyphen selects and
--    looks up the whole term, and not the last word of the paragraph before it (the dictionary has an entry for
--    that run-together too); a term half inside a link is read whole; "well" in "well-lit" (no entry for the whole) stays "well"; a plain word asks
--    sdcv nothing extra; a drag inside the term looks it up; a drag over two words gets the menu; and with
--    "Dictionary on single word selection" off the menu comes as KOReader has it.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/word_hold_test.lua SHOTS 150
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local ReaderUI = require("apps/reader/readerui")
local Geom = require("ui/geometry")
local Screen = require("device").screen
local logger = require("logger")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-76s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "WORDHOLD PASS\n" or ("WORDHOLD FAIL " .. failed .. "\n"))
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
local ReaderUX = require("crossplay_reader_ux")
local WordHold = require("crossplay_wordhold")
local Dict = require("crossplay_dict")

local KEY = "highlight_long_hold_threshold_s"
local VERTA = { model = "PB635", isPocketBook = function() return true end }
local function state(rev, threshold)
    G_reader_settings:saveSetting("crossplay_reader_ux_rev", rev)
    if threshold == nil then G_reader_settings:delSetting(KEY) else G_reader_settings:saveSetting(KEY, threshold) end
end

local wordhold_lines = {}
local orig_info = logger.info
logger.info = function(...)
    local first = ...
    if type(first) == "string" and first:find("CrossPlay WORDHOLD:", 1, true) == 1 then wordhold_lines[#wordhold_lines + 1] = first end
    return orig_info(...)
end

UIManager:scheduleIn(2, function()
    -- 1. The settings step ---------------------------------------------------------------------------------------
    state(nil, nil)
    G_reader_settings:delSetting("cre_partial_rerendering")
    G_reader_settings:delSetting("highlight_dialog_position")
    check("fresh Verta: the step runs", ReaderUX.install(VERTA) == true)
    check("fresh Verta: no long-hold threshold is written (KOReader's 3 s stays)", G_reader_settings:readSetting(KEY) == nil)
    check("fresh Verta: the other two defaults are written",
        G_reader_settings:readSetting("cre_partial_rerendering") == false
        and G_reader_settings:readSetting("highlight_dialog_position") == "gesture")
    check("fresh Verta: marked with the current revision", G_reader_settings:readSetting("crossplay_reader_ux_rev") == ReaderUX.REV)
    check("it runs once", ReaderUX.install(VERTA) == false)

    state(1, 2.0)
    ReaderUX.install(VERTA)
    check("a threshold he chose himself (2.0 s) is left alone", G_reader_settings:readSetting(KEY) == 2.0)

    state(2, 1.3)
    check("(a later revision's step still runs from rev 2)", ReaderUX.REV == 2 or ReaderUX.install(VERTA) == true)
    check("1.3 s chosen after rev 2 is his choice and stays", G_reader_settings:readSetting(KEY) == 1.3)

    state(1, 1.3)
    check("not a PocketBook: nothing is touched", ReaderUX.install({ model = "emu", isPocketBook = function() return false end }) == false
        and G_reader_settings:readSetting(KEY) == 1.3)

    -- What is one word for the dictionary.
    check("one word: QRS-B7, B7, and a Greek letter joined by U+2011", WordHold.oneToken("QRS-B7") and WordHold.oneToken("B7")
        and WordHold.oneToken("QRS\226\128\145\206\177"))
    check("not one word: two words, a no-break space, nothing, only a hyphen, a line of 60 letters",
        not WordHold.oneToken("lantern road") and not WordHold.oneToken("QRS\194\160B7") and not WordHold.oneToken("")
        and not WordHold.oneToken("-") and not WordHold.oneToken(string.rep("a", 60)) and not WordHold.oneToken(nil))

    -- An invented dictionary and book ----------------------------------------------------------------------------
    F.stardict(Dict.dictRoot() .. "/test-english", "test-english", "Test English Dictionary", {
        { "qrs-b7", "the whole term" }, { "1qrs-b7", "two blocks run together" }, { "lmn-k4", "half in a link" }, { "qrs", "one half" }, { "lantern", "a lamp in a case" }, { "well", "in a good way" } })
    F.resetDictionaries()
    local book = DataStorage:getDataDir() .. "/books/Hold Novel.epub"
    require("util").makePath(DataStorage:getDataDir() .. "/books")
    F.epub(book, { title = "Hold Novel", subjects = { "Fiction" },
        -- Every paragraph begins with the term and the one before it ends in a digit: as in a list of terms, the
        -- word before the term is in another block and must not be read into it.
        -- LMN-K4 is half inside a link and half after it, as "HLA" linked in "HLA-DR5" is.
        text = '<a href="#z">QRS-B7</a>, e.g., <a href="#y">LMN</a><span>-K4</span> the lantern by a well-lit road' })
    ReaderUI:showReader(book)
    waitFor(function() return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance.highlight
        and ReaderUI.instance.crossplay end, 30, function(opened)
        check("the book opened", opened)
        if not opened then return finish() end
        local rui = ReaderUI.instance
        local hl, doc = rui.highlight, rui.document
        UIManager:scheduleIn(1.5, function()
            check("CrossPlay hooked the book's ReaderHighlight", hl._cp_wordhold == true)

            -- Where the words are: the first paragraph line, read off a grid.
            local at = {}
            for y = 246, 500, 6 do -- the second paragraph: there is a paragraph before the term
                for x = 20, Screen:getWidth() - 20, 6 do
                    local pos = rui.view:screenToPageTransform(Geom:new{ x = x, y = y, w = 0, h = 0 })
                    local ok, w = pcall(doc.getWordFromPosition, doc, pos, true)
                    if ok and w and w.word and not at[w.word] then at[w.word] = Geom:new{ x = x + 4, y = y + 4, w = 0, h = 0 } end
                end
                if at.road and at.QRS then break end
            end
            doc:clearSelection()
            local all = at.QRS and at["-"] and at.B7 and at.LMN and at.K4 and at.lantern and at.well and at.road and true or false
            check("the words are on the page: QRS, -, B7, LMN, K4, lantern, well, road", all)
            if not all then return finish() end
            local before = doc:getPrevVisibleWordStart(doc:getWordFromPosition(rui.view:screenToPageTransform(at.QRS), true).pos0)
            check("the term under test begins a paragraph that follows another", before ~= nil)
            doc:clearSelection()

            local looked, menus = {}, 0
            rui.dictionary.onLookupWord = function(_self, w) looked[#looked + 1] = w return true end
            local sdcv_calls = 0
            local start_sdcv = rui.dictionary.startSdcv
            rui.dictionary.startSdcv = function(self, ...) sdcv_calls = sdcv_calls + 1 return start_sdcv(self, ...) end

            -- Stock KOReader for the controls: the instance hooks off, back on with install().
            local function hook(on)
                hl.onHold, hl.onHoldRelease, hl._cp_wordhold = nil, nil, nil
                if on then WordHold.install(rui) end
                hl.onShowHighlightMenu = function() menus = menus + 1 end
            end

            -- Press on `from`, stay `held_s` after KOReader has seen the hold (sliding to `to` first), lift.
            -- `shot`: the page as it is while the finger is down, for a look at what is greyed.
            local function hold(from, to, held_s, cb, shot)
                looked, menus, sdcv_calls = {}, 0, 0
                hl:onHold(nil, { ges = "hold", pos = from })
                if to then hl:onHoldPan(nil, { ges = "hold_pan", pos = to }) end
                UIManager:scheduleIn(held_s, function()
                    if shot and os.getenv("KO_SHOTS") then
                        UIManager:forceRePaint()
                        Screen:shot(os.getenv("KO_SHOTS") .. "/" .. shot .. ".png")
                    end
                    local res = { long = hl.long_hold_reached == true, sdcv = sdcv_calls,
                        selected = hl.selected_text and hl.selected_text.text,
                        span = hl.selected_text and hl.selected_text.pos0
                            and doc:getTextFromXPointers(hl.selected_text.pos0, hl.selected_text.pos1, true),
                        boxes = hl.selected_text and hl.selected_text.sboxes and #hl.selected_text.sboxes or 0 }
                    hl:onHoldRelease(nil, { ges = "hold_release", pos = to or from })
                    UIManager:scheduleIn(0.3, function()
                        res.looked, res.nlooked, res.menus = looked[1], #looked, menus
                        hl:clear()
                        cb(res)
                    end)
                end)
            end

            local steps = {}
            local function nextStep()
                local s = table.remove(steps, 1)
                if not s then
                    rui:onClose()
                    return UIManager:scheduleIn(0.8, finish)
                end
                s()
            end
            local function add(fn) steps[#steps + 1] = fn end

            -- 2. The hold timer --------------------------------------------------------------------------------
            add(function()
                hook(true)
                state(1, 1.3)
                hold(at.lantern, nil, 1.7, function(r)
                    check("control (rev 1, 1.3 s): a word held 1.7 s gets the highlight menu, not the dictionary",
                        r.long and r.menus == 1 and r.nlooked == 0, string.format("menus=%d looked=%d", r.menus, r.nlooked))
                    check("rev 1 with 1.3 s: the step runs", ReaderUX.install(VERTA) == true)
                    check("rev 1 with 1.3 s: the threshold is taken back", G_reader_settings:readSetting(KEY) == nil)
                    nextStep()
                end)
            end)
            add(function()
                hold(at.lantern, nil, 1.7, function(r)
                    check("the same 1.7 s hold opens the dictionary on that word", r.nlooked == 1 and r.looked == "lantern", tostring(r.looked))
                    check("... and shows no highlight menu", r.menus == 0 and not r.long)
                    check("... and a plain word asks sdcv nothing extra", r.sdcv == 0, tostring(r.sdcv))
                    nextStep()
                end)
            end)
            add(function()
                hold(at.lantern, nil, 3.3, function(r)
                    check("held past KOReader's 3 s: the highlight menu, for the one word", r.long and r.menus == 1 and r.nlooked == 0,
                        string.format("menus=%d looked=%d", r.menus, r.nlooked))
                    nextStep()
                end)
            end)

            -- 3. Hyphenated terms ------------------------------------------------------------------------------
            add(function()
                hook(false)
                hold(at.QRS, nil, 0.4, function(r)
                    check("control (stock): a hold on QRS-B7 looks up the half under the finger", r.looked == "QRS" and r.menus == 0, tostring(r.looked))
                    nextStep()
                end)
            end)
            add(function()
                hold(at.QRS, at.B7, 0.4, function(r)
                    check("control (stock): a drag from QRS to B7 selects the term and gets the menu, no dictionary",
                        r.selected == "QRS-B7" and r.menus == 1 and r.nlooked == 0, string.format("%s menus=%d looked=%d", tostring(r.selected), r.menus, r.nlooked))
                    hook(true)
                    nextStep()
                end)
            end)
            for _i, part in ipairs({ "QRS", "B7", "-" }) do
                add(function()
                    local lines_before = #wordhold_lines
                    hold(at[part], nil, 0.4, function(r)
                        check("hold on '" .. part .. "': the whole term is looked up", r.nlooked == 1 and r.looked == "QRS-B7" and r.menus == 0, tostring(r.looked))
                        check("hold on '" .. part .. "': the selection is the whole term (its text, its span in the book, a box)",
                            r.selected == "QRS-B7" and r.span == "QRS-B7" and r.boxes >= 1, tostring(r.selected) .. " / " .. tostring(r.span))
                        check("hold on '" .. part .. "': one log line, with lengths and no text",
                            #wordhold_lines == lines_before + 1 and not wordhold_lines[#wordhold_lines]:find("QRS", 1, true), wordhold_lines[#wordhold_lines])
                        nextStep()
                    end, "wordhold-held-" .. (part == "-" and "hyphen" or part))
                end)
            end
            for _i, part in ipairs({ "LMN", "K4" }) do
                add(function()
                    hold(at[part], nil, 0.4, function(r)
                        check("hold on '" .. part .. "' of a term half inside a link: the whole term", r.looked == "LMN-K4" and r.selected == "LMN-K4"
                            and r.span == "LMN-K4" and r.menus == 0, tostring(r.looked) .. " / " .. tostring(r.span))
                        nextStep()
                    end)
                end)
            end
            add(function()
                hold(at.well, nil, 0.4, function(r)
                    check("'well' in well-lit (no entry for the whole): the held word, as KOReader has it", r.looked == "well" and r.selected == "well" and r.menus == 0,
                        tostring(r.looked) .. " / " .. tostring(r.selected))
                    check("... its span in the book is still the held word", r.span == "well")
                    check("... and the dictionary was asked once about the whole", r.sdcv == 1, tostring(r.sdcv))
                    nextStep()
                end, "wordhold-held-well")
            end)
            add(function()
                hold(at.QRS, at.B7, 0.4, function(r)
                    check("a drag from QRS to B7 opens the dictionary on the term", r.nlooked == 1 and r.looked == "QRS-B7" and r.menus == 0,
                        string.format("%s menus=%d", tostring(r.looked), r.menus))
                    nextStep()
                end)
            end)
            add(function()
                hold(at.QRS, at.B7, 2.0, function(r)
                    check("... also when the drag took two seconds", r.nlooked == 1 and r.looked == "QRS-B7" and r.menus == 0)
                    nextStep()
                end)
            end)
            add(function()
                hold(at.lantern, at.road, 0.4, function(r)
                    check("a drag over several words gets the highlight menu, no dictionary", r.menus == 1 and r.nlooked == 0,
                        string.format("%s menus=%d looked=%d", tostring(r.selected), r.menus, r.nlooked))
                    nextStep()
                end)
            end)
            add(function()
                G_reader_settings:saveSetting("highlight_action_on_single_word", true)
                hold(at.QRS, nil, 0.4, function(r)
                    check("'Dictionary on single word selection' off: the menu, on the half KOReader selected", r.menus == 1 and r.nlooked == 0 and r.selected == "QRS" and r.sdcv == 0,
                        string.format("%s menus=%d sdcv=%d", tostring(r.selected), r.menus, r.sdcv))
                    G_reader_settings:delSetting("highlight_action_on_single_word")
                    nextStep()
                end)
            end)
            nextStep()
        end)
    end)
end)
