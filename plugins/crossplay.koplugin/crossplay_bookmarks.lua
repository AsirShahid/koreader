--[[--
Bookmarks that are easy to find while reading (Asir, Dec 19: "I think finding bookmarks when I'm reading a book
should be easier").

As it was on the Verta (Bookshelf with Kinda's reading menus): a page is bookmarked by the star of Kinda's
toolbar or by a tap in the top-right corner, but nothing on screen leads to the bookmarks themselves. The list is
KOReader's "Bookmarks", four taps down (toolbar, menu, All settings, the first tab, Bookmarks) or a two-finger
swipe to the left. In it a bookmark is one line, "in <chapter title>", so two in one chapter read the same;
nothing marks where the reader is; and a tap on a row turns the page with no word about the way back.

Here, on the open book's ReaderBookmark (KOReader's file is untouched):

  1. The star of Kinda's toolbar opens the bookmarks, as the bookmark button of a Kindle does. A tap in the
     top-right corner of a page still sets and clears that page's bookmark at once. KOReader's own "Bookmarks"
     row, its gesture and its action open the same list.
  2. The list is in the order of the book, with the reader's own place as a row among the rest, and opens on
     that row. A page bookmark shows its chapter and the first words of its page; a highlight its words; a note
     the note, then the words it is on. Under the list: "Bookmark page N" (or "Remove bookmark on page N") and
     "Back to page N".
  3. A tap on a row shows its page with the bar the search uses (crossplay_place.lua):
         ‹ Previous | 3 of 8 · List | Next ›
         Back to page N | Stay here
     so the bookmarks can be leafed through with the page buttons, and every way out is named.
  4. The list's menu button chooses what is listed (everything, page bookmarks, highlights, notes) and leads to
     KOReader's own list (select, edit, remove). A hold on a row says when it was made; a page bookmark can be
     removed there.

Switch: the first row of KOReader's bookmark settings (on); off gives KOReader's own list and the star its old
job back, and KOReader's own also takes over by itself when something here fails. Nothing of a bookmark's text
goes to the log.
]]
local ButtonDialog = require("ui/widget/buttondialog")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Place = require("crossplay_place")

local Bookmarks = {
    SETTING = "crossplay_bookmarks_simple", -- nil or true: this list; false: KOReader's own
    SHOW = "crossplay_bookmarks_show", -- nil: everything; "bookmark", "highlight", "note": that kind only
    TOOLBAR = "kinda_toolbar", -- the name of Kinda's toolbar widget
    HOOK = "kinda.toolbar_star",
    WORDS = 120, -- characters of a page shown for its bookmark
}

local KINDS = { bookmark = true, highlight = true, note = true }

--- What an entry of the book's annotations is: "bookmark" (a page's), "highlight" or "note".
-- KOReader's own rule, kept here because its home moved: ReaderBookmark.getBookmarkType until its Dec 12 rework
-- of the bookmark list (#16523, in the Verta's v2026.07.2-411), ui/widget/bookmarkbrowser's since. 0.5.8 asked
-- ReaderBookmark for it, found nothing on the Verta's KOReader and left the whole list out.
function Bookmarks.kindOf(ann)
    if ann.drawer then return ann.note and "note" or "highlight" end
    return "bookmark"
end

function Bookmarks.enabled()
    return G_reader_settings:nilOrTrue(Bookmarks.SETTING)
end

--- What the list shows: "all", or one kind.
function Bookmarks.showing()
    local kind = G_reader_settings:readSetting(Bookmarks.SHOW)
    return KINDS[kind] and kind or "all"
end

local shown = Place.shown
local closeWidgets, finish

-- One look at the bookmarks, from the moment the list comes up until the reader is back in the book: a visit of
-- crossplay_place.lua (origin, moved, pushed, index), with the list's own things (items, rows, counts).
local function state(rb)
    local v = rb._crossplay_bookmarks
    if not v then
        v = {
            ui = rb.ui,
            tag = "BOOKMARKS",
            bar_name = "crossplay_bookmarks_bar",
            words = { first = _("That was the first one."), last = _("That was the last one.") },
            first_words = setmetatable({}, { __mode = "k" }), -- annotation -> the first words of its page
        }
        v.count = function() return v.items and #v.items or 0 end
        v.show = function(k) return Bookmarks.showItem(rb, k) end
        v.boxes = function(k) return Bookmarks.boxes(rb, k) end
        v.relist = function() return Bookmarks.showList(rb) end
        v.close = function() closeWidgets(v) end
        v.done = function() finish(rb) end
        rb._crossplay_bookmarks = v
    end
    return v
end
Bookmarks.state = state

local function begin(rb)
    local v = state(rb)
    if v.active then return v end
    v.active = true
    v.origin = Place.here(rb.ui)
    v.moved = false
    v.pushed = nil
    v.index = nil
    v.items = nil
    v.rows = nil
    return v
end

function closeWidgets(v)
    for _i, key in ipairs({ "dialog", "list", "bar" }) do
        local w = v[key]
        v[key] = nil
        if w then UIManager:close(w) end
    end
end

function finish(rb)
    local v = state(rb)
    closeWidgets(v)
    v.active = false
    v.moved = false
    v.pushed = nil
    v.index = nil
    v.items = nil
    v.rows = nil
end

-- The bookmarks asked for from the book. A look that was left without any of its windows on screen (closed from
-- outside) is put away first, so the place named is where the reader is now.
local function enter(rb)
    local v = state(rb)
    if v.active and not (shown(v.list) or shown(v.bar) or shown(v.dialog)) then
        finish(rb)
    end
    return begin(rb)
end

----------------------------------------------------------------------------------------------------
-- What there is to list
----------------------------------------------------------------------------------------------------

local function clean(text)
    return (tostring(text or ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

--- The first words of the page a bookmark is on, or nil when the page has no text to read.
function Bookmarks.firstWords(rb, ann)
    local v = state(rb)
    local known = v.first_words[ann]
    if known ~= nil then return known or nil end
    local ui = rb.ui
    local ok, text = pcall(function()
        if ui.rolling then
            local doc = ui.document
            local page = doc:getPageFromXPointer(ann.page)
            local after = page and page < doc:getPageCount() and doc:getPageXPointer(page + 1)
            local paragraph = doc:getTextFromXPointer(ann.page) -- the whole paragraph the page begins in
            local words = after and doc:getTextFromXPointers(ann.page, after) or paragraph
            if type(words) ~= "string" then return nil end
            -- (a page that begins inside a paragraph: its xpointer carries an offset into the text)
            local inside = (tonumber(tostring(ann.page):match("%.(%d+)$") or "0") or 0) > 0
            if inside and after and type(paragraph) == "string" then
                -- ... and when it begins inside a word (one hyphenated over the page turn), that piece is left out.
                local at = paragraph:find(words:sub(1, 16), 1, true)
                if at and at > 1 and not paragraph:sub(at - 1, at - 1):match("%s") then
                    words = words:gsub("^%S+%s*", "", 1)
                end
            end
            words = clean(words)
            if words == "" then return nil end
            return (inside and "… " or "") .. Place.shorten(words, Bookmarks.WORDS)
        end
        local lines = ui.document:getPageText(ann.page)
        if type(lines) ~= "table" then return nil end
        local out, length = {}, 0
        for _i, line in ipairs(lines) do
            if type(line) == "table" then
                for _j, word in ipairs(line) do
                    local w = type(word) == "table" and word.word
                    if w and w ~= "" then
                        out[#out + 1] = w
                        length = length + #w + 1
                    end
                end
            end
            if length > Bookmarks.WORDS then break end
        end
        if #out == 0 then return nil end
        return Place.shorten(clean(table.concat(out, " ")), Bookmarks.WORDS)
    end)
    if not ok then
        logger.warn("CrossPlay BOOKMARKS: the words of a bookmark's page could not be read:", text)
        text = nil
    end
    v.first_words[ann] = text or false
    return text
end

--- Every bookmark, highlight and note of the book in the order of the book (KOReader keeps them so), with the
-- kind, the page and the page's label; `counts` has how many there are of each kind, shown or not.
local function buildItems(rb)
    local v = state(rb)
    local showing = Bookmarks.showing()
    local items, counts = {}, { bookmark = 0, highlight = 0, note = 0 }
    for _i, ann in ipairs(rb.ui.annotation.annotations) do
        local kind = Bookmarks.kindOf(ann)
        counts[kind] = (counts[kind] or 0) + 1
        if showing == "all" or showing == kind then
            items[#items + 1] = {
                ann = ann,
                kind = kind,
                pageno = rb:getBookmarkPageNumber(ann),
                label = rb:getBookmarkPageString(ann.page),
            }
        end
    end
    v.items, v.counts = items, counts
    v.total = counts.bookmark + counts.highlight + counts.note
    return items
end

local function rowText(rb, item)
    local ann = item.ann
    local prefix = rb.display_prefix and rb.display_prefix[item.kind] or ""
    local bold, plain = TextBoxWidget.PTF_BOLD_START, TextBoxWidget.PTF_BOLD_END
    if item.kind == "highlight" then
        return prefix .. clean(ann.text)
    elseif item.kind == "note" then
        return TextBoxWidget.PTF_HEADER .. prefix .. bold .. clean(ann.note) .. plain .. " " .. clean(ann.text)
    end
    -- A page bookmark: what the reader wrote on it if anything, else its chapter; then how its page begins.
    local head = ann.note and clean(ann.note) or ann.chapter
    if not head or head == "" then head = _("Bookmark") end
    local text = TextBoxWidget.PTF_HEADER .. prefix .. bold .. head .. plain
    local words = Bookmarks.firstWords(rb, ann)
    if words then text = text .. " " .. words end
    return text
end

--- Is a tap in the top-right corner of a page set to bookmark it (KOReader's default)?
local function cornerBookmarks(ui)
    local set = ui.gestures and ui.gestures.gestures
    local corner = type(set) == "table" and set.tap_top_right_corner
    return type(corner) == "table" and corner.toggle_bookmark == true
end

local NONE = {
    all = _("No bookmarks in this book yet."),
    bookmark = _("No page bookmarks in this book."),
    highlight = _("No highlights in this book."),
    note = _("No notes in this book."),
}

-- One row an item, and one row for the reader's own place, before the first item on a later page.
local function buildRows(rb)
    local v = state(rb)
    local items = v.items or buildItems(rb)
    local rows, marker_at = {}, nil
    local function marker()
        marker_at = #rows + 1
        rows[marker_at] = { text = Place.MARKER .. _("Your place"), mandatory = v.origin.label, bold = true, is_place = true }
    end
    for k, item in ipairs(items) do
        if not marker_at and item.pageno and item.pageno > v.origin.page then marker() end
        rows[#rows + 1] = { text = rowText(rb, item), mandatory = item.label, item = k }
    end
    if not marker_at then marker() end
    if #items == 0 then
        -- Nothing to list: say so, and say how one is made (rows that are read, not tapped).
        local showing = Bookmarks.showing()
        local how
        if showing ~= "all" and v.total > 0 then
            how = _("The menu button, top left, lists everything again.")
        elseif cornerBookmarks(rb.ui) then
            how = _("A tap in the top-right corner of a page bookmarks it. So does the button below.")
        else
            how = _("The button below bookmarks the page you are on.")
        end
        rows[#rows + 1] = { text = NONE[showing], dim = true, select_enabled = false }
        rows[#rows + 1] = { text = how, dim = true, select_enabled = false }
    end
    v.rows, v.marker_at = rows, marker_at
    return rows
end

local function rowOfItem(rows, k)
    for i, row in ipairs(rows) do
        if row.item == k then return i end
    end
end

----------------------------------------------------------------------------------------------------
-- An item on its page
----------------------------------------------------------------------------------------------------

--- Turns to item `k`. The first turn of a look puts the starting page in the location history.
function Bookmarks.showItem(rb, k)
    local v = state(rb)
    local item = v.items and v.items[k]
    if not item then return false end
    Place.leaving(v)
    rb:gotoBookmark(item.ann.page, item.ann.pos0) -- KOReader's own, as its list goes to one
    v.index = k
    return true
end

--- The rectangles of item `k` on the screen: a highlight's or a note's words. A page bookmark has none.
function Bookmarks.boxes(rb, k)
    local v = state(rb)
    local item = v.items and v.items[k]
    local ann = item and item.ann
    if not (ann and ann.drawer) then return nil end
    local ui = rb.ui
    if ui.rolling then
        local ok, boxes = pcall(ui.document.getScreenBoxesFromPositions, ui.document, ann.pos0, ann.pos1, true)
        if ok and type(boxes) == "table" and #boxes > 0 then return boxes end
        return nil
    end
    local boxes = {}
    for _i, pbox in ipairs(ann.pboxes or {}) do
        local ok, rect = pcall(ui.view.pageToScreenTransform, ui.view, ann.page, pbox)
        if ok and rect then boxes[#boxes + 1] = rect end
    end
    return #boxes > 0 and boxes or nil
end

----------------------------------------------------------------------------------------------------
-- The list
----------------------------------------------------------------------------------------------------

local function counted(v)
    local c, parts = v.counts, {}
    if c.bookmark > 0 then parts[#parts + 1] = c.bookmark == 1 and _("1 bookmark") or T(_("%1 bookmarks"), c.bookmark) end
    if c.highlight > 0 then parts[#parts + 1] = c.highlight == 1 and _("1 highlight") or T(_("%1 highlights"), c.highlight) end
    if c.note > 0 then parts[#parts + 1] = c.note == 1 and _("1 note") or T(_("%1 notes"), c.note) end
    return parts
end

local TITLES = {
    all = _("Bookmarks"),
    bookmark = _("Page bookmarks"),
    highlight = _("Highlights"),
    note = _("Notes"),
}

function Bookmarks.showList(rb)
    local v = begin(rb)
    closeWidgets(v)
    local here = Place.here(rb.ui)
    local away = Place.away(v)
    -- (made anew each time: what is listed can have changed, and KOReader renumbers pages after a turn of the reader)
    buildItems(rb)
    local rows = buildRows(rb)
    local showing = Bookmarks.showing()

    local buttons
    if away then
        buttons = {
            Place.backButton(v),
            { id = "stay", text = T(_("Stay on page %1"), here.label), callback = function() Place.stay(v) end },
        }
    else
        local marked = rb:isPageBookmarked()
        buttons = {
            {
                id = "mark",
                text = marked and T(_("Remove bookmark on page %1"), v.origin.label) or T(_("Bookmark page %1"), v.origin.label),
                callback = function() Bookmarks.toggleHere(rb) end,
            },
            Place.backButton(v),
        }
    end

    -- Under the title: how many there are; away from the reader's place, where that is and where the book is now.
    local parts
    if away then
        parts = { T(_("your place: page %1, now on %2"), v.origin.label, here.label) }
    elseif showing ~= "all" then
        parts = { T(_("%1 of %2 shown"), #v.items, v.total) }
    else
        parts = counted(v)
        if #parts == 0 then parts = { T(_("your place: page %1"), v.origin.label) } end
    end
    local focus = v.index and rowOfItem(rows, v.index) or v.marker_at
    rows.current = v.index and focus or nil -- (KOReader's list writes this row in bold)
    local list
    list = Place.List:new{
        name = "crossplay_bookmarks_list",
        buttons = buttons,
        focus = focus,
        menu_args = {
            title = TITLES[showing],
            subtitle = table.concat(parts, " · "),
            item_table = rows,
            items_per_page = 10,
            title_bar_left_icon = "appbar.menu",
            onLeftButtonTap = function() Bookmarks.chooseKinds(rb) end,
            onMenuHold = function(_menu, row)
                if row.item then Bookmarks.details(rb, row.item) end
                return true
            end,
        },
        on_gone = function() v.list = nil end,
        -- A row: the reader's own place goes back to it; anything else shows its page with the bar.
        on_choice = function(row)
            if row.is_place then return Place.back(v) end
            Bookmarks.showItem(rb, row.item)
            Place.showBar(v)
        end,
        -- Closed without a choice (the X, Back, Home): the book stays on the page it is on.
        on_close = function() return Place.stay(v) end,
    }
    v.list = list
    UIManager:show(list)
    return list
end

--- "Bookmark page N" / "Remove bookmark on page N" under the list: KOReader's own toggle, for the page the book
-- is on (the reader's place), and the list again with the change in it.
function Bookmarks.toggleHere(rb)
    local v = state(rb)
    if not rb:isPageBookmarked() and G_reader_settings:isTrue("bookmark_prompt") then
        -- KOReader is set to ask for a note on a new bookmark: the list makes way for its box.
        Place.stay(v)
        return rb._crossplay_bookmarks_stock.onToggleBookmark(rb)
    end
    rb._crossplay_bookmarks_stock.onToggleBookmark(rb)
    v.items, v.rows, v.index = nil, nil, nil
    logger.info("CrossPlay BOOKMARKS: the page's bookmark was " .. (rb:isPageBookmarked() and "set" or "cleared") .. " from the list")
    return Bookmarks.showList(rb)
end

--- The list's menu button: what the list shows, and the way to KOReader's own list.
function Bookmarks.chooseKinds(rb)
    local v = state(rb)
    local showing = Bookmarks.showing()
    local c = v.counts
    local dialog
    local function choice(kind, name, n)
        return {
            id = kind,
            text = (showing == kind and "\u{2713} " or "") .. T(_("%1 (%2)"), name, n),
            callback = function()
                v.dialog = nil
                UIManager:close(dialog)
                G_reader_settings:saveSetting(Bookmarks.SHOW, kind ~= "all" and kind or nil)
                v.items, v.rows, v.index = nil, nil, nil
                Bookmarks.showList(rb)
            end,
        }
    end
    dialog = ButtonDialog:new{
        name = "crossplay_bookmarks_kinds",
        title = _("Show in this list"),
        title_align = "center",
        buttons = {
            { choice("all", _("Everything"), v.total), choice("bookmark", _("Page bookmarks"), c.bookmark) },
            { choice("highlight", _("Highlights"), c.highlight), choice("note", _("Notes"), c.note) },
            {},
            {
                {
                    id = "stock",
                    text = _("KOReader's own list (select, edit, remove)"),
                    callback = function()
                        v.dialog = nil
                        UIManager:close(dialog)
                        Place.stay(v) -- (the book stays where it is; a page turned to keeps its way back)
                        rb._crossplay_bookmarks_stock.onShowBookmark(rb)
                    end,
                },
            },
        },
    }
    v.dialog = dialog
    UIManager:show(dialog)
    return dialog
end

local function madeOn(datetime)
    local y, mo, d, h, mi = tostring(datetime or ""):match("^(%d+)-(%d+)-(%d+) (%d+):(%d+)")
    if not y then return nil end
    local at = os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = tonumber(h), min = tonumber(mi) }
    local clock
    if G_reader_settings:isTrue("twelve_hour_clock") then
        clock = (os.date("%I:%M %p", at):gsub("^0", ""))
    else
        clock = os.date("%H:%M", at)
    end
    local day = os.date("%Y-%m-%d", at)
    local now = os.time()
    if day == os.date("%Y-%m-%d", now) then return T(_("today at %1"), clock) end
    if day == os.date("%Y-%m-%d", now - 86400) then return T(_("yesterday at %1"), clock) end
    return T(_("%1 at %2"), (os.date("%a, %b %d, %Y", at):gsub(" 0", " ")), clock)
end

local KIND_NAMES = { bookmark = _("Bookmark"), highlight = _("Highlight"), note = _("Note") }

--- A hold on a row: where it is and when it was made; a page bookmark can be removed here.
function Bookmarks.details(rb, k)
    local v = state(rb)
    local item = v.items and v.items[k]
    if not item then return end
    local ann = item.ann
    local lines = { T(_("Page %1"), item.label) .. (ann.chapter and ann.chapter ~= "" and (" · " .. ann.chapter) or "") }
    local made = madeOn(ann.datetime)
    lines[#lines + 1] = made and T(_("%1, made %2"), KIND_NAMES[item.kind], made) or KIND_NAMES[item.kind]
    if ann.note then lines[#lines + 1] = "“" .. Place.shorten(clean(ann.note), 200) .. "”" end
    local dialog
    local function gone()
        v.dialog = nil
        UIManager:close(dialog)
    end
    local row = {
        {
            id = "go",
            text = T(_("Go to page %1"), item.label),
            callback = function()
                gone()
                closeWidgets(v)
                Bookmarks.showItem(rb, k)
                Place.showBar(v)
            end,
        },
    }
    if item.kind == "bookmark" then
        row[#row + 1] = {
            id = "remove",
            text = _("Remove this bookmark"),
            callback = function()
                gone()
                Bookmarks.remove(rb, k)
            end,
        }
    end
    dialog = ButtonDialog:new{
        name = "crossplay_bookmarks_details",
        title = table.concat(lines, "\n"),
        buttons = { row, { { id = "close", text = _("Close"), callback = gone } } },
    }
    v.dialog = dialog
    UIManager:show(dialog)
    return dialog
end

--- Removes page bookmark `k` (KOReader's own removal, as its list does it) and shows the list without it.
function Bookmarks.remove(rb, k)
    local v = state(rb)
    local item = v.items and v.items[k]
    if not (item and item.kind == "bookmark") then return false end
    local index
    for i, ann in ipairs(rb.ui.annotation.annotations) do
        if ann == item.ann then index = i break end
    end
    if not index then return false end
    rb:removeItem(item.ann, index)
    local on_screen = v.index
    v.items, v.rows = nil, nil
    if on_screen then
        -- The item the book is on keeps its number, moves up one, or is the one that went.
        v.index = (on_screen == k and nil) or (on_screen > k and on_screen - 1) or on_screen
    end
    logger.info("CrossPlay BOOKMARKS: a page bookmark was removed from the list")
    Bookmarks.showList(rb)
    return true
end

----------------------------------------------------------------------------------------------------
-- On the open book
----------------------------------------------------------------------------------------------------

--- Kinda's toolbar when it is the window on top (its star is then what asked for a bookmark), else nil.
function Bookmarks.toolbarOnTop()
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if not w.toast then
            if w.name == Bookmarks.TOOLBAR and type(w.close) == "function" then return w end
            return nil
        end
    end
    return nil
end

local NEEDS = { "onShowBookmark", "onToggleBookmark", "addToMainMenu", "isPageBookmarked", "gotoBookmark", "removeItem",
    "getBookmarkPageNumber", "getBookmarkPageString" }

--- Puts this list on the open book's ReaderBookmark. KOReader's own stays reachable (the switch, and the list's
-- menu button), and takes over by itself when something here fails.
function Bookmarks.install(ui)
    local rb = ui and ui.bookmark
    if not rb or rb._crossplay_bookmarks_stock then return false end
    local missing
    for _i, name in ipairs(NEEDS) do
        if type(rb[name]) ~= "function" then missing = name break end
    end
    if not missing and not (ui.annotation and type(ui.annotation.annotations) == "table") then missing = "the annotations" end
    if not missing and not (ui.link and ui.link.addCurrentLocationToStack and ui.link.getCurrentLocation
        and ui.link.popFromLocationStack) then missing = "the location history" end
    if missing then
        logger.warn("CrossPlay BOOKMARKS: KOReader's own bookmarks are left as they are (" .. missing .. " is not there)")
        return false
    end
    local stock = {}
    for _i, name in ipairs(NEEDS) do stock[name] = rb[name] end
    rb._crossplay_bookmarks_stock = stock
    -- What the star rests on in Kinda (its toolbar's name, its close, the call its star makes).
    pcall(function() require("crossplay_hooks").probe(Bookmarks.HOOK) end)

    -- Runs `fn`; when it fails, the look is put away and KOReader's own does the job.
    local function guarded(what, fn, fallback)
        local ok, err = pcall(fn)
        if ok then return true end
        logger.warn("CrossPlay BOOKMARKS: " .. what .. " failed, KOReader's own takes over:", err)
        pcall(finish, rb)
        return fallback()
    end

    -- KOReader's "Bookmarks" row, its gesture (a two-finger swipe to the left) and its action.
    rb.onShowBookmark = function(self, ...)
        if not Bookmarks.enabled() then return stock.onShowBookmark(self, ...) end
        return guarded("the list", function()
            enter(self)
            Bookmarks.showList(self)
        end, function() return stock.onShowBookmark(self) end)
    end
    -- The star of Kinda's toolbar asks for the page's bookmark to be set or cleared: with the toolbar on top, it
    -- opens the bookmarks instead. Anything else that asks (the corner of the page, a gesture) is KOReader's.
    rb.onToggleBookmark = function(self, ...)
        local toolbar = Bookmarks.enabled() and Bookmarks.toolbarOnTop()
        if not toolbar then return stock.onToggleBookmark(self, ...) end
        return guarded("the list from the toolbar", function()
            toolbar:close()
            enter(self)
            Bookmarks.showList(self)
            pcall(function() require("crossplay_hooks").probe(Bookmarks.HOOK) end)
        end, function() return stock.onToggleBookmark(self) end)
    end
    -- The switch, first in KOReader's bookmark settings.
    rb.addToMainMenu = function(self, menu_items)
        stock.addToMainMenu(self, menu_items)
        local settings = menu_items.bookmarks_settings
        if type(settings) ~= "table" or type(settings.sub_item_table) ~= "table" then return end
        table.insert(settings.sub_item_table, 1, {
            text = _("A list that says what each one is, with a way back"),
            help_text = _("The star in the reading toolbar opens the bookmarks of the book: each with its chapter and the first words of its page, your own place as a row among them, and Back to page N on screen until you leave. A tap in the top-right corner of a page still bookmarks it at once. Off: KOReader's own list, and the star sets or clears the bookmark of the page."),
            checked_func = Bookmarks.enabled,
            callback = function()
                G_reader_settings:saveSetting(Bookmarks.SETTING, not Bookmarks.enabled())
                pcall(finish, self)
            end,
            separator = true,
        })
    end
    return true
end

return Bookmarks
