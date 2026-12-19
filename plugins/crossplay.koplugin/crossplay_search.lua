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
     A row is a passage (crossplay_passages.lua): the sentence the result is in, so a mention can be read where
     it stands, and results close together in one paragraph share a row, each in bold. The chapter's name and
     the number of its results stand above its rows. "Chapters" under the list (and a tap on a chapter's name)
     shows the chapters alone, each with its number, on one screen; a tap on one is back in the list at it.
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
local Menu = require("ui/widget/menu")
local Passages = require("crossplay_passages")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local Utf8Proc = require("ffi/utf8proc")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")
local T = require("ffi/util").template
local Device = require("device")
local Font = require("ui/font")
local Place = require("crossplay_place")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local Screen = Device.screen

local Search = {
    SETTING = "crossplay_search_simple", -- nil or true: this search; false: KOReader's own
    MARKER = Place.MARKER, -- before "Your place" in the list
    BACK = Place.BACK, -- before "Back to page N"
    MAX_LINES = 6, -- a row of the list is as high as its passage needs, up to this many lines
    FONT_SIZE = 19, -- the list's letters (KOReader's own size for lists, when one is set, goes first)
    MEASURED_ROWS = 600, -- up to this many rows each is laid out to learn its height; more are estimated
}

function Search.enabled()
    return G_reader_settings:nilOrTrue(Search.SETTING)
end

local shown, shorten = Place.shown, Place.shorten
local closeWidgets, finish

-- One search, from the moment the box or the list comes up until the reader is back in the book: a visit of
-- crossplay_place.lua (origin, moved, pushed, index), with what the search adds to it. What outlives it: results,
-- hash and query of the last search with their passages and chapters, for "Last fulltext search results".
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
    st.view = nil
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
    st.view = nil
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

--- The chapter a place in the book is in, by KOReader's table of contents: its number there (0 before the first
-- entry and in a book without one) and its name.
function Search.chapterOf(rs, pos)
    local toc = rs.ui.toc
    local ok, index = pcall(toc.getTocIndexByPage, toc, pos, toc.toc_chapter_title_bind_to_ticks)
    if not ok or not index then return 0 end
    local entry = toc.toc and toc.toc[index]
    local title = entry and toc:cleanUpTocTitle(entry.title) or nil
    return index, title ~= "" and title or nil
end

-- What the list is made from, once for a set of results: the passages (the sentence of each result, results close
-- together in one row) and the chapters they are in, each with the number of its results.
local function digest(rs)
    local st = state(rs)
    if st.passages and st.chapters then return end
    local passages = Passages.build(st.results, { exact = rs.ui.rolling and true or false })
    local chapters, chapter = {}, nil
    for _i, p in ipairs(passages) do
        local index, title = Search.chapterOf(rs, st.results[p.first].start)
        if not chapter or chapter.index ~= index then
            chapter = { index = index, title = title or _("Start of the book"), named = title ~= nil, count = 0 }
            chapters[#chapters + 1] = chapter
        end
        chapter.count = chapter.count + p.last - p.first + 1
        p.chapter = chapter
        local text = { TextBoxWidget.PTF_HEADER }
        for _j, part in ipairs(p.parts) do
            if part.bold then
                text[#text + 1] = TextBoxWidget.PTF_BOLD_START
                text[#text + 1] = part.text
                text[#text + 1] = TextBoxWidget.PTF_BOLD_END
            else
                text[#text + 1] = part.text
            end
        end
        p.text = table.concat(text)
    end
    st.passages, st.chapters, st.lines = passages, chapters, {}
    -- (a book without a table of contents has one chapter without a name: no names above the rows then)
    st.headed = #chapters > 1 or (chapters[1] ~= nil and chapters[1].named)
end

-- The rows. All results: one row a passage, the chapter's name above its first one, and one row for the reader's
-- own place, before the first passage on a later page. By chapter: one row a chapter, the reader's place after
-- the chapter it is in.
local function buildRows(rs)
    local st = state(rs)
    local ui = rs.ui
    digest(rs)
    local rows, marker_at = {}, nil
    local own_chapter = Search.chapterOf(rs, st.origin.xp or st.origin.page)
    local function marker()
        marker_at = #rows + 1
        rows[marker_at] = { text = Search.MARKER .. _("Your place"), mandatory = st.origin.label, bold = true, is_place = true }
    end
    local function chapterRow(chapter, bold)
        rows[#rows + 1] = { text = chapter.title, mandatory = chapter.count, bold = bold, is_chapter = true, chapter = chapter }
        chapter.row = #rows
    end
    if st.view == "chapters" then
        for _i, chapter in ipairs(st.chapters) do
            if not marker_at and chapter.index > own_chapter then marker() end
            chapterRow(chapter)
        end
    else
        local current
        for _i, p in ipairs(st.passages) do
            local item = st.results[p.first]
            local pageno = resultPage(rs, item)
            local opens = st.headed and p.chapter ~= current
            if not marker_at and pageno and pageno > st.origin.page then
                -- (the reader is in this chapter, before its first result: the chapter's name comes first)
                if opens and p.chapter.index == own_chapter then
                    chapterRow(p.chapter, true)
                    current, opens = p.chapter, false
                end
                marker()
            end
            if opens then
                chapterRow(p.chapter, true)
                current = p.chapter
            end
            rows[#rows + 1] = {
                text = p.text,
                mandatory = ui.annotation:getPageRef(item.start, pageno) or pageno,
                result = p.first,
                last = p.last,
            }
        end
    end
    if not marker_at then marker() end
    st.rows, st.marker_at = rows, marker_at
    return rows
end

local function rowOfResult(rows, k)
    for i, row in ipairs(rows) do
        if row.result and row.result <= k and k <= row.last then return i end
    end
end

-- KOReader gives each row of such a list the height its text is estimated to need and fills the pages with the
-- rows as they come. Two things are done better here. A row's lines are counted by laying its text out (the
-- estimate is often a line short, and the row then ends in "…" before its last words); a list longer than
-- MEASURED_ROWS keeps the estimate. And a chapter's name is never the last row of a page: it goes over to the
-- next page with its first passage. `known`: the lines counted so far (a list is laid out more than once while
-- it is up, and again each time it comes back).
local function setupItemHeights(menu, known)
    local ok, err = pcall(function()
        local items = menu.item_table
        if #items > Search.MEASURED_ROWS then
            Menu.setupItemHeights(menu)
        else
            local face = Font:getFace("smallinfofont", menu.font_size)
            local info_face = Font:getFace("infont", menu.items_mandatory_font_size or (menu.font_size - 4))
            local probe = TextBoxWidget:new{ text = "A", face = face }
            local line_height = probe:getSize().h
            probe:free()
            local content_width = menu.inner_dimen.w - 2 * Size.padding.fullscreen
            local widths = {}
            for _i, item in ipairs(items) do
                local mandatory = item.mandatory and tostring(item.mandatory) or ""
                local key = mandatory .. (item.bold and "\0b" or "")
                if not widths[key] then widths[key] = TextWidget.getTextWidth(mandatory, info_face, item.bold) end
                local width = content_width - (item.mandatory and Size.span.horizontal_default or 0) - widths[key]
                local id = table.concat({ menu.font_size, width, item.bold and 1 or 0, item.text }, "\0")
                local lines = known[id]
                if not lines then
                    local box = TextBoxWidget:new{ text = item.text, face = face, width = width, alignment = "left", bold = item.bold }
                    lines = #box.vertical_string_list
                    box:free()
                    known[id] = lines
                end
                lines = math.max(1, math.min(lines, menu.items_max_lines))
                item.height = lines * line_height + 2 * Size.span.vertical_default + menu.linesize
            end
        end
        local pages = Passages.pages(items, menu.available_height)
        assert(#pages > 0, "no pages")
        menu.page_items = pages
    end)
    if not ok then
        logger.warn("CrossPlay SEARCH: the list's rows and pages are laid out as KOReader does it:", err)
        Menu.setupItemHeights(menu)
    end
end

--- opts.view: "chapters" for the chapters alone, false for all results again; opts.chapter: the chapter the list
-- opens on.
function Search.showList(rs, opts)
    opts = opts or {}
    local st = begin(rs)
    if not (st.results and #st.results > 0) then return Search.openBox(rs) end
    closeWidgets(st)
    local t0 = time.now()
    local first_time = not st.passages
    digest(rs)
    if opts.view ~= nil then st.view = opts.view or nil end
    if #st.chapters < 2 then st.view = nil end
    local by_chapter = st.view == "chapters"
    local here = place(rs)
    local away = Place.away(st)
    local buttons = { Place.backButton(st) }
    if away then
        buttons[#buttons + 1] = { id = "stay", text = T(_("Stay on page %1"), here.label), callback = function() Search.stay(rs) end }
    end
    if #st.chapters > 1 then
        buttons[#buttons + 1] = {
            id = "view",
            text = by_chapter and _("All results") or _("Chapters"),
            -- (the third in the row is the narrow one: the two ways out keep the room their page numbers need)
            width = away and math.floor(Screen:getWidth() * 0.26) or nil,
            callback = function() Search.showList(rs, { view = not by_chapter and "chapters" }) end,
        }
    end
    local rows = buildRows(rs)
    st.lines = st.lines or {}
    local focus
    if opts.chapter and opts.chapter.row then
        focus = opts.chapter.row
    elseif st.index and by_chapter then
        for _i, p in ipairs(st.passages) do
            if p.first <= st.index and st.index <= p.last then focus = p.chapter.row break end
        end
    elseif st.index then
        focus = rowOfResult(rows, st.index)
    end
    focus = focus or st.marker_at
    rows.current = (st.index and not by_chapter) and rowOfResult(rows, st.index) or nil -- (KOReader's list writes this row in bold)
    local n = #st.results
    local title = n == 1 and _("1 result") or T(_("%1 results"), n)
    if #st.chapters > 1 then title = T(_("%1 results in %2 chapters"), n, #st.chapters) end
    local subtitle = T(_("“%1” · your place: page %2"), shorten(st.query), st.origin.label)
    if away then subtitle = T(_("“%1” · your place: page %2, now on %3"), shorten(st.query, 18), st.origin.label, here.label) end
    local list
    list = Place.List:new{
        name = "crossplay_search_results",
        buttons = buttons,
        focus = focus,
        menu_args = {
            title = title,
            subtitle = subtitle,
            item_table = rows,
            items_per_page = rs.findall_results_per_page or 10,
            items_max_lines = rs.findall_results_max_lines or Search.MAX_LINES,
            items_font_size = not G_reader_settings:has("items_font_size") and Search.FONT_SIZE or nil,
            setupItemHeights = Menu.setupItemHeights and function(menu) return setupItemHeights(menu, st.lines) end or nil,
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
                if item.last > item.result then
                    lines[#lines + 1] = T(_("%1 results in this passage"), item.last - item.result + 1)
                end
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
        -- A row: the reader's own place goes back to it; a chapter's name shows the chapters alone, and a chapter
        -- there shows all results again, at that chapter; a passage shows its page with the bar.
        on_choice = function(chosen)
            if chosen.is_place then return Search.back(rs) end
            if chosen.is_chapter then
                return Search.showList(rs, { view = not by_chapter and "chapters", chapter = chosen.chapter })
            end
            Search.showResult(rs, chosen.result)
            Search.showBar(rs)
        end,
        -- Closed without a choice (the X, Back, Home): the book stays on the page it is on.
        on_close = function() return Search.stay(rs) end,
    }
    st.list = list
    UIManager:show(list)
    if first_time then
        logger.info(string.format("CrossPlay SEARCH: the list: %d passage(s) in %d chapter(s), %d row(s) on %d page(s), made in %.2f s",
            #st.passages, #st.chapters, #rows, list.menu.page_num or 0, time.to_s(time.now() - t0)))
    end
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
        tostring(use_regex), tostring(Passages.CONTEXT_WORDS) }, "\0")
    local function nothing(notice)
        Search.openBox(rs, { text = text, notice = notice, on_cancel = opts.on_cancel })
    end
    local function show(results, fresh)
        st.results, st.hash, st.query = results, hash, text
        if fresh then st.passages, st.chapters, st.lines = nil, nil, nil end
        st.rows, st.index, st.view = nil, nil, nil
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
                -- (more words around each result than KOReader's own list asks for: a row shows the sentence)
                return ui.document:findAllText(pattern, rs.case_insensitive, Passages.CONTEXT_WORDS,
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
            help_text = _("Search shows a list of every result and never turns a page by itself. Each result is shown with its sentence, under the name of its chapter; Chapters shows where in the book the results are. Your place is a row in the list, and Back to page N is on screen until you leave the search. Off: KOReader's own search, which goes to the next page with a result at once."),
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
