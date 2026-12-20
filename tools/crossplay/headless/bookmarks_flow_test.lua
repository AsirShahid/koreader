-- Bookmarks that are easy to find while reading (crossplay_bookmarks.lua), headless at the Verta's size with the
-- pinned Kinda and Bookshelf loaded as on the Verta. Driven by tools/crossplay/bookmarks/run_e2e.sh. Presses are
-- real tap, hold and swipe gestures on the real widgets; page and Home keys go through the input router.
--   * the star of Kinda's toolbar opens the bookmarks and closes the toolbar; it sets no bookmark by itself; a
--     book with none says so and says how one is made; "Bookmark page N" under the list sets it, the list shows
--     it at once, the same button removes it; a tap in the top-right corner still bookmarks at once
--   * a book in use: KOReader's own gesture opens the same list; the reader's place is a row among the rest in
--     book order and the list opens on it; a page bookmark shows its chapter and the first words of its page, so
--     two in one chapter read differently; a highlight its words; a note the note, then the words
--   * a row's page: the bar with every button named, never over a highlight (at the top when the highlight is
--     low), on-screen and page-button steps, the ends, Back to page N (no trace), Stay here / a tap outside (the
--     page kept, a notice, one swipe right returns), the list again from the bar, the place row, Home
--   * the list's menu button: page bookmarks only (remembered), everything again, a kind with none, KOReader's
--     own list; a hold on a row: where and when, Go to, Remove (page bookmarks only)
--   * a look left open from outside, a failure inside (KOReader's own takes over), the switch (off: the star
--     sets the bookmark at once and KOReader's own list comes: the control), KOReader's note prompt on a new
--     bookmark, landscape, and a PDF
-- BOOKMARKS_MUTANT=stock (no hook), nowords (a bookmark without the words of its page), nostack (the starting
-- page not put in the location history), nodock (the bar always at the bottom): each must fail.
-- Prints CHECK lines and "BOOKMARKS PASS" / "BOOKMARKS FAIL n of m".
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Device = require("device")
local Key = require("device/key")
local InfoMessage = require("ui/widget/infomessage")
local TextBoxWidget = require("ui/widget/textboxwidget")
local ReaderUI = require("apps/reader/readerui")
local Screen = Device.screen
local shots = os.getenv("KO_SHOTS")
local book = os.getenv("BOOKMARKS_BOOK")
local MUTANT = os.getenv("BOOKMARKS_MUTANT") or ""

local failed, total = 0, 0
local function check(name, ok, extra)
    total = total + 1
    io.stderr:write(string.format("CHECK %-86s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "BOOKMARKS PASS\n" or string.format("BOOKMARKS FAIL %d of %d\n", failed, total))
    UIManager:quit()
end
local function shot(name)
    if not shots then return end
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    Screen:shot(shots .. "/" .. name .. ".png")
end
local function gesture(ges, x, y, more)
    local ev = { ges = ges, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").realtime() }
    for k, val in pairs(more or {}) do ev[k] = val end
    UIManager:sendEvent(Event:new("Gesture", ev))
end
local function tapAt(x, y) gesture("tap", x, y) end
local function centre(w)
    assert(w and w.dimen, "no widget on screen")
    return w.dimen.x + math.floor(w.dimen.w / 2), w.dimen.y + math.floor(w.dimen.h / 2)
end
local function tapWidget(w) tapAt(centre(w)) end
local function key(name)
    UIManager:sendEvent(Event:new("KeyPress", Key:new(name, {})))
    UIManager:sendEvent(Event:new("KeyRelease", Key:new(name, {})))
end
local function find(w, pred, depth)
    depth = depth or 0
    if type(w) ~= "table" or depth > 16 then return nil end
    if pred(w) then return w end
    for _i, child in ipairs(w) do
        local hit = find(child, pred, depth + 1)
        if hit then return hit end
    end
    return nil
end
local function top()
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if not w.toast and getmetatable(w) ~= InfoMessage then return w end
    end
end
local function toastText()
    for _i, entry in ipairs(UIManager._window_stack) do
        if entry.widget.toast then return tostring(entry.widget.text) end
    end
    return nil
end
local function clearToasts()
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if w.toast or getmetatable(w) == InfoMessage then UIManager:close(w) end
    end
end
local function squeeze(text)
    return (tostring(text or ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end
-- A row's text as it reads: `bold` what is in bold, `rest` what follows it.
local function parts(text)
    text = tostring(text)
    local bold = text:match(TextBoxWidget.PTF_BOLD_START .. "(.-)" .. TextBoxWidget.PTF_BOLD_END)
    local rest = text:match(TextBoxWidget.PTF_BOLD_END .. "%s*(.*)$")
    return bold, rest
end
-- (the words of a page as the list shows them: without the "… " before and the "…" after)
local function bare(words)
    return (tostring(words or ""):gsub("^… ", ""):gsub("…$", ""))
end

local rui, bm, B, doc, P0, pages
local function v() return bm._crossplay_bookmarks or {} end
local function W() return Screen:getWidth() end
local function H() return Screen:getHeight() end
local function topName()
    local w = top()
    if not w then return "none" end
    if w == rui then return "reader" end
    return tostring(w.name or w.title or (w[1] and w[1].title) or "?")
end
local function page() return rui:getCurrentPage() end
local function stack() return #rui.link.location_stack end
local function notes() return #rui.annotation.annotations end
local function listUp() return v().list ~= nil and top() == v().list end
local function barUp() return v().bar ~= nil and top() == v().bar end
-- KOReader's own bookmark list when it is the window on top: its Menu and how many it says it lists. Until
-- KOReader's Dec 12 rework of the list (#16523, in the Verta's v2026.07.2-411) ReaderBookmark kept it as
-- bookmark_menu, a container around the Menu, titled "Bookmarks (6)". Since, ui/widget/bookmarkbrowser shows the
-- Menu itself, titled "Bookmarks: 6", and ReaderBookmark keeps no handle on it: it is told by what that list has.
local function stockList()
    local w = top()
    if not w or w == rui then return nil end
    local menu
    if bm.bookmark_menu ~= nil then
        if w ~= bm.bookmark_menu then return nil end
        menu = w[1]
    elseif w ~= v().list and w.title_bar and w.title_bar_fm_style and w.search_callback and w.close_callback then
        menu = w
    end
    if not menu then return nil end
    -- (the title as given when the Menu was made, or as its title bar shows it once the list was filled)
    local tb = menu.title_bar
    for _i, title in ipairs({ tostring(menu.title), tostring(tb and tb.title), tostring(tb and tb.title_widget and tb.title_widget.text) }) do
        local n = tonumber(title:match("^Bookmarks[%s:(]+(%d+)"))
        if n then return menu, n, title end
    end
    return menu, nil, tostring(menu.title)
end
local function stockUp() return (stockList()) ~= nil end
local function toolbarShown()
    local T = package.loaded["kinda/toolbar"]
    return T ~= nil and T.is_shown()
end
-- Everything above the book closed, the book on page `p`, no history.
local function reset(p)
    clearToasts()
    -- (KOReader's own list is closed the way its X closes it: KOReader tells by it whether a list is open)
    local own = bm.bookmark_menu and bm.bookmark_menu[1]
    if own and own.close_callback then
        own.close_callback()
    elseif stockUp() then
        (stockList()):onClose() -- (since the rework: the Menu's own close, which tells the browser)
    end
    while #UIManager._window_stack > 0 and UIManager._window_stack[#UIManager._window_stack].widget ~= rui do
        UIManager:close(UIManager._window_stack[#UIManager._window_stack].widget)
    end
    rui.link:onClearLocationStack()
    rui.link.swipe_back_resist = false
    rui:handleEvent(Event:new("GotoPage", p or P0))
end
local function swipeRight()
    clearToasts()
    local x, y, d = math.floor(W() * 0.3), math.floor(H() * 0.5), math.floor(W() * 0.4)
    UIManager:sendEvent(Event:new("Gesture", { ges = "swipe", direction = "east", distance = d,
        pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, end_pos = Geom:new{ x = x + d, y = y, w = 0, h = 0 },
        time = require("ui/time").now() }))
end
local function star()
    local tb = top()
    if not tb or tb.name ~= "kinda_toolbar" then return nil end
    return find(tb, function(w) return (w.icon == "star.empty" or w.icon == "star.full") and w.callback ~= nil end)
end
local function rowWidget(row)
    local list = v().list
    return find(list.menu.item_group, function(w) return w.entry == row end)
end
-- Shows the list page holding row `i` and returns the row's widget.
local function rowOnScreen(i)
    local list = v().list
    list.menu:onGotoPage(list.menu:getPageNumber(i))
    UIManager:forceRePaint()
    return rowWidget(v().rows[i])
end
local function tapRow(i) tapWidget(rowOnScreen(i)) end
local function holdRow(i)
    local x, y = centre(rowOnScreen(i))
    gesture("hold", x, y)
end
-- The item (its number in the list's order) of a kind on a page, and its row.
local function itemOn(kind, pageno)
    for k, item in ipairs(v().items or {}) do
        if item.kind == kind and item.pageno == pageno then return k end
    end
end
local function rowOf(k)
    for i, row in ipairs(v().rows or {}) do
        if row.item == k then return i end
    end
end
local function rowFor(kind, pageno)
    local k = itemOn(kind, pageno)
    return k and v().rows[rowOf(k)], k
end
local function overlap(a, b)
    return not (a.y + a.h <= b.y or a.y >= b.y + b.h or a.x + a.w <= b.x or a.x >= b.x + b.w)
end
-- The bar on screen, whole, and clear of the words of the item it belongs to (when it has words to cover).
local function barClear()
    UIManager:forceRePaint()
    local bar = v().bar
    local d = bar and bar.movable and bar.movable.dimen
    if not d then return false, "no bar" end
    if d.y < 0 or d.y + d.h > H() then return false, "bar off the screen at y " .. d.y end
    for _i, b in ipairs(B.boxes(bm, v().index) or {}) do
        if overlap(b, d) then return false, string.format("words at y %d..%d under the bar at %d..%d", b.y, b.y + b.h, d.y, d.y + d.h) end
    end
    return true, d.y
end
local function pageText(p)
    local from = doc:getPageXPointer(p)
    local to = p < doc:getPageCount() and doc:getPageXPointer(p + 1)
    return squeeze(to and doc:getTextFromXPointers(from, to) or doc:getTextFromXPointer(from))
end
local function show() rui:handleEvent(Event:new("ShowBookmark")) end

-- Steps: { delay, fn } or { cond, fn, timeout } (fn runs when cond holds, or after the timeout with false).
local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay = delay, fn = fn } end
-- (a mutant run waits less: most of its windows never come)
local WAIT = MUTANT ~= "" and 4 or 20
local function when(cond, fn, timeout) steps[#steps + 1] = { cond = cond, fn = fn, timeout = timeout or WAIT } end
local function run()
    local s = table.remove(steps, 1)
    if not s then return finish() end
    local function go(arg)
        local ok, err = pcall(s.fn, arg)
        if not ok then check("a step ran to its end", false, tostring(err)) end
        run()
    end
    if s.cond then
        local t0 = os.time()
        local function poll()
            local okc, val = pcall(s.cond)
            if okc and val then return UIManager:scheduleIn(0.4, function() go(true) end) end
            if os.time() - t0 > s.timeout then return go(false) end
            UIManager:scheduleIn(0.2, poll)
        end
        poll()
    else
        UIManager:scheduleIn(s.delay, function() go() end)
    end
end

UIManager:scheduleIn(2, function()
    ReaderUI:showReader(book)
    local t0 = os.time()
    local function ready()
        local r = ReaderUI.instance
        if r and r.document and r.bookmark and r.link and r.crossplay and r.bookmark._crossplay_bookmarks_stock then return true end
        return os.time() - t0 > 40
    end
    when(ready, function()
        rui = ReaderUI.instance
        bm, doc = rui.bookmark, rui.document
        B = require("crossplay_bookmarks")
        check("the book opened and its bookmarks are CrossPlay's", bm._crossplay_bookmarks_stock ~= nil)
        check("Kinda is loaded, as on the Verta", package.loaded["kinda/reader"] ~= nil or rui.kinda ~= nil)
    end, 45)
    step(1.5, function()
        clearToasts()
        pages = doc:getPageCount()
        P0 = math.floor(pages / 2)
        check("the book has pages either side, and no bookmarks", pages >= 20 and notes() == 0, pages .. " pages, " .. notes())
        rui:handleEvent(Event:new("GotoPage", P0))
        -- The mutants: the same checks on the code with one part taken out.
        if MUTANT == "stock" then
            for _i, name in ipairs({ "onShowBookmark", "onToggleBookmark", "addToMainMenu" }) do bm[name] = nil end
        elseif MUTANT == "nowords" then
            B.firstWords = function() return nil end
        elseif MUTANT == "nostack" then
            local real = B.showItem
            B.showItem = function(r, k)
                r._crossplay_bookmarks.moved = true
                return real(r, k)
            end
        elseif MUTANT == "nodock" then
            B.state(bm).on_top = function() return false end
        end
        local items = {}
        bm:addToMainMenu(items)
        local row = items.bookmarks_settings and items.bookmarks_settings.sub_item_table[1]
        check("[switch] first in KOReader's bookmark settings, and on", row and row.checked_func and row.checked_func() == true
            and tostring(row.text):find("way back", 1, true) ~= nil, row and tostring(row.text))
    end)

    -- The star of Kinda's toolbar, in a book with no bookmarks ----------------------------------------------------------
    step(0.8, function() tapAt(math.floor(W() / 2), math.floor(H() / 2)) end)
    step(1.5, function()
        check("a tap in the middle opens Kinda's toolbar, with its star empty", topName() == "kinda_toolbar" and star() ~= nil
            and star().icon == "star.empty", topName())
        if star() then tapWidget(star()) end
    end)
    step(1.5, function()
        local list = v().list
        check("[star] the star opens the bookmarks", listUp() and list.menu.title == "Bookmarks", topName())
        check("[star] ... and Kinda's toolbar is closed", not toolbarShown() and listUp())
        check("[star] it sets no bookmark, and the page has not moved", notes() == 0 and page() == P0 and stack() == 0,
            notes() .. " " .. page() .. "/" .. stack())
        local hook = require("crossplay_hooks").state["kinda.toolbar_star"]
        check("[star] the hook into Kinda's toolbar reports ok", hook and hook.state == "ok", hook and (hook.state .. " " .. tostring(hook.detail)))
        if not listUp() then return end
        local rows = v().rows
        check("[none] the reader's place, then two lines that are read and not tapped", #rows == 3 and rows[1].is_place
            and rows[2].select_enabled == false and rows[3].select_enabled == false, tostring(#rows))
        check("[none] it says there are none, and how one is made", tostring(rows[2].text) == "No bookmarks in this book yet."
            and tostring(rows[3].text):find("top-right corner", 1, true) ~= nil, tostring(rows[3] and rows[3].text))
        local mark, back = list.bar:getButtonById("mark"), list.bar:getButtonById("back")
        check("[none] under the list: Bookmark page N and Back to page N", mark and mark.text == "Bookmark page " .. P0
            and back and tostring(back.text):find("Back to page " .. P0, 1, true) ~= nil, mark and tostring(mark.text))
        shot("1-none")
        tapRow(2)
    end)
    step(1.0, function()
        check("[none] a tap on the line that says so does nothing", listUp() and page() == P0, topName())
        if listUp() then tapWidget(v().list.bar:getButtonById("mark")) end
    end)
    step(1.5, function()
        check("[mark] Bookmark page N: the page is bookmarked, its dog-ear set", notes() == 1 and bm:isPageBookmarked()
            and rui.view.dogear_visible == true, tostring(notes()))
        check("[mark] the list is there again with the bookmark in it, before the reader's place", listUp() and #v().rows == 2
            and v().rows[1].item == 1 and v().rows[2].is_place, topName())
        local mark = listUp() and v().list.bar:getButtonById("mark")
        check("[mark] the button now removes it", mark and mark.text == "Remove bookmark on page " .. P0, mark and tostring(mark.text))
        if mark then tapWidget(mark) end
    end)
    step(1.5, function()
        local mark = listUp() and v().list.bar:getButtonById("mark")
        check("[mark] Remove bookmark on page N: gone, the dog-ear with it, the button as before", notes() == 0
            and not bm:isPageBookmarked() and rui.view.dogear_visible ~= true and mark and mark.text == "Bookmark page " .. P0,
            notes() .. " " .. tostring(mark and mark.text))
        if listUp() then tapWidget(v().list.menu.title_bar.right_button) end
    end)
    step(1.0, function()
        check("[none] the X: back in the book on the same page, no history, no notice", topName() == "reader" and page() == P0
            and stack() == 0 and not v().active and toastText() == nil, topName() .. " " .. page() .. "/" .. stack())
        tapAt(math.floor(W() * 15 / 16), math.floor(H() / 16))
    end)
    step(1.0, function()
        check("[corner] a tap in the top-right corner still bookmarks the page at once", bm:isPageBookmarked() and notes() == 1
            and topName() == "reader", notes() .. " " .. topName())
        tapAt(math.floor(W() * 15 / 16), math.floor(H() / 16))
    end)
    step(1.0, function()
        check("[corner] ... and a second tap clears it", not bm:isPageBookmarked() and notes() == 0, tostring(notes()))
    end)

    -- A book in use: four page bookmarks (two in one chapter), a highlight low on its page, a note high on its page ----
    local PA, PB, PC, PD -- the bookmarked pages: PA and PB in one chapter before the reader's place, PC and PD after
    local LOW, HIGH -- the pages of the highlight and of the note
    local LOW_WORD, HIGH_WORD -- and the words they are on
    local NOTE = "Is this the same lantern as before?"
    step(0.5, function()
        for p = 3, P0 - 3 do
            local a, b = rui.toc:getTocTitleByPage(p), rui.toc:getTocTitleByPage(p + 1)
            if a ~= "" and a == b then PA, PB = p, p + 1 break end
        end
        PC, PD = P0 + 3, pages - 2
        check("[setup] two pages of one chapter before the reader's place", PA ~= nil, tostring(PA))
        for _i, p in ipairs({ PA, PB, PC, PD }) do bm:toggleBookmark(p) end
        -- (highlights as KOReader keeps them, made from the word on the last line of one page and from a word at
        -- the top of another, whatever the layout: Kinda's releases lay the page out differently)
        local function wordAt(p, from_y, to_y, dy)
            rui:handleEvent(Event:new("GotoPage", p))
            UIManager:forceRePaint()
            for y = from_y, to_y, dy do
                for _i, x in ipairs({ 0.5, 0.3, 0.7 }) do
                    local w = doc:getWordFromPosition(Geom:new{ x = math.floor(W() * x), y = y, w = 0, h = 0 }, true)
                    -- (a place under the last line can answer with the first word of the next page)
                    if w and w.pos0 and w.pos1 and w.sbox and w.word and #w.word >= 3
                        and doc:getPageFromXPointer(w.pos0) == p and doc:getPageFromXPointer(w.pos1) == p then return w end
                end
            end
        end
        local low, high
        for p = P0 + 4, PD - 1 do
            local w = wordAt(p, H() - 20, math.floor(H() * 0.86), -12)
            if w and w.sbox.y + w.sbox.h > H() * 0.86 then low, LOW = w, p break end
        end
        for p = P0 + 4, PD - 1 do
            local w = p ~= LOW and wordAt(p, 20, math.floor(H() * 0.3), 12)
            if w then high, HIGH = w, p break end
        end
        check("[setup] a word on the last line of one page and a word at the top of another", low ~= nil and high ~= nil,
            tostring(LOW) .. " " .. tostring(HIGH))
        local function highlight(w, note)
            local word = squeeze(w.word) -- (KOReader tidies the text it keeps for a highlight)
            rui.annotation:addItem({ page = w.pos0, pos0 = w.pos0, pos1 = w.pos1, drawer = "lighten", color = "yellow",
                text = word, chapter = rui.toc:getTocTitleByPage(w.pos0), note = note })
            return word
        end
        if low then LOW_WORD = highlight(low) end
        if high then HIGH_WORD = highlight(high, NOTE) end
        rui.view:resetHighlightBoxesCache() -- (as KOReader does when a highlight is made: the pages are drawn anew)
        reset()
        check("[setup] six in the book: four bookmarks, a highlight, a note", notes() == 6, tostring(notes()))
    end)
    step(1.0, function()
        local x, y, d = math.floor(W() * 0.7), math.floor(H() * 0.5), math.floor(W() * 0.4)
        gesture("two_finger_swipe", x, y, { direction = "west", distance = d, time = require("ui/time").now() })
    end)
    local KC -- the item of the bookmark on PC
    when(listUp, function(up)
        check("[list] KOReader's own gesture (a two-finger swipe to the left) opens this list", up, topName())
        if not up then return end
        local s, list = v(), v().list
        check("[list] the book has not moved and nothing is in the location history", page() == P0 and stack() == 0,
            page() .. "/" .. stack())
        check("[list] six rows and one more for the reader's place", #s.items == 6 and #s.rows == 7, #s.items .. "/" .. #s.rows)
        check("[list] under the title: how many of each", list.menu.subtitle == "4 bookmarks · 1 highlight · 1 note",
            tostring(list.menu.subtitle))
        local m = s.marker_at
        local place_row = s.rows[m]
        check("[list] the place row is named and carries its page", place_row.is_place and tostring(place_row.text):find("Your place", 1, true) ~= nil
            and tostring(place_row.mandatory) == tostring(P0), tostring(place_row.text))
        local order_ok, last = m == 3, 0
        for i, row in ipairs(s.rows) do
            if row.item then
                local p = s.items[row.item].pageno
                if (i < m and p > P0) or (i > m and p <= P0) or p < last then order_ok = false end
                last = p
            end
        end
        check("[list] in the order of the book, the two earlier bookmarks before the place row and the rest after", order_ok, "place row " .. m)
        check("[list] it opens on the place row", list.menu.page == list.menu:getPageNumber(m) and rowWidget(place_row) ~= nil,
            tostring(list.menu.page))
        local ra, rb_ = rowFor("bookmark", PA), rowFor("bookmark", PB)
        local chapter = rui.toc:getTocTitleByPage(PA)
        local ha, wa = parts(ra and ra.text)
        local hb, wb = parts(rb_ and rb_.text)
        check("[words] a page bookmark carries its chapter in bold and its page on the right", ha == chapter and hb == chapter
            and tostring(ra.mandatory) == tostring(PA) and tostring(rb_.mandatory) == tostring(PB), tostring(ha))
        check("[words] ... and then the first words of its own page", wa ~= nil and #bare(wa) >= 30
            and pageText(PA):find(bare(wa), 1, true) ~= nil and pageText(PB):find(bare(wb), 1, true) ~= nil, tostring(wa))
        check("[words] so two bookmarks in one chapter read differently", ra ~= nil and rb_ ~= nil and ra.text ~= rb_.text, tostring(wb))
        local rh = rowFor("highlight", LOW)
        check("[words] a highlight shows its words", rh ~= nil and LOW_WORD ~= nil and tostring(rh.text):find(LOW_WORD, 1, true) ~= nil
            and tostring(rh.mandatory) == tostring(LOW), rh and tostring(rh.text))
        local rn = rowFor("note", HIGH)
        local hn, wn = parts(rn and rn.text)
        check("[words] a note shows the note in bold, then the words it is on", hn == NOTE and HIGH_WORD ~= nil and wn == HIGH_WORD,
            tostring(hn) .. " / " .. tostring(wn))
        local mark, back = list.bar:getButtonById("mark"), list.bar:getButtonById("back")
        check("[list] under the list: Bookmark page N and Back to page N", mark and mark.text == "Bookmark page " .. P0
            and back and tostring(back.text):find("Back to page " .. P0, 1, true) ~= nil, mark and tostring(mark.text))
        shot("2-list")
        KC = itemOn("bookmark", PC)
        tapRow(rowOf(KC))
    end)

    -- A row's page ----------------------------------------------------------------------------------------------------
    when(barUp, function(up)
        check("[item] a tap on a bookmark shows the bar", up, topName())
        if not up then return end
        local s, bar = v(), v().bar
        check("[item] the book is on that bookmark's page, its dog-ear showing", page() == PC and s.index == KC
            and rui.view.dogear_visible == true, page() .. " want " .. PC)
        check("[item] the starting page went into the location history, once", stack() == 1, tostring(stack()))
        local back, stay, mid = bar:getButtonById("back"), bar:getButtonById("stay"), bar:getButtonById("counter")
        check("[item] the bar names the way back by its page", back and tostring(back.text):find("Back to page " .. P0, 1, true) ~= nil,
            back and tostring(back.text))
        check("[item] ... and Stay here, Previous, Next, and which one this is", stay and stay.text == "Stay here"
            and tostring(bar:getButtonById("prev").text):find("Previous", 1, true) ~= nil
            and tostring(bar:getButtonById("next").text):find("Next", 1, true) ~= nil
            and mid.text == KC .. " of 6 · List", mid and tostring(mid.text))
        local clear, where = barClear()
        check("[item] the bar is on screen, at the bottom for a page bookmark", clear and s.bar_on_top == false
            and tonumber(where) and where > H() / 2, tostring(where))
        shot("3-item")
        tapWidget(bar:getButtonById("next"))
    end)
    step(1.2, function()
        local s, bar = v(), v().bar
        check("[step] Next: the next one, its page, the count", s.index == KC + 1 and page() == s.items[KC + 1].pageno
            and bar:getButtonById("counter").text == (KC + 1) .. " of 6 · List", tostring(s.index))
        check("[step] ... and nothing more in the location history", stack() == 1, tostring(stack()))
        tapWidget(bar:getButtonById("prev"))
    end)
    step(1.2, function()
        check("[step] Previous: back on the one before", v().index == KC and page() == PC, tostring(v().index))
        key("LPgFwd")
    end)
    step(1.2, function()
        check("[step] the page-forward button goes to the next one", v().index == KC + 1 and barUp(), tostring(v().index))
        key("LPgBack")
    end)
    step(1.2, function()
        check("[step] the page-back button goes to the one before", v().index == KC and barUp(), tostring(v().index))
        -- Every one from here to the last, then back to the first: each on its page, the bar never over its words.
        local s, bar = v(), v().bar
        local covered, tops, bottoms, wrong_page = 0, 0, 0, 0
        local function look()
            local clear = barClear()
            if not clear then covered = covered + 1 end
            if s.bar_on_top then tops = tops + 1 else bottoms = bottoms + 1 end
            if page() ~= s.items[s.index].pageno then wrong_page = wrong_page + 1 end
        end
        for _k = s.index + 1, #s.items do bar.crossplay_step(1) look() end
        check("[walk] forward to the last one", s.index == 6 and bar:getButtonById("next").enabled == false, tostring(s.index))
        for _k = 5, 1, -1 do bar.crossplay_step(-1) look() end
        check("[walk] back to the first", s.index == 1 and bar:getButtonById("prev").enabled == false
            and bar:getButtonById("next").enabled == true, tostring(s.index))
        check("[walk] each on its own page", wrong_page == 0 and page() == PA, tostring(wrong_page))
        check("[walk] the bar never covered a highlight's words", covered == 0, covered .. " covered")
        check("[walk] the bar went to the top for the highlight low on its page, and stayed at the bottom for the rest",
            tops >= 1 and bottoms > tops, tops .. " top, " .. bottoms .. " bottom")
        check("[walk] still one entry in the location history", stack() == 1, tostring(stack()))
        key("LPgBack")
    end)
    step(1.0, function()
        check("[walk] before the first one: stays, and says so", v().index == 1 and barUp()
            and tostring(toastText()):find("first one", 1, true) ~= nil, tostring(toastText()))
        clearToasts()
        tapWidget(v().bar:getButtonById("back"))
    end)
    step(1.2, function()
        check("[back] Back to page N: the book is on the starting page", topName() == "reader" and page() == P0, topName() .. " " .. page())
        check("[back] ... with nothing left in the location history, no notice, the look over", stack() == 0 and toastText() == nil
            and not v().active, stack() .. " " .. tostring(toastText()))
        show()
    end)

    -- Stay: a tap outside the bar ---------------------------------------------------------------------------------------
    when(listUp, function(up)
        check("[stay] KOReader's Bookmarks action opens the list", up, topName())
        if up then tapRow(rowOf(itemOn("bookmark", PA))) end
    end)
    when(barUp, function(up)
        if not up then return check("[stay] the bar came up", false, topName()) end
        check("[stay] a bookmark before the reader's place: its page", page() == PA, tostring(page()))
        local d = v().bar.movable.dimen
        local y = d.y > H() / 2 and math.floor(H() * 0.2) or math.floor(H() * 0.8)
        tapAt(math.floor(W() / 2), y)
    end)
    step(1.0, function()
        check("[stay] a tap outside the bar closes it and keeps the page", topName() == "reader" and page() == PA, topName() .. " " .. page())
        check("[stay] the starting page stays in the location history", stack() == 1 and not v().active, tostring(stack()))
        local text = tostring(toastText())
        check("[stay] a notice says how to return, by the page", text:find("Swipe right", 1, true) ~= nil
            and text:find("page " .. P0, 1, true) ~= nil, text)
        shot("4-stayed")
        swipeRight()
    end)
    step(1.0, function()
        check("[stay] one swipe right is back on the starting page", page() == P0 and stack() == 0, page() .. "/" .. stack())
        reset()
        show()
    end)

    -- The list again from the bar, the place row, Home ------------------------------------------------------------------
    when(listUp, function(up)
        if not up then return check("[relist] the list came up", false, topName()) end
        tapRow(rowOf(KC))
    end)
    when(barUp, function(up)
        if not up then return check("[relist] the bar came up", false, topName()) end
        tapWidget(v().bar:getButtonById("counter"))
    end)
    when(listUp, function(up)
        check("[relist] the count button shows the list again", up, topName())
        if not up then return end
        local s, list = v(), v().list
        check("[relist] the bookmark on screen is the row in bold, and the list is on its page", s.rows.current == rowOf(KC)
            and list.menu.page == list.menu:getPageNumber(rowOf(KC)), tostring(s.rows.current))
        check("[relist] under the title: the starting page and the page now", list.menu.subtitle == "your place: page " .. P0 .. ", now on " .. PC,
            tostring(list.menu.subtitle))
        local back, stay = list.bar:getButtonById("back"), list.bar:getButtonById("stay")
        check("[relist] under the list: Back to page N and Stay on page M, and no bookmark button for another page", back and stay
            and tostring(back.text):find("Back to page " .. P0, 1, true) ~= nil and stay.text == "Stay on page " .. PC
            and list.bar:getButtonById("mark") == nil, stay and tostring(stay.text))
        shot("5-list-from-a-bookmark")
        tapWidget(stay)
    end)
    step(1.0, function()
        check("[relist] Stay on page M: that page, the notice, the history", topName() == "reader" and page() == PC
            and stack() == 1 and tostring(toastText()):find("Swipe right", 1, true) ~= nil, topName() .. " " .. page())
        swipeRight()
    end)
    step(1.0, function()
        check("[relist] ... and a swipe right is back on the starting page", page() == P0, tostring(page()))
        reset()
        show()
    end)
    when(listUp, function(up) if up then tapRow(rowOf(KC)) end end)
    when(barUp, function(up) if up then tapWidget(v().bar:getButtonById("counter")) end end)
    when(listUp, function(up)
        if not up then return check("[place] the list came up", false, topName()) end
        tapRow(v().marker_at)
    end)
    step(1.0, function()
        check("[place] a tap on the place row goes back to it, no trace", topName() == "reader" and page() == P0 and stack() == 0,
            topName() .. " " .. page() .. "/" .. stack())
        show()
    end)
    when(listUp, function(up)
        if not up then return check("[keys] the list came up", false, topName()) end
        key("Home")
    end)
    step(1.5, function()
        check("[keys] the Home button on the list closes it, not the book", ReaderUI.instance == rui and topName() == "reader"
            and page() == P0 and stack() == 0, topName())
        show()
    end)
    when(listUp, function(up)
        if not up then return check("[keys] the list came up", false, topName()) end
        tapRow(rowOf(KC))
    end)
    when(barUp, function(up)
        if not up then return check("[keys] the bar came up", false, topName()) end
        key("Home")
    end)
    step(1.5, function()
        check("[keys] the Home button on the bar closes it, not the book: the page kept, the way back kept",
            ReaderUI.instance == rui and topName() == "reader" and page() == PC and stack() == 1, topName() .. " " .. page() .. "/" .. stack())
        reset()
        show()
    end)

    -- A bookmark on the page the reader is on ---------------------------------------------------------------------------
    when(listUp, function(up)
        if not up then return check("[same page] the list came up", false, topName()) end
        tapWidget(v().list.bar:getButtonById("mark"))
    end)
    step(1.5, function()
        local k = itemOn("bookmark", P0)
        check("[same page] Bookmark page N in a book in use: one more, listed just before the reader's place", notes() == 7 and k ~= nil
            and listUp() and rowOf(k) == v().marker_at - 1, tostring(notes()))
        if k and listUp() then tapRow(rowOf(k)) end
    end)
    when(barUp, function(up)
        if not up then return check("[same page] the bar came up", false, topName()) end
        check("[same page] its page is the page the reader is on", page() == P0, tostring(page()))
        tapWidget(v().bar:getButtonById("stay"))
    end)
    step(1.0, function()
        check("[same page] Stay here: nothing to go back to, so no notice and nothing in the location history", topName() == "reader"
            and page() == P0 and stack() == 0 and toastText() == nil and not v().active, stack() .. " " .. tostring(toastText()))
        show()
    end)
    when(listUp, function(up)
        local mark = up and v().list.bar:getButtonById("mark")
        check("[same page] the button under the list removes it again", mark and mark.text == "Remove bookmark on page " .. P0,
            mark and tostring(mark.text))
        if mark then tapWidget(mark) end
    end)
    step(1.5, function()
        check("[same page] ... and six are left", notes() == 6 and listUp(), tostring(notes()))
    end)

    -- The list's menu button ----------------------------------------------------------------------------------------------
    when(listUp, function(up)
        if not up then return check("[kinds] the list came up", false, topName()) end
        tapWidget(v().list.menu.title_bar.left_button)
    end)
    step(1.2, function()
        local d = v().dialog
        check("[kinds] the menu button asks what to show", d ~= nil and top() == d and d.name == "crossplay_bookmarks_kinds", topName())
        if not d then return end
        check("[kinds] everything is ticked, each kind with how many there are", d:getButtonById("all").text == "✓ Everything (6)"
            and d:getButtonById("bookmark").text == "Page bookmarks (4)" and d:getButtonById("highlight").text == "Highlights (1)"
            and d:getButtonById("note").text == "Notes (1)", tostring(d:getButtonById("all").text))
        shot("6-kinds")
        tapWidget(d:getButtonById("bookmark"))
    end)
    when(listUp, function(up)
        check("[kinds] Page bookmarks: the list again, so titled", up and v().list.menu.title == "Page bookmarks", topName())
        if not up then return end
        local s = v()
        local only = #s.items == 4
        for _i, item in ipairs(s.items) do if item.kind ~= "bookmark" then only = false end end
        check("[kinds] ... with the four page bookmarks and the reader's place, nothing else", only and #s.rows == 5, #s.items .. "/" .. #s.rows)
        check("[kinds] ... and how many are left out", s.list.menu.subtitle == "4 of 6 shown", tostring(s.list.menu.subtitle))
        tapRow(rowOf(itemOn("bookmark", PD)))
    end)
    when(barUp, function(up)
        if not up then return check("[kinds] the bar came up", false, topName()) end
        check("[kinds] the bar steps through what is shown", v().bar:getButtonById("counter").text == "4 of 4 · List" and page() == PD,
            tostring(v().bar:getButtonById("counter").text))
        tapWidget(v().bar:getButtonById("back"))
    end)
    step(1.0, function() show() end)
    when(listUp, function(up)
        check("[kinds] the choice is kept for the next time", up and v().list.menu.title == "Page bookmarks"
            and G_reader_settings:readSetting(B.SHOW) == "bookmark", topName())
        if up then tapWidget(v().list.menu.title_bar.left_button) end
    end)
    step(1.2, function()
        local d = v().dialog
        check("[kinds] ... and ticked", d ~= nil and d:getButtonById("bookmark").text == "✓ Page bookmarks (4)")
        if d then tapWidget(d:getButtonById("all")) end
    end)
    when(listUp, function(up)
        check("[kinds] Everything: all six again", up and v().list.menu.title == "Bookmarks" and #v().items == 6
            and G_reader_settings:readSetting(B.SHOW) == nil, topName())
        if up then tapWidget(v().list.menu.title_bar.left_button) end
    end)
    step(1.2, function()
        local d = v().dialog
        if d then tapWidget(d:getButtonById("stock")) end
    end)
    step(1.5, function()
        local _own, n, title = stockList()
        check("[kinds] KOReader's own list: there, with all six, this one put away", stockUp() and n == 6
            and not v().active and page() == P0, topName() .. " / " .. tostring(title))
        reset()
        show()
    end)

    -- A hold on a row --------------------------------------------------------------------------------------------------
    when(listUp, function(up)
        if not up then return check("[hold] the list came up", false, topName()) end
        holdRow(rowOf(itemOn("bookmark", PB)))
    end)
    step(1.2, function()
        local d = v().dialog
        check("[hold] a hold on a bookmark says where it is and when it was made", d ~= nil and top() == d
            and tostring(d.title):find("Page " .. PB .. " · " .. rui.toc:getTocTitleByPage(PB), 1, true) ~= nil
            and tostring(d.title):find("Bookmark, made today at ", 1, true) ~= nil, d and tostring(d.title))
        if not d then return end
        check("[hold] ... with Go to page N, Remove this bookmark and Close", d:getButtonById("go").text == "Go to page " .. PB
            and d:getButtonById("remove") ~= nil and d:getButtonById("close") ~= nil)
        shot("7-hold")
        tapWidget(d:getButtonById("remove"))
    end)
    when(listUp, function(up)
        check("[hold] Remove this bookmark: that one is gone from the book, the others are not", up and notes() == 5
            and itemOn("bookmark", PB) == nil and itemOn("bookmark", PA) ~= nil and itemOn("bookmark", PC) ~= nil
            and itemOn("highlight", LOW) ~= nil, notes() .. " " .. topName())
        check("[hold] ... and the list says so", up and #v().rows == 6 and v().list.menu.subtitle == "3 bookmarks · 1 highlight · 1 note",
            up and tostring(v().list.menu.subtitle))
        if up then holdRow(rowOf(itemOn("highlight", LOW))) end
    end)
    step(1.2, function()
        local d = v().dialog
        check("[hold] a highlight: where and when, and no Remove here", d ~= nil and top() == d and d:getButtonById("remove") == nil
            and tostring(d.title):find("Highlight, made ", 1, true) ~= nil, d and tostring(d.title))
        if d then tapWidget(d:getButtonById("go")) end
    end)
    when(barUp, function(up)
        check("[hold] Go to page N: its page, with the bar", up and page() == LOW and stack() == 1, topName() .. " " .. page())
        local clear, why = barClear()
        check("[hold] ... the bar at the top, clear of the highlight low on the page", up and clear and v().bar_on_top == true, tostring(why))
        shot("8-highlight-low-bar-on-top")
        if up then tapWidget(v().bar:getButtonById("back")) end
    end)

    -- A kind with none, a look left open from outside, a failure inside, the switch ------------------------------------
    step(1.0, function()
        reset()
        G_reader_settings:saveSetting(B.SHOW, "note")
        for i = notes(), 1, -1 do
            if rui.annotation.annotations[i].note then table.remove(rui.annotation.annotations, i) end
        end
        show()
    end)
    when(listUp, function(up)
        local rows = up and v().rows or {}
        check("[kinds] a kind with none says so, and where everything is", up and v().list.menu.title == "Notes" and #rows == 3
            and tostring(rows[2].text) == "No notes in this book." and tostring(rows[3].text):find("menu button", 1, true) ~= nil,
            tostring(rows[2] and rows[2].text))
        G_reader_settings:delSetting(B.SHOW)
        if up then UIManager:close(v().list) end -- closed by something else: the look is still marked as going on
        rui:handleEvent(Event:new("GotoPage", P0 + 2))
        show()
    end)
    when(listUp, function(up)
        check("[stale] a look left behind does not name an old page: the place is where the reader is now",
            up and tostring(v().rows[v().marker_at].mandatory) == tostring(P0 + 2), topName())
        if up then tapWidget(v().list.menu.title_bar.right_button) end
    end)
    local real_list
    step(1.0, function()
        reset()
        real_list = B.showList
        B.showList = function() error("made to fail", 0) end
        show()
    end)
    step(1.5, function()
        local _own, n, title = stockList()
        check("[failure] when the list fails, KOReader's own list comes up", stockUp() and n ~= nil
            and not v().active, topName() .. " / " .. tostring(title))
        reset()
        tapAt(math.floor(W() / 2), math.floor(H() / 2))
    end)
    step(1.5, function()
        if star() then tapWidget(star()) end
    end)
    step(1.5, function()
        check("[failure] ... and from the star, KOReader's own job for it: the page is bookmarked", bm:isPageBookmarked() and not v().active,
            topName())
        B.showList = real_list
        if bm:isPageBookmarked() then bm:toggleBookmark() end
        reset()
        G_reader_settings:saveSetting(B.SETTING, false)
        tapAt(math.floor(W() / 2), math.floor(H() / 2))
    end)
    step(1.5, function()
        if star() then tapWidget(star()) end
    end)
    step(1.5, function()
        check("[switch] off, the control: the star sets the page's bookmark at once and the toolbar stays", bm:isPageBookmarked()
            and topName() == "kinda_toolbar" and v().list == nil, topName())
        if star() then tapWidget(star()) end
    end)
    step(1.5, function()
        check("[switch] ... and a second tap clears it", not bm:isPageBookmarked() and topName() == "kinda_toolbar", topName())
        reset()
        show()
    end)
    step(1.5, function()
        check("[switch] off: KOReader's own list", stockUp() and v().list == nil, topName())
        reset()
        G_reader_settings:saveSetting(B.SETTING, true)
        show()
    end)
    when(listUp, function(up)
        check("[switch] on again: this list", up, topName())
        G_reader_settings:saveSetting("bookmark_prompt", true) -- KOReader's "ask for a note when a bookmark is made"
        if up then tapWidget(v().list.bar:getButtonById("mark")) end
    end)
    step(1.5, function()
        local box = top()
        check("[prompt] with KOReader set to ask for a note on a new bookmark, the list makes way for its box",
            bm:isPageBookmarked() and v().list == nil and not v().active and box ~= rui and box ~= nil and box.title ~= nil
            and stack() == 0, topName())
        G_reader_settings:delSetting("bookmark_prompt")
        reset()
        if bm:isPageBookmarked() then bm:toggleBookmark() end
    end)

    -- Landscape --------------------------------------------------------------------------------------------------------
    -- (a place is told by its position here: that holds whatever KOReader does to the page numbers after a turn)
    local LP, LXP
    step(1.0, function()
        reset()
        rui:handleEvent(Event:new("SetRotationMode", 1))
    end)
    step(2.5, function()
        LP = math.floor(doc:getPageCount() / 2)
        rui:handleEvent(Event:new("GotoPage", LP))
        LXP = doc:getXPointer()
        show()
    end)
    when(listUp, function(up)
        check("[landscape] the list, the place row on its page", up and W() > H()
            and tostring(v().rows[v().marker_at].mandatory) == tostring(LP), topName())
        if not up then return end
        local back = v().list.bar:getButtonById("back")
        UIManager:forceRePaint()
        check("[landscape] the buttons are on screen under the list", back.dimen.y + back.dimen.h <= H() and back.dimen.y > H() * 0.8,
            tostring(back.dimen.y))
        shot("9-landscape-list")
        local k
        for i, item in ipairs(v().items) do if item.kind == "highlight" then k = i end end
        tapRow(rowOf(k))
    end)
    when(barUp, function(up)
        if not up then return check("[landscape] the bar came up", false, topName()) end
        local clear, why = barClear()
        local words = B.boxes(bm, v().index)
        local on_screen = words ~= nil and words[1].y >= 0 and words[1].y + words[1].h <= H()
        check("[landscape] the highlight is on the page shown, the bar clear of it", clear and on_screen, tostring(why))
        shot("10-landscape-highlight")
        tapWidget(v().bar:getButtonById("back"))
        check("[landscape] Back to page N: the place the reader was at", doc:getXPointer() == LXP and stack() == 0 and not v().active,
            page() .. "/" .. stack())
    end)
    step(1.0, function() rui:handleEvent(Event:new("SetRotationMode", 0)) end)
    step(1.5, function() reset() end)

    -- A fixed-layout book (PDF): the same list, by pages ----------------------------------------------------------------
    local pdf = os.getenv("BOOKMARKS_PDF")
    local PP
    step(0.5, function()
        if MUTANT == "stock" then pdf = nil end -- (that mutant takes the hook off the first book only)
        if pdf then ReaderUI:showReader(pdf) end
    end)
    when(function()
        local r = ReaderUI.instance
        return not pdf or (r and r ~= rui and r.paging and r.bookmark and r.bookmark._crossplay_bookmarks_stock)
    end, function(up)
        if not pdf then return end
        check("[pdf] a PDF opens with CrossPlay's bookmarks on it", up == true)
        if not up then pdf = nil return end
        rui = ReaderUI.instance
        bm, doc = rui.bookmark, rui.document
        clearToasts()
        PP = math.floor(doc:getPageCount() / 2)
        P0 = PP
        rui:handleEvent(Event:new("GotoPage", PP))
        bm:toggleBookmark(4)
        bm:toggleBookmark(PP + 3)
    end, 40)
    step(1.5, function()
        if not pdf then return end
        show()
    end)
    when(function() return not pdf or listUp() end, function()
        if not pdf then return end
        check("[pdf] the list comes and turns no page", listUp() and page() == PP and stack() == 0, topName() .. " " .. page())
        if not listUp() then pdf = nil return end
        local s = v()
        check("[pdf] the place row sits between the bookmark before and the one after", #s.rows == 3 and s.marker_at == 2
            and tostring(s.rows[2].mandatory) == tostring(PP), "place row " .. tostring(s.marker_at))
        local _head, words = parts(s.rows[1].text)
        check("[pdf] a bookmark shows the first words of its page", tostring(words):find("Page 4, line 0: the quick brown fox", 1, true) == 1,
            tostring(words))
        tapRow(3)
    end)
    when(function() return not pdf or barUp() end, function()
        if not pdf then return end
        if not barUp() then pdf = nil return check("[pdf] the bar came up", false, topName()) end
        check("[pdf] a bookmark: its page, the starting page in the location history", page() == PP + 3 and stack() == 1,
            page() .. "/" .. stack())
        local clear = barClear()
        check("[pdf] the bar names the way back", clear and tostring(v().bar:getButtonById("back").text):find("Back to page " .. PP, 1, true) ~= nil)
        shot("11-pdf-bookmark")
        tapWidget(v().bar:getButtonById("back"))
    end)
    step(1.2, function()
        if not pdf then return end
        check("[pdf] Back to page N: the starting page, no trace", topName() == "reader" and page() == PP and stack() == 0 and not v().active,
            topName() .. " " .. page() .. "/" .. stack())
        show()
    end)
    when(function() return not pdf or listUp() end, function()
        if not pdf then return end
        if not listUp() then pdf = nil return check("[pdf] the list came up again", false, topName()) end
        tapRow(1)
    end)
    when(function() return not pdf or barUp() end, function()
        if not pdf then return end
        if not barUp() then pdf = nil return check("[pdf] the bar came up again", false, topName()) end
        tapWidget(v().bar:getButtonById("stay"))
    end)
    step(1.0, function()
        if not pdf then return end
        check("[pdf] Stay here: page 4 kept, the notice, the way back kept", topName() == "reader" and page() == 4 and stack() == 1
            and tostring(toastText()):find("page " .. PP, 1, true) ~= nil, page() .. "/" .. stack() .. " " .. tostring(toastText()))
        swipeRight()
    end)
    step(1.0, function()
        if not pdf then return end
        check("[pdf] ... and one swipe right is back on the starting page", page() == PP and stack() == 0, page() .. "/" .. stack())
    end)
    run()
end)
