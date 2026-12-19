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

Text selected in the book and sent to Search goes straight to the list. A fixed-layout book (PDF) gets the same,
by pages. Switch: the first row of KOReader's "Fulltext search settings" (on); off gives KOReader's own search
back, and it also takes over by itself when something here fails. A turn of the reader while the list or the bar
is up waits until they are closed, as with KOReader's own lists inside a book (contents, bookmarks). Nothing of
the search text goes to the log, only its length.
]]
local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local ButtonTable = require("ui/widget/buttontable")
local CheckButton = require("ui/widget/checkbutton")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local LineWidget = require("ui/widget/linewidget")
local Menu = require("ui/widget/menu")
local Notification = require("ui/widget/notification")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local Utf8Proc = require("ffi/utf8proc")
local VerticalGroup = require("ui/widget/verticalgroup")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local Search = {
    SETTING = "crossplay_search_simple", -- nil or true: this search; false: KOReader's own
    MARKER = "\u{25CF}  ", -- before "Your place" in the list
    BACK = "\u{21A9} ", -- before "Back to page N"
}

function Search.enabled()
    return G_reader_settings:nilOrTrue(Search.SETTING)
end

-- One search, from the moment the box or the list comes up until the reader is back in the book:
--   origin   where the reader was (page, label, xpointer in a reflowable book)
--   moved    a result has been shown, so the book is no longer on the origin's page
--   pushed   the entry this search put in KOReader's location history (taken out again by "Back to page N")
--   index    the result on screen
-- What outlives it: results, hash and query of the last search, for "Last fulltext search results".
local function state(rs)
    local st = rs._crossplay_search
    if not st then
        st = {}
        rs._crossplay_search = st
    end
    return st
end
Search.state = state

--- Where the book is now: page number, the label KOReader shows for that page, and the xpointer of its top.
local function place(rs)
    local ui = rs.ui
    local page = ui:getCurrentPage()
    local xp = ui.rolling and ui.document:getXPointer() or nil
    local label = page
    if ui.annotation and ui.annotation.getPageRef then
        local ok, ref = pcall(ui.annotation.getPageRef, ui.annotation, xp or page, page)
        if ok and ref then label = ref end
    end
    return { page = page, xp = xp, label = tostring(label) }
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

local function shown(widget)
    if not widget then return false end
    for _i, entry in ipairs(UIManager._window_stack) do
        if entry.widget == widget then return true end
    end
    return false
end

local function closeWidgets(st)
    for _i, key in ipairs({ "box", "list", "bar" }) do
        local w = st[key]
        st[key] = nil
        if w then UIManager:close(w) end
    end
end

local function finish(rs)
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

local function shorten(text, max)
    max = max or 28
    local out, n = {}, 0
    for ch in tostring(text):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        n = n + 1
        if n > max then
            out[#out + 1] = "…"
            break
        end
        out[#out + 1] = ch
    end
    return table.concat(out)
end

----------------------------------------------------------------------------------------------------
-- The ways out
----------------------------------------------------------------------------------------------------

--- Back to the page the search started on. Nothing of the search is left behind.
function Search.back(rs)
    local st = state(rs)
    local ui = rs.ui
    closeWidgets(st)
    rs:restorePageView() -- KOReader's: the marks on the page go, a fixed-layout book leaves its search view
    if st.active and st.moved and st.origin then
        if ui.rolling then
            ui.rolling:onGotoXPointer(st.origin.xp)
        else
            ui.paging:onGotoPage(st.origin.page)
        end
        local stack = ui.link and ui.link.location_stack
        if st.pushed and stack and stack[#stack] == st.pushed then
            ui.link:popFromLocationStack()
        end
        logger.info("CrossPlay SEARCH: back to the page the search started on")
    end
    finish(rs)
    return true
end

--- Leave the search on the page it is showing. The old place stays one swipe away, and the reader is told.
function Search.stay(rs)
    local st = state(rs)
    local ui = rs.ui
    closeWidgets(st)
    rs:restorePageView()
    if st.active and st.moved and st.origin then
        local here = place(rs)
        local stack = ui.link and ui.link.location_stack
        if here.page == st.origin.page then
            -- The result was on the page the reader was already on: nothing to go back to.
            if st.pushed and stack and stack[#stack] == st.pushed then ui.link:popFromLocationStack() end
        else
            local text
            if G_reader_settings:isTrue("swipe_to_go_back") then
                text = T(_("Swipe right to go back to page %1."), st.origin.label)
            else
                text = T(_("Page %1 is kept: Go back to previous location, in the menu."), st.origin.label)
            end
            UIManager:show(Notification:new{ text = text, timeout = 4 })
            logger.info("CrossPlay SEARCH: stayed on a result's page; the starting page is in the location history")
        end
    end
    finish(rs)
    return true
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
    if not st.moved then
        st.pushed = ui.link:getCurrentLocation()
        ui.link:addCurrentLocationToStack(st.pushed)
        st.moved = true
    end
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

-- Room left under the bar when it sits at the bottom: the status bar stays readable, and the Verta's bezel
-- hides the screen's last few pixels.
local function bottomGap(rs)
    local gap = Size.padding.large
    local footer = rs.ui.view and rs.ui.view.footer
    if footer and rs.ui.view.footer_visible and footer.getHeight then
        local ok, h = pcall(footer.getHeight, footer)
        if ok and type(h) == "number" then gap = gap + h end
    end
    return gap
end

--- True when a bar `bar_h` high at the bottom would cover the result on screen (or come within a line of it).
function Search.barGoesOnTop(rs, bar_h)
    local st = state(rs)
    local item = st.results and st.index and st.results[st.index]
    local boxes = item and Search.hitBoxes(rs, item)
    if not boxes then return false end
    local limit = Screen:getHeight() - bottomGap(rs) - bar_h - Screen:scaleBySize(24)
    for _i, box in ipairs(boxes) do
        if box.y + box.h > limit then return true end
    end
    return false
end

function Search.showBar(rs)
    local st = state(rs)
    local n = #st.results
    local dialog
    local function counter() return T(_("%1 of %2 · List"), st.index, n) end
    local function dock()
        -- (after the first paint: the dialog's own position minus what it was moved by is where it is drawn from)
        local movable = dialog.movable
        if not (movable and movable.dimen) then return end
        local on_top = Search.barGoesOnTop(rs, movable.dimen.h)
        if on_top == st.bar_on_top then return end
        st.bar_on_top = on_top
        local off = movable:getMovedOffset()
        local base_y = movable.dimen.y - off.y
        local top = on_top and Size.padding.large or (Screen:getHeight() - bottomGap(rs) - movable.dimen.h)
        movable:setMovedOffset(Geom:new{ x = off.x, y = top - base_y })
    end
    local function step(d)
        local k = st.index + d
        if k < 1 or k > n then
            UIManager:show(Notification:new{
                text = d > 0 and _("That was the last result.") or _("That was the first result."),
            })
            return true
        end
        Search.showResult(rs, k)
        local prev, nxt, mid = dialog:getButtonById("prev"), dialog:getButtonById("next"), dialog:getButtonById("counter")
        if prev and prev.enabled ~= (k > 1) then prev:enableDisable(k > 1) end
        if nxt and nxt.enabled ~= (k < n) then nxt:enableDisable(k < n) end
        if mid then mid:setText(counter(), mid.width) end
        dock()
        UIManager:setDirty("all", "ui")
        return true
    end
    dialog = ButtonDialog:new{
        name = "crossplay_search_bar",
        buttons = {
            {
                { id = "prev", text = "‹ " .. _("Previous"), enabled = st.index > 1, callback = function() step(-1) end },
                {
                    id = "counter",
                    text = counter(),
                    callback = function()
                        st.bar = nil
                        UIManager:close(dialog)
                        Search.showList(rs)
                    end,
                },
                { id = "next", text = _("Next") .. " ›", enabled = st.index < n, callback = function() step(1) end },
            },
            {
                {
                    id = "back",
                    text = Search.BACK .. T(_("Back to page %1"), st.origin.label),
                    callback = function() Search.back(rs) end,
                },
                { id = "stay", text = _("Stay here"), callback = function() Search.stay(rs) end },
            },
        },
        -- Where it is first drawn: at the bottom, above the status bar; at the top when the result is down there.
        anchor = function()
            local movable = dialog and dialog.movable
            local h = movable and movable.dimen and movable.dimen.h or 0
            st.bar_on_top = Search.barGoesOnTop(rs, h)
            if st.bar_on_top then
                return { y = Size.padding.large }, true
            end
            return { y = Screen:getHeight() - bottomGap(rs) }
        end,
        -- A tap outside the bar, Back, Menu or Home: the search ends on this page, and says how to return.
        tap_close_callback = function()
            st.bar = nil
            Search.stay(rs)
        end,
    }
    if Device:hasKeys() then
        dialog.key_events.CrossPlaySearchNext = { { Device.input.group.PgFwd } }
        dialog.key_events.CrossPlaySearchPrev = { { Device.input.group.PgBack } }
        dialog.onCrossPlaySearchNext = function() return step(1) end
        dialog.onCrossPlaySearchPrev = function() return step(-1) end
    end
    dialog.crossplay_step = step
    st.bar = dialog
    UIManager:show(dialog)
    return dialog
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

local Results = InputContainer:extend{
    name = "crossplay_search_results",
    covers_fullscreen = true,
    rs = nil,
}

function Results:init()
    local rs = self.rs
    local st = state(rs)
    local W, H = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = W, h = H }
    local here = place(rs)
    local away = st.moved and here.page ~= st.origin.page

    local row = {
        {
            id = "back",
            text = Search.BACK .. T(_("Back to page %1"), st.origin.label),
            callback = function() Search.back(rs) end,
        },
    }
    if away then
        row[#row + 1] = { id = "stay", text = T(_("Stay on page %1"), here.label), callback = function() Search.stay(rs) end }
    end
    self.bar = ButtonTable:new{ width = W, buttons = { row }, zero_sep = true, show_parent = self }
    local rule = LineWidget:new{ background = Blitbuffer.COLOR_BLACK, dimen = Geom:new{ w = W, h = Size.line.thick } }
    -- The Verta's bezel hides the last pixels of the screen: the buttons end a little above it.
    local foot = LineWidget:new{ background = Blitbuffer.COLOR_WHITE, dimen = Geom:new{ w = W, h = Size.padding.default } }
    local bar_h = self.bar:getSize().h + rule:getSize().h + foot:getSize().h

    local rows = st.rows or buildRows(rs)
    local focus = st.index and rowOfResult(rows, st.index) or st.marker_at
    rows.current = st.index and focus or nil -- (KOReader's list writes this row in bold)
    local n = #st.results
    local subtitle = T(_("“%1” · your place: page %2"), shorten(st.query), st.origin.label)
    if away then subtitle = T(_("“%1” · your place: page %2, now on %3"), shorten(st.query, 18), st.origin.label, here.label) end
    local per_page = rs.findall_results_per_page or 10
    self.menu = Menu:new{
        title = n == 1 and _("1 result") or T(_("%1 results"), n),
        subtitle = subtitle,
        item_table = rows,
        items_per_page = per_page,
        items_max_lines = rs.findall_results_max_lines,
        multilines_forced = true, -- so the match is always in bold
        width = W,
        height = H - bar_h,
        is_borderless = true,
        is_popout = false,
        is_enable_shortcut = false,
        title_bar_fm_style = true,
        title_bar_left_icon = "appbar.search",
        show_parent = self,
        onLeftButtonTap = function()
            st.list = nil
            UIManager:close(self)
            Search.openBox(rs, { text = st.query, on_cancel = function() Search.showList(rs) end })
        end,
        onMenuChoice = function(_menu, item)
            self.chosen = item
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
        -- After a tap on a row, and for the X, Back and Home.
        close_callback = function()
            local chosen = self.chosen
            self.chosen = nil
            st.list = nil
            UIManager:close(self)
            if not chosen then
                -- Closed without a choice: the book stays on the page it is on.
                return Search.stay(rs)
            elseif chosen.is_place then
                return Search.back(rs)
            end
            Search.showResult(rs, chosen.result)
            Search.showBar(rs)
        end,
    }
    self.menu:switchItemTable(nil, rows, focus)
    self[1] = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0,
        padding = 0,
        margin = 0,
        VerticalGroup:new{ align = "left", self.menu, rule, self.bar, foot },
    }
end

function Results:onShow()
    UIManager:setDirty(self, "ui")
    return true
end

function Results:onCloseWidget()
    UIManager:setDirty(nil, "ui")
end

function Search.showList(rs)
    local st = begin(rs)
    if not (st.results and #st.results > 0) then return Search.openBox(rs) end
    closeWidgets(st)
    local list = Results:new{ rs = rs }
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
