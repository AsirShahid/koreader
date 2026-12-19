--[[--
Search in a book that keeps the reader's place (Asir, Dec 19: "Right now it's somewhat unintuitive and I'm kinda
scared of using it because it feels like I'll lose my place in the book").

KOReader's own search: a box whose buttons are Cancel / All / ◁ / ▷, where ◁ and ▷ turn to another page at once;
then a row of eight symbols across the middle of the page, of which the fourth (a circular arrow) is the way back;
a tap anywhere else closes the row and leaves the reader on the page the search went to, with nothing on screen
that says where they were.

Here, on the open book's ReaderSearch (KOReader's file is untouched, and the search itself is still KOReader's
findAllText):

  1. The box says "Search in this book" and "Your place, page N, is kept.", with Cancel, Options and Search.
     The four switches (case, whole words, accents, regular expression) are behind Options, shown at once when
     one of them is on.
  2. Search never turns a page. It lists every result in the order of the book, with the reader's own place as
     a row among them ("Your place", its page on the right), and opens on that row. Under the list, always on
     screen: "Back to page N".
  3. A tap on a result shows its page with the result marked and a bar that is kept clear of it:
         ‹ Previous | 3 of 38 · List | Next ›
         Back to page N | Stay here
     The page buttons go to the next and the previous result.
  4. Every way out is named. "Back to page N" returns and leaves no trace. "Stay here" (and a tap outside the
     bar, Back or Home) keeps the new page, says how to return ("Swipe right to go back to page N.") and keeps
     the old place in KOReader's location history, which is what that swipe uses.

The list, the bar and the ways out are crossplay_place.lua, which the bookmarks use too. Text selected in the
book and sent to Search goes straight to the list. A fixed-layout book (PDF) gets the same,
by pages. Switch: the first row of KOReader's "Fulltext search settings" (on); off gives KOReader's own search
back, and it also takes over by itself when something here fails. A turn of the reader while the list or the bar
is up waits until they are closed, as with KOReader's own lists inside a book (contents, bookmarks). Nothing of
the search text goes to the log, only its length.
]]
local CheckButton = require("ui/widget/checkbutton")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local Utf8Proc = require("ffi/utf8proc")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")
local T = require("ffi/util").template
local Device = require("device")
local Place = require("crossplay_place")
local Screen = Device.screen

local Search = {
    SETTING = "crossplay_search_simple", -- nil or true: this search; false: KOReader's own
    MARKER = Place.MARKER, -- before "Your place" in the list
    BACK = Place.BACK, -- before "Back to page N"
}

function Search.enabled()
    return G_reader_settings:nilOrTrue(Search.SETTING)
end

local shown, shorten = Place.shown, Place.shorten
local closeWidgets, finish

-- One search, from the moment the box or the list comes up until the reader is back in the book: a visit of
-- crossplay_place.lua (origin, moved, pushed, index), with what the search adds to it. What outlives it: results,
-- hash and query of the last search, for "Last fulltext search results".
local function state(rs)
    local st = rs._crossplay_search
    if not st then
        st = {
            ui = rs.ui,
            tag = "SEARCH",
            bar_name = "crossplay_search_bar",
            words = { first = _("That was the first result."), last = _("That was the last result.") },
        }
        st.count = function() return st.results and #st.results or 0 end
        st.show = function(k) return Search.showResult(rs, k) end
        st.boxes = function(k)
            local item = st.results and st.results[k]
            return item and Search.hitBoxes(rs, item) or nil
        end
        st.on_top = function(bar_h) return Search.barGoesOnTop(rs, bar_h) end
        st.relist = function() return Search.showList(rs) end
        st.close = function() closeWidgets(st) end
        st.clear = function() rs:restorePageView() end -- KOReader's: the marks go, a fixed-layout book leaves its search view
        st.done = function() finish(rs) end
        rs._crossplay_search = st
    end
    return st
end
Search.state = state

--- Where the book is now: page number, the label KOReader shows for that page, and the xpointer of its top.
local function place(rs)
    return Place.here(rs.ui)
end
Search.place = place

local function begin(rs)
    local st = state(rs)
    if st.active then return st end
    st.active = true
    st.origin = place(rs)
    st.moved = false
    st.pushed = nil
    st.index = nil
    st.rows = nil
    st.texts = st.texts or {}
    -- KOReader's action "Fulltext search: go back to original page" reads this.
    rs.start_page = st.origin.xp or st.origin.page
    return st
end

function closeWidgets(st)
    for _i, key in ipairs({ "box", "list", "bar" }) do
        local w = st[key]
        st[key] = nil
        if w then UIManager:close(w) end
    end
end

function finish(rs)
    local st = state(rs)
    closeWidgets(st)
    st.active = false
    st.searching = false
    st.moved = false
    st.pushed = nil
    st.index = nil
    st.rows = nil
end

-- A search asked for from the book (the toolbar, a menu row, a gesture, selected text). One that was left without
-- any of its windows on screen (closed from outside) is put away first, so the place named is where the reader
-- is now and never where an old search began.
local function enter(rs)
    local st = state(rs)
    if st.active and not (st.searching or shown(st.box) or shown(st.list) or shown(st.bar)) then
        finish(rs)
    end
    return begin(rs)
end

----------------------------------------------------------------------------------------------------
-- The ways out
----------------------------------------------------------------------------------------------------

--- Back to the page the search started on. Nothing of the search is left behind.
function Search.back(rs)
    return Place.back(state(rs))
end

--- Leave the search on the page it is showing. The old place stays one swipe away, and the reader is told.
function Search.stay(rs)
    return Place.stay(state(rs))
end

----------------------------------------------------------------------------------------------------
-- A result on its page, and the bar
----------------------------------------------------------------------------------------------------

--- Turns to result `k` and marks it. The first turn of a search puts the starting page in the location history.
function Search.showResult(rs, k)
    local st = state(rs)
    local ui = rs.ui
    local item = st.results[k]
    if not item then return false end
    Place.leaving(st)
    if ui.rolling then
        ui.rolling:onGotoXPointer(item.start)
        ui.document:getTextFromXPointers(item.start, item["end"], true) -- draws the mark
    else
        if not rs.skim_mode then
            rs.skim_mode = true
            ui.paging:enterSkimMode() -- the whole page, as KOReader's search shows it
        end
        local page = item.start
        local boxes = {}
        for i, box in ipairs(item.boxes or {}) do
            boxes[i] = ui.document:nativeToPageRectTransform(page, box)
        end
        ui.link:onGotoLink({ page = page - 1 }, true)
        ui.view.highlight.temp[page] = boxes
    end
    st.index = k
    UIManager:setDirty(rs.dialog, "ui")
    return true
end

--- The rectangles of result `item` on the screen, or nil when they cannot be told.
function Search.hitBoxes(rs, item)
    local ui = rs.ui
    if ui.rolling then
        local ok, boxes = pcall(ui.document.getScreenBoxesFromPositions, ui.document, item.start, item["end"], true)
        if ok and type(boxes) == "table" and #boxes > 0 then return boxes end
        return nil
    end
    local boxes = {}
    for _i, box in ipairs(item.boxes or {}) do
        local ok, rect = pcall(function()
            return ui.view:pageToScreenTransform(item.start, ui.document:nativeToPageRectTransform(item.start, box))
        end)
        if ok and rect then boxes[#boxes + 1] = rect end
    end
    return #boxes > 0 and boxes or nil
end

--- True when a bar `bar_h` high at the bottom would cover the result on screen (or come within a line of it).
function Search.barGoesOnTop(rs, bar_h)
    return Place.barOnTop(state(rs), bar_h)
end

function Search.showBar(rs)
    return Place.showBar(state(rs))
end

----------------------------------------------------------------------------------------------------
-- The list
----------------------------------------------------------------------------------------------------

local function resultPage(rs, item)
    local ui = rs.ui
    return ui.rolling and ui.document:getPageFromXPointer(item.start) or item.start
end

-- One row a result, as KOReader's own list writes them (the words around it, the match in bold, its page on the
-- right), and one row for the reader's own place, before the first result on a later page.
local function buildRows(rs)
    local st = state(rs)
    local ui = rs.ui
    local rows, marker_at = {}, nil
    local function marker()
        marker_at = #rows + 1
        rows[marker_at] = { text = Search.MARKER .. _("Your place"), mandatory = st.origin.label, bold = true, is_place = true }
    end
    for k, item in ipairs(st.results) do
        local pageno = resultPage(rs, item)
        if not marker_at and pageno and pageno > st.origin.page then marker() end
        local text = st.texts[k]
        if not text then
            local parts = { TextBoxWidget.PTF_HEADER }
            if item.prev_text then
                parts[#parts + 1] = item.prev_text
                if not item.prev_text:find("%s$") then parts[#parts + 1] = " " end
            end
            parts[#parts + 1] = TextBoxWidget.PTF_BOLD_START
            parts[#parts + 1] = item.matched_word_prefix or ""
            parts[#parts + 1] = item.matched_text or ""
            parts[#parts + 1] = item.matched_word_suffix or ""
            parts[#parts + 1] = TextBoxWidget.PTF_BOLD_END
            if item.next_text then
                if not item.next_text:find("^[%s%p]") then parts[#parts + 1] = " " end
                parts[#parts + 1] = item.next_text
            end
            text = table.concat(parts)
            st.texts[k] = text
        end
        rows[#rows + 1] = {
            text = text,
            mandatory = ui.annotation:getPageRef(item.start, pageno) or pageno,
            result = k,
        }
    end
    if not marker_at then marker() end
    st.rows, st.marker_at = rows, marker_at
    return rows
end

local function rowOfResult(rows, k)
    for i, row in ipairs(rows) do
        if row.result == k then return i end
    end
end

function Search.showList(rs)
    local st = begin(rs)
    if not (st.results and #st.results > 0) then return Search.openBox(rs) end
    closeWidgets(st)
    local here = place(rs)
    local away = Place.away(st)
    local buttons = { Place.backButton(st) }
    if away then
        buttons[#buttons + 1] = { id = "stay", text = T(_("Stay on page %1"), here.label), callback = function() Search.stay(rs) end }
    end
    local rows = st.rows or buildRows(rs)
    local focus = st.index and rowOfResult(rows, st.index) or st.marker_at
    rows.current = st.index and focus or nil -- (KOReader's list writes this row in bold)
    local n = #st.results
    local subtitle = T(_("“%1” · your place: page %2"), shorten(st.query), st.origin.label)
    if away then subtitle = T(_("“%1” · your place: page %2, now on %3"), shorten(st.query, 18), st.origin.label, here.label) end
    local list
    list = Place.List:new{
        name = "crossplay_search_results",
        buttons = buttons,
        focus = focus,
        menu_args = {
            title = n == 1 and _("1 result") or T(_("%1 results"), n),
            subtitle = subtitle,
            item_table = rows,
            items_per_page = rs.findall_results_per_page or 10,
            items_max_lines = rs.findall_results_max_lines,
            title_bar_left_icon = "appbar.search",
            onLeftButtonTap = function()
                st.list = nil
                UIManager:close(list)
                Search.openBox(rs, { text = st.query, on_cancel = function() Search.showList(rs) end })
            end,
            onMenuHold = function(_menu, item)
                if not item.result then return true end
                local res = st.results[item.result]
                local lines = { T(_("Page: %1"), item.mandatory) }
                local chapters = rs.ui.toc:getFullTocTitleByPage(res.start)
                local last = table.remove(chapters)
                local indent = ""
                for _i, level in ipairs(chapters) do
                    lines[#lines + 1] = indent .. "▾ " .. level
                    indent = indent .. " "
                end
                if last then lines[#lines + 1] = indent .. "• " .. last end
                UIManager:show(InfoMessage:new{ text = table.concat(lines, "\n") })
                return true
            end,
        },
        on_gone = function() st.list = nil end,
        -- A row: the reader's own place goes back to it; a result shows its page with the bar.
        on_choice = function(chosen)
            if chosen.is_place then return Search.back(rs) end
            Search.showResult(rs, chosen.result)
            Search.showBar(rs)
        end,
        -- Closed without a choice (the X, Back, Home): the book stays on the page it is on.
        on_close = function() return Search.stay(rs) end,
    }
    st.list = list
    UIManager:show(list)
    return list
end

----------------------------------------------------------------------------------------------------
-- The search itself (KOReader's findAllText, in its own process, as KOReader runs it)
----------------------------------------------------------------------------------------------------

function Search.run(rs, text, opts)
    opts = opts or {}
    local st = begin(rs)
    local ui = rs.ui
    local flags = rs.current_search_type.flags
    local pattern = text
    if rs.whole_words then
        if ui.rolling then
            flags = flags + rs.whole_words_flags
        else
            pattern = " " .. text .. " "
        end
    end
    local use_regex = rs.current_search_type.regex
    local hash = table.concat({ text, tostring(rs.case_insensitive), tostring(rs.whole_words), tostring(flags),
        tostring(use_regex), tostring(rs.findall_nb_context_words) }, "\0")
    local function nothing(notice)
        Search.openBox(rs, { text = text, notice = notice, on_cancel = opts.on_cancel })
    end
    local function show(results, fresh)
        st.results, st.hash, st.query = results, hash, text
        if fresh or not st.texts then st.texts = {} end
        st.rows, st.index = nil, nil
        rs.last_search_text = text
        ui.doc_settings:saveSetting("fulltext_search_last_search_text", text)
        Search.showList(rs)
        if fresh then pcall(rs.showErrorNotification, rs, #results) end -- KOReader's "Too many hits"
    end
    if st.hash == hash and st.results and #st.results > 0 then
        return show(st.results, false)
    end
    local Trapper = require("ui/trapper")
    st.searching = true
    Trapper:wrap(function()
        local info
        local ok, err = pcall(function()
            info = InfoMessage:new{ text = _("Searching… (tap to cancel)") }
            UIManager:show(info)
            UIManager:forceRePaint()
            local t0 = time.now()
            local completed, res = Trapper:dismissableRunInSubprocess(function()
                return ui.document:findAllText(pattern, rs.case_insensitive, rs.findall_nb_context_words,
                    rs.findall_max_hits, use_regex, flags)
            end, info)
            st.searching = false
            if not completed then
                logger.info("CrossPlay SEARCH: cancelled")
                return nothing(nil)
            end
            UIManager:close(info)
            local n = type(res) == "table" and #res or 0
            logger.info(string.format("CrossPlay SEARCH: %d result(s) for %d character(s) in %.1f s", n, #text,
                time.to_s(time.now() - t0)))
            if n == 0 then
                return nothing(T(_("No results for “%1”."), shorten(text)))
            end
            show(res, true)
        end)
        if not ok then
            -- Put away, so the next search starts from where the reader is; KOReader's own box takes this one.
            logger.warn("CrossPlay SEARCH: the search failed, KOReader's own search takes over:", err)
            if info then UIManager:close(info) end
            pcall(finish, rs)
            local stock = rs._crossplay_search_stock
            if stock then pcall(stock.onShowFulltextSearchInput, rs, text) end
        end
    end)
    return true
end

----------------------------------------------------------------------------------------------------
-- The box
----------------------------------------------------------------------------------------------------

--- opts: text (nil: the last search), notice (a line above "Your place ... is kept"), expanded (the switches
-- shown), on_cancel (what Cancel returns to; by default the book).
function Search.openBox(rs, opts)
    opts = opts or {}
    local st = begin(rs)
    local ui = rs.ui
    closeWidgets(st)
    local expanded = opts.expanded or not rs.case_insensitive or rs.whole_words
        or rs.current_search_type ~= rs.default_search_type
    local input = opts.text
    if input == nil then
        input = rs.last_search_text or ui.doc_settings:readSetting("fulltext_search_last_search_text")
    end
    local kept = T(_("Your place, page %1, is kept."), st.origin.label)
    local dialog
    local check_case
    local function leave()
        st.box = nil
        UIManager:close(dialog)
    end
    local row = {
        {
            text = _("Cancel"),
            id = "close",
            callback = function()
                leave()
                if opts.on_cancel then return opts.on_cancel() end
                finish(rs)
            end,
        },
    }
    if not expanded then
        row[#row + 1] = {
            text = _("Options"),
            id = "options",
            callback = function()
                local text = dialog:getInputText()
                leave()
                Search.openBox(rs, { text = text or "", notice = opts.notice, expanded = true, on_cancel = opts.on_cancel })
            end,
        }
    end
    row[#row + 1] = {
        text = _("Search"),
        id = "search",
        is_enter_default = true,
        callback = function()
            local text = dialog:getInputText()
            if text == nil or text == "" then return end
            text = Utf8Proc.normalize_NFC(text)
            if check_case then rs.case_insensitive = not check_case.checked end
            if rs.current_search_type.regex and ui.document.checkRegex then
                local code = ui.document:checkRegex(text)
                if code ~= 0 then
                    UIManager:show(InfoMessage:new{ text = _("That is not a valid regular expression.") })
                    return
                end
            end
            leave()
            Search.run(rs, text, { on_cancel = opts.on_cancel })
        end,
    }
    dialog = InputDialog:new{
        name = "crossplay_search_box",
        title = _("Search in this book"),
        description = opts.notice and (opts.notice .. "\n" .. kept) or kept,
        width = math.floor(math.min(Screen:getWidth(), Screen:getHeight()) * 0.9),
        input = input,
        buttons = { row },
    }
    if expanded then
        check_case = CheckButton:new{ text = _("Case sensitive"), checked = not rs.case_insensitive, parent = dialog }
        dialog:addWidget(check_case)
        -- The rest as in KOReader's own box: whole words, and in a reflowable book one of its search types
        -- (accents ignored, regular expression) or none; a regular expression and whole words exclude each other.
        local exclusive = {}
        local function refresh()
            for _i, button in ipairs(exclusive) do
                button.checked = button.checked_func()
                button:enable()
            end
        end
        local whole = CheckButton:new{
            text = _("Whole words"),
            checked = rs.whole_words,
            checked_func = function() return rs.whole_words end,
            callback = function()
                rs.whole_words = not rs.whole_words
                if rs.current_search_type.regex then rs.current_search_type = rs.default_search_type end
                refresh()
            end,
            parent = dialog,
        }
        exclusive[#exclusive + 1] = whole
        dialog:addWidget(whole)
        if ui.rolling then
            for _i, search_type in ipairs(rs.search_types or {}) do
                local button = CheckButton:new{
                    text = search_type.regex and _("Regular expression") or search_type.text,
                    checked_func = function() return rs.current_search_type == search_type end,
                    callback = function()
                        if rs.current_search_type == search_type then
                            rs.current_search_type = rs.default_search_type
                        else
                            rs.current_search_type = search_type
                        end
                        if rs.current_search_type.regex then rs.whole_words = false end
                        refresh()
                    end,
                    parent = dialog,
                }
                button.checked = button.checked_func()
                exclusive[#exclusive + 1] = button
                dialog:addWidget(button)
            end
        end
        refresh()
    end
    st.box = dialog
    UIManager:show(dialog)
    dialog:onShowKeyboard()
    return dialog
end

----------------------------------------------------------------------------------------------------
-- On the open book
----------------------------------------------------------------------------------------------------

local NEEDS = { "onShowFulltextSearchInput", "searchText", "onShowFindAllResults", "restorePageView", "addToMainMenu" }

--- Puts this search on the open book's ReaderSearch. KOReader's own stays reachable through the switch, and takes
-- over by itself when something here fails.
function Search.install(ui)
    local rs = ui and ui.search
    if not rs or rs._crossplay_search_stock then return false end
    local missing
    for _i, name in ipairs(NEEDS) do
        if type(rs[name]) ~= "function" then missing = name break end
    end
    if not missing and not (ui.document and ui.document.findAllText) then missing = "document.findAllText" end
    if not missing and not (ui.link and ui.link.addCurrentLocationToStack and ui.link.getCurrentLocation
        and ui.link.popFromLocationStack) then missing = "the location history" end
    if not missing and not (rs.default_search_type and rs.current_search_type) then missing = "search types" end
    if missing then
        logger.warn("CrossPlay SEARCH: KOReader's own search is left as it is (" .. missing .. " is not there)")
        return false
    end
    local stock = {}
    for _i, name in ipairs(NEEDS) do stock[name] = rs[name] end
    rs._crossplay_search_stock = stock

    -- Runs `fn`; when it fails, the search is put away and KOReader's own does the job.
    local function guarded(what, fn, fallback)
        local ok, err = pcall(fn)
        if ok then return true end
        logger.warn("CrossPlay SEARCH: " .. what .. " failed, KOReader's own search takes over:", err)
        pcall(finish, rs)
        return fallback()
    end

    -- The search icon of Kinda's toolbar, KOReader's menu row, the gesture action; with text: a hold on Search
    -- in the selection menu (the text is there to be changed first).
    rs.onShowFulltextSearchInput = function(self, search_string)
        if not Search.enabled() then return stock.onShowFulltextSearchInput(self, search_string) end
        return guarded("the box", function()
            enter(self)
            Search.openBox(self, { text = search_string })
        end,
            function() return stock.onShowFulltextSearchInput(self, search_string) end)
    end
    -- Search in the selection menu and in the dictionary window: the words are known, so the list comes at once.
    rs.searchText = function(self, text)
        if not Search.enabled() then return stock.searchText(self, text) end
        if text == nil or text == "" then return end
        return guarded("a search for the selected text", function()
            enter(self)
            self.ui.highlight:clear()
            self.case_insensitive = true
            self.whole_words = false
            self.current_search_type = self.default_search_type
            Search.run(self, text)
        end, function() return stock.searchText(self, text) end)
    end
    -- "Last fulltext search results": the list again, around the page the reader is on now.
    rs.onShowFindAllResults = function(self, not_cached)
        if not Search.enabled() then return stock.onShowFindAllResults(self, not_cached) end
        return guarded("the list", function()
            local st = enter(self)
            if st.results and #st.results > 0 then
                Search.showList(self)
            else
                Search.openBox(self)
            end
        end, function() return stock.onShowFindAllResults(self, not_cached) end)
    end
    -- The switch, first in KOReader's "Fulltext search settings".
    rs.addToMainMenu = function(self, menu_items)
        stock.addToMainMenu(self, menu_items)
        local settings = menu_items.fulltext_search_settings
        if type(settings) ~= "table" or type(settings.sub_item_table) ~= "table" then return end
        table.insert(settings.sub_item_table, 1, {
            text = _("Results as a list first, with a way back"),
            help_text = _("Search shows a list of every result and never turns a page by itself. Your place is a row in the list, and Back to page N is on screen until you leave the search. Off: KOReader's own search, which goes to the next page with a result at once."),
            checked_func = Search.enabled,
            callback = function()
                G_reader_settings:saveSetting(Search.SETTING, not Search.enabled())
                pcall(finish, self)
                self.last_search_hash = nil -- KOReader's own list starts from a search of its own
            end,
            separator = true,
        })
    end
    return true
end

return Search
