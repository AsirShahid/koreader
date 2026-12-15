--[[--
Hacker News screen. Port of CrossPlay's HackerNewsActivity and HackerNewsScreens.

Lists: Front page (and, as an extra over the C++, New, Ask HN and Show HN from the same Algolia endpoint)
and Saved. Each story row shows the title, points, comments, age and site; tap the row for the article, tap
the comments badge on the right for the thread. The article comes through r.jina.ai exactly as in the C++,
behind the same readability gate. Threads are Algolia's items/<id> response scanned as it arrives, shown as
one flat document with a ">" gutter per reply level and the author in capitals.

The reader pages a flat document a screenful at a time (TextBoxWidget, the same shape as the C++): tap the
left or right side of the text, swipe, page buttons or the footer arrows. KOReader's TextViewer would add
nothing here (no paging buttons, no per-page state to resume) and an HTML document would give up the
plain-text saved format the C++ keeps, so the paging is done by this screen.

Saved stories live in <home folder>/hackernews/ as saved.tsv plus one text file per article, the C++
format, readable in any editor. What you open is also cached there (cache/*.cache), so a story opened once
opens offline; the last front page opens offline too.
]]

local Core = require("shelf/items/hackernews/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Library = require("shelf/items/hackernews/library")
local Net = require("shelf/items/hackernews/net")
local Store = require("shelf/lib/store")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local rapidjson = require("rapidjson")
local _ = require("gettext")

local HackerNews = GameScreen:extend{
    item_id = "hackernews",
    title = _("Hacker News"),
    rules = _([[Hacker News in four taps.

The list shows the story, its points, comments, age and site. Tap a story to read the linked article. Tap the comment count on the right to read the discussion instead.

Reading: tap the right side of the text, swipe up, or press the page button for the next page; tap the left side or swipe down to go back. The buttons under the text do the same. Comments is the discussion for the article you are reading, and Article takes you back.

Save keeps what you are reading: the article or the discussion, each on its own. Saved stories open without a network, and so does anything you have already opened. Hold a saved story to remove it.

Some links are PDFs, videos or pages only a browser can show. The article reader says so and offers the comments instead.

The article text comes from r.jina.ai, a free service that turns a web page into plain text. It tells that service which articles you open. The list and the comments come straight from Hacker News.

Menu > List switches between the front page, New, Ask HN and Show HN.]]),
}

local TEXT_PX_MIN, TEXT_PX_MAX, TEXT_PX_STEP, TEXT_PX_DEFAULT = 36, 64, 4, 44

local function homeDir()
    local dir = G_reader_settings and G_reader_settings:readSetting("home_dir")
    if not dir or dir == "" then dir = require("device").home_dir end
    return dir or "."
end

local function ago(then_time, now)
    return Core.ageText(then_time, now)
end

-- Setup and state --------------------------------------------------------------------------------------

function HackerNews:dataDir()
    return self.data_dir or (homeDir() .. "/hackernews")
end

function HackerNews:setup()
    local saved = Store.load(self.item_id) or {}
    self.list_id = Core.listById(saved.list).id
    self.shelf_view = saved.view == Core.SAVED and Core.SAVED or Core.FRONT
    self.page = tonumber(saved.page) or 0
    self.text_px = math.max(TEXT_PX_MIN, math.min(TEXT_PX_MAX, tonumber(saved.text_px) or TEXT_PX_DEFAULT))
    self.library = Library.new(self:dataDir())
    self.library:load()
    self.cache = Library.Cache.new(self:dataDir() .. "/cache")
    self.rows = Core.newRows()
    self.stories = {}
    self.stories_when = nil       -- unix time the list was fetched (from the cache entry when offline)
    self.front_failed = false
    self.view = "list"            -- "list" | "reader" | "notice"
    self.hits = {}
    self.doc = nil
    self.notice = nil
    -- The last list opens from the cache, offline or not (the C++ opens on the list with the radio down).
    self:loadCachedList()
    self:updateStatus()
end

function HackerNews:save()
    Store.save(self.item_id, { list = self.list_id, view = self.shelf_view, page = self.page, text_px = self.text_px })
end

function HackerNews:currentList() return Core.listById(self.list_id) end

function HackerNews:loadCachedList()
    local entry = self.cache:get("list-" .. self.list_id)
    self.stories, self.stories_when = {}, nil
    if not entry then return false end
    local ok, data = pcall(rapidjson.decode, entry.text)
    if not ok or type(data) ~= "table" or type(data.hits) ~= "table" then return false end
    self.stories = Core.storiesFromHits(data.hits)
    self.stories_when = entry.saved
    self.stories_cached = true
    return #self.stories > 0
end

function HackerNews:updateStatus(text)
    local status
    if text then
        status = text
    elseif self.view == "reader" and self.doc then
        status = self.doc.note or (self.doc.kind == "thread" and _("Comments") or _("Article"))
    elseif self.view == "notice" then
        status = ""
    elseif self.shelf_view == Core.SAVED then
        status = string.format(_("Saved: %d"), #self.library.articles)
    elseif #self.stories > 0 then
        status = self:currentList().name .. ", " .. string.format(_("%d stories"), #self.stories)
        if self.stories_cached and self.stories_when then
            status = status .. ", " .. string.format(_("copy from %s"), ago(self.stories_when))
        elseif self.stories_when then
            status = status .. ", " .. _("just loaded")
        end
    else
        status = self:currentList().name
    end
    self.status = status
    if self.title_bar then self:setStatus(status) end
end

-- Layout (shared by paint and taps) --------------------------------------------------------------------

function HackerNews:layout(w, h)
    local u = w / 1072
    local L = { u = u, w = w, h = h }
    L.margin = math.floor(32 * u)
    L.strip_h = math.floor(104 * u)
    L.label_h = math.floor(52 * u)
    L.list_y = L.strip_h + math.floor(8 * u)
    L.list_h = h - L.list_y - L.label_h
    local target = 196 * u
    L.rows = math.max(3, math.floor(L.list_h / target))
    L.row_h = math.floor(L.list_h / L.rows)
    L.badge_w = math.floor(170 * u)
    L.title_px = math.floor(40 * u)
    L.meta_px = math.floor(31 * u)
    return L
end

function HackerNews:pageCount()
    local n = #self.rows.titles
    local L = self:layout(self:bodySize())
    return math.max(1, math.ceil(n / L.rows))
end

function HackerNews:syncRows()
    local view = self.shelf_view
    if Core.rowsStale(self.rows, view) then
        Core.buildRows(self.rows, view, self.stories, self.library.articles)
    end
    local pages = self:pageCount()
    if self.page >= pages then self.page = pages - 1 end
    if self.page < 0 then self.page = 0 end
end

function HackerNews:hit(x, y, w, h, id, value)
    self.hits[#self.hits + 1] = { x = x, y = y, w = w, h = h, id = id, value = value }
end

-- Painting ---------------------------------------------------------------------------------------------

-- A paragraph cut to `max_lines` lines with an ellipsis. Returns the widget (paint it, then free it).
local function fitted(text, width, px, max_lines, bold, face)
    local f = Draw.face{ face = face, bold = bold, size = Draw.px2size(px) }
    local tb = TextBoxWidget:new{ text = text, face = f, width = width }
    if tb:getAllLineCount() > max_lines then
        local lh = tb:getLineHeight()
        tb:free()
        tb = TextBoxWidget:new{ text = text, face = f, width = width, height = lh * max_lines, height_adjust = true,
            height_overflow_show_ellipsis = true }
    end
    return tb
end

local function paintFitted(bb, x, y, text, width, px, max_lines, bold, face)
    local tb = fitted(text, width, px, max_lines, bold, face)
    local sz = tb:getSize()
    tb:paintTo(bb, x, y)
    tb:free()
    return sz.h
end

function HackerNews:button(bb, x, y, w, h, label, id, opts)
    opts = opts or {}
    if opts.filled then
        Draw.box(bb, x, y, w, h, { fill = Draw.BLACK, border = 3, r = Draw.S(6) })
    else
        Draw.box(bb, x, y, w, h, { fill = Draw.WHITE, border = 3, r = Draw.S(6) })
    end
    Draw.text(bb, label, x + w / 2, y + h / 2, { size = Draw.px2size(opts.px or 40), bold = true, align = "center",
        valign = "middle", maxw = w - 24, color = opts.filled and Draw.WHITE or Draw.BLACK })
    self:hit(x, y, w, h, id)
end

function HackerNews:paintStrip(bb, x, y, L)
    local gap = math.floor(16 * L.u)
    local half = math.floor((L.w - 2 * L.margin - gap) / 2)
    local sy, sh = y + math.floor(12 * L.u), L.strip_h - math.floor(20 * L.u)
    local front_active = self.shelf_view == Core.FRONT
    self:button(bb, x + L.margin, sy, half, sh, self:currentList().name .. (front_active and "  \u{25BE}" or ""), "strip_front",
        { filled = front_active })
    self:button(bb, x + L.margin + half + gap, sy, half, sh, string.format(_("Saved (%d)"), #self.library.articles), "strip_saved",
        { filled = not front_active })
end

function HackerNews:paintList(bb, x, y, w, h)
    local L = self:layout(w, h)
    self:syncRows()
    self:paintStrip(bb, x, y, L)
    local rows = self.rows
    local n = #rows.titles
    if n == 0 then
        local empty = Core.emptyState(self.shelf_view, self.front_failed)
        local cx = x + w / 2
        local top = y + L.list_y + math.floor(h * 0.14)
        Draw.text(bb, empty.headline, cx, top, { size = Draw.px2size(64 * L.u), bold = true, align = "center" })
        local ph = Draw.para(bb, empty.message, x + L.margin * 2, top + math.floor(110 * L.u), w - L.margin * 4,
            { size = Draw.px2size(40 * L.u), align = "center" })
        if empty.action_label then
            local bw, bh = math.floor(520 * L.u), math.floor(110 * L.u)
            self:button(bb, cx - bw / 2, top + math.floor(110 * L.u) + ph + math.floor(50 * L.u), bw, bh, empty.action_label, "load",
                { filled = true })
        end
        return
    end
    local first = self.page * L.rows + 1
    local saved_view = self.shelf_view == Core.SAVED
    for slot = 0, L.rows - 1 do
        local i = first + slot
        if i > n then break end
        local ry = y + L.list_y + slot * L.row_h
        Draw.rect(bb, x + L.margin, ry + L.row_h - 2, w - 2 * L.margin, 2, Draw.LIGHT)
        local text_w = w - 2 * L.margin - (saved_view and 0 or L.badge_w)
        local pad = math.floor(14 * L.u)
        local th = paintFitted(bb, x + L.margin, ry + pad, rows.titles[i], text_w - pad, L.title_px, 2, true)
        Draw.text(bb, rows.metas[i], x + L.margin, ry + pad + th + math.floor(6 * L.u),
            { size = Draw.px2size(L.meta_px), color = Draw.DARK, maxw = text_w - pad })
        self:hit(x, ry, w - (saved_view and 0 or L.badge_w), L.row_h, "open", i)
        if not saved_view then
            local bx = x + w - L.margin - L.badge_w + math.floor(20 * L.u)
            local bw2 = L.badge_w - math.floor(20 * L.u)
            local by, bh = ry + math.floor(L.row_h * 0.16), math.floor(L.row_h * 0.62)
            Draw.box(bb, bx, by, bw2, bh, { fill = Draw.WHITE, border = 3, r = Draw.S(6) })
            Draw.text(bb, rows.values[i], bx + bw2 / 2, by + bh * 0.40, { size = Draw.px2size(44 * L.u), bold = true,
                align = "center", valign = "middle", maxw = bw2 - 12 })
            Draw.text(bb, _("comments"), bx + bw2 / 2, by + bh * 0.76, { size = Draw.px2size(24 * L.u), align = "center",
                valign = "middle", maxw = bw2 - 8, color = Draw.DARK })
            self:hit(bx - math.floor(10 * L.u), ry, bw2 + math.floor(30 * L.u), L.row_h, "comments", i)
        end
    end
    local pages = self:pageCount()
    Draw.text(bb, string.format(_("Page %d of %d"), self.page + 1, pages), x + w / 2, y + h - L.label_h / 2,
        { size = Draw.px2size(30 * L.u), align = "center", valign = "middle", color = Draw.DARK })
end

-- The reader's text widget is built for the current size and kept until the document or size changes.
function HackerNews:readerGeometry(w, h)
    local u = w / 1072
    local g = { u = u, margin = math.floor(40 * u) }
    g.foot_h = math.floor(60 * u)
    -- The header is as tall as the title needs (one or two lines), then a rule.
    local tb = fitted(self.doc.title, w - 2 * g.margin, 46 * u, 2, true)
    g.title_h = tb:getSize().h
    tb:free()
    g.head_h = g.title_h + math.floor(40 * u)
    g.text_y = g.head_h + math.floor(10 * u)
    g.text_h = h - g.text_y - g.foot_h
    g.text_w = w - 2 * g.margin
    return g
end

function HackerNews:ensureTextBox(w, h)
    local g = self:readerGeometry(w, h)
    local key = table.concat({ self.doc.id, g.text_w, g.text_h, self.text_px }, ":")
    if self.tb and self.tb_key == key then return self.tb, g end
    local ratio = 0
    if self.tb then
        local total = self.tb:getAllLineCount()
        ratio = total > 0 and (self.tb.virtual_line_num - 1) / total or 0
        self.tb:free()
        self.tb = nil
    end
    self.tb = TextBoxWidget:new{
        text = Core.displayText(self.doc.title, self.doc.text),
        face = Draw.face{ face = "serif", size = Draw.px2size(self.text_px * g.u) },
        width = g.text_w,
        height = g.text_h,
        height_adjust = true,
    }
    if ratio > 0 then self.tb:scrollToRatio(ratio, true) end
    self.tb_key = key
    return self.tb, g
end

function HackerNews:readerPages()
    if not self.tb then return 1, 1 end
    local total = self.tb:getAllLineCount()
    local per = math.max(1, self.tb:getVisLineCount())
    local pages = math.max(1, math.ceil(total / per))
    local page = math.min(pages, math.floor((self.tb.virtual_line_num - 1) / per) + 1)
    return page, pages
end

function HackerNews:paintReader(bb, x, y, w, h)
    local tb, g = self:ensureTextBox(w, h)
    local doc = self.doc
    -- Header: the story's own title, then a rule.
    paintFitted(bb, x + g.margin, y + math.floor(12 * g.u), doc.title, w - 2 * g.margin, 46 * g.u, 2, true)
    Draw.rect(bb, x + g.margin, y + g.head_h - 6, w - 2 * g.margin, 3, Draw.BLACK)
    tb:paintTo(bb, x + g.margin, y + g.text_y)
    local page, pages = self:readerPages()
    local state = self:docSaved() and _("Saved") or _("Not saved")
    Draw.text(bb, string.format(_("Page %d of %d"), page, pages), x + g.margin, y + h - g.foot_h / 2,
        { size = Draw.px2size(30 * g.u), valign = "middle", color = Draw.DARK })
    Draw.text(bb, state, x + w - g.margin, y + h - g.foot_h / 2,
        { size = Draw.px2size(30 * g.u), valign = "middle", align = "right", color = Draw.DARK })
end

function HackerNews:paintNotice(bb, x, y, w, h)
    local u = w / 1072
    local n = self.notice
    local cx = x + w / 2
    local top = y + math.floor(h * 0.14)
    Draw.text(bb, n.headline, cx, top, { size = Draw.px2size(64 * u), bold = true, align = "center" })
    local ph = Draw.para(bb, n.message, x + math.floor(80 * u), top + math.floor(110 * u), w - math.floor(160 * u),
        { size = Draw.px2size(40 * u), align = "center" })
    local by = top + math.floor(110 * u) + ph + math.floor(60 * u)
    local bw, bh = math.floor(640 * u), math.floor(110 * u)
    for i, a in ipairs(n.actions) do
        self:button(bb, cx - bw / 2, by + (i - 1) * (bh + math.floor(30 * u)), bw, bh, a.text, "notice" .. i, { filled = i == 1 })
    end
end

function HackerNews:paintBody(bb, x, y, w, h)
    self.hits = {}
    if self.view == "reader" and self.doc then
        self:paintReader(bb, x, y, w, h)
    elseif self.view == "notice" and self.notice then
        self:paintNotice(bb, x, y, w, h)
    else
        self:paintList(bb, x, y, w, h)
    end
    -- hit rectangles were registered in absolute coordinates; keep them body-local
    for _i, r in ipairs(self.hits) do r.x = r.x - x; r.y = r.y - y end
end

-- Input ------------------------------------------------------------------------------------------------

function HackerNews:hitAt(lx, ly)
    for i = #self.hits, 1, -1 do
        local r = self.hits[i]
        if lx >= r.x and lx < r.x + r.w and ly >= r.y and ly < r.y + r.h then return r end
    end
    return nil
end

--- Finds a registered tap target by id (and value). For tests and for keyboards.
function HackerNews:findHit(id, value)
    for _i, r in ipairs(self.hits) do
        if r.id == id and (value == nil or r.value == value) then return r end
    end
    return nil
end

function HackerNews:setView(view)
    self.view = view
    self:updateStatus()
    self:rebuild()
    self:refresh()
end

function HackerNews:onBodyTap(lx, ly, w, h)
    if self.view == "reader" then
        local g = self:readerGeometry(w, h)
        if ly >= g.text_y then
            if lx < w * 0.3 then self:turn(-1) else self:turn(1) end
            return false
        end
        return false
    end
    local r = self:hitAt(lx, ly)
    if not r then return false end
    return self:activate(r.id, r.value)
end

function HackerNews:activate(id, value)
    if id == "strip_front" then
        if self.shelf_view == Core.FRONT then
            self:chooseList()
        else
            self:showShelf(Core.FRONT)
        end
    elseif id == "strip_saved" then
        self:showShelf(Core.SAVED)
    elseif id == "load" then
        self:loadList(true)
    elseif id == "open" then
        self:openRow(value, false)
    elseif id == "comments" then
        self:openRow(value, true)
    elseif id == "notice1" or id == "notice2" then
        local a = self.notice and self.notice.actions[id == "notice1" and 1 or 2]
        if a then a.callback() end
    end
    return false
end

function HackerNews:onBodyHold(lx, ly)
    if self.view ~= "list" or self.shelf_view ~= Core.SAVED then return false end
    local r = self:hitAt(lx, ly)
    if not r or r.id ~= "open" then return false end
    local article = self.library.articles[r.value]
    if not article then return false end
    self:ask(string.format(_("Remove \"%s\" from saved?"), article.title), _("Remove"), function()
        self.library:remove(article.url)
        Core.invalidateRows(self.rows)
        self:updateStatus()
        self:refresh()
    end)
    return false
end

function HackerNews:onBodySwipe(direction)
    local forward = direction == "north" or direction == "west"
    local back = direction == "south" or direction == "east"
    if not (forward or back) then return false end
    if self.view == "reader" then
        self:turn(forward and 1 or -1)
    elseif self.view == "list" then
        self:turnList(forward and 1 or -1)
    end
    return false
end

function HackerNews:onKeyNext()
    if self.view == "reader" then self:turn(1) elseif self.view == "list" then self:turnList(1) end
    return false
end

function HackerNews:onKeyPrev()
    if self.view == "reader" then self:turn(-1) elseif self.view == "list" then self:turnList(-1) end
    return false
end

--- Back: one layer at a time (reader or notice returns to the list; the list closes the app).
function HackerNews:onShelfClose()
    if self.view ~= "list" then
        self:returnToList()
    else
        self:close()
    end
    return true
end

function HackerNews:turnList(delta)
    local pages = self:pageCount()
    if pages <= 1 then return end
    self.page = (self.page + delta) % pages
    self:refreshBody()
end

function HackerNews:turn(delta)
    if not self.tb then return end
    local page, pages = self:readerPages()
    if delta > 0 then
        if page >= pages then return end
        self.tb:scrollDown()
    else
        if page <= 1 then return end
        self.tb:scrollUp()
    end
    self:refreshBody()
end

function HackerNews:showShelf(view)
    if self.shelf_view == view and self.view == "list" then return end
    self.shelf_view = view
    self.page = 0
    Core.invalidateRows(self.rows)
    self.view = "list"
    self:updateStatus()
    self:rebuild()
    self:refresh()
end

function HackerNews:chooseList()
    local entries = {}
    for _i, l in ipairs(Core.LISTS) do
        entries[#entries + 1] = {
            text = l.name .. (l.id == self.list_id and "  \u{2713}" or ""),
            callback = function() self:switchList(l.id) end,
        }
    end
    self:choose(_("List"), entries)
end

function HackerNews:switchList(id)
    self.list_id = id
    self.page = 0
    self.front_failed = false
    self.stories_cached = nil
    Core.invalidateRows(self.rows)
    self.shelf_view = Core.FRONT
    self.view = "list"
    if not self:loadCachedList() then self.stories = {}; self.stories_when = nil end
    self:updateStatus()
    self:rebuild()
    self:refresh()
    if #self.stories == 0 then self:loadList(true) end
end

-- Footer -----------------------------------------------------------------------------------------------

function HackerNews:getButtons()
    if self.view == "reader" and self.doc then
        local doc = self.doc
        local swap
        if doc.kind == "thread" then
            swap = { text = _("Article"), enabled = self:swapAvailable(), callback = function() self:swap() end }
        else
            swap = { text = _("Comments"), enabled = self:swapAvailable(), callback = function() self:swap() end }
        end
        return {
            {
                { text = "\u{2039} " .. _("Previous page"), callback = function() self:turn(-1) end },
                { text = _("Next page") .. " \u{203A}", callback = function() self:turn(1) end },
            },
            {
                { text = _("List"), callback = function() self:returnToList() end },
                swap,
                { text = self:docSaved() and _("Unsave") or _("Save"), callback = function() self:toggleSave() end },
            },
        }
    elseif self.view == "notice" then
        return nil
    end
    local prev = { text = "\u{2039} " .. _("Previous"), callback = function() self:turnList(-1) end }
    local nxt = { text = _("Next") .. " \u{203A}", callback = function() self:turnList(1) end }
    if self.shelf_view == Core.SAVED then return { prev, nxt } end
    return { prev, { text = _("Refresh"), callback = function() self:loadList(true) end }, nxt }
end

function HackerNews:getMenuItems()
    local items = {}
    table.insert(items, { text = _("List: ") .. self:currentList().name, callback = function() self:chooseList() end })
    table.insert(items, { text = _("Text size: larger"), callback = function() self:setTextSize(self.text_px + TEXT_PX_STEP) end })
    table.insert(items, { text = _("Text size: smaller"), callback = function() self:setTextSize(self.text_px - TEXT_PX_STEP) end })
    local n = self.cache:stats()
    table.insert(items, { text = string.format(_("Clear opened pages (%d)"), n), callback = function()
        self.cache:clear()
        self.stories_cached = nil
        self:message(_("Cleared. Saved stories are kept."), 3)
    end })
    return items
end

function HackerNews:setTextSize(px)
    px = math.max(TEXT_PX_MIN, math.min(TEXT_PX_MAX, px))
    if px == self.text_px then return end
    self.text_px = px
    self:refreshBody()
end

-- Network: every action goes through here ------------------------------------------------------------

local NetworkMgr = require("ui/network/manager")

--- Runs fn once online (raising KOReader's Wi-Fi prompt when needed), after painting `label`.
function HackerNews:online(label, fn)
    require("shelf/lib/netmeter").runOnline(function()
        self:think(fn, label)
    end, label or "Hacker News")
end

function HackerNews:failNotice(headline, message, actions)
    self.notice = { headline = headline, message = message, actions = actions }
    self:setView("notice")
end

function HackerNews:unreachableNotice(err)
    local message = Core.UNREACHABLE_MESSAGE
    if err and err ~= "" then message = message .. "\n\n(" .. err .. ")" end
    self:failNotice(Core.UNREACHABLE_HEADLINE, message, {
        { text = _("Back to the list"), callback = function() self:returnToList() end },
    })
end

--- Fetches the current list. The cached copy stays on screen when the fetch fails.
function HackerNews:loadList(explicit)
    local list = self:currentList()
    self:online(string.format(_("Loading %s\u{2026}"), list.name), function()
        local function decode(body)
            if not body then return nil end
            local ok, data = pcall(rapidjson.decode, body)
            if ok and type(data) == "table" and type(data.hits) == "table" then
                return Core.storiesFromHits(data.hits)
            end
        end
        -- The mirror first: one small file, and the front page is the list it carries.
        -- Algolia itself when the mirror is down or unreadable. A stopped fetch (Back
        -- dismissing the meter) keeps what is on screen and tries nothing else.
        local stories, body, err
        local source = "origin"
        local mirror = Core.MIRROR_FOR[list.url]
        if mirror then
            body, err = Net.get(mirror)
            stories = decode(body)
            if stories and #stories == 0 then stories = nil end -- an empty mirror file is no answer
            if not body and err == "stopped" then return end
            if stories then
                source = "mirror"
            else
                -- Named, because a mirror that has quietly stopped updating looks exactly like
                -- an origin that answered, and the fallback is otherwise invisible.
                logger.warn("HN: mirror list failed, asking the origin", err)
            end
        end
        if not stories then
            body, err = Net.get(list.url)
            stories = decode(body)
            if body and not stories then err = "Hacker News sent something unreadable" end
            if not body and err == "stopped" then return end
        end
        logger.info("HN: list", list.id, source, stories and #stories or 0, err or "")
        if stories and #stories > 0 then
            self.stories = stories
            self.stories_when = os.time()
            self.stories_cached = nil
            self.front_failed = false
            self.page = 0
            self.shelf_view = Core.FRONT
            self.cache:put("list-" .. list.id, { title = list.name, text = body })
            Core.invalidateRows(self.rows)
            self.view = "list"
            self:updateStatus()
            self:rebuild()
            self:refresh()
        else
            logger.warn("HN: list failed", err)
            if #self.stories == 0 then self.front_failed = true end
            self.view = "list"
            self.shelf_view = Core.FRONT
            self:updateStatus(#self.stories > 0 and _("Offline, showing the last copy") or list.name)
            self:rebuild()
            self:refresh()
            if #self.stories > 0 then self:message(_("Could not reach Hacker News. Showing the last copy."), 4) end
        end
    end)
end

function HackerNews:openRow(i, want_comments)
    if self.shelf_view == Core.SAVED then
        self:openSaved(i)
        return
    end
    local story = self.stories[i]
    if not story then return end
    if want_comments then self:openThread(story) else self:openArticle(story) end
end

function HackerNews:showDocument(doc)
    self.doc = doc
    self.tb_key = nil
    if self.tb then self.tb:free(); self.tb = nil end
    self.view = "reader"
    self:updateStatus()
    self:rebuild()
    self:refresh()
end

function HackerNews:articleKey(story) return "article-" .. Core.savedIdFor(story.url) end
function HackerNews:threadKey(story) return "thread-" .. story.id end

function HackerNews:docFromCache(kind, story, entry)
    return {
        kind = kind, story = story, title = entry.title, text = entry.text,
        key = kind == "thread" and Core.savedThreadUrl(story.id) or story.url,
        id = (kind == "thread" and "t" .. story.id or "a" .. Core.savedIdFor(story.url)),
        note = nil,
    }
end

function HackerNews:noteFor(entry, cached_label)
    return string.format(cached_label, ago(entry.saved))
end

function HackerNews:openArticle(story)
    if story.url == "" then return self:openThread(story) end
    if not Core.urlCanBeArticle(story.url) then
        return self:unreadableNotice(story)
    end
    -- An article never changes under you, so one already opened comes straight from the cache.
    local entry = self.cache:get(self:articleKey(story))
    if entry then
        local doc = self:docFromCache("article", story, entry)
        doc.note = self:noteFor(entry, _("Article, opened %s"))
        return self:showDocument(doc)
    end
    self:online(_("Opening\u{2026}"), function()
        local opts = { max_bytes = Core.MAX_ARTICLE_BYTES, total_timeout = 60 }
        -- The mirror already holds the extractor's answer for this story, on a host that
        -- answers one small file; the extractor itself is the fallback for a story it
        -- lacks (one it could not read) or a mirror that is down.
        local resp, err, info
        local source = "extractor"
        if story.id and story.id ~= 0 then
            resp, err, info = Net.get(Core.mirrorArticleUrl(story.id), opts)
            if resp then source = "mirror" else logger.info("HN: mirror article had nothing, asking the extractor", story.id, err) end
        end
        if not resp and err ~= "stopped" then resp, err, info = Net.get(Core.EXTRACTOR_PREFIX .. story.url, opts) end
        if not resp and err == "stopped" then
            logger.info("HN: stopped with Back", "article", story.id)
            return -- Back: the list it was asked from stays
        end
        if resp then logger.info("HN: article", story.id, source, #resp) end
        if not resp then
            logger.warn("HN: article failed", err)
            return self:unreachableNotice(err)
        end
        local ex = Core.splitExtractorResponse(resp)
        if not Core.readsAsProse(ex.body) then
            logger.info("HN: gate rejected", story.url, Core.proseChars(ex.body))
            return self:unreadableNotice(story)
        end
        local title = ex.title ~= "" and ex.title or story.title
        local text = Core.articleDocument(title, Core.paragraphsFromMarkdown(ex.body))
        self.cache:put(self:articleKey(story), { title = title, text = text })
        local doc = self:docFromCache("article", story, { title = title, text = text })
        doc.note = info and info.truncated and _("Article, cut at 96 KB") or _("Article")
        self:showDocument(doc)
    end)
end

function HackerNews:unreadableNotice(story)
    self:failNotice(_("Not readable here"),
        _("That link is a PDF, a video, or a page that only a browser can open. There is no article text to bring back. The discussion is still here, and you can keep that for later."), {
            { text = _("Read the comments"), callback = function() self:openThread(story) end },
            { text = _("Back to the list"), callback = function() self:returnToList() end },
        })
end

function HackerNews:openThread(story)
    local key = self:threadKey(story)
    local function show_cached(entry)
        local doc = self:docFromCache("thread", story, entry)
        doc.note = self:noteFor(entry, _("Comments, opened %s"))
        self:showDocument(doc)
    end
    local NetworkMgr = require("ui/network/manager")
    local entry = self.cache:get(key)
    if entry and not NetworkMgr:isOnline() then
        return show_cached(entry) -- offline: what was opened before
    end
    self:online(_("Fetching the thread\u{2026}"), function()
        local scanner = Core.CommentScanner()
        -- The whole body in one request, so the wait runs in the subprocess behind the meter
        -- and Back can stop it; the scanner is fed here, which is fast and touches no
        -- network. Streaming it off the socket (on_chunk) ran in place, so the screen and
        -- every button sat dead for as long as the server took, up to the total timeout.
        -- 2 MB cap: the biggest thread measured was 249 KB.
        local opts = { max_bytes = 2 * 1024 * 1024 }
        local body, err
        local source = "origin"
        if story.id and story.id ~= 0 then
            body, err = Net.get(Core.mirrorThreadUrl(story.id), opts)
            if body then source = "mirror" else logger.info("HN: mirror thread had nothing, asking the origin", story.id, err) end
        end
        if not body and err ~= "stopped" then body, err = Net.get(Core.ITEM_URL_PREFIX .. story.id, opts) end
        if not body and err == "stopped" then
            logger.info("HN: stopped with Back", "thread", story.id)
            return -- Back: the screen it was asked from stays
        end
        if not body or not scanner:feed(body) then
            logger.warn("HN: thread failed", err)
            if entry then
                self:message(_("Could not reach Hacker News. Showing the copy you opened before."), 4)
                return show_cached(entry)
            end
            return self:unreachableNotice(err or "Hacker News sent something unreadable")
        end
        logger.info("HN: thread", story.id, source, #body, #scanner.comments .. " comments")
        local text = Core.threadDocument(story.title, scanner.comments, {
            has_url = story.url ~= "", truncated = scanner:truncated(), total = scanner:totalSeen(),
            root_paragraphs = scanner.root_paragraphs,
        })
        self.cache:put(key, { title = story.title, text = text })
        local doc = self:docFromCache("thread", story, { title = story.title, text = text })
        doc.note = _("Comments")
        self:showDocument(doc)
    end)
end

function HackerNews:openSaved(i)
    local article = self.library.articles[i]
    if not article then return end
    local text = self.library:readArticle(article)
    if not text then
        return self:failNotice(_("Not there"), _("That article is in the list but its text is missing from the folder."), {
            { text = _("Back to the list"), callback = function() self:returnToList() end },
        })
    end
    self.came_from_saved = true
    local doc = {
        kind = Core.isThreadTitle(article.title) and "thread" or "article",
        title = article.title, text = text, key = article.url, id = "s" .. article.id,
        from_saved = true, note = _("Saved"),
    }
    self:showDocument(doc)
end

function HackerNews:returnToList()
    -- Back from a saved story returns to the saved list, from a front-page story to the front page.
    if self.doc and self.doc.from_saved then self.shelf_view = Core.SAVED end
    self.view = "list"
    self.notice = nil
    self.came_from_saved = nil
    Core.invalidateRows(self.rows)
    self:updateStatus()
    self:rebuild()
    self:refresh()
end

function HackerNews:swapAvailable()
    local doc = self.doc
    if not doc or doc.from_saved or not doc.story then return false end
    if doc.kind == "thread" then return doc.story.url ~= "" and Core.urlCanBeArticle(doc.story.url) end
    return true
end

function HackerNews:swap()
    local doc = self.doc
    if not self:swapAvailable() then return end
    if doc.kind == "thread" then self:openArticle(doc.story) else self:openThread(doc.story) end
end

-- Saving -----------------------------------------------------------------------------------------------

function HackerNews:docSaved()
    return self.doc ~= nil and self.doc.key ~= nil and self.library:contains(self.doc.key)
end

function HackerNews:toggleSave()
    local doc = self.doc
    if not doc or not doc.key then return end
    if self:docSaved() then
        self.library:remove(doc.key)
        Core.invalidateRows(self.rows)
        if doc.from_saved then
            -- Removing what you are reading drops you back to the list.
            return self:returnToList()
        end
    else
        local title = doc.kind == "thread" and not Core.isThreadTitle(doc.title) and Core.savedThreadTitle(doc.title) or doc.title
        if not self.library:save(doc.key, title, doc.text) then
            self:message(_("Not saved: the storage is full or cannot be written."), 4)
            return
        end
        Core.invalidateRows(self.rows)
    end
    self:updateStatus()
    self:rebuild()
    self:refresh()
end

function HackerNews:onCloseWidget()
    if self.tb then self.tb:free(); self.tb = nil end
    GameScreen.onCloseWidget(self)
end

return HackerNews
