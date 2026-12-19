-- Search in a book that keeps the reader's place (crossplay_search.lua), headless at the Verta's size with the
-- pinned Kinda and Bookshelf loaded as on the Verta. Driven by tools/crossplay/search/run_e2e.sh. Presses are real
-- tap gestures on the real widgets, page and Home keys go through the input router, the way back is a real swipe.
--   * the box: named, says the place is kept, Cancel / Options / Search and no direction buttons; Options shows
--     the four switches; reached from Kinda's toolbar icon, KOReader's action and a hold on Search in a selection
--   * Search turns no page: a list, the reader's place a row among the results in book order, the list open on it,
--     "Back to page N" under it; the X leaves the book where it was, with nothing in the location history
--   * a row is a passage: the result's sentence whole, results close together in one paragraph in one row with
--     each in bold, the chapter's name and the number of its results above its rows, no row cut short and no name
--     left at the foot of a page; "Chapters" shows the chapters alone on one screen, a tap on one is back in the
--     list at it, a tap on a name in the list shows the chapters
--   * a result: its page, the bar with every button named, never over the result (bottom, or top when the result
--     is low), on-screen and page-button steps, the ends
--   * the ways out: Back to page N (no trace), Stay here / a tap outside / Home (the page kept, a notice, and one
--     swipe right returns), from the list too, and the place row
--   * no results, a new search from the list, selected text, "Last fulltext search results", a search left open
--     from outside, a failure inside (KOReader's own search takes over), the switch (KOReader's own box, which
--     turns the page at once: the control), landscape, the page and Home buttons on the list and the box, and a
--     PDF (a fixed-layout book: pages, not positions)
-- SEARCH_MUTANT=stock (no hook), nostack (the starting page not put in the location history), nodock (the bar
-- always at the bottom), nopassage (a row as KOReader's own list writes it: five words either side, every result
-- a row), nochapters (no chapter told): each must fail. Prints CHECK lines and "SEARCH PASS" / "SEARCH FAIL n".
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Device = require("device")
local Key = require("device/key")
local InfoMessage = require("ui/widget/infomessage")
local ReaderUI = require("apps/reader/readerui")
local Screen = Device.screen
local shots = os.getenv("KO_SHOTS")
local book = os.getenv("SEARCH_BOOK")
local MUTANT = os.getenv("SEARCH_MUTANT") or ""

local failed, total = 0, 0
local function check(name, ok, extra)
    total = total + 1
    io.stderr:write(string.format("CHECK %-86s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "SEARCH PASS\n" or string.format("SEARCH FAIL %d of %d\n", failed, total))
    UIManager:quit()
end
local function shot(name)
    if not shots then return end
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    Screen:shot(shots .. "/" .. name .. ".png")
end
local function tapAt(x, y)
    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 },
        time = require("ui/time").realtime() }))
end
local function tapWidget(w)
    assert(w and w.dimen, "no widget to tap")
    tapAt(w.dimen.x + math.floor(w.dimen.w / 2), w.dimen.y + math.floor(w.dimen.h / 2))
end
local function holdWidget(w)
    assert(w and w.dimen, "no widget to hold")
    UIManager:sendEvent(Event:new("Gesture", { ges = "hold", pos = Geom:new{ x = w.dimen.x + math.floor(w.dimen.w / 2),
        y = w.dimen.y + math.floor(w.dimen.h / 2), w = 0, h = 0 }, time = require("ui/time").realtime() }))
end
local function infoText()
    for _i, entry in ipairs(UIManager._window_stack) do
        if getmetatable(entry.widget) == InfoMessage then return tostring(entry.widget.text) end
    end
    return nil
end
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

local rui, rs, S, doc, P0, pages
local BUTTON_SIZE -- the letters of a button under the list when there are two of them
local LANTERN_PAGES = {} -- pages with a result of the main search on them
local function st() return rs._crossplay_search or {} end
local function topName()
    local w = top()
    if not w then return "none" end
    if w == rui then return "reader" end
    return tostring(w.name or w.title or "?")
end
local function page() return rui:getCurrentPage() end
local function stack() return #rui.link.location_stack end
local function resultPage(k)
    local start = st().results[k].start
    return rui.rolling and doc:getPageFromXPointer(start) or start -- (a fixed-layout book's results carry the page itself)
end
-- Everything above the book closed, the book on its starting page, no history, the marks gone.
local function reset(p)
    clearToasts()
    while #UIManager._window_stack > 0 and UIManager._window_stack[#UIManager._window_stack].widget ~= rui do
        UIManager:close(UIManager._window_stack[#UIManager._window_stack].widget)
    end
    pcall(rs.restorePageView, rs)
    rui.link:onClearLocationStack()
    rui.link.swipe_back_resist = false
    rui:handleEvent(Event:new("GotoPage", p or P0))
end
local function swipeRight()
    clearToasts()
    local W, H = Screen:getWidth(), Screen:getHeight()
    local x, y, d = math.floor(W * 0.3), math.floor(H * 0.5), math.floor(W * 0.4)
    UIManager:sendEvent(Event:new("Gesture", { ges = "swipe", direction = "east", distance = d,
        pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, end_pos = Geom:new{ x = x + d, y = y, w = 0, h = 0 },
        time = require("ui/time").now() }))
end
local function boxButton(id) return st().box and st().box.button_table:getButtonById(id) end
local function rowWidget(menu, row)
    return find(menu.item_group, function(w) return w.entry == row end)
end
-- Shows the list page holding `row` and taps the row.
local function tapRow(row_index)
    local list = st().list
    local row = st().rows[row_index]
    list.menu:onGotoPage(list.menu:getPageNumber(row_index))
    UIManager:forceRePaint()
    tapWidget(rowWidget(list.menu, row))
end
local function rowOf(k)
    for i, row in ipairs(st().rows) do
        if row.result and row.result <= k and k <= (row.last or row.result) then return i end
    end
end
-- A row's words without the marks around what is in bold, and how many stretches of bold it has.
local function plain(row) return (tostring(row.text):gsub("\u{FFF1}", ""):gsub("\u{FFF2}", ""):gsub("\u{FFF3}", "")) end
local function bolds(row)
    local _s, n = tostring(row.text):gsub("\u{FFF2}", "")
    return n
end
-- How many rows of each kind the list has: passages, chapters' names, the reader's place.
local function kinds()
    local n = { result = 0, chapter = 0, place = 0 }
    for _i, row in ipairs(st().rows) do
        if row.result then n.result = n.result + 1 elseif row.is_chapter then n.chapter = n.chapter + 1
        elseif row.is_place then n.place = n.place + 1 end
    end
    return n
end
-- The rows on screen that the list itself cut short (their last words given up for "…"), and how many it drew.
local function cutRows(menu)
    local cut, seen = 0, 0
    for _i, w in ipairs(menu.item_group) do
        local box = find(w, function(x) return x.vertical_string_list ~= nil and x.lines_per_page ~= nil end)
        if box then
            seen = seen + 1
            if #box.vertical_string_list > box.lines_per_page then cut = cut + 1 end
        end
    end
    return cut, seen
end
-- The first result on a page after `p` (dir 1) or the last on a page before it (dir -1).
local function resultBeyond(p, dir)
    local n = #st().results
    if dir > 0 then
        for k = 1, n do if resultPage(k) > p then return k end end
    else
        for k = n, 1, -1 do if resultPage(k) < p then return k end end
    end
end
local function overlap(a, b)
    return not (a.y + a.h <= b.y or a.y >= b.y + b.h or a.x + a.w <= b.x or a.x >= b.x + b.w)
end
-- The bar on screen, whole, and clear of the result it belongs to.
local function barClear()
    UIManager:forceRePaint()
    local bar = st().bar
    local d = bar and bar.movable and bar.movable.dimen
    local boxes = d and S.hitBoxes(rs, st().results[st().index])
    if not boxes then return false, "no bar or no result on screen" end
    if d.y < 0 or d.y + d.h > Screen:getHeight() then return false, "bar off the screen at y " .. d.y end
    for _i, b in ipairs(boxes) do
        if overlap(b, d) then return false, string.format("result at y %d..%d under the bar at %d..%d", b.y, b.y + b.h, d.y, d.y + d.h) end
    end
    return true, d.y
end
local function searchFor(text)
    rui:handleEvent(Event:new("ShowFulltextSearchInput"))
    st().box:setInputText(text)
    UIManager:forceRePaint()
    tapWidget(boxButton("search"))
end
local function listUp() return st().list ~= nil and top() == st().list end
local function barUp() return st().bar ~= nil and top() == st().bar end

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
            local okc, v = pcall(s.cond)
            if okc and v then return UIManager:scheduleIn(0.4, function() go(true) end) end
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
        if r and r.document and r.search and r.link and r.crossplay and r.search._crossplay_search_stock then return true end
        return os.time() - t0 > 40
    end
    when(ready, function()
        rui = ReaderUI.instance
        rs, doc = rui.search, rui.document
        S = require("crossplay_search")
        check("the book opened and its search is CrossPlay's", rs._crossplay_search_stock ~= nil)
        check("Kinda is loaded, as on the Verta", package.loaded["kinda/reader"] ~= nil or rui.kinda ~= nil)
    end, 45)
    step(1.5, function()
        clearToasts()
        pages = doc:getPageCount()
        P0 = math.floor(pages / 2)
        check("the book has pages either side", pages >= 20, tostring(pages))
        rui:handleEvent(Event:new("GotoPage", P0))
        -- The mutants: the same checks on the code with one part taken out.
        if MUTANT == "stock" then
            for _i, name in ipairs({ "onShowFulltextSearchInput", "searchText", "onShowFindAllResults", "addToMainMenu" }) do
                rs[name] = nil
            end
        elseif MUTANT == "nostack" then
            local real = S.showResult
            S.showResult = function(r, k)
                r._crossplay_search.moved = true
                return real(r, k)
            end
        elseif MUTANT == "nodock" then
            S.barGoesOnTop = function() return false end
        elseif MUTANT == "nopassage" then
            local function some(text, n, from_end)
                local words = {}
                for w in (text or ""):gsub("\n", " "):gmatch("%S+") do words[#words + 1] = w end
                local a, b = 1, math.min(n, #words)
                if from_end then a, b = math.max(1, #words - n + 1), #words end
                return table.concat(words, " ", a, b)
            end
            require("crossplay_passages").build = function(results)
                local rows = {}
                for k, r in ipairs(results) do
                    rows[k] = { first = k, last = k, parts = { { text = some(r.prev_text, 5, true) .. " " },
                        { text = r.matched_text, bold = true }, { text = " " .. some(r.next_text, 5) } } }
                end
                return rows
            end
        elseif MUTANT == "nochapters" then
            S.chapterOf = function() return 0 end
        end
        local items = {}
        rs:addToMainMenu(items)
        local row = items.fulltext_search_settings and items.fulltext_search_settings.sub_item_table[1]
        check("[switch] first in KOReader's Fulltext search settings, and on", row and row.checked_func and row.checked_func() == true
            and tostring(row.text):find("list") ~= nil, row and tostring(row.text))
    end)

    -- The box, from Kinda's toolbar ---------------------------------------------------------------------------------
    step(0.8, function() tapAt(math.floor(Screen:getWidth() / 2), math.floor(Screen:getHeight() / 2)) end)
    step(1.5, function()
        local toolbar = top()
        check("a tap in the middle opens Kinda's toolbar", toolbar and toolbar.name == "kinda_toolbar", topName())
        local icon = find(toolbar, function(w) return w.icon == "appbar.search" and w.callback ~= nil end)
        check("... with its search icon", icon ~= nil)
        if icon then tapWidget(icon) end
    end)
    step(1.5, function()
        local box = st().box
        check("[box] the toolbar's search icon opens Search in this book", box ~= nil and top() == box
            and box.title == "Search in this book", topName())
        check("[box] it says the place is kept, by its page", box and tostring(box.description):find("page " .. P0, 1, true) ~= nil
            and tostring(box.description):find("is kept", 1, true) ~= nil, box and tostring(box.description))
        check("[box] Cancel, Options and Search", boxButton("close") and boxButton("options") and boxButton("search")
            and boxButton("search").text == "Search")
        local arrow = box and find(box, function(w) return w.text == "◁" or w.text == "▷" or w.text == "All" end)
        check("[box] no direction buttons, no All", box ~= nil and arrow == nil)
        check("[box] no switches until Options is pressed", box and box._added_widgets == nil)
        check("[box] the page has not moved", page() == P0 and stack() == 0, page() .. "/" .. stack())
        shot("1-box")
        st().box:setInputText("lantern")
        UIManager:forceRePaint()
        tapWidget(boxButton("options"))
    end)
    step(1.5, function()
        local box = st().box
        local n = box and box._added_widgets and #box._added_widgets or 0
        check("[box] Options shows the four switches and keeps what was typed", n == 4 and box:getInputText() == "lantern", tostring(n))
        check("[box] ... and leaves Cancel and Search", boxButton("options") == nil and boxButton("search") ~= nil)
        shot("2-box-options")
        tapWidget(boxButton("close"))
    end)
    step(1.0, function()
        check("[box] Cancel is back in the book, same page, nothing kept", topName() == "reader" and page() == P0 and stack() == 0
            and not st().active, topName())
    end)

    -- Search: a list, no page turned ----------------------------------------------------------------------------------
    step(0.5, function() reset() searchFor("lantern") end)
    when(listUp, function(up)
        check("[list] Search shows the list", up, topName())
        if not up then return end
        local s, list = st(), st().list
        for k = 1, #s.results do LANTERN_PAGES[resultPage(k)] = true end
        check("[list] the book has not moved and nothing is in the location history", page() == P0 and stack() == 0,
            page() .. "/" .. stack())
        local n = kinds()
        check("[list] 60 results: a row each, a row for each of the 12 chapters' names, and one for the reader's place",
            #s.results == 60 and n.result == 60 and n.chapter == 12 and n.place == 1 and #s.rows == 73,
            #s.results .. "/" .. n.result .. "/" .. n.chapter .. "/" .. n.place .. "/" .. #s.rows)
        check("[list] titled by the count of results and of chapters", list.menu.title == "60 results in 12 chapters", tostring(list.menu.title))
        check("[list] the search and the place are under the title", tostring(list.menu.subtitle):find("lantern", 1, true) ~= nil
            and tostring(list.menu.subtitle):find("page " .. P0, 1, true) ~= nil, tostring(list.menu.subtitle))
        local m = s.marker_at
        local place_row = s.rows[m]
        check("[list] the place row is named and carries its page", place_row.is_place and tostring(place_row.text):find("Your place", 1, true) ~= nil
            and tostring(place_row.mandatory) == tostring(P0), tostring(place_row.text))
        local order_ok = m > 1 and m < #s.rows
        for i, row in ipairs(s.rows) do
            if row.result then
                local p = resultPage(row.result)
                if (i < m and p > P0) or (i > m and p <= P0) then order_ok = false end
            end
        end
        check("[list] results up to the reader's page come before the place row, later ones after", order_ok, "place row " .. m)
        check("[list] it opens on the place row", list.menu.page == list.menu:getPageNumber(m) and rowWidget(list.menu, place_row) ~= nil,
            tostring(list.menu.page))
        local back = list.bar:getButtonById("back")
        check("[list] Back to page N is under the list, and no Stay while the book has not moved", back and tostring(back.text):find("Back to page " .. P0, 1, true) ~= nil
            and list.bar:getButtonById("stay") == nil, back and tostring(back.text))
        local row
        for i = m + 1, #s.rows do
            if s.rows[i].result then row = s.rows[i] break end
        end
        check("[list] a result's row is its sentence, whole, with the result in bold", row ~= nil
            and plain(row):find("^Chapter %d+, paragraph %d+: the keeper raised the lantern over the quiet road and waited for the tide to turn%.$") ~= nil
            and tostring(row.text):find("\u{FFF2}lantern\u{FFF3}", 1, true) ~= nil, row and plain(row))
        local cut, seen = cutRows(list.menu)
        check("[list] no row on screen is cut short by the list", seen > 3 and cut == 0, cut .. " of " .. seen)
        local names_ok, total = n.chapter > 0, 0
        for i, r in ipairs(s.rows) do
            if r.is_chapter then
                total = total + (tonumber(r.mandatory) or 0)
                local after = s.rows[i + 1]
                if tostring(r.text):find("^Chapter %d+$") == nil or r.mandatory ~= 5 or not (after and (after.result or after.is_place)) then
                    names_ok = false
                end
            end
        end
        check("[list] each chapter's name stands above its rows, with the number of its results", names_ok and total == 60, tostring(total))
        local foot = 0
        for _pg, items in ipairs(list.menu.page_items or {}) do
            if s.rows[items[#items]].is_chapter then foot = foot + 1 end
        end
        check("[list] no page of the list ends on a chapter's name", list.menu.page_items ~= nil and #list.menu.page_items > 2 and foot == 0,
            tostring(foot))
        local view = list.bar:getButtonById("view")
        check("[list] Chapters is under the list, beside Back to page N", view ~= nil and view.text == "Chapters", view and tostring(view.text))
        BUTTON_SIZE = back and back.label_widget and back.label_widget.face and back.label_widget.face.orig_size
        shot("3-list")
        tapWidget(list.menu.title_bar.right_button)
    end)
    step(1.0, function()
        check("[list] the X: back in the book on the same page, no history, no notice", topName() == "reader" and page() == P0
            and stack() == 0 and not st().active and toastText() == nil, topName() .. " " .. page() .. "/" .. stack())
    end)

    -- A result on its page ------------------------------------------------------------------------------------------
    local K
    step(0.5, function() reset() rui:handleEvent(Event:new("ShowFindAllResults")) end)
    when(listUp, function(up)
        check("[last] Last fulltext search results brings the list back", up and #st().results == 60, topName())
        if not up then return end
        K = resultBeyond(P0 + 1, 1)
        tapRow(rowOf(K))
    end)
    when(barUp, function(up)
        check("[result] a tap on a result shows the bar", up, topName())
        if not up then return end
        local s, bar = st(), st().bar
        check("[result] the book is on that result's page", page() == resultPage(K) and page() ~= P0 and s.index == K,
            page() .. " want " .. resultPage(K))
        check("[result] the starting page went into the location history, once", stack() == 1, tostring(stack()))
        local back, stay, mid = bar:getButtonById("back"), bar:getButtonById("stay"), bar:getButtonById("counter")
        check("[result] the bar names the way back by its page", back and tostring(back.text):find("Back to page " .. P0, 1, true) ~= nil,
            back and tostring(back.text))
        check("[result] ... and Stay here, Previous, Next, and which result this is", stay and stay.text == "Stay here"
            and tostring(bar:getButtonById("prev").text):find("Previous", 1, true) ~= nil
            and tostring(bar:getButtonById("next").text):find("Next", 1, true) ~= nil
            and mid.text == K .. " of 60 · List", mid and tostring(mid.text))
        local clear, why = barClear()
        check("[result] the bar is on screen and not over the result", clear, tostring(why))
        shot("4-result")
        tapWidget(bar:getButtonById("next"))
    end)
    step(1.2, function()
        local s, bar = st(), st().bar
        check("[step] Next: the next result, its page, the count", s.index == K + 1 and page() == resultPage(K + 1)
            and bar:getButtonById("counter").text == (K + 1) .. " of 60 · List", tostring(s.index))
        check("[step] ... and nothing more in the location history", stack() == 1, tostring(stack()))
        tapWidget(bar:getButtonById("prev"))
    end)
    step(1.2, function()
        check("[step] Previous: back on the result before", st().index == K and page() == resultPage(K), tostring(st().index))
        key("LPgFwd")
    end)
    step(1.2, function()
        check("[step] the page-forward button goes to the next result", st().index == K + 1 and barUp(), tostring(st().index))
        key("LPgBack")
    end)
    step(1.2, function()
        check("[step] the page-back button goes to the one before", st().index == K and barUp(), tostring(st().index))
        -- Every result from here to the last, then back to the first: the bar never over the result.
        local s, bar = st(), st().bar
        local covered, tops, bottoms, wrong_page = 0, 0, 0, 0
        local function look()
            local clear = barClear()
            if not clear then covered = covered + 1 end
            if s.bar_on_top then tops = tops + 1 else bottoms = bottoms + 1 end
            if page() ~= resultPage(s.index) then wrong_page = wrong_page + 1 end
        end
        for _k = s.index + 1, #s.results do bar.crossplay_step(1) look() end
        check("[walk] forward to the last result", s.index == 60 and bar:getButtonById("next").enabled == false, tostring(s.index))
        for _k = 59, 1, -1 do bar.crossplay_step(-1) look() end
        check("[walk] back to the first", s.index == 1 and bar:getButtonById("prev").enabled == false
            and bar:getButtonById("next").enabled == true, tostring(s.index))
        check("[walk] every result on its own page", wrong_page == 0, tostring(wrong_page))
        check("[walk] the bar never covered the result it showed", covered == 0, covered .. " covered")
        check("[walk] the bar sat at the bottom for most and went to the top for results low on the page",
            tops > 0 and bottoms > tops, tops .. " top, " .. bottoms .. " bottom")
        check("[walk] still one entry in the location history", stack() == 1, tostring(stack()))
        key("LPgBack")
    end)
    step(1.0, function()
        check("[walk] before the first result: stays, and says so", st().index == 1 and barUp()
            and tostring(toastText()):find("first result", 1, true) ~= nil, tostring(toastText()))
        clearToasts()
        tapWidget(st().bar:getButtonById("back"))
    end)
    step(1.2, function()
        check("[back] Back to page N: the book is on the starting page", topName() == "reader" and page() == P0, topName() .. " " .. page())
        check("[back] ... with nothing left in the location history, no notice, the search over", stack() == 0 and toastText() == nil
            and not st().active, stack() .. " " .. tostring(toastText()))
    end)

    -- Stay: a tap outside the bar -----------------------------------------------------------------------------------
    local KB
    local restores = 0
    step(0.5, function()
        reset()
        local real = rs.restorePageView
        rs.restorePageView = function(self) restores = restores + 1 return real(self) end
        rui:handleEvent(Event:new("ShowFindAllResults"))
    end)
    when(listUp, function(up)
        if not up then return check("[stay] the list came up", false, topName()) end
        KB = resultBeyond(P0 - 1, -1)
        tapRow(rowOf(KB))
    end)
    when(barUp, function(up)
        if not up then return check("[stay] the bar came up", false, topName()) end
        check("[stay] a result before the reader's place: its page", page() == resultPage(KB) and page() < P0, tostring(page()))
        local d = st().bar.movable.dimen
        local y = d.y > Screen:getHeight() / 2 and math.floor(Screen:getHeight() * 0.2) or math.floor(Screen:getHeight() * 0.8)
        restores = 0
        tapAt(math.floor(Screen:getWidth() / 2), y)
    end)
    step(1.0, function()
        check("[stay] a tap outside the bar closes it and keeps the page", topName() == "reader" and page() == resultPage(KB),
            topName() .. " " .. page())
        check("[stay] the marks on the page are cleared", restores >= 1, tostring(restores))
        check("[stay] the starting page stays in the location history", stack() == 1 and not st().active, tostring(stack()))
        local text = tostring(toastText())
        check("[stay] a notice says how to return, by the page", text:find("Swipe right", 1, true) ~= nil
            and text:find("page " .. P0, 1, true) ~= nil, text)
        shot("5-stayed")
        swipeRight()
    end)
    step(1.0, function()
        check("[stay] one swipe right is back on the starting page", page() == P0 and stack() == 0, page() .. "/" .. stack())
    end)

    -- Stay here (the button), Home, and the list while on a result ----------------------------------------------------
    step(0.5, function() reset() rui:handleEvent(Event:new("ShowFindAllResults")) end)
    when(listUp, function(up)
        if not up then return check("[stay] the list came up", false, topName()) end
        tapRow(rowOf(K))
    end)
    when(barUp, function(up)
        if not up then return check("[stay] the bar came up", false, topName()) end
        tapWidget(st().bar:getButtonById("stay"))
    end)
    step(1.0, function()
        local text = tostring(toastText())
        check("[stay] Stay here: the page kept, the notice, the history", topName() == "reader" and page() == resultPage(K)
            and stack() == 1 and text:find("page " .. P0, 1, true) ~= nil, topName() .. " " .. page() .. " " .. text)
        reset()
        rui:handleEvent(Event:new("ShowFindAllResults"))
    end)
    when(listUp, function(up)
        if not up then return check("[home] the list came up", false, topName()) end
        tapRow(rowOf(K))
    end)
    when(barUp, function(up)
        if not up then return check("[home] the bar came up", false, topName()) end
        key("Home")
    end)
    step(1.5, function()
        check("[home] the Home button closes the bar, not the book: the page kept, the way back kept",
            ReaderUI.instance == rui and topName() == "reader" and page() == resultPage(K) and stack() == 1,
            topName() .. " " .. page() .. "/" .. stack())
        reset()
        rui:handleEvent(Event:new("ShowFindAllResults"))
    end)
    when(listUp, function(up)
        if not up then return check("[relist] the list came up", false, topName()) end
        tapRow(rowOf(K))
    end)
    when(barUp, function(up)
        if not up then return check("[relist] the bar came up", false, topName()) end
        tapWidget(st().bar:getButtonById("counter"))
    end)
    when(listUp, function(up)
        check("[relist] the count button shows the list again", up, topName())
        if not up then return end
        local s, list = st(), st().list
        check("[relist] the result on screen is the row in bold, and the list is on its page", s.rows.current == rowOf(K)
            and list.menu.page == list.menu:getPageNumber(rowOf(K)), tostring(s.rows.current))
        check("[relist] the place row still carries the starting page", tostring(s.rows[s.marker_at].mandatory) == tostring(P0))
        check("[relist] under the title: the starting page and the page now", tostring(list.menu.subtitle):find("page " .. P0, 1, true) ~= nil
            and tostring(list.menu.subtitle):find("now on " .. resultPage(K), 1, true) ~= nil, tostring(list.menu.subtitle))
        local back, stay = list.bar:getButtonById("back"), list.bar:getButtonById("stay")
        check("[relist] under the list: Back to page N and Stay on page M", back and stay
            and tostring(back.text):find("Back to page " .. P0, 1, true) ~= nil
            and stay.text == "Stay on page " .. resultPage(K), stay and tostring(stay.text))
        local view = list.bar:getButtonById("view")
        local sizes = {}
        for i, b in ipairs({ back, stay, view }) do
            sizes[i] = b and b.label_widget and b.label_widget.face and b.label_widget.face.orig_size or 0
        end
        check("[relist] Chapters is the third, narrower than the two ways out, and none of the three is in smaller letters to fit",
            view ~= nil and view.text == "Chapters" and BUTTON_SIZE ~= nil and sizes[1] == BUTTON_SIZE and sizes[2] == BUTTON_SIZE
            and sizes[3] == BUTTON_SIZE and view.dimen.w < back.dimen.w and back.dimen.w == stay.dimen.w
            and view.dimen.x + view.dimen.w <= Screen:getWidth(), table.concat(sizes, "/") .. " of " .. tostring(BUTTON_SIZE))
        shot("6-list-on-a-result")
        tapWidget(stay)
    end)
    step(1.0, function()
        check("[relist] Stay on page M: that page, the notice, the history", topName() == "reader" and page() == resultPage(K)
            and stack() == 1 and tostring(toastText()):find("Swipe right", 1, true) ~= nil, topName() .. " " .. page())
        swipeRight()
    end)
    step(1.0, function()
        check("[relist] ... and a swipe right is back on the starting page", page() == P0, tostring(page()))
        reset()
        rui:handleEvent(Event:new("ShowFindAllResults"))
    end)
    when(listUp, function(up) if up then tapRow(rowOf(K)) end end)
    when(barUp, function(up) if up then tapWidget(st().bar:getButtonById("counter")) end end)
    when(listUp, function(up)
        if not up then return check("[relist] the list came up again", false, topName()) end
        tapWidget(st().list.bar:getButtonById("back"))
    end)
    step(1.0, function()
        check("[relist] Back to page N under the list: the starting page, no trace", topName() == "reader" and page() == P0
            and stack() == 0 and toastText() == nil, topName() .. " " .. page() .. "/" .. stack())
        rui:handleEvent(Event:new("ShowFindAllResults"))
    end)
    when(listUp, function(up) if up then tapRow(rowOf(K)) end end)
    when(barUp, function(up) if up then tapWidget(st().bar:getButtonById("counter")) end end)
    when(listUp, function(up)
        if not up then return check("[place] the list came up", false, topName()) end
        tapRow(st().marker_at)
    end)
    step(1.0, function()
        check("[place] a tap on the place row goes back to it, no trace", topName() == "reader" and page() == P0 and stack() == 0,
            topName() .. " " .. page() .. "/" .. stack())
        rui:handleEvent(Event:new("ShowFindAllResults"))
    end)
    when(listUp, function(up)
        if not up then return check("[home] the list came up", false, topName()) end
        key("Home")
    end)
    step(1.5, function()
        check("[home] the Home button on the list closes it, not the book", ReaderUI.instance == rui and topName() == "reader"
            and page() == P0 and stack() == 0, topName())
    end)

    -- No results, a new search from the list, selected text ---------------------------------------------------------
    step(0.5, function() reset() searchFor("zebrafish") end)
    when(function() return st().box ~= nil and top() == st().box and tostring(st().box.description):find("No results", 1, true) ~= nil end, function(up)
        check("[none] nothing found: the box again, saying so, the words still in it", up and st().box:getInputText() == "zebrafish",
            topName())
        check("[none] ... the place still named, the page not moved", up and tostring(st().box.description):find("page " .. P0, 1, true) ~= nil
            and page() == P0 and stack() == 0)
        shot("7-no-results")
        if up then tapWidget(boxButton("close")) end
    end, 15)
    step(1.0, function()
        check("[none] Cancel is back in the book", topName() == "reader" and page() == P0 and not st().active, topName())
        rui:handleEvent(Event:new("ShowFindAllResults"))
    end)
    when(listUp, function(up)
        check("[none] the last search that found something is still the list", up and #st().results == 60 and st().query == "lantern",
            tostring(st().query))
        if up then tapWidget(st().list.menu.title_bar.left_button) end
    end)
    step(1.2, function()
        local box = st().box
        check("[again] the magnifier on the list opens the box with the search in it", box ~= nil and top() == box
            and box:getInputText() == "lantern", topName())
        if box then tapWidget(boxButton("close")) end
    end)
    when(listUp, function(up)
        check("[again] Cancel there is back on the list", up, topName())
        if up then tapWidget(st().list.menu.title_bar.right_button) end
    end)
    step(1.0, function()
        reset()
        rs:searchText("silver compass") -- Search in the selection menu and in the dictionary window
    end)
    when(listUp, function(up)
        check("[selected] selected text goes straight to the list", up and #st().results == 2 and st().list.menu.title == "2 results in 2 chapters"
            and page() == P0 and stack() == 0, up and tostring(st().list.menu.title) or topName())
        if up then tapWidget(st().list.menu.title_bar.right_button) end
    end)
    step(1.0, function()
        reset()
        rs:onShowFulltextSearchInput("heliotrope") -- a hold on Search in the selection menu
    end)
    step(1.2, function()
        local box = st().box
        check("[selected] a hold on Search opens the box with the text in it", box ~= nil and top() == box and box:getInputText() == "heliotrope",
            topName())
        if box then tapWidget(boxButton("search")) end
    end)
    when(listUp, function(up)
        local s = st()
        check("[one] one result: titled 1 result, its chapter's name above it, the place row after it, and no Chapters to choose from",
            up and #s.results == 1 and s.list.menu.title == "1 result" and #s.rows == 3 and s.rows[1].is_chapter and s.rows[1].text == "Chapter 2"
            and s.rows[2].result == 1 and s.marker_at == 3 and s.list.bar:getButtonById("view") == nil, up and (tostring(s.list.menu.title) .. " " .. #s.rows))
        if up then tapWidget(s.list.menu.title_bar.right_button) end
    end)

    -- The chapters alone ------------------------------------------------------------------------------------------------
    step(1.0, function() reset() searchFor("lantern") end)
    when(listUp, function(up)
        if not up then return check("[chapters] the list came up", false, topName()) end
        tapWidget(st().list.bar:getButtonById("view"))
    end)
    step(1.5, function()
        local s, list = st(), st().list
        if not (listUp() and s.view == "chapters") then return check("[chapters] Chapters shows the chapters", false, topName()) end
        local n = kinds()
        check("[chapters] Chapters: the twelve chapters and the reader's place, nothing else, on one screen", n.chapter == 12 and n.result == 0
            and n.place == 1 and #s.rows == 13 and list.menu.page_num == 1, n.chapter .. "/" .. n.result .. "/" .. n.place .. " pages " .. tostring(list.menu.page_num))
        local ok, total = true, 0
        for _i, row in ipairs(s.rows) do
            if row.is_chapter then
                total = total + row.mandatory
                if row.mandatory ~= 5 or not rowWidget(list.menu, row) then ok = false end
            end
        end
        check("[chapters] each with the number of its results, all sixty accounted for", ok and total == 60, tostring(total))
        local own = rui.toc:getTocTitleByPage(P0)
        local m = s.marker_at
        check("[chapters] the reader's place stands after the chapter the reader is in", m > 1 and s.rows[m].is_place and s.rows[m - 1].text == own
            and tostring(s.rows[m].mandatory) == tostring(P0), tostring(own) .. " / " .. tostring(s.rows[m - 1] and s.rows[m - 1].text))
        local view = list.bar:getButtonById("view")
        check("[chapters] the button now leads back to all results; the title and the way back are as they were", view and view.text == "All results"
            and list.menu.title == "60 results in 12 chapters" and list.bar:getButtonById("back") ~= nil, view and tostring(view.text))
        check("[chapters] the book has not moved", page() == P0 and stack() == 0, page() .. "/" .. stack())
        shot("3b-chapters")
        for i, row in ipairs(s.rows) do
            if row.text == "Chapter 10" then tapRow(i) break end
        end
    end)
    step(1.5, function()
        local s, list = st(), st().list
        local name
        for i, row in ipairs(s.rows or {}) do
            if row.is_chapter and row.text == "Chapter 10" then name = i end
        end
        check("[chapters] a tap on a chapter: all results again, on the page with that chapter's name", listUp() and s.view == nil and name ~= nil
            and kinds().result == 60 and list.menu.page == list.menu:getPageNumber(name) and rowWidget(list.menu, s.rows[name]) ~= nil
            and page() == P0 and stack() == 0, tostring(name))
        if name then tapRow(name) end
    end)
    step(1.5, function()
        local s = st()
        local on_screen
        for _i, row in ipairs(s.rows or {}) do
            if row.is_chapter and row.text == "Chapter 10" then on_screen = rowWidget(s.list.menu, row) ~= nil end
        end
        check("[chapters] a tap on a chapter's name in the list shows the chapters", listUp() and s.view == "chapters" and on_screen == true
            and kinds().result == 0, tostring(s.view))
        if listUp() then tapWidget(s.list.bar:getButtonById("view")) end
    end)
    step(1.5, function()
        check("[chapters] All results: the list of results again", listUp() and st().view == nil and kinds().result == 60, tostring(st().view))
        if listUp() then tapWidget(st().list.bar:getButtonById("view")) end
    end)
    step(1.5, function()
        if listUp() then tapWidget(st().list.bar:getButtonById("back")) end
    end)
    step(1.0, function()
        check("[chapters] Back to page N from the chapters: the starting page, no trace", topName() == "reader" and page() == P0 and stack() == 0
            and not st().active and toastText() == nil, topName() .. " " .. page() .. "/" .. stack())
    end)

    -- Passages: results close together share a row ------------------------------------------------------------------------
    step(0.5, function() reset() searchFor("Marlow") end)
    when(listUp, function(up)
        if not up then return check("[passage] the list came up", false, topName()) end
        local s = st()
        local n = kinds()
        check("[passage] six results in four rows, under three chapters' names", #s.results == 6 and n.result == 4 and n.chapter == 3
            and s.list.menu.title == "6 results in 3 chapters", #s.results .. "/" .. n.result .. "/" .. n.chapter)
        local rows = {}
        for _i, row in ipairs(s.rows) do
            if row.result then rows[#rows + 1] = row end
        end
        check("[passage] three results close together in a paragraph are one row, each in bold; Dr. and Mr. end no sentence, the next sentence is left out",
            rows[1] ~= nil and rows[1].result == 1 and rows[1].last == 3 and bolds(rows[1]) == 3 and plain(rows[1])
            == "Chapter 6, paragraph 44: Dr. Marlow kept the log of the light. In it Marlow wrote the tides and the weather, as Mr. Marlow, his father, had done before him.",
            rows[1] and plain(rows[1]))
        check("[passage] a result by itself: its sentence", rows[2] ~= nil and bolds(rows[2]) == 1
            and plain(rows[2]) == "Chapter 9, paragraph 44: Long after that winter, Marlow came back to the light alone.", rows[2] and plain(rows[2]))
        local a, b = rows[3] and plain(rows[3]) or "", rows[4] and plain(rows[4]) or ""
        local _x, in_a = a:gsub("Marlow", "")
        local _y, in_b = b:gsub("Marlow", "")
        check("[passage] two results far apart in one paragraph: two rows, each with its own result only, marked as cut where they meet",
            rows[4] ~= nil and rows[3].result == 5 and rows[3].last == 5 and rows[4].result == 6 and in_a == 1 and in_b == 1
            and a:sub(-3) == "…" and b:sub(1, 3) == "…" and b:sub(-1) == ".", a .. " || " .. b)
        local _n, night = (a .. " " .. b):gsub("night", "")
        check("[passage] ... and the words between them are shared out, none shown twice", a:find("dusk", 1, true) ~= nil and b:find("dusk", 1, true) == nil
            and b:find("gulls", 1, true) ~= nil and a:find("gulls", 1, true) == nil and night == 1, tostring(night))
        local cut, seen = cutRows(s.list.menu)
        check("[passage] the whole list is on one screen and no row is cut short", cut == 0 and seen == #s.rows, cut .. " of " .. seen)
        shot("3c-passages")
        holdWidget(rowWidget(s.list.menu, rows[1]))
    end)
    step(1.0, function()
        local text = infoText() or ""
        check("[passage] a hold on a shared row: its page, how many results it holds, its chapter", text:find("Page: ", 1, true) ~= nil
            and text:find("3 results in this passage", 1, true) ~= nil and text:find("Chapter 6", 1, true) ~= nil and listUp()
            and page() == P0, (text:gsub("\n", " / ")))
        clearToasts()
        tapRow(rowOf(2))
    end)
    when(barUp, function(up)
        if not up then return check("[passage] the bar came up", false, topName()) end
        local s = st()
        check("[passage] a tap on a shared row goes to the first of its results", s.index == 1 and page() == resultPage(1), tostring(s.index))
        tapWidget(s.bar:getButtonById("next"))
    end)
    step(1.0, function()
        local s = st()
        check("[passage] Next is the second result of that row, counted as the second of six", s.index == 2
            and tostring(s.bar:getButtonById("counter").text):find("2 of 6", 1, true) ~= nil, tostring(s.index))
        tapWidget(s.bar:getButtonById("counter"))
    end)
    when(listUp, function(up)
        check("[passage] the list again: the shared row is the one in bold", up and rowOf(2) == rowOf(1) and rowOf(3) == rowOf(1) and rowOf(4) ~= rowOf(1)
            and st().rows.current == rowOf(2), up and tostring(st().rows.current))
        if up then tapWidget(st().list.bar:getButtonById("back")) end
    end)
    step(1.0, function()
        check("[passage] Back to page N: the starting page, no trace", topName() == "reader" and page() == P0 and stack() == 0 and not st().active,
            topName() .. " " .. page() .. "/" .. stack())
    end)

    -- A search left open from outside, a failure inside, the switch ---------------------------------------------------
    local QUIET
    step(1.0, function()
        reset()
        rui:handleEvent(Event:new("ShowFulltextSearchInput"))
    end)
    step(1.2, function()
        local box = st().box
        UIManager:close(box) -- closed by something else: the search is still marked as going on
        rui:handleEvent(Event:new("GotoPage", P0 + 3))
        rui:handleEvent(Event:new("ShowFulltextSearchInput"))
    end)
    step(1.2, function()
        local box = st().box
        check("[stale] a search left behind does not name an old page: the place is where the reader is now",
            box ~= nil and tostring(box.description):find("page " .. (P0 + 3), 1, true) ~= nil, box and tostring(box.description))
        if box then tapWidget(boxButton("close")) end
    end)
    step(1.0, function()
        reset()
        local real = S.openBox
        S.openBox = function() error("made to fail", 0) end
        rui:handleEvent(Event:new("ShowFulltextSearchInput"))
        S.openBox = real
    end)
    step(1.2, function()
        local own = rs.input_dialog
        check("[failure] when the box fails, KOReader's own search box comes up", own ~= nil and top() == own
            and own.title == "Enter text to search for" and not st().active, topName())
        if own then UIManager:close(own) end
        -- The same when it fails after the search has run (in the list): put away, KOReader's own box with the words.
        local real = S.showList
        S.showList = function() error("made to fail", 0) end
        st().hash = nil -- (search again, not the list kept from before)
        searchFor("lantern")
        UIManager:scheduleIn(3, function() S.showList = real end)
    end)
    step(4, function()
        local own = rs.input_dialog
        check("[failure] when the list fails, KOReader's own box comes up with the words, and nothing is left behind",
            own ~= nil and top() == own and own:getInputText() == "lantern" and not st().active and not st().searching
            and page() == P0 and stack() == 0, topName())
        if own then UIManager:close(own) end
        -- (from a page with no result on it: KOReader's own search shows the current page's results first)
        QUIET = P0
        while LANTERN_PAGES[QUIET] do QUIET = QUIET + 1 end
        reset(QUIET)
        G_reader_settings:saveSetting(S.SETTING, false)
        rui:handleEvent(Event:new("ShowFulltextSearchInput"))
    end)
    step(1.2, function()
        local own = rs.input_dialog
        check("[switch] off: KOReader's own box", own ~= nil and top() == own and own.title == "Enter text to search for", topName())
        own:setInputText("lantern")
        rs:searchCallback(0) -- its forward button
    end)
    step(1.5, function()
        check("[switch] the control: KOReader's own search turns the page at once", page() > QUIET and top() == rs.search_dialog,
            page() .. " from " .. tostring(QUIET))
        reset()
        G_reader_settings:saveSetting(S.SETTING, true)
        rui:handleEvent(Event:new("ShowFulltextSearchInput"))
    end)
    step(1.2, function()
        check("[switch] on again: Search in this book", st().box ~= nil and top() == st().box, topName())
        if st().box then tapWidget(boxButton("close")) end
    end)

    -- Landscape --------------------------------------------------------------------------------------------------------
    local LP
    step(1.0, function()
        reset()
        rui:handleEvent(Event:new("SetRotationMode", 1))
    end)
    step(2.5, function()
        LP = math.floor(doc:getPageCount() / 2)
        rui:handleEvent(Event:new("GotoPage", LP))
        searchFor("lantern")
    end)
    when(listUp, function(up)
        check("[landscape] the list, the place row on its page", up and Screen:getWidth() > Screen:getHeight()
            and tostring(st().rows[st().marker_at].mandatory) == tostring(LP), topName())
        if not up then return end
        local list = st().list
        local back = list.bar:getButtonById("back")
        UIManager:forceRePaint()
        check("[landscape] Back to page N is on screen under the list", back.dimen.y + back.dimen.h <= Screen:getHeight()
            and back.dimen.y > Screen:getHeight() * 0.8, tostring(back.dimen.y))
        shot("8-landscape-list")
        tapRow(rowOf(resultBeyond(LP + 1, 1)))
    end)
    when(barUp, function(up)
        if not up then return check("[landscape] the bar came up", false, topName()) end
        local s, bar = st(), st().bar
        local covered = 0
        for _i = 1, 12 do
            if not barClear() then covered = covered + 1 end
            bar.crossplay_step(1)
        end
        check("[landscape] the bar clear of the result over a dozen results", covered == 0, covered .. " covered")
        shot("9-landscape-result")
        tapWidget(bar:getButtonById("back"))
        check("[landscape] Back to page N", page() == LP and stack() == 0 and not s.active, page() .. "/" .. stack())
    end)
    step(1.0, function()
        rui:handleEvent(Event:new("SetRotationMode", 0))
    end)
    step(1.5, function() reset() end)

    -- The buttons on the list and on the box ---------------------------------------------------------------------------
    step(0.5, function() reset() rui:handleEvent(Event:new("ShowFindAllResults")) end)
    when(listUp, function(up)
        if not up then return check("[keys] the list came up", false, topName()) end
        local before = st().list.menu.page
        key("LPgFwd")
        UIManager:forceRePaint()
        check("[keys] the page-forward button turns the list's page", st().list.menu.page == before + 1 and listUp(),
            before .. " -> " .. tostring(st().list.menu.page))
        key("LPgBack")
        UIManager:forceRePaint()
        check("[keys] the page-back button turns it back", st().list.menu.page == before and listUp(), tostring(st().list.menu.page))
        tapWidget(st().list.menu.title_bar.right_button)
    end)
    step(1.0, function()
        rui:handleEvent(Event:new("ShowFulltextSearchInput"))
    end)
    step(1.2, function()
        check("[keys] the box is up", st().box ~= nil and top() == st().box, topName())
        key("Home")
    end)
    step(1.5, function()
        check("[keys] the Home button closes the box, not the book", ReaderUI.instance == rui and topName() == "reader" and page() == P0
            and not st().active, topName())
    end)

    -- A fixed-layout book (PDF): the same search, on pages instead of positions ----------------------------------------
    local pdf = os.getenv("SEARCH_PDF")
    local PP, PK
    step(0.5, function()
        if MUTANT == "stock" then pdf = nil end -- (that mutant takes the hook off the first book only)
        if pdf then ReaderUI:showReader(pdf) end
    end)
    when(function()
        local r = ReaderUI.instance
        return not pdf or (r and r ~= rui and r.paging and r.search and r.search._crossplay_search_stock)
    end, function(up)
        if not pdf then return end
        check("[pdf] a PDF opens with CrossPlay's search on it", up == true)
        if not up then pdf = nil return end
        rui = ReaderUI.instance
        rs, doc = rui.search, rui.document
        clearToasts()
        PP = math.floor(doc:getPageCount() / 2)
        P0 = PP
        rui:handleEvent(Event:new("GotoPage", PP))
    end, 40)
    step(1.5, function()
        if not pdf then return end
        searchFor("lantern")
    end)
    when(function() return not pdf or listUp() end, function(up)
        if not pdf then return end
        check("[pdf] Search shows the list and turns no page", up and listUp() and page() == PP and stack() == 0, topName() .. " " .. page())
        if not listUp() then pdf = nil return end
        local s = st()
        local order_ok = true
        for i, row in ipairs(s.rows) do
            if row.result then
                local p = resultPage(row.result)
                if (i < s.marker_at and p > PP) or (i > s.marker_at and p <= PP) then order_ok = false end
            end
        end
        check("[pdf] the place row sits between the results before and after its page", order_ok and s.rows[s.marker_at].is_place
            and tostring(s.rows[s.marker_at].mandatory) == tostring(PP), "place row " .. tostring(s.marker_at))
        PK = resultBeyond(PP + 1, 1)
        tapRow(rowOf(PK))
    end)
    when(function() return not pdf or barUp() end, function()
        if not pdf then return end
        if not barUp() then pdf = nil return check("[pdf] the bar came up", false, topName()) end
        local s, bar = st(), st().bar
        check("[pdf] a result: its page, the starting page in the location history", page() == resultPage(PK) and stack() == 1,
            page() .. "/" .. stack())
        check("[pdf] the bar names the way back and is clear of the result", tostring(bar:getButtonById("back").text):find("Back to page " .. PP, 1, true) ~= nil
            and barClear() == true)
        local covered, wrong = 0, 0
        for _k = s.index + 1, #s.results do
            bar.crossplay_step(1)
            if not barClear() then covered = covered + 1 end
            if page() ~= resultPage(s.index) then wrong = wrong + 1 end
        end
        check("[pdf] to the last result: each on its page, the bar never over it", s.index == #s.results and covered == 0 and wrong == 0,
            covered .. " covered, " .. wrong .. " on another page")
        shot("10-pdf-result")
        tapWidget(bar:getButtonById("back"))
    end)
    step(1.2, function()
        if not pdf then return end
        check("[pdf] Back to page N: the starting page, no trace, the page view as it was", topName() == "reader" and page() == PP
            and stack() == 0 and not rs.skim_mode and not st().active, topName() .. " " .. page() .. "/" .. stack())
        rui:handleEvent(Event:new("ShowFindAllResults"))
    end)
    when(function() return not pdf or listUp() end, function()
        if not pdf then return end
        if not listUp() then pdf = nil return check("[pdf] the list came up again", false, topName()) end
        tapRow(rowOf(resultBeyond(PP - 1, -1)))
    end)
    when(function() return not pdf or barUp() end, function()
        if not pdf then return end
        if not barUp() then pdf = nil return check("[pdf] the bar came up again", false, topName()) end
        tapWidget(st().bar:getButtonById("stay"))
    end)
    step(1.0, function()
        if not pdf then return end
        check("[pdf] Stay here: an earlier page kept, the notice, the way back kept", topName() == "reader" and page() < PP and stack() == 1
            and tostring(toastText()):find("page " .. PP, 1, true) ~= nil, page() .. "/" .. stack() .. " " .. tostring(toastText()))
        swipeRight()
    end)
    step(1.0, function()
        if not pdf then return end
        check("[pdf] ... and one swipe right is back on the starting page", page() == PP and stack() == 0, page() .. "/" .. stack())
    end)
    run()
end)
