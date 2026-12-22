-- A held or selected measurement is shown converted in the highlight menu, headless, through KOReader's own
-- ReaderHighlight (the real crengine word under the finger, the real hold and release, the real menu) with an
-- invented book. Asir, Dec 22: "I highlight like 8km, 84F, or 5 meters per second or whatever and then it shows
-- the me the conversions?" (plugins/shelf.koplugin/shelf/items/calculator/reader.lua and units.lua)
--
-- 1. A held word that is part of a measurement gets the menu with the conversion as its title, not the
--    dictionary: the unit of "8 km", its number, "9km" in one piece, each piece of 84 F, the "per" of
--    "5 meters per second", "miles" after "twenty". The held word stays selected and the menu's own buttons
--    are the ones KOReader gives a word (same texts, same order), with Dictionary still looking the word up.
-- 2. What stays with the dictionary: a plain word, a word beside a measurement, the first word of a paragraph
--    whose neighbour above ends in a number ("... 2" / "Miles"), "foot" after "a", the 7 of "7 in the morning".
-- 3. A selection: "5 meters per second" dragged over gets the menu with the title; a drag over a line of prose
--    that holds a measurement gets the menu as it was, without one.
-- 4. The switch (Calculator's menu, setting shelf_units_in_books): off, a held unit opens the dictionary and a
--    selected measurement gets the plain menu. The control for the whole test: with the hooks taken off
--    (stock KOReader plus CrossPlay's own word hold) the same hold on "km" opens the dictionary.
-- 5. One log line per conversion shown, with the kind of measurement and no text of the book.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/units_hold_test.lua SHOTS 150
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local ReaderUI = require("apps/reader/readerui")
local Geom = require("ui/geometry")
local Screen = require("device").screen
local logger = require("logger")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-84s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "UNITS HOLD PASS\n" or ("UNITS HOLD FAIL " .. failed .. "\n"))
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
local UnitsReader = require("shelf/items/calculator/reader")
local SETTING = "shelf_units_in_books"
local DEG = "\194\176"

local unit_lines = {}
local orig_info = logger.info
logger.info = function(...)
    local first = ...
    if type(first) == "string" and first:find("Shelf UNITS:", 1, true) == 1 then unit_lines[#unit_lines + 1] = first end
    return orig_info(...)
end

UIManager:scheduleIn(2, function()
    G_reader_settings:delSetting(SETTING)
    G_reader_settings:delSetting("highlight_action_on_single_word")
    G_reader_settings:delSetting("default_highlight_action")
    -- As on the Verta (crossplay_reader_ux.lua): the menu opens by the selection, not in the middle of the screen.
    G_reader_settings:saveSetting("highlight_dialog_position", "gesture")
    local book = DataStorage:getDataDir() .. "/books/Units Novel.epub"
    require("util").makePath(DataStorage:getDataDir() .. "/books")
    -- Every paragraph begins with "Miles" and the one before it ends in its number: a held "Miles" must not
    -- read that number as its own.
    F.epub(book, { title = "Units Novel", subjects = { "Fiction" },
        text = "Miles ran 8 km at 84" .. DEG .. "F and then 5 meters per second for twenty miles to a lantern 9km off, "
            .. "past a lesion 12 x 10 x 6 mm wide, put a foot down at 7 in the morning" })
    ReaderUI:showReader(book)
    waitFor(function() return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance.highlight
        and ReaderUI.instance.shelf end, 30, function(opened)
        check("the book opened, with the shelf plugin", opened)
        if not opened then return finish() end
        local rui = ReaderUI.instance
        local hl, doc = rui.highlight, rui.document
        UIManager:scheduleIn(1.5, function()
            -- KOReader's first-run notices would cover the menu in the screenshots.
            local InfoMessage = require("ui/widget/infomessage")
            for _i = 1, 10 do
                local notice
                for _j, w in ipairs(UIManager._window_stack) do
                    if getmetatable(w.widget) == InfoMessage then notice = w.widget break end
                end
                if not notice then break end
                UIManager:close(notice)
            end
            check("the shelf plugin hooked the book's ReaderHighlight", hl._shelf_units == true)
            check("... and hooking it again changes nothing", UnitsReader.install(rui) == true)

            -- Where the words are, read off a grid: every place a word was found, top to bottom.
            local at, last = {}, {}
            for y = 150, 900, 6 do
                for x = 20, Screen:getWidth() - 20, 6 do
                    local pos = rui.view:screenToPageTransform(Geom:new{ x = x, y = y, w = 0, h = 0 })
                    local ok, w = pcall(doc.getWordFromPosition, doc, pos, true)
                    if ok and w and w.word and w.word ~= "" then
                        local g = Geom:new{ x = x + 4, y = y + 4, w = 0, h = 0 }
                        if not at[w.word] then at[w.word] = g end
                        last[w.word] = g
                    end
                end
            end
            doc:clearSelection()
            local pieces = {}
            for w in pairs(at) do pieces[#pieces + 1] = w end
            table.sort(pieces)
            io.stderr:write("WORDS " .. table.concat(pieces, " | ") .. "\n")
            -- 84 F: crengine may give it whole or in pieces; every piece that carries a digit, the sign or the F is held.
            local temp = {}
            for _i, w in ipairs(pieces) do
                if w:find("84", 1, true) or w == DEG or w == "F" or w == DEG .. "F" then temp[#temp + 1] = w end
            end
            local need = { "Miles", "ran", "8", "km", "5", "meters", "per", "second", "twenty", "miles", "lantern", "9km", "foot", "7", "12", "mm" }
            local missing = {}
            for _i, w in ipairs(need) do if not at[w] then missing[#missing + 1] = w end end
            check("the words are on the page", #missing == 0 and #temp > 0, "missing: " .. table.concat(missing, " ") .. " temperature pieces: " .. #temp)
            if #missing > 0 or #temp == 0 then return finish() end

            local looked = {}
            rui.dictionary.onLookupWord = function(_self, w) looked[#looked + 1] = w return true end

            local function closeMenu()
                if hl.highlight_dialog then
                    UIManager:close(hl.highlight_dialog)
                    hl.highlight_dialog = nil
                end
                hl:clear()
            end
            local function buttonTexts(dialog)
                local out = {}
                for _i, row in ipairs(dialog and dialog.buttons or {}) do
                    for _j, b in ipairs(row) do out[#out + 1] = tostring(b.text) end
                end
                return table.concat(out, " / ")
            end
            -- Press on `from`, slide to `to` if given, stay `held_s`, lift; then what happened.
            local function hold(from, to, held_s, cb, shot)
                looked = {}
                local lines_before = #unit_lines
                hl:onHold(nil, { ges = "hold", pos = from })
                if to then hl:onHoldPan(nil, { ges = "hold_pan", pos = to }) end
                UIManager:scheduleIn(held_s, function()
                    hl:onHoldRelease(nil, { ges = "hold_release", pos = to or from })
                    UIManager:scheduleIn(0.3, function()
                        local dialog = hl.highlight_dialog
                        UIManager:forceRePaint() -- the menu is painted (and placed by the selection) before it is judged
                        local res = { menu = dialog ~= nil, title = dialog and dialog.title or nil, dialog = dialog,
                            y = dialog and dialog.movable and dialog.movable.dimen and dialog.movable.dimen.y or nil,
                            buttons = buttonTexts(dialog), looked = looked[1], nlooked = #looked,
                            selected = hl.selected_text and hl.selected_text.text,
                            span = hl.selected_text and hl.selected_text.pos0
                                and doc:getTextFromXPointers(hl.selected_text.pos0, hl.selected_text.pos1, true),
                            logged = #unit_lines - lines_before, line = unit_lines[#unit_lines] }
                        if shot and os.getenv("KO_SHOTS") then
                            UIManager:forceRePaint()
                            Screen:shot(os.getenv("KO_SHOTS") .. "/" .. shot .. ".png")
                        end
                        cb(res)
                    end)
                end)
            end

            local steps = {}
            local function nextStep()
                closeMenu()
                local s = table.remove(steps, 1)
                if not s then
                    -- The verdict first: with KOReader's first-run notices closed (above) nothing is left on
                    -- screen once the book closes, and KOReader then stops before a later timer would run.
                    io.stderr:write(failed == 0 and "UNITS HOLD PASS\n" or ("UNITS HOLD FAIL " .. failed .. "\n"))
                    rui:onClose()
                    return UIManager:quit()
                end
                s()
            end
            local function add(fn) steps[#steps + 1] = fn end
            local plain_buttons

            -- The menu KOReader gives a word (a very long press), for the comparison of buttons below.
            add(function()
                hold(at.lantern, nil, 3.3, function(r)
                    check("control: a very long press on a plain word gets KOReader's menu, with no title", r.menu and r.title == nil and r.nlooked == 0,
                        tostring(r.title))
                    plain_buttons = r.buttons
                    check("... which has a Dictionary button", plain_buttons:find("Dictionary", 1, true) ~= nil, plain_buttons)
                    check("... and opens just under the held word", r.y ~= nil and r.y > at.lantern.y and r.y < at.lantern.y + 120,
                        tostring(r.y) .. " for a word at " .. at.lantern.y)
                    nextStep()
                end)
            end)

            -- 2. What stays with the dictionary ----------------------------------------------------------------
            add(function()
                hold(at.lantern, nil, 0.4, function(r)
                    check("a plain word opens the dictionary, as before", r.nlooked == 1 and r.looked == "lantern" and not r.menu, tostring(r.looked))
                    check("... and logs nothing", r.logged == 0)
                    nextStep()
                end)
            end)
            add(function()
                hold(at.ran, nil, 0.4, function(r)
                    check("a word beside a measurement ('ran' before '8 km') opens the dictionary", r.looked == "ran" and not r.menu, tostring(r.looked))
                    nextStep()
                end)
            end)
            add(function()
                -- the last "Miles" on the grid begins a paragraph that follows one ending in a number
                local w = doc:getWordFromPosition(rui.view:screenToPageTransform(last.Miles), true)
                local before = doc:getSelectedWordContext("Miles", 5, w.pos0, w.pos1)
                doc:clearSelection()
                check("(the paragraph before 'Miles' ends in a number)", type(before) == "string" and before:match("%d%s*$") ~= nil,
                    string.format("%q", tostring(before):sub(-12)))
                check("(... and crengine hands that number over with nothing between it and 'Miles')", UnitsReader ~= nil
                    and require("shelf/items/calculator/units").heldLines(before, "Miles", " ran") ~= nil, "without the block rule this would read as miles")
                local b, a = UnitsReader.neighbours(doc, w.pos0, w.pos1, 5)
                doc:clearSelection()
                check("the words read around 'Miles' stay inside its paragraph", b == "" and type(a) == "string" and a:find("ran 8 km", 1, true) ~= nil,
                    string.format("%q / %q", tostring(b), tostring(a)))
                hold(last.Miles, nil, 0.4, function(r)
                    check("'Miles' after a paragraph ending in a number is not that many miles: the dictionary",
                        r.nlooked == 1 and r.looked:match("^Miles%s*$") ~= nil and not r.menu, tostring(r.looked) .. " / " .. tostring(r.title))
                    nextStep()
                end)
            end)
            add(function()
                hold(at.foot, nil, 0.4, function(r)
                    check("'foot' after 'a' opens the dictionary", r.looked == "foot" and not r.menu, tostring(r.looked) .. " / " .. tostring(r.title))
                    nextStep()
                end)
            end)
            add(function()
                hold(at["7"], nil, 0.4, function(r)
                    check("the 7 of '7 in the morning' is not inches", not r.menu and r.title == nil, tostring(r.title))
                    nextStep()
                end)
            end)

            -- 1. A held word that is part of a measurement ---------------------------------------------------------
            add(function()
                hold(at.km, nil, 0.4, function(r)
                    check("hold on 'km' of '8 km': the menu, with the conversion as its title", r.menu and r.title == "8 km = 4.97 mi", tostring(r.title))
                    check("... and no dictionary", r.nlooked == 0, tostring(r.looked))
                    check("... it opens just under the held word, as KOReader's menu does", r.y ~= nil and r.y > at.km.y and r.y < at.km.y + 120,
                        tostring(r.y) .. " for a word at " .. at.km.y)
                    check("... the held word is still what is selected, in the book too", r.selected == "km" and r.span == "km", tostring(r.selected) .. " / " .. tostring(r.span))
                    check("... the menu's buttons are the ones KOReader gives a word, in the same order", r.buttons == plain_buttons, r.buttons)
                    check("... one log line, with the kind of measurement and no text of the book", r.logged == 1 and r.line:find("length", 1, true) ~= nil
                        and r.line:find("a held word", 1, true) ~= nil and not r.line:find("km", 1, true) and not r.line:find("8", 1, true), tostring(r.line))
                    -- the Dictionary button of that menu still looks the held word up
                    local pressed = false
                    for _i, row in ipairs(r.dialog.buttons) do
                        for _j, b in ipairs(row) do
                            if b.text == "Dictionary" and not pressed then
                                pressed = true
                                b.callback()
                            end
                        end
                    end
                    check("... and its Dictionary button looks the held word up", pressed and looked[1] == "km", tostring(looked[1]))
                    nextStep()
                end, "units-held-km")
            end)
            if at["km "] then
                add(function()
                    hold(at["km "], nil, 0.4, function(r)
                        check("hold where crengine gives the word with the space after it ('km '): the same title",
                            r.menu and r.title == "8 km = 4.97 mi" and r.nlooked == 0, string.format("%q / %s", tostring(r.selected), tostring(r.title)))
                        nextStep()
                    end)
                end)
            end
            add(function()
                hold(at["8"], nil, 0.4, function(r)
                    check("hold on the number of '8 km': the same title", r.menu and r.title == "8 km = 4.97 mi" and r.nlooked == 0, tostring(r.title))
                    nextStep()
                end)
            end)
            add(function()
                hold(at["9km"], nil, 0.4, function(r)
                    check("hold on '9km' written in one piece", r.menu and r.title == "9 km = 5.59 mi" and r.nlooked == 0, tostring(r.title))
                    nextStep()
                end)
            end)
            for _i, piece in ipairs(temp) do
                add(function()
                    hold(at[piece], nil, 0.4, function(r)
                        check("hold on '" .. piece .. "' of 84 F", r.menu and r.title == "84 " .. DEG .. "F = 28.9 " .. DEG .. "C" and r.nlooked == 0, tostring(r.title))
                        check("... logged as a temperature", r.logged == 1 and r.line:find("temperature", 1, true) ~= nil, tostring(r.line))
                        nextStep()
                    end, "units-held-" .. _i .. "-of-84F")
                end)
            end
            add(function()
                hold(at.per, nil, 0.4, function(r)
                    check("hold on 'per' of '5 meters per second'", r.menu and r.title == "5 m/s = 11.2 mph = 18 km/h" and r.nlooked == 0, tostring(r.title))
                    nextStep()
                end)
            end)
            add(function()
                hold(at.miles, nil, 0.4, function(r)
                    check("hold on 'miles' after 'twenty'", r.menu and r.title == "20 mi = 32.2 km" and r.nlooked == 0, tostring(r.title))
                    nextStep()
                end)
            end)

            -- 3. A selection -----------------------------------------------------------------------------------------
            add(function()
                hold(at["5"], at.second, 0.4, function(r)
                    check("'5 meters per second' dragged over: the menu, with the conversion as its title",
                        r.menu and r.title == "5 m/s = 11.2 mph = 18 km/h" and r.nlooked == 0, tostring(r.selected) .. " / " .. tostring(r.title))
                    check("... the buttons are KOReader's", r.buttons == plain_buttons, r.buttons)
                    check("... logged as a selection", r.logged == 1 and r.line:find("speed; a selection", 1, true) ~= nil, tostring(r.line))
                    nextStep()
                end, "units-selected-speed")
            end)
            add(function()
                -- numbers that share a unit: all of them on one line (the third used to be left out)
                hold(at["12"], at.mm, 0.4, function(r)
                    check("'12 x 10 x 6 mm' dragged over: the three sides converted on one line",
                        r.menu and r.title == "12 \195\151 10 \195\151 6 mm = 0.472 \195\151 0.394 \195\151 0.236 in" and r.nlooked == 0,
                        tostring(r.selected) .. " / " .. tostring(r.title))
                    check("... the buttons are KOReader's", r.buttons == plain_buttons, r.buttons)
                    nextStep()
                end, "units-selected-list")
            end)
            add(function()
                hold(at.ran, at.meters, 0.4, function(r)
                    check("a line of prose that holds measurements gets the menu as it was, with no title", r.menu and r.title == nil and r.logged == 0,
                        tostring(r.selected) .. " / " .. tostring(r.title))
                    nextStep()
                end)
            end)

            -- 4. The switch, and the control ---------------------------------------------------------------------------
            add(function()
                G_reader_settings:saveSetting(SETTING, false)
                hold(at.km, nil, 0.4, function(r)
                    check("switched off: a held 'km' opens the dictionary", r.looked == "km" and not r.menu and r.logged == 0, tostring(r.looked) .. " / " .. tostring(r.title))
                    nextStep()
                end)
            end)
            add(function()
                hold(at["5"], at.second, 0.4, function(r)
                    check("switched off: a selected measurement gets the plain menu", r.menu and r.title == nil and r.logged == 0, tostring(r.title))
                    G_reader_settings:delSetting(SETTING)
                    nextStep()
                end)
            end)
            add(function()
                hold(at.km, nil, 0.4, function(r)
                    check("switched on again: the conversion is back", r.menu and r.title == "8 km = 4.97 mi", tostring(r.title))
                    nextStep()
                end)
            end)
            add(function()
                -- the three hooks off this book's ReaderHighlight: KOReader's own methods (CrossPlay's word hold is put back)
                hl.onHoldRelease, hl.lookupDictWord, hl.onShowHighlightMenu, hl._shelf_units = nil, nil, nil, nil
                hl.onHold, hl._cp_wordhold = nil, nil
                require("crossplay_wordhold").install(rui)
                hold(at.km, nil, 0.4, function(r)
                    check("control (without the hooks): the same hold on 'km' opens the dictionary", r.looked == "km" and not r.menu, tostring(r.looked))
                    check("... and they go back on", UnitsReader.install(rui) == true and hl._shelf_units == true)
                    nextStep()
                end)
            end)
            add(function()
                hold(at.km, nil, 0.4, function(r)
                    check("hooked again: the conversion is back", r.menu and r.title == "8 km = 4.97 mi" and r.nlooked == 0, tostring(r.title))
                    nextStep()
                end)
            end)
            nextStep()
        end)
    end)
end)
