--[[--
The HOOPS and RSS screens (logic in shelf/lib/news.lua), drawn like the X4's and like Hacker News here:

  All     every post of the app's feeds, newest first: the headline in two lines at most, under it the
          feed's short name and when it came out. Unread posts carry a dot and a bold headline; read
          ones are grey.
  Feeds   the app's feeds with their unread counts; tap one for its posts (Back returns to All).

Footer: Previous, Refresh (this app's feeds only, with CrossPlay's download meter, Skip and Stop), Next.
The menu at the top left adds Mark all as read and the raw news folder. A post opens in KOReader's
reader; closing the book comes back to the list and page it was opened from.
]]

local DataStorage = require("datastorage")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local News = require("shelf/lib/news")

local NewsApp = {
    TITLES = { hoops = "HOOPS", rss = "RSS" },
    -- Set when a post is opened; the shelf reopens the list when the book is closed (see Shelf:onShow).
    pending_return = nil,
}

local store
local function getStore()
    if not store then store = LuaSettings:open(DataStorage:getSettingsDir() .. "/crossplay_news.lua") end
    return store
end

local function newsDir(ui)
    local nd = ui and ui.newsdownloader
    if nd and type(nd.lazyInitialization) == "function" then pcall(nd.lazyInitialization, nd) end
    local dir = nd and nd.download_dir
    if not dir then
        local s = G_reader_settings:readSetting("news_downloader") or {}
        dir = s.download_dir
    end
    return dir or ((G_reader_settings:readSetting("home_dir") or DataStorage:getDataDir()) .. "/News/")
end

local function feedConfig(ui)
    local nd = ui and ui.newsdownloader
    local path = nd and nd.feed_config_path
    if not path then return {} end
    -- With the feed names (and "HOOPS:"), which setup writes as Lua comments: CrossPlay reads them.
    local has_cp, CPNews = pcall(require, "crossplay_news")
    local ok, config
    if has_cp and CPNews.loadConfig then
        ok, config = CPNews.loadConfig(path)
    else
        ok, config = pcall(dofile, path)
    end
    return ok and type(config) == "table" and config or {}
end

local function cachedFeed(url)
    local ok, Backend = pcall(require, "epubdownloadbackend")
    if not ok or not Backend.getCache then return nil end
    local cache = Backend:getCache()
    local hit = cache and cache:check(url)
    return type(hit) == "table" and hit.content or nil
end

local function safeFolder(title)
    return util.getSafeFilename(util.htmlEntitiesToUtf8(title))
end

local function epubTitle(path)
    local ok, Archiver = pcall(require, "ffi/archiver")
    if not ok then return nil end
    local reader = Archiver.Reader:new()
    if not reader:open(path) then return nil end
    local opf
    for entry in reader:iterate() do
        if entry.mode == "file" and entry.path:match("%.opf$") then
            opf = reader:extractToMemory(entry.path)
            break
        end
    end
    reader:close()
    return News.opfTitle(opf, util.htmlEntitiesToUtf8)
end

local function opened(path)
    local ok, DocSettings = pcall(require, "docsettings")
    return ok and DocSettings:hasSidecarFile(path) and true or false
end

--- All posts, with the folder index refreshed from News downloader's cache.
function NewsApp.load(ui)
    local s = getStore()
    local index = News.folderIndex(feedConfig(ui), cachedFeed, safeFolder, s:readSetting("folders"))
    s:saveSetting("folders", index)
    local titles = s:readSetting("titles") or {}
    local read = s:readSetting("read") or {}
    local posts = News.collect(newsDir(ui), {
        lfs = lfs, index = index, titles = titles, read = read, title_of = epubTitle, opened = opened,
    })
    s:saveSetting("titles", titles)
    s:flush()
    return posts
end

local function markRead(rels)
    local s = getStore()
    local read = s:readSetting("read") or {}
    local now = os.time()
    for _i, rel in ipairs(rels) do read[rel] = read[rel] or now end
    s:saveSetting("read", read)
    s:flush()
end

-- The screen -------------------------------------------------------------------------------------------

local NewsScreen = GameScreen:extend{
    item_id = "news",
    group = "hoops",
    folder = nil,     -- narrowed to one feed
    view = "all",     -- "all" | "feeds"
    page = 0,
}

function NewsScreen:setup()
    self.title = NewsApp.TITLES[self.group] or self.group
    self.hits = {}
    self:reloadPosts()
end

local function mutedFeeds()
    local m = G_reader_settings:readSetting("crossplay_news_muted")
    return type(m) == "table" and m or {}
end

local function toggleMuteFeed(folder)
    if type(folder) ~= "string" or folder == "" then return end
    local m = mutedFeeds()
    if m[folder] then m[folder] = nil else m[folder] = true end
    G_reader_settings:saveSetting("crossplay_news_muted", m)
    G_reader_settings:flush()
end

local function pruneOldArticles(root_dir, days)
    if type(root_dir) ~= "string" or root_dir == "" then return 0 end
    local cutoff = os.time() - (tonumber(days) or 14) * 86400
    local removed = 0
    local function scan(dir)
        local ok_iter, iter, obj = pcall(lfs.dir, dir)
        if not ok_iter then return end
        for entry in iter, obj do
            if entry ~= "." and entry ~= ".." then
                local full = dir .. "/" .. entry
                local attr = lfs.attributes(full)
                if attr and attr.mode == "directory" then
                    scan(full)
                elseif attr and attr.mode == "file" and entry:match("%.epub$") and (attr.modification or os.time()) < cutoff then
                    if os.remove(full) then removed = removed + 1 end
                end
            end
        end
    end
    scan(root_dir)
    return removed
end

function NewsScreen:reloadPosts()
    pruneOldArticles(newsDir(self.ui), 14)
    self.all = News.filter(NewsApp.load(self.ui), self.group)
    self.feed_list = News.feeds(self.all)
    self:updateStatus()
end

function NewsScreen:updateStatus()
    local unread = News.unreadCount(self.all or {})
    local parts = { unread > 0 and T(_("%1 unread"), unread) or _("All read") }
    local cp = self.ui and self.ui.crossplay
    local last = cp and cp.settings and cp.settings.news_last
    local ok, Bg = pcall(require, "crossplay_bg")
    local st = ok and Bg.running("news") and Bg.status("news")
    if ok and Bg.running("news") then
        parts[#parts + 1] = st and st.total and T(_("updating %1 of %2"), st.pos, st.total) or _("updating")
    elseif last then
        parts[#parts + 1] = T(_("refreshed %1"), News.ageText(last))
    end
    self.status = table.concat(parts, " \u{00B7} ")
    -- Only the title bar repaints (background progress changes it once per feed).
    if self.title_bar then self.title_bar:setSubTitle(self.status) end
end

--- What the list shows now: { kind = "post"|"feed", ... }.
function NewsScreen:rows()
    if self.view == "feeds" then return self.feed_list end
    if self.folder then return News.filter(self.all, nil, self.folder) end
    local m = mutedFeeds()
    local out = {}
    for _i, p in ipairs(self.all or {}) do
        if not m[p.folder] and (self.view ~= "unread" or not p.read) then
            out[#out + 1] = p
        end
    end
    return out
end

function NewsScreen:layout(w, h)
    local u = w / 1072
    local L = { u = u, w = w, h = h }
    L.margin = math.floor(32 * u)
    L.strip_h = math.floor(104 * u)
    L.label_h = math.floor(52 * u)
    L.list_y = L.strip_h + math.floor(8 * u)
    L.list_h = h - L.list_y - L.label_h
    -- Posts: two-line headlines, six to a page. Feeds: one-line names, eight to a page.
    local target = (self.view == "feeds" and 128 or 168) * u
    L.rows = math.max(3, math.floor(L.list_h / target))
    L.row_h = math.floor(L.list_h / L.rows)
    L.dot_w = math.floor(42 * u)
    L.title_px = math.floor(46 * u)
    L.meta_px = math.floor(33 * u)
    return L
end

function NewsScreen:pageCount()
    local L = self:layout(self:bodySize())
    return math.max(1, math.ceil(#self:rows() / L.rows))
end

function NewsScreen:hit(x, y, w, h, id, value)
    self.hits[#self.hits + 1] = { x = x, y = y, w = w, h = h, id = id, value = value }
end

--- A paragraph cut to `max_lines` lines with an ellipsis. Returns the widget (paint it, then free it).
local function fitted(text, width, px, max_lines, bold, color)
    local f = Draw.face{ bold = bold, size = Draw.px2size(px) }
    local tb = TextBoxWidget:new{ text = text, face = f, width = width, fgcolor = color }
    if tb:getAllLineCount() > max_lines then
        local lh = tb:getLineHeight()
        tb:free()
        tb = TextBoxWidget:new{ text = text, face = f, width = width, fgcolor = color, height = lh * max_lines,
            height_adjust = true, height_overflow_show_ellipsis = true }
    end
    return tb
end

function NewsScreen:button(bb, x, y, w, h, label, id, filled)
    Draw.box(bb, x, y, w, h, { fill = filled and Draw.BLACK or Draw.WHITE, border = 3, r = Draw.S(6) })
    Draw.text(bb, label, x + w / 2, y + h / 2, { size = Draw.px2size(40 * (self.L and self.L.u or 1)),
        bold = true, align = "center", valign = "middle", maxw = w - 24, color = filled and Draw.WHITE or Draw.BLACK })
    self:hit(x, y, w, h, id)
end

function NewsScreen:paintStrip(bb, x, y, L)
    local gap = math.floor(12 * L.u)
    local third = math.floor((L.w - 2 * L.margin - 2 * gap) / 3)
    local sy, sh = y + math.floor(12 * L.u), L.strip_h - math.floor(20 * L.u)
    local all_active = self.view == "all" and not self.folder
    local unread_active = self.view == "unread" and not self.folder
    self:button(bb, x + L.margin, sy, third, sh, _("All"), "strip_all", all_active)
    self:button(bb, x + L.margin + third + gap, sy, third, sh, _("Unread"), "strip_unread", unread_active)
    local right = self.folder and (self:rows()[1] and self:rows()[1].feed or _("Feed")) or T(_("Feeds (%1)"), #self.feed_list)
    self:button(bb, x + L.margin + 2 * (third + gap), sy, third, sh, right, "strip_feeds", not all_active and not unread_active)
end

function NewsScreen:paintEmpty(bb, x, y, w, h, L)
    local cx = x + w / 2
    local top = y + L.list_y + math.floor(h * 0.14)
    Draw.text(bb, _("Nothing here yet"), cx, top, { size = Draw.px2size(60 * L.u), bold = true, align = "center" })
    Draw.para(bb, _("Refresh reads your feeds (Wi-Fi needed). New posts arrive here, newest first."),
        x + L.margin * 2, top + math.floor(110 * L.u), w - L.margin * 4, { size = Draw.px2size(40 * L.u), align = "center" })
end

function NewsScreen:paintBody(bb, x, y, w, h)
    self.hits = {}
    local L = self:layout(w, h)
    self.L = L
    local pages = self:pageCount()
    if self.page >= pages then self.page = pages - 1 end
    if self.page < 0 then self.page = 0 end
    self:paintStrip(bb, x, y, L)
    local rows = self:rows()
    if #rows == 0 then
        self:paintEmpty(bb, x, y, w, h, L)
    else
        local now = os.time()
        local first = self.page * L.rows + 1
        local pad = math.floor(14 * L.u)
        local text_x = x + L.margin + L.dot_w
        local text_w = w - 2 * L.margin - L.dot_w
        for slot = 0, L.rows - 1 do
            local i = first + slot
            local r = rows[i]
            if not r then break end
            local ry = y + L.list_y + slot * L.row_h
            Draw.rect(bb, x + L.margin, ry + L.row_h - 2, w - 2 * L.margin, 2, Draw.LIGHT)
            local unread, title, meta
            if self.view == "feeds" then
                unread = r.unread > 0
                title = r.label
                local parts = { unread and T(_("%1 unread"), r.unread) or _("All read"),
                    r.total == 1 and _("1 post") or T(_("%1 posts"), r.total) }
                if r.newest then parts[#parts + 1] = T(_("newest %1"), News.ageText(r.newest, now)) end
                meta = table.concat(parts, " \u{00B7} ")
            else
                unread = not r.read
                title = r.title
                meta = self.folder and News.ageText(r.ts, now) or (r.feed .. " \u{00B7} " .. News.ageText(r.ts, now))
            end
            -- Headline and meta line, centred in the row.
            local tb = fitted(title, text_w, L.title_px, 2, unread, unread and Draw.BLACK or Draw.DARK)
            local th = tb:getSize().h
            local gap = math.floor(8 * L.u)
            local _mw, mh = Draw.textSize(meta, { size = Draw.px2size(L.meta_px) })
            local ty = ry + math.max(pad, math.floor((L.row_h - th - gap - mh) / 2))
            tb:paintTo(bb, text_x, ty)
            if unread then
                local line_h = tb:getLineHeight()
                Draw.disc(bb, x + L.margin + math.floor(L.dot_w * 0.35), ty + math.floor(line_h / 2), math.floor(10 * L.u), Draw.BLACK)
            end
            tb:free()
            Draw.text(bb, meta, text_x, ty + th + gap, { size = Draw.px2size(L.meta_px), color = Draw.DARK, maxw = text_w })
            self:hit(x, ry, w, L.row_h, self.view == "feeds" and "feed" or "post", i)
        end
    end
    Draw.text(bb, T(_("Page %1 of %2"), self.page + 1, pages), x + w / 2, y + h - L.label_h / 2,
        { size = Draw.px2size(30 * L.u), align = "center", valign = "middle", color = Draw.DARK })
    for _i, r in ipairs(self.hits) do r.x = r.x - x; r.y = r.y - y end
end

function NewsScreen:hitAt(lx, ly)
    for i = #self.hits, 1, -1 do
        local r = self.hits[i]
        if lx >= r.x and lx < r.x + r.w and ly >= r.y and ly < r.y + r.h then return r end
    end
end

function NewsScreen:findHit(id, value)
    for _i, r in ipairs(self.hits) do
        if r.id == id and (value == nil or r.value == value) then return r end
    end
end

function NewsScreen:show_view(view, folder)
    self.view, self.folder, self.page = view, folder, 0
    self:refreshBody()
end

function NewsScreen:onBodyTap(lx, ly)
    local r = self:hitAt(lx, ly)
    if not r then return false end
    if r.id == "strip_all" then
        self:show_view("all", nil)
    elseif r.id == "strip_unread" then
        self:show_view("unread", nil)
    elseif r.id == "strip_feeds" then
        self:show_view("feeds", nil)
    elseif r.id == "feed" then
        local f = self.feed_list[r.value]
        if f then self:show_view("all", f.folder) end
    elseif r.id == "post" then
        local p = self:rows()[r.value]
        if p then self:openPost(p) end
    end
    return false
end

function NewsScreen:turnList(delta)
    local pages = self:pageCount()
    if pages <= 1 then return end
    self.page = (self.page + delta) % pages
    self:refreshBody()
end

function NewsScreen:onBodySwipe(direction)
    if direction == "north" or direction == "west" then self:turnList(1)
    elseif direction == "south" or direction == "east" then self:turnList(-1) end
    return false
end

function NewsScreen:onKeyNext() self:turnList(1) return false end
function NewsScreen:onKeyPrev() self:turnList(-1) return false end

--- Back: a feed or the feed list returns to All; All closes the app.
function NewsScreen:onShelfClose()
    if self.view ~= "all" or self.folder then
        self:show_view("all", nil)
    else
        self:close()
    end
    return true
end

function NewsScreen:getButtons()
    return {
        { text = "\u{2039} " .. _("Previous"), callback = function() self:turnList(-1) end },
        { text = _("Refresh"), callback = function() self:refreshFeeds() end },
        { text = _("Next") .. " \u{203A}", callback = function() self:turnList(1) end },
    }
end

function NewsScreen:getMenuItems()
    local items = {
        { text = _("Mark all as read"), callback = function() self:markAllRead() end },
        { text = _("Open the news folder"), callback = function() self:openFolder() end },
    }
    if self.folder then
        local muted = mutedFeeds()[self.folder] == true
        table.insert(items, 2, {
            text = muted and _("Unmute this feed") or _("Mute this feed"),
            callback = function()
                toggleMuteFeed(self.folder)
                self:refreshBody()
            end,
        })
    end
    return items
end

function NewsScreen:markAllRead()
    local rels = {}
    for _i, p in ipairs(self.view == "feeds" and self.all or self:rows()) do rels[#rels + 1] = p.rel end
    markRead(rels)
    self:reloadPosts()
    self:refreshBody()
end

-- From CrossPlay's background refresh: progress in the title line, and new posts when it ends.
function NewsScreen:onCrossPlayNewsProgress()
    self:updateStatus()
end

function NewsScreen:onCrossPlayNewsUpdated()
    self:reloadAndShow()
end

function NewsScreen:reloadAndShow()
    self:reloadPosts()
    self:refreshBody()
end

function NewsScreen:refreshFeeds()
    local cp = self.ui and self.ui.crossplay
    if not cp or not cp.refreshNews then
        self:message(_("Refresh needs the CrossPlay plugin, which is turned off."))
        return
    end
    local group = self.group
    cp:refreshNews("all", false, {
        only = function(entry) return News.groupOf(entry.label) == group end,
        title = NewsApp.TITLES[group],
        on_done = function() self:reloadAndShow() end,
    })
end

function NewsScreen:leave()
    self:close()
    if self.shelf and self.shelf.closeFolders then self.shelf:closeFolders() end
end

function NewsScreen:openPost(post)
    markRead({ post.rel })
    NewsApp.pending_return = { group = self.group, view = self.view, folder = self.folder, page = self.page, path = post.path,
        origin = self.origin or NewsApp.origin() }
    logger.info("CrossPlay NEWS open " .. self.title .. ": " .. post.rel)
    self:leave()
    require("apps/reader/readerui"):showReader(post.path)
end

function NewsScreen:openFolder()
    self:leave()
    local nd = self.ui and self.ui.newsdownloader
    if nd and nd.openDownloadsFolder then nd:openDownloadsFolder() end
end

local function bookshelfShown()
    for _i, e in ipairs(UIManager._window_stack or {}) do
        if e.widget and e.widget.name == "bookshelf" then return true end
    end
    return false
end

--- What the list was opened over: the file browser's folder, and whether Bookshelf (the home screen) was
-- showing. A post's reader closes to KOReader's file browser in the post's own folder (Bookshelf comes back
-- only after books it opened itself), so the return to the list puts both back first, and X or Back on the
-- list then lands where it did before the post (Asir, Dec 14: "Pressing x on the hoops page brought me
-- here", the file browser in News/@joshlloyd.bsky.social - Josh Lloyd).
function NewsApp.origin()
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local fm = FileManager and FileManager.instance
    local fc = fm and fm.file_chooser
    return { path = fc and fc.path, bookshelf = bookshelfShown() }
end

--- Puts back what `origin` (NewsApp.origin) recorded, under where the list will open. Returns what it did.
function NewsApp.restoreOrigin(origin)
    if type(origin) ~= "table" then return "nothing recorded" end
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local fm = FileManager and FileManager.instance
    local fc = fm and fm.file_chooser
    local did = {}
    if fc and origin.path and fc.path ~= origin.path and lfs.attributes(origin.path, "mode") == "directory" then
        -- Before Bookshelf shows: it follows the file browser's folder changes only while it is up.
        local from = fc.path
        fc:changeToPath(origin.path)
        did[#did + 1] = string.format("file browser %s -> %s", tostring(from), origin.path)
    end
    if origin.bookshelf and not bookshelfShown() then
        local bs = fm and fm.bookshelf
        if type(bs) == "table" and bs.handleEvent then
            bs:handleEvent(Event:new("SetBookshelf", true))
            did[#did + 1] = bookshelfShown() and "Bookshelf back" or "Bookshelf did not come back"
        else
            did[#did + 1] = "Bookshelf not loaded"
        end
    end
    return #did > 0 and table.concat(did, "; ") or "already in place"
end

--- Opens HOOPS ("hoops") or RSS ("rss"). shelf: the Shelf plugin instance. folder, page: where to start.
-- origin: what the list was first opened over (NewsApp.origin), carried from post to post.
function NewsApp.open(shelf, group, folder, page, origin, view)
    local screen = NewsScreen:new{ shelf = shelf, ui = shelf.ui, group = group, folder = folder, page = page or 0,
        item_id = "news_" .. group, origin = origin, view = view or "all" }
    screen:show()
    return screen
end

NewsApp.Screen = NewsScreen

return NewsApp
