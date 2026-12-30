--[[--
Wikipedia screen. Port of CrossPlay's WikipediaActivity and screens, minus the USB hand-over: the pack is on the
device (<storage root>/wikipedia), read like a book. Views:

  chooser   several packs (languages) on the device: pick one
  search    the home: a search field (the on-screen keyboard opens on tap), matches under it, CONTINUE, RANDOM,
            RECENT, and the door to the install screen
  article   the page the reader is on; links are underlined and open on tap; Back walks the history
  contents  the article's headings, jump to one
  install   get a pack: languages and sizes from packs.ma-r-s.com, copy with resume and checksums, over Wi-Fi
  notice    one sentence and a way out

Back (title bar X, Back key) steps up one view, like the CrossPlay Back button.
]]

local Article = require("shelf/items/wikipedia/article")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Installer = require("shelf/items/wikipedia/installer")
local Medicine = require("shelf/items/wikipedia/medicine")
local Pack = require("shelf/items/wikipedia/pack")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local HISTORY_DEPTH = 8
local FRESH_PAGE_BYTES = 24 * 1024
local MAX_RESULTS = 8

local Wikipedia = GameScreen:extend{
    item_id = "wikipedia",
    title = _("Wikipedia"),
    -- Test hooks: the folder the packs live in, and the pack host / slice size for the installer.
    root_dir = nil,
    pack_host = nil,
    chunk = nil,
    rules = _([[Wikipedia on the device: the articles are on its storage, so it works with no network.

Search: tap the field and type. Matches appear as you finish typing; tap one to read it. RANDOM opens a random article from the essentials. CONTINUE opens the article you were reading, on the page you left. RECENT lists the last ten.

Reading: tap the right two thirds of the page (or press the page button, or tap >) to turn forward, the left third (or <) to go back. Underlined words are links: tap one to open that article. Back returns to the article you came from, up to eight steps, then to the search. CONTENTS lists the article's sections.

An article that is not on the device is marked WI-FI in the search. Open it and it is fetched by itself (a few seconds, about 16 KB) and kept. With Wi-Fi off you are asked to turn it on first, and the article opens once it is connected. While it comes, Back or Cancel stops it and leaves you where you were. This needs a size that carries every title: anything bigger than the essentials.

Get Wikipedia (menu, or the empty screen): pick a size: the essentials (a few hundred megabytes; in English, Wikipedia's own list of its 50,000 vital articles), the essentials with every title (about 150 MB more: every other article is fetched when you open it), up to 1, 2 or 4 GB (the essentials, then the rest by how often they are read), or everything (many gigabytes). Each size includes the smaller ones, so a bigger one later only adds parts. The device downloads over Wi-Fi, checks every part against the published checksum and keeps what it has if you stop; start again to continue. Anything bigger than the essentials leaves at least 1 GB free for your books. A copy keeps the reader awake and Wi-Fi on until it ends, and a part that fails on the way is tried again after a short wait (the screen says so), so leave it on a charger.

ADD THE MEDICINE ARTICLES (the last row once a size is on the device, English): about 95,000 articles of medicine, anatomy, pharmacology, microbiology, physiology, neuroscience and related subjects, chosen by the English Wikipedia's own project tags. The ones that are in the parts you have are already here; the rest are fetched from the parts you do not have, a block at a time, and kept, for a few hundred megabytes (about 640 MB beside the 4 GB size, up to 950 MB beside the essentials). The row says how much is still to fetch; it can be stopped and started again.]]),
}

-- Folders -----------------------------------------------------------------------

local function defaultRoot()
    local home
    local ok, Device = pcall(require, "device")
    if ok and Device.home_dir then home = Device.home_dir end
    if not home and G_reader_settings then home = G_reader_settings:readSetting("home_dir") end
    if not home then home = require("datastorage"):getDataDir() end
    return home .. "/wikipedia"
end
Wikipedia.defaultRoot = defaultRoot

-- Setup and state -------------------------------------------------------------------

function Wikipedia:setup()
    self.settings = Store.load(self.item_id) or {}
    self.text_px = self.settings.text_px or 40
    self.root = self.root_dir or defaultRoot()
    self.history = {}
    self.query = ""
    self.results = {}
    self.view = "search"
    self:openStart()
end

function Wikipedia:save()
    self:saveState()
    Store.save(self.item_id, { text_px = self.text_px })
end

function Wikipedia:saveState()
    if self.pack and self.state then
        if self.view == "article" and self.article then
            self.state.current_page = (self.page or 1) - 1
        end
        self.pack:saveState(self.state)
    end
end

--- Chooses where to start: no pack is the install screen, one opens, several is the chooser.
function Wikipedia:openStart()
    self:closePack()
    self.packs = Pack.discover(self.root)
    if #self.packs == 0 then
        self.view = "install"
        self:installInit(nil)
        self:later(0.2, function() self:installLoadLanguages() end)
    elseif #self.packs == 1 then
        if not self:openPack(1) then
            self.view = "install"
            self:installInit(self.packs[1].pack)
            self:later(0.2, function() self:installLoadLanguages() end)
        end
    else
        self.view = "chooser"
    end
    self:updateTitle()
end

function Wikipedia:closePack()
    if self.pack then
        self:saveState()
        self.pack:close()
    end
    self.pack, self.state, self.article, self.layout = nil, nil, nil, nil
    self.history, self.query, self.results = {}, "", {}
end

function Wikipedia:openPack(index)
    local summary = self.packs[index]
    if not summary then return false end
    self:closePack()
    local pack, err = Pack.open(self.root, summary.dir)
    if not pack then
        require("logger").warn("wikipedia: pack", summary.dir, "did not open:", err)
        return false
    end
    local ok, why = pack:warm()
    if not ok then
        require("logger").warn("wikipedia: pack", summary.dir, "did not warm:", why)
        pack:close()
        return false
    end
    self.pack = pack
    self.pack_index = index
    self.summary = summary
    self.state = pack:loadState()
    local m = pack.manifest
    self.footer_text = string.format(_("%s articles, %s"), Pack.withCommas(m.articles), Pack.snapshotMonth(m.snapshot))
    self.parts_line = nil
    if pack.shards_present < pack:shardsTotal() then
        self.parts_line = string.format(_("%d of %d parts on the device"), pack.shards_present, pack:shardsTotal())
    end
    self.facts_heading = Pack.factsHeading(m)
    self.band_title = #self.packs > 1 and (_("Wikipedia") .. " " .. m.pack:upper()) or _("Wikipedia")
    self.view = "search"
    self:updateTitle()
    return true
end

function Wikipedia:updateTitle()
    local view = self.view
    if view == "article" and self.article then
        self.title = self.article.title
        self.status = ""
    elseif view == "search" then
        self.title = self.band_title or _("Wikipedia")
        self.status = self.footer_text or ""
    elseif view == "chooser" then
        self.title = _("Wikipedia")
        self.status = _("Choose a language")
    elseif view == "contents" then
        self.title = self.article and self.article.title or _("Contents")
        self.status = _("Contents")
    elseif view == "install" then
        self.title = _("Get Wikipedia")
        self.status = self.inst_status or ""
    else
        self.title = _("Wikipedia")
        self.status = ""
    end
end

function Wikipedia:go(view)
    if view ~= "install" then self:stopMedicineScan() end
    self.view = view
    self:updateTitle()
    if self.title_bar then
        self:rebuild()
        self:refresh()
    end
end

--- Steps up one view (the CrossPlay Back button).
function Wikipedia:close()
    local view = self.view
    if view == "article" then
        self:popHistory()
    elseif view == "contents" or view == "notice" then
        if self.article and self.layout then self:go("article") else self:go(self.pack and "search" or "chooser") end
    elseif view == "install" then
        self:installBack()
    elseif view == "search" then
        if self.keyboard_open then return end
        if #(self.packs or {}) > 1 then
            self:closePack()
            self:go("chooser")
        else
            GameScreen.close(self)
        end
    else
        GameScreen.close(self)
    end
end

function Wikipedia:showNotice(headline, body, opts)
    self.notice = { headline = headline, body = body, back = opts and opts.back }
    self:go("notice")
end

function Wikipedia:noticeAbout(headline, fmt, title)
    self:showNotice(headline, string.format(fmt, title))
end

-- Search ------------------------------------------------------------------------------

function Wikipedia:refreshResults()
    self.results = {}
    if self.query == "" or not self.pack then return end
    -- Every title the pack knows: one whose article is not on the device is fetched when it is opened (reach).
    self.results = self.pack:prefix(self.query, MAX_RESULTS + 1, true)
end

function Wikipedia:editQuery()
    self:input(_("Search Wikipedia"), self.query, function(text)
        self.query = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if #self.query > 120 then self.query = self.query:sub(1, 120) end
        self:refreshResults()
        self:refreshBody()
    end, _("Search Wikipedia"))
end

--- True when Wi-Fi is connected (tests set wifi_up).
function Wikipedia:wifiUp()
    if self.wifi_up ~= nil then return self.wifi_up end
    local ok, up = pcall(function() return require("ui/network/manager"):isConnected() end)
    return ok and up == true
end

--- An article that is not on the device (Asir, Dec 26, to "an article that isn't on the device downloads by
-- itself when you open it, and stays": "Let's do it"). Its block, about 16 KB, is fetched and kept in the pack's
-- folder. A pack of a middle size, or the essentials with every title, knows where every article is.
-- Asir, Dec 27, of the notice that said to turn Wi-Fi on and open the article again: "Instead it should open a turn
-- in wifi button like what happens when I try and update. And then just download/open the page when wifi is
-- connected." And: "I can't seem to go back while one of these pages is downloading?" (the fetch held the screen
-- until it was done, 4 to 12 s on the Verta). So with Wi-Fi off the question every download he starts asks comes
-- first (crossplay_nativewifi's "Turn on Wi-Fi?", as for Sync & update and the updater; declined, nothing happens),
-- and the fetch runs once the connection is up. The fetch runs behind the CrossPlay download meter
-- (GameScreen:think): in a subprocess, so the screen keeps answering, and Back, Home or the box's Cancel stops it
-- and leaves the screen as it was, with nothing kept.
-- True when the article is on the device now (`after` is not called). Otherwise false; `after` runs once the
-- article has been fetched, and never when the question is declined, the fetch is stopped or fails, or the
-- screen was closed or the pack changed meanwhile.
function Wikipedia:reach(locator, title, after)
    if self.pack:onCard(locator) then return true end
    title = title or ""
    if self.fetching then return false end -- one at a time (the meter's box holds the screen meanwhile)
    local pack = self.pack
    local function here()
        if self.pack ~= pack then return false end
        local ok, shown = pcall(function() return require("ui/uimanager"):isWidgetShown(self) end)
        return not ok or shown == true
    end
    local function fetch()
        if self.fetching or not here() then return end
        self.fetching = true
        self:think(function()
            local fetcher = Installer.new{ root = self.root, host = self.pack_host, timeout = { 8, 20 } }
            local ok, why = fetcher:fetchBlock(pack, Pack.locatorBlock(locator), title)
            self.fetching = nil
            local still = here()
            if ok then
                require("logger").info("wikipedia: fetched and kept:", title)
                if still and after then return after() end
            elseif why == "stopped" then
                require("logger").info("wikipedia: fetch stopped:", title)
            else
                require("logger").warn("wikipedia: fetch", locator, why)
                if still then
                    return self:showNotice(_("Could not get it"),
                        string.format(_("\"%s\" could not be fetched: %s."), title, tostring(why)))
                end
            end
            if still then self:go(self.view) end -- puts back the status line that said "Getting ..."
        end, string.format(_("Getting \"%s\"\u{2026}"), title))
    end
    if self:wifiUp() then
        fetch()
    else
        require("shelf/lib/netmeter").runOnline(fetch, "Wikipedia article")
    end
    return false
end

function Wikipedia:openTitle(title)
    local entry = self.pack:find(title)
    if not entry then
        self:noticeAbout(_("Not found"), _("There is no article called \"%s\" on this device."), title)
        return false
    end
    return self:openLocator(entry.locator, 0, nil, entry.title)
end

--- From a book (shelf/items/wikipedia/lookup.lua): the article whose title is one of `variants` (the text first), in
-- this pack or in another one on the device, and the search for the text (or for a variant that has matches when the
-- text has none). Shows nothing; lookupFinish does, once the screen is up. Returns the title's entry (nil when no
-- title matches) and how many matches the search has.
function Wikipedia:lookupPrepare(text, variants)
    variants = variants or { text }
    local function findHere()
        if not self.pack then return nil end
        for _i, t in ipairs(variants) do
            local e = self.pack:find(t)
            if e then return e end
        end
    end
    local entry = findHere()
    if not entry and #(self.packs or {}) > 1 then
        local start = self.pack_index
        for i = 1, #self.packs do
            if i ~= start and self:openPack(i) then
                entry = findHere()
                if entry then break end
            end
        end
        if not entry and start and self.pack_index ~= start then self:openPack(start) end
    end
    if not self.pack and #(self.packs or {}) > 0 then self:openPack(1) end
    if not self.pack then return nil, 0 end
    self.history = {}
    self.query = text
    self:refreshResults()
    for i = 2, #variants do
        if #self.results > 0 then break end
        self.query = variants[i]
        self:refreshResults()
    end
    if #self.results == 0 then self.query = text end
    self.view = "search"
    self:updateTitle()
    return entry, #self.results
end

--- Opens what lookupPrepare found (an article not on the device asks for Wi-Fi first, as a tap on it would), else
-- the search. True when the article is shown now.
function Wikipedia:lookupFinish(entry)
    if entry then
        local shown = false
        local function open() shown = self:openLocator(entry.locator, 0, nil, entry.title) end
        if self:reach(entry.locator, entry.title, open) then
            open()
            if shown then return true end
        end
    end
    if self.view ~= "article" then self:go("search") end
    return false
end

function Wikipedia:openResult(i)
    local entry = self.results[i]
    if not entry then return end
    local function open()
        self.history = {}
        self:openLocator(entry.locator, 0, nil, entry.title)
    end
    if self:reach(entry.locator, entry.title, open) then open() end
end

function Wikipedia:openRandom()
    local entry = self.pack:random()
    if not entry then
        self:showNotice(_("Nothing yet"), _("Not on the device yet"))
        return
    end
    self.history = {}
    self:openLocator(entry.locator, 0, nil, entry.title)
end

-- Articles ----------------------------------------------------------------------------

--- Reads an article and shows it. `page` is 0-based (as state.json keeps it); `anchor` jumps to a heading.
-- False when it is not shown now: not readable, or still to come over Wi-Fi (then it opens when it has come).
-- `refetched` (internal): it has just been fetched, so it is not fetched again.
function Wikipedia:openLocator(locator, page, anchor, title, refetched)
    local function again() self:openLocator(locator, page, anchor, title, true) end
    if not self:reach(locator, title, again) then return false end
    local art, err = self.pack:readArticle(locator)
    if not art and err == "not on the card" and not refetched then
        -- A kept block that was damaged was dropped by the read: fetch it again (asking for Wi-Fi when it is off).
        if not self:reach(locator, title, again) then return false end
        art, err = self.pack:readArticle(locator)
    end
    if not art then
        require("logger").warn("wikipedia: article", locator, err)
        if err == "not on the card" then
            self:noticeAbout(_("Not yet"), _("\"%s\" is not on the device yet."), title or "")
        else
            self:showNotice(_("Sorry"), _("Could not open this article"))
        end
        return false
    end
    self.article = art
    self.locator = locator
    self.blocks = Article.parse(art.xhtml)
    self.layout = nil
    self.reading_at = nil
    self.target_page = (page or 0) + 1
    self.pending_anchor = anchor
    self.page = self.target_page
    self.status_text = ""
    self.state:touch({ title = art.title, locator = locator })
    self.state.current = { title = art.title, locator = locator }
    self.state.current_page = page or 0
    self.pack:saveState(self.state)
    self:go("article")
    return true
end

function Wikipedia:pushHistory()
    if not self.article then return end
    if #self.history >= HISTORY_DEPTH then table.remove(self.history, 1) end
    self.history[#self.history + 1] = { locator = self.locator, page = (self.page or 1) - 1, title = self.article.title }
end

function Wikipedia:popHistory()
    if #self.history == 0 then
        self.pack:saveState(self.state)
        self.article, self.layout = nil, nil
        self:go("search")
        return
    end
    local back = table.remove(self.history)
    self:saveState()
    self:openLocator(back.locator, back.page, nil, back.title)
end

function Wikipedia:followLink(href)
    local entry = self.pack:find(href)
    if not entry then
        self:noticeAbout(_("Not found"), _("There is no article called \"%s\" on this device."), href)
        return
    end
    local function open()
        self:pushHistory()
        if not self:openLocator(entry.locator, 0, nil, entry.title) then
            table.remove(self.history)
        end
    end
    if self:reach(entry.locator, entry.title, open) then open() end
end

-- Fonts and layout ---------------------------------------------------------------------

local FACE_FILES = {
    r = "NotoSerif-Regular.ttf", b = "NotoSerif-Bold.ttf", i = "NotoSerif-Italic.ttf", bi = "NotoSerif-BoldItalic.ttf",
    h1 = "NotoSans-Bold.ttf", h2 = "NotoSans-Bold.ttf", h3 = "NotoSans-Bold.ttf", h4 = "NotoSans-BoldItalic.ttf",
}

function Wikipedia:faces()
    if self._faces and self._faces_px == self.text_px then return self._faces end
    local Font = require("ui/font")
    local body = Draw.px2size(self.text_px)
    local scale = { r = 1, b = 1, i = 1, bi = 1, h1 = 1.3, h2 = 1.2, h3 = 1.1, h4 = 1.0 }
    local faces = {}
    for style, file in pairs(FACE_FILES) do faces[style] = Font:getFace(file, math.max(6, math.floor(body * scale[style] + 0.5))) end
    self._faces, self._faces_px = faces, self.text_px
    return faces
end

function Wikipedia:metrics()
    local faces = self:faces()
    local RenderText = require("ui/rendertext")
    local function lineHeight(face)
        local h = face.ftsize:getHeightAndAscender()
        return math.ceil(h * 1.12)
    end
    return {
        measure = function(text, style) return RenderText:sizeUtf8Text(0, 100000, faces[style] or faces.r, text, true, false).x end,
        line_h = { body = lineHeight(faces.r), h1 = lineHeight(faces.h1) + 6, h2 = lineHeight(faces.h2) + 8,
            h3 = lineHeight(faces.h3) + 4, h4 = lineHeight(faces.h4) + 2 },
    }
end

function Wikipedia:pageGeometry(w, h)
    local side = Draw.S(16)
    local top = Draw.S(8)
    return side, top, w - 2 * side, h - top - Draw.S(30)
end

--- Builds (or keeps) the layout for this body size and the target page / anchor.
function Wikipedia:ensureLayout(w, h)
    if not self.article then return end
    local _side, _top, pw, ph = self:pageGeometry(w, h)
    local key = pw .. "x" .. ph .. ":" .. self.text_px .. ":" .. tostring(self.locator)
    if not self.layout or self.layout_key ~= key then
        local m = self:metrics()
        local fresh
        if #self.article.xhtml > FRESH_PAGE_BYTES then
            fresh = {}
            for k, name in ipairs(self.article.headings) do
                if name ~= self.facts_heading then fresh["s" .. k] = true end
            end
        end
        -- The title bar shows the title; the page keeps its own h1 only when the bar would cut it.
        local title_w = m.measure(self.article.title, "h1")
        self.layout = Article.layout(self.blocks, {
            width = pw, height = ph, measure = m.measure, line_h = m.line_h, gap = Draw.S(7),
            li_indent = Draw.S(16), cell_pad = Draw.S(5), fresh_anchors = fresh,
            skip_h1 = title_w <= pw * 0.8,
        })
        self.layout_key = key
        self.m_cache = m
        -- The pages have another size now (the screen turned, or another text size), so the same page number is
        -- another place in the article: go to the page that holds what was at the top of the one being read.
        local at = self.reading_at
        if at and not self.pending_anchor then
            local p = at.first and 1 or self.layout:buildBlock(at.block, at.row)
            if p then self.target_page = p end
        end
    end
    local layout = self.layout
    if self.pending_anchor then
        local p = layout:buildAnchor(self.pending_anchor)
        if p then self.target_page = p end
        self.pending_anchor = nil
    end
    layout:buildTo(self.target_page)
    if self.target_page > #layout.pages then self.target_page = #layout.pages end
    if self.target_page < 1 then self.target_page = 1 end
    self.page = self.target_page
    if self.state then self.state.current_page = self.page - 1 end
    self:noteReadingAt()
end

--- Remembers what the page being read starts with (Article's `at`), for a layout with pages of another size.
function Wikipedia:noteReadingAt()
    local pg = self.layout and self.layout.pages[self.page]
    self.reading_at = pg and pg.at and { block = pg.at.block, row = pg.at.row, first = self.page == 1 } or nil
end

function Wikipedia:headingForPage(page)
    local best
    for k = 1, #(self.article and self.article.headings or {}) do
        local p = self.layout and self.layout.anchors["s" .. k]
        if p and p <= page then best = k end
    end
    return best
end

function Wikipedia:updateFooter()
    if not self.layout then return end
    local total = self.layout.complete and #self.layout.pages or nil
    self.page_text = total and string.format(_("%d of %d"), self.page, total) or string.format(_("page %d"), self.page)
    local k = self:headingForPage(self.page)
    self.section_text = k and self.article.headings[k] or nil
    self.status_text = self.page_text
end

function Wikipedia:turnPage(delta)
    if self.view ~= "article" or not self.layout then return false end
    local nxt = self.page + delta
    if nxt < 1 then return false end
    if delta > 0 and not self.layout:buildTo(nxt) then return false end
    self.target_page = nxt
    self.page = nxt
    self.state.current_page = nxt - 1
    self:noteReadingAt()
    return true
end

-- Painting --------------------------------------------------------------------------------

local function inside(r, lx, ly) return lx >= r.x and lx < r.x + r.w and ly >= r.y and ly < r.y + r.h end

local function centered(bb, text, cx, y, w, opts)
    return Draw.para(bb, text, cx - w / 2, y, w, { size = opts.size, bold = opts.bold, face = opts.face, align = "center", color = opts.color })
end

local function row(bb, x, y, w, h, text, opts)
    opts = opts or {}
    local pad = Draw.S(14)
    local right_w = 0
    if opts.right then
        right_w = Draw.text(bb, opts.right, x + w - pad, opts.sub and (y + Draw.S(10)) or (y + h / 2),
            { size = Draw.px2size(34), align = "right", valign = (not opts.sub) and "middle" or nil, color = Draw.DARK })
    end
    Draw.text(bb, text, x + pad, y + (opts.sub and Draw.S(4) or h / 2), {
        size = Draw.px2size(opts.size or 44), bold = opts.bold, maxw = w - 2 * pad - right_w - Draw.S(10),
        valign = (not opts.sub) and "middle" or nil, face = opts.face,
    })
    if opts.sub then
        Draw.text(bb, opts.sub, x + pad, y + h - Draw.S(6), { size = Draw.px2size(32), maxw = w - 2 * pad, valign = "bottom", color = Draw.DARK })
    end
    Draw.rect(bb, x + pad, y + h - 1, w - 2 * pad, 1, Draw.GRAY)
end

function Wikipedia:paintBody(bb, x, y, w, h)
    local view = self.view
    if view == "search" then
        self:paintSearch(bb, x, y, w, h)
    elseif view == "chooser" then
        self:paintChooser(bb, x, y, w, h)
    elseif view == "article" then
        self:paintArticle(bb, x, y, w, h)
    elseif view == "contents" then
        self:paintContents(bb, x, y, w, h)
    elseif view == "install" then
        self:paintInstall(bb, x, y, w, h)
    elseif view == "notice" then
        local n = self.notice or { headline = "", body = "" }
        local cy = y + h * 0.25
        local hh = centered(bb, string.upper(n.headline), x + w / 2, cy, w - Draw.S(40), { size = Draw.px2size(64), bold = true })
        centered(bb, n.body, x + w / 2, cy + hh + Draw.S(24), w - Draw.S(60), { size = Draw.px2size(46), face = "serif" })
    end
end

-- Search view geometry: a list of rects with what a tap on each does.
function Wikipedia:searchRows(w, h)
    local rows = {}
    local pad = Draw.S(14)
    local row_h = Draw.S(56)
    local y = Draw.S(10)
    rows[#rows + 1] = { kind = "field", x = pad, y = y, w = w - 2 * pad, h = Draw.S(58) }
    y = y + Draw.S(58) + Draw.S(10)
    local bottom = h - Draw.S(8)
    if self.query ~= "" then
        local n = math.min(#self.results, MAX_RESULTS)
        for i = 1, n do
            rows[#rows + 1] = { kind = "result", i = i, x = 0, y = y, w = w, h = row_h }
            y = y + row_h
        end
        if n == 0 then rows[#rows + 1] = { kind = "nomatch", x = 0, y = y + Draw.S(10), w = w, h = row_h } end
        if #self.results > MAX_RESULTS then rows[#rows + 1] = { kind = "more", x = 0, y = y + Draw.S(6), w = w, h = Draw.S(40) } end
        return rows
    end
    local cont = self.state and self.state.current.title ~= "" and self.state.current
    local card_h = Draw.S(76)
    rows[#rows + 1] = { kind = "continue", x = pad, y = y, w = w - 2 * pad, h = card_h, enabled = cont and true or false }
    y = y + card_h + Draw.S(10)
    rows[#rows + 1] = { kind = "random", x = pad, y = y, w = w - 2 * pad, h = Draw.S(56) }
    y = y + Draw.S(56) + Draw.S(10)
    -- The doors at the bottom: parts line and the way to a newer pack.
    local door_h = Draw.S(52)
    local doors_y = bottom - door_h
    rows[#rows + 1] = { kind = "install", x = pad, y = doors_y, w = w - 2 * pad, h = door_h }
    if self.parts_line then
        doors_y = doors_y - door_h - Draw.S(6)
        rows[#rows + 1] = { kind = "parts", x = pad, y = doors_y, w = w - 2 * pad, h = door_h }
    end
    -- RECENT: as many rows as fit above the doors, skipping the article CONTINUE names.
    local recent = {}
    for _i, r in ipairs(self.state and self.state.recent or {}) do
        if not (cont and r.locator == cont.locator) then recent[#recent + 1] = r end
    end
    if #recent > 0 then
        rows[#rows + 1] = { kind = "caption", text = _("RECENT"), x = pad, y = y, w = w - 2 * pad, h = Draw.S(36) }
        y = y + Draw.S(38)
        for i, r in ipairs(recent) do
            if y + row_h > doors_y - Draw.S(6) then break end
            rows[#rows + 1] = { kind = "recent", entry = r, x = 0, y = y, w = w, h = row_h }
            y = y + row_h
        end
    end
    return rows
end

function Wikipedia:paintSearch(bb, x, y, w, h)
    local pad = Draw.S(14)
    for _i, r in ipairs(self:searchRows(w, h)) do
        local rx, ry = x + r.x, y + r.y
        if r.kind == "field" then
            Draw.box(bb, rx, ry, r.w, r.h, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(8) })
            local text = self.query ~= "" and self.query or _("Search Wikipedia")
            Draw.text(bb, text, rx + Draw.S(14), ry + r.h / 2, { size = Draw.px2size(42), valign = "middle", maxw = r.w - Draw.S(90),
                color = self.query ~= "" and Draw.BLACK or Draw.DARK })
            if self.query ~= "" then
                Draw.text(bb, "X", rx + r.w - Draw.S(30), ry + r.h / 2, { size = Draw.px2size(42), bold = true, align = "center", valign = "middle" })
            end
        elseif r.kind == "result" then
            local e = self.results[r.i]
            -- An article that is not on the device says how it comes: over Wi-Fi, when it is opened.
            row(bb, rx, ry, r.w, r.h, e.title, { bold = not e.redirect, right = not self.pack:onCard(e.locator) and _("WI-FI") or nil })
        elseif r.kind == "nomatch" then
            Draw.text(bb, _("No article with that name"), x + w / 2, ry, { size = Draw.px2size(44), align = "center", color = Draw.DARK })
        elseif r.kind == "more" then
            Draw.text(bb, _("KEEP TYPING FOR MORE"), x + w / 2, ry, { size = Draw.px2size(32), align = "center", color = Draw.DARK })
        elseif r.kind == "continue" then
            local active = r.enabled
            Draw.box(bb, rx, ry, r.w, r.h, { fill = active and Draw.BLACK or Draw.WHITE, border = Draw.S(2), r = Draw.S(8) })
            local ink = active and Draw.WHITE or Draw.DARK
            Draw.text(bb, _("CONTINUE"), rx + Draw.S(16), ry + Draw.S(8), { size = Draw.px2size(30), bold = true, color = ink })
            local title = active and self.state.current.title or _("Open any article and it waits here.")
            Draw.text(bb, title, rx + Draw.S(16), ry + r.h - Draw.S(8), { size = Draw.px2size(42), valign = "bottom", color = ink, maxw = r.w - Draw.S(140), face = "serif" })
            if active then
                Draw.text(bb, string.format(_("PAGE %d"), (self.state.current_page or 0) + 1), rx + r.w - Draw.S(16), ry + Draw.S(8),
                    { size = Draw.px2size(30), align = "right", color = ink, bold = true })
            end
        elseif r.kind == "random" then
            Draw.box(bb, rx, ry, r.w, r.h, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(8) })
            Draw.text(bb, _("RANDOM ARTICLE"), rx + r.w / 2, ry + r.h / 2, { size = Draw.px2size(40), bold = true, align = "center", valign = "middle" })
        elseif r.kind == "caption" then
            Draw.text(bb, r.text, rx + Draw.S(2), ry + r.h - Draw.S(4), { size = Draw.px2size(30), bold = true, valign = "bottom", color = Draw.DARK })
        elseif r.kind == "recent" then
            row(bb, rx, ry, r.w, r.h, r.entry.title, { face = "serif" })
        elseif r.kind == "parts" then
            Draw.text(bb, string.upper(self.parts_line) .. "  >", rx + r.w / 2, ry + r.h / 2, { size = Draw.px2size(34), align = "center", valign = "middle" })
        elseif r.kind == "install" then
            Draw.text(bb, self.parts_line and _("GET THE REST OR A NEWER PACK  >") or _("GET A NEWER PACK  >"),
                rx + r.w / 2, ry + r.h / 2, { size = Draw.px2size(32), align = "center", valign = "middle", color = Draw.DARK, maxw = r.w })
        end
    end
end

function Wikipedia:paintChooser(bb, x, y, w, h)
    local row_h = Draw.S(84)
    for i, p in ipairs(self.packs) do
        local ry = y + (i - 1) * row_h
        local sub = string.format(_("%s articles, %s"), Pack.withCommas(p.articles), Pack.snapshotMonth(p.snapshot))
        if p.shards_present < p.shards_total then sub = sub .. string.format(_(", %d of %d parts"), p.shards_present, p.shards_total) end
        Draw.text(bb, p.name, x + Draw.S(16), ry + Draw.S(8), { size = Draw.px2size(52), bold = true })
        Draw.text(bb, p.pack:upper(), x + w - Draw.S(16), ry + Draw.S(12), { size = Draw.px2size(36), bold = true, align = "right", color = Draw.DARK })
        Draw.text(bb, sub, x + Draw.S(16), ry + row_h - Draw.S(6), { size = Draw.px2size(32), valign = "bottom", color = Draw.DARK })
        Draw.rect(bb, x + Draw.S(14), ry + row_h - 1, w - 2 * Draw.S(14), 1, Draw.GRAY)
    end
    local ry = y + #self.packs * row_h + Draw.S(20)
    Draw.box(bb, x + Draw.S(14), ry, w - 2 * Draw.S(14), Draw.S(56), { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(8) })
    Draw.text(bb, _("ADD A LANGUAGE"), x + w / 2, ry + Draw.S(28), { size = Draw.px2size(40), bold = true, align = "center", valign = "middle" })
end

function Wikipedia:paintArticle(bb, x, y, w, h)
    self:ensureLayout(w, h)
    local layout = self.layout
    if not layout then return end
    local side, top = self:pageGeometry(w, h)
    local faces = self:faces()
    local RenderText = require("ui/rendertext")
    local page = layout.pages[self.page]
    if page then
        local line_h = self.m_cache.line_h
        for _i, it in ipairs(page.items) do
            if it.t == "text" then
                local face = faces[it.style] or faces.r
                local _hh, asc = face.ftsize:getHeightAndAscender()
                local lh = line_h[(it.style:match("^h%d$") and it.style) or "body"]
                local px, py = x + side + it.x, y + top + it.y
                RenderText:renderUtf8Text(bb, px, py + math.floor((lh - _hh) / 2) + math.floor(asc + 0.5), face, it.text, true, false, Draw.BLACK)
                if it.href and it.href ~= "" then
                    Draw.rect(bb, px, py + lh - Draw.S(3), it.w, Draw.S(2), Draw.BLACK)
                end
            elseif it.t == "rule" then
                Draw.rect(bb, x + side + it.x, y + top + it.y, it.w, it.h, Draw.GRAY)
            end
        end
    end
    -- A thin progress rule along the bottom, with the page and section above it.
    local total = layout.complete and #layout.pages or math.max(self.page, #layout.pages)
    self:updateFooter()
    local fy = y + h - Draw.S(28)
    Draw.text(bb, self.page_text, x + side, fy + Draw.S(12), { size = Draw.px2size(28), valign = "middle", color = Draw.DARK })
    if self.section_text then
        Draw.text(bb, self.section_text, x + w - side, fy + Draw.S(12), { size = Draw.px2size(28), align = "right", valign = "middle",
            color = Draw.DARK, maxw = w * 0.6 })
    end
    Draw.rect(bb, x, y + h - Draw.S(3), w, Draw.S(3), Draw.LIGHT)
    Draw.rect(bb, x, y + h - Draw.S(3), math.floor(w * self.page / math.max(1, total)), Draw.S(3), Draw.BLACK)
end

-- Contents -------------------------------------------------------------------------------

function Wikipedia:contentsGeometry(w, h)
    local row_h = Draw.S(60)
    local rows = math.max(1, math.floor((h - Draw.S(8)) / row_h) - 1)   -- one row left for MORE
    return row_h, rows
end

function Wikipedia:paintContents(bb, x, y, w, h)
    local row_h, rows = self:contentsGeometry(w, h)
    local count = #self.article.headings + 1
    local current = (self:headingForPage(self.page) or 0) + 1
    local first = self.contents_first or 0
    for i = 0, rows - 1 do
        local idx = first + i
        if idx >= count then break end
        local ry = y + i * row_h
        local name = idx == 0 and _("Top") or self.article.headings[idx]
        local page = idx == 0 and 1 or self.layout.anchors["s" .. idx]
        if idx == current - 1 then Draw.box(bb, x + Draw.S(10), ry + 2, w - Draw.S(20), row_h - 4, { fill = Draw.LIGHT, r = Draw.S(6) }) end
        row(bb, x, ry, w, row_h, name, { bold = idx == current - 1, right = page and tostring(page) or "" })
    end
    if count > rows then
        local shown = math.min(rows, count - first)
        Draw.text(bb, (first + shown < count) and _("MORE >") or _("< FIRST"), x + w / 2, y + rows * row_h + row_h / 2,
            { size = Draw.px2size(36), bold = true, align = "center", valign = "middle" })
    end
end

function Wikipedia:openContents()
    if not self.article or #self.article.headings == 0 then return end
    -- Let the layout reach every heading, so each row can say its page.
    if self.layout then self.layout:buildAll() end
    local _row_h, rows = self:contentsGeometry(self:bodySize())
    local current = (self:headingForPage(self.page) or 0)
    self.contents_first = math.floor(current / rows) * rows
    self:go("contents")
end

-- Install --------------------------------------------------------------------------------------

function Wikipedia:installInit(failed_pack)
    self.inst = { stage = "langs", langs = nil, failed = failed_pack }
    self.inst_status = ""
    self.step_timer = nil
end

function Wikipedia:installer()
    -- background: the copy's requests never hold the screen, so Stop and Back answer at once.
    return Installer.new{ root = self.root, host = self.pack_host, chunk = self.chunk, background = true }
end

--- The installer for the two small lookups of the install screen (the pack list, a pack's manifest): short waits, as
-- the article fetch has (reach), since a screen that is waiting on them is waiting on a host it cannot get an answer from.
function Wikipedia:lookupInstaller()
    return Installer.new{ root = self.root, host = self.pack_host, timeout = { 8, 20 } }
end

local function clock() return require("socket").gettime() end

function Wikipedia:installBack()
    self:stopMedicineScan()
    local inst = self.inst or {}
    if inst.stage == "copy" then
        if inst.job and inst.job.status == "working" then inst.job:stop() end
        return
    end
    if inst.stage == "detail" and #(inst.langs or {}) > 1 then
        inst.stage = "langs"
        self:go("install")
        return
    end
    -- Leave the install screen: back to the packs on the device (re-read, a pack may have just arrived).
    self.lookup_gen = (self.lookup_gen or 0) + 1 -- a lookup still running puts nothing back on a screen that was left
    if inst.timer then self:cancel(inst.timer) inst.timer = nil end
    local had_pack = self.packs and #self.packs > 0
    self:openStart()
    if self.view == "install" then
        -- Still no pack: leave the app.
        GameScreen.close(self)
    else
        self:go(self.view)
    end
end

function Wikipedia:enterInstall(want)
    self:stopMedicineScan()
    if self.pack then self:saveState() end
    self:installHold(false)
    self.packs = Pack.discover(self.root)
    self.inst = { stage = "langs", langs = nil, want = want }
    self:go("install")
    self:installLoadLanguages()
end

--- Fetches the language list (after the device is online), then shows it.
function Wikipedia:installLoadLanguages()
    local inst = self.inst
    inst.stage = "loading"
    inst.message = _("Looking up the packs\u{2026}")
    self:go("install")
    UIManager:forceRePaint()
    local gen = self.lookup_gen or 0
    require("shelf/lib/netmeter").runOnline(function()
        inst.timer = self:later(0.05, function()
            inst.timer = nil
            -- Behind the download meter (Installer:fetchText): a subprocess with its box, so the screen answers and Back
            -- or Cancel stops the lookup (nil, "stopped" below) instead of the reader waiting on the host.
            require("shelf/lib/netmeter").wrap(function()
                local t0 = clock()
                local langs, reachable, why = self:lookupInstaller():languages({ meter = { title = "Wikipedia", detail = _("The list of packs") } })
                Installer.log(string.format("install: the pack list %s in %.1f s", reachable and "was read" or ("was not read (" .. tostring(why) .. ")"), clock() - t0))
                -- The screen was closed while it came (onCloseWidget), or started over: nothing to put back.
                if self.inst ~= inst or (self.lookup_gen or 0) ~= gen then return end
                inst.langs, inst.reachable = langs, reachable
                -- Mark what is on the device already.
                inst.have = {}
                for _i, p in ipairs(Pack.discover(self.root)) do inst.have[p.dir] = p end
                inst.stage = "langs"
                -- Go straight to sizes for a single choice. On cancellation or failure
                -- leave the retry screen in place instead of starting another lookup.
                if reachable and #langs == 1 then
                    self:installPickLanguage(langs[1])
                    return
                elseif reachable then
                    inst.message = ""
                elseif why == "stopped" then
                    inst.message = _("Stopped. Check Wi-Fi and try again.")
                else
                    inst.message = _("Could not reach the pack server. Check Wi-Fi and try again.")
                end
                self:go("install")
            end)
        end)
    end)
end

function Wikipedia:installPickLanguage(lang)
    local inst = self.inst
    inst.lang = lang
    inst.stage = "loading"
    inst.message = string.format(_("Looking up %s\u{2026}"), lang.name)
    self:go("install")
    UIManager:forceRePaint()
    local gen = self.lookup_gen or 0
    inst.timer = self:later(0.05, function()
        inst.timer = nil
        -- Behind the download meter, as the pack list is (installLoadLanguages).
        require("shelf/lib/netmeter").wrap(function()
            local t0 = clock()
            local m, why = self:lookupInstaller():manifest(lang, { meter = { title = "Wikipedia", detail = lang.name } })
            Installer.log(string.format("install: the %s manifest %s in %.1f s", tostring(lang.code), m and "was read" or ("was not read (" .. tostring(why) .. ")"), clock() - t0))
            if self.inst ~= inst or (self.lookup_gen or 0) ~= gen then return end
            if not m then
                inst.stage = "langs"
                if why == "stopped" then
                    inst.message = _("Stopped. Nothing on the device was touched.")
                else
                    inst.message = string.format(_("The pack could not be reached (%s). Nothing on the device was touched."), tostring(why))
                end
                self:go("install")
                return
            end
            inst.manifest = m
            inst.stage = "detail"
            inst.message = ""
            -- go() only schedules the paint. Offer the sizes before doing optional card work.
            self:scanMedicine(false)
            local t1 = clock()
            self:go("install")
            UIManager:forceRePaint()
            Installer.log(string.format("install: the detail screen for %s was drawn in %.1f s", tostring(lang.code), clock() - t1))
        end)
    end)
end

function Wikipedia:installStart(tier_name)
    local inst = self.inst
    local m = inst.manifest
    if tier_name == Installer.MEDICINE then
        local info = self:installMedicine()
        if not info then return end
        if info.count == 0 then
            inst.message = _("Every medicine article is on the device already.")
            self:go("install")
            return
        end
        -- The pack on the device is a part of the pack: its parts hold the most-read articles, so most medicine
        -- articles are in them. What is left lies in the parts that are not on the device, a block here and a block
        -- there; each is fetched with the others of its part in one request and kept like an article opened with Wi-Fi.
        self:ask(string.format(_("Fetch the %s medicine, anatomy, pharmacology, microbiology and related articles of %s that are not on the device yet (%s)? Keep Wi-Fi on. If you stop, what arrived is kept and the next start continues."),
            Pack.withCommas(info.articles), inst.lang.name, Installer.formatBytes(info.bytes)), _("Fetch"), function() self:installRun(tier_name) end)
        return
    end
    local bytes = Installer.tierBytes(m, tier_name)
    local what = tier_name == "essentials" and _("the essentials") or _("everything")
    if tier_name == Installer.INDEX then
        what = _("the essentials and the title of every other article (each of those is fetched over Wi-Fi when you open it, and kept)")
    end
    if Installer.partsOf(tier_name) then
        -- The pack's parts are its essentials (in English Wikipedia's vital articles, not a readership list), then
        -- the rest by a month of page views (docs/apps/wikipedia-plan.md: "Vital levels 1 to 5, then monthly
        -- readership, then everything else"), so a middle size is the essentials plus the most-read after them.
        local size = self:installSize(tier_name)
        local ess = Installer.tierByName(m, "essentials")
        local more = size and size.articles and ess and size.articles - ess.articles
        if more and more > 0 then
            what = string.format(_("the essentials and the %s most-read articles after them"), Pack.withCommas(more))
        else
            what = _("the essentials and the most-read articles after them")
        end
    end
    self:ask(string.format(_("Download %s of %s (%s)? Keep Wi-Fi on. If you stop, what arrived is kept and the next start continues."),
        what, inst.lang.name, Installer.formatBytes(bytes)), _("Download"), function() self:installRun(tier_name) end)
end

--- The sizes the detail screen offers between the essentials and everything, with their article counts when the
-- block directory is on the device (it is once the essentials are), what each still needs, and what is free.
-- Worked out once per manifest: the count reads the whole directory (10.5 MB for English).
function Wikipedia:installSizes()
    local inst = self.inst
    local m = inst.manifest
    if not m then return {} end
    if inst.sizes_for == m then return inst.sizes end
    local folder = Pack.packPath(self.root, inst.lang and inst.lang.dir or "")
    local by_shard = Installer.articlesByShard(folder, m)
    local sizes = Installer.middleSizes(m)
    for _i, s in ipairs(sizes) do s.articles = Installer.articlesInParts(by_shard, s.shards) or s.articles end
    inst.need = {}
    for _i, name in ipairs({ "essentials", Installer.INDEX, "all" }) do inst.need[name] = Installer.bytesNeeded(m, name, folder) end
    for _i, s in ipairs(sizes) do inst.need[s.name] = Installer.bytesNeeded(m, s.name, folder) end
    inst.free = Installer.freeBytes(folder) or Installer.freeBytes(self.root)
        or Installer.freeBytes((self.root:gsub("/[^/]*$", "")))
    inst.sizes, inst.sizes_for = sizes, m
    return sizes
end

function Wikipedia:installSize(name)
    for _i, s in ipairs(self:installSizes()) do if s.name == name then return s end end
    return nil
end

--- False when what is free is known and the tier would not fit with the room it keeps.
function Wikipedia:installFits(name)
    local inst = self.inst
    self:installSizes()
    if name == Installer.MEDICINE then self:installMedicine() end
    local need = inst.need and inst.need[name]
    if not inst.free or not need then return true end
    return inst.free >= need + Installer.keepFree(name)
end

-- The English pack used to spend over two minutes inside paintInstall while the e-ink
-- panel still said "Looking up English". Never walk the set from paint, hit testing or Fetch.
function Wikipedia:stopMedicineScan()
    local inst = self.inst
    if not inst then return end
    local scan = inst.med_scan
    if scan then
        if scan.timer then self:cancel(scan.timer) end
        if scan.pack then scan.pack:close() end
        inst.med_scan = nil
    end
    inst.medicine = nil -- also drops the list of blocks when leaving the detail screen
end

function Wikipedia:scanMedicine(resume)
    self:stopMedicineScan()
    local inst = self.inst
    local dir = inst.lang.dir or ""
    if not resume and not (inst.have and inst.have[dir]) then return end
    local scan = {}
    inst.med_scan = scan
    local started, deadline = clock()
    local function checkpoint()
        if clock() >= deadline then coroutine.yield() end
    end
    local co = coroutine.create(function()
        local pack, why = Pack.open(self.root, dir)
        if not pack then return nil, why end
        scan.pack = pack
        local set, err = Medicine.load(pack:fetchedKey())
        if not set then return nil, err end
        checkpoint()
        return Installer.medicinePlan(pack, set, checkpoint)
    end)
    local function step()
        if self.inst ~= inst or inst.med_scan ~= scan then return end
        scan.timer = nil
        deadline = clock() + 0.020
        local ok, plan, why = coroutine.resume(co)
        if ok and coroutine.status(co) == "suspended" then
            scan.timer = self:later(0.01, step)
            return
        end
        self:stopMedicineScan()
        if not ok then why, plan = plan, nil end
        Installer.log(string.format("install: the medicine count took %.1f s (%s)", clock() - started,
            plan and (plan.count .. " missing, " .. plan.kept .. " kept") or tostring(why)))
        inst.medicine = plan
        if resume then
            if plan then self:installRun(Installer.MEDICINE) return end
            inst.stage, inst.message = "detail", tostring(why)
            self:go("install")
        elseif plan or inst.lang.code == "en" then
            self:refreshBody()
        end
    end
    scan.timer = self:later(0.05, step)
end

function Wikipedia:installMedicine()
    local inst = self.inst
    if inst.medicine then
        -- Each block is a file of its own and a card hands room out in clusters: what the files take. Set each
        -- time: installSizes starts the table over whenever it works the sizes out again.
        inst.need = inst.need or {}
        inst.need[Installer.MEDICINE] = inst.medicine.disk
    end
    return inst.medicine
end

function Wikipedia:installRun(tier_name)
    local inst = self.inst
    if tier_name == Installer.MEDICINE and not inst.medicine then
        -- Continue and Try again must account for newly saved blocks. Back can interrupt this too.
        inst.stage, inst.message = "loading", _("Checking the medicine articles on the device...")
        self:go("install")
        self:scanMedicine(true)
        return
    end
    local installer = self:installer()
    local job, why = installer:start(inst.manifest, tier_name, inst.lang.dir, inst.medicine)
    if not job then
        inst.stage = "detail"
        inst.message = why
        self:go("install")
        return
    end
    self:stopMedicineScan()
    inst.job, inst.tier, inst.stage, inst.message = job, tier_name, "copy", ""
    inst.painted_at = 0
    self:installHold(true)
    self:go("install")
    self:installTick()
end

--- Keeps the reader from sleeping while a copy runs, and Wi-Fi from being switched off under it (Asir, Dec 27: "I
-- keep having it like stop while its downloading"). A copy takes hours at the speeds of a phone hotspot, and
-- nothing in it is a touch: the reader's idle lock (10 minutes) put it to sleep, Wi-Fi went off with the sleep, and
-- the next slice failed. Held through SleepStatus (the idle lock and KOReader's auto-suspend both read it, as for a
-- running Pomodoro) and CrossPlay's Wi-Fi saver (as Sync everything does); let go when the copy ends, the install
-- screen is left or this screen closes. Safe to call twice either way.
function Wikipedia:installHold(on)
    local inst = self.inst
    if not inst then return end
    if on and not inst.held then
        inst.held = true
        pcall(function() require("shelf/lib/sleepstatus").set("wikipedia-install", { awake = true }) end)
        local ok, WifiSaver = pcall(require, "crossplay_wifisaver")
        if ok and type(WifiSaver) == "table" and WifiSaver.hold then pcall(WifiSaver.hold, "wikipedia_install") end
        Installer.log("install: holding the reader awake and Wi-Fi on until it ends")
    elseif not on and inst.held then
        inst.held = nil
        pcall(function() require("shelf/lib/sleepstatus").clear("wikipedia-install") end)
        local ok, WifiSaver = pcall(require, "crossplay_wifisaver")
        if ok and type(WifiSaver) == "table" and WifiSaver.release then pcall(WifiSaver.release, "wikipedia_install") end
        Installer.log("install: the reader may sleep again")
    end
end

function Wikipedia:onCloseWidget()
    self:stopMedicineScan()
    self.lookup_gen = (self.lookup_gen or 0) + 1 -- a lookup that comes back after this has nothing to put back
    if self.inst and self.inst.job then self.inst.job:stop() end -- a request still on its way ends with the screen
    self:installHold(false)
    return GameScreen.onCloseWidget(self)
end

function Wikipedia:installTick()
    local inst = self.inst
    if not inst or inst.stage ~= "copy" or not inst.job then return end
    -- Waiting before a retry: look again once a second (Stop answers then), not every 20 ms.
    local wait = inst.job.delay and inst.job:delay() or 0
    inst.timer = self:later(wait > 0 and math.min(1, wait) or (self.tick_delay or 0.02), function()
        inst.timer = nil
        if inst.stage ~= "copy" or not inst.job then return end
        local job = inst.job
        local status = job:step()
        local now = os.time()
        if status == "working" then
            -- Once a second, and at once when a retry starts or ends (the line under the bar changes).
            local changed = job.changed
            job.changed = nil
            -- While a request is on its way nothing on the screen changes: no refresh of the panel for it.
            if (now ~= inst.painted_at and not job.request) or changed then
                inst.painted_at = now
                self:refreshBody()
            end
            self:installTick()
        else
            self:installHold(false)
            inst.stage = status == "done" and "done" or "failed"
            inst.message = job.message
            self:go("install")
        end
    end)
end

function Wikipedia:installOpenPack()
    local inst = self.inst
    self:openStart()
    -- Land on the pack that was just installed when there are several.
    if self.view == "chooser" or (self.view == "search" and self.summary and self.summary.dir ~= inst.lang.dir) then
        for i, p in ipairs(self.packs) do
            if p.dir == inst.lang.dir and self:openPack(i) then break end
        end
    end
    self:go(self.view)
end

function Wikipedia:installRows(w, h)
    local inst = self.inst
    local rows = {}
    local row_h = Draw.S(72)
    local y = Draw.S(84)
    if inst.stage == "langs" then
        for i, l in ipairs(inst.langs or {}) do
            rows[#rows + 1] = { kind = "lang", i = i, x = 0, y = y, w = w, h = row_h }
            y = y + row_h
        end
        rows[#rows + 1] = { kind = "retry", x = Draw.S(14), y = y + Draw.S(16), w = w - 2 * Draw.S(14), h = Draw.S(52) }
    elseif inst.stage == "detail" then
        local m = inst.manifest
        local ty = Draw.S(104)
        local list = {}
        local ess, all = Installer.tierByName(m, "essentials"), Installer.tierByName(m, "all")
        if ess then list[#list + 1] = { name = "essentials", info = ess } end
        -- The essentials with the title of every other article: those are fetched one at a time, over Wi-Fi, when
        -- they are opened (reach). Offered when the pack has titles beyond the essentials'.
        if ess and all and #m.titles > 1 then
            list[#list + 1] = { name = Installer.INDEX, info = { index = true, rest = math.max(0, m.articles - ess.articles) } }
        end
        for _i, s in ipairs(self:installSizes()) do list[#list + 1] = { name = s.name, info = s } end
        if all then list[#list + 1] = { name = "all", info = all } end
        -- The medicine articles of the pack that is on the device, fetched apart from its parts (see installStart).
        local med = self:installMedicine()
        if med then
            list[#list + 1] = { name = Installer.MEDICINE, info = { medicine = true, articles = med.articles, bytes = med.bytes, disk = med.disk, count = med.count } }
        elseif inst.med_scan and inst.lang.code == "en" then
            list[#list + 1] = { name = Installer.MEDICINE, info = { medicine = true, pending = true, bytes = 0 } }
        end
        -- Six rows fit a portrait screen at full height; turned to landscape they are made shorter (one line each
        -- when two do not fit) so the last one stays on the screen.
        local step = Draw.S(90)
        local room = h - ty - Draw.S(8)
        if (inst.message or "") ~= "" then room = room - Draw.S(70) end -- a refusal is read below the rows
        if #list * step > room then step = math.max(Draw.S(40), math.floor(room / #list)) end
        local rh = math.min(Draw.S(76), step - Draw.S(10))
        for _i, t in ipairs(list) do
            rows[#rows + 1] = { kind = "tier", tier = t.name, info = t.info, x = Draw.S(14), y = ty, w = w - 2 * Draw.S(14), h = rh }
            ty = ty + step
        end
    end
    return rows
end

function Wikipedia:paintInstall(bb, x, y, w, h)
    local inst = self.inst or { stage = "langs" }
    local cx = x + w / 2
    if inst.stage == "loading" then
        centered(bb, inst.message or "", cx, y + h * 0.3, w - Draw.S(60), { size = Draw.px2size(50), bold = true })
        return
    end
    if inst.stage == "langs" then
        local intro
        if #(inst.langs or {}) == 1 then
            intro = _("Tap the pack to see download options.")
        elseif self.packs and #self.packs == 0 then
            intro = _("There is no Wikipedia on this device yet. Choose a language to download it over Wi-Fi.")
        else
            intro = _("Choose a language. A language you have already is checked and completed, not copied again.")
        end
        local hh = centered(bb, intro, cx, y + Draw.S(10), w - Draw.S(60), { size = Draw.px2size(38), face = "serif" })
        for _i, r in ipairs(self:installRows(w, h)) do
            if r.kind == "lang" then
                local l = inst.langs[r.i]
                local have = inst.have and inst.have[l.dir]
                local sub = _("Not on the device")
                if have then
                    sub = string.format(_("On the device: %s, %d of %d parts"), Pack.snapshotMonth(have.snapshot), have.shards_present, have.shards_total)
                end
                row(bb, x + r.x, y + r.y, r.w, r.h, l.name, { bold = true, size = 50, sub = sub, right = l.code:upper() })
            elseif r.kind == "retry" then
                Draw.box(bb, x + r.x, y + r.y, r.w, r.h, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(8) })
                Draw.text(bb, _("REFRESH THE LIST"), x + r.x + r.w / 2, y + r.y + r.h / 2, { size = Draw.px2size(34), bold = true, align = "center", valign = "middle" })
            end
        end
        if (inst.message or "") ~= "" then
            centered(bb, inst.message, cx, y + h - Draw.S(120), w - Draw.S(60), { size = Draw.px2size(38), color = Draw.DARK })
        end
    elseif inst.stage == "detail" then
        local m = inst.manifest
        local hh = centered(bb, inst.lang.name, cx, y + Draw.S(14), w, { size = Draw.px2size(60), bold = true })
        centered(bb, string.format(_("%s, %s articles"), Pack.snapshotMonth(m.snapshot), Pack.withCommas(m.articles)), cx, y + Draw.S(14) + hh + Draw.S(6), w,
            { size = Draw.px2size(38), color = Draw.DARK })
        local rows = self:installRows(w, h)
        for _i, r in ipairs(rows) do
            local fits = self:installFits(r.tier)
            Draw.box(bb, x + r.x, y + r.y, r.w, r.h, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(8) })
            local bytes = r.info.medicine and r.info.bytes or Installer.tierBytes(m, r.tier)
            local head = r.tier == "essentials" and _("THE ESSENTIALS") or r.tier == "all" and _("EVERYTHING")
                or r.tier == Installer.INDEX and _("ESSENTIALS + ALL TITLES")
                or r.info.medicine and _("ADD THE MEDICINE ARTICLES")
                or string.format(_("UP TO %d GB"), math.floor((r.info.target or bytes) / 1e9 + 0.5))
            local sub = r.info.pending and _("Checking what is on the device...")
                or r.info.medicine and (r.info.count == 0
                    and string.format(_("%s articles, all on the device"), Pack.withCommas(r.info.articles))
                    or string.format(_("%s articles, %s still to fetch"), Pack.withCommas(r.info.articles), Installer.formatBytes(bytes)))
                or r.info.index and string.format(_("The other %s over Wi-Fi when opened, %s"), Pack.withCommas(r.info.rest), Installer.formatBytes(bytes))
                or r.info.articles and string.format(_("%s articles, %s"), Pack.withCommas(r.info.articles), Installer.formatBytes(bytes))
                or string.format(_("The essentials and the most-read after them, %s"), Installer.formatBytes(bytes))
            if not fits then sub = sub .. _(", does not fit") end
            if r.h >= Draw.S(66) then
                Draw.text(bb, head, x + r.x + Draw.S(16), y + r.y + Draw.S(10),
                    { size = Draw.px2size(42), bold = true, color = fits and not r.info.pending and Draw.BLACK or Draw.DARK })
                Draw.text(bb, sub, x + r.x + Draw.S(16), y + r.y + r.h - Draw.S(10), { size = Draw.px2size(36), valign = "bottom", color = Draw.DARK })
            else
                -- A short row (landscape): the name on the left, the size on the right, one line.
                Draw.text(bb, head, x + r.x + Draw.S(16), y + r.y + r.h / 2,
                    { size = Draw.px2size(40), bold = true, valign = "middle", color = fits and not r.info.pending and Draw.BLACK or Draw.DARK })
                Draw.text(bb, sub, x + r.x + r.w - Draw.S(16), y + r.y + r.h / 2,
                    { size = Draw.px2size(34), align = "right", valign = "middle", color = Draw.DARK, maxw = r.w * 0.6 })
            end
        end
        local note = _("The essentials come first, then the rest by how often they are read. Each size includes the smaller ones. Parts already on the device are checked, not downloaded again.")
        local last = rows[#rows]
        local ny = y + (last and (last.y + last.h) or Draw.S(104)) + Draw.S(22)
        local bottom = y + h - Draw.S(10)
        if (inst.message or "") ~= "" then
            -- A refusal or an error is what to read now: it takes the place of the note.
            centered(bb, inst.message, cx, ny, w - Draw.S(60), { size = Draw.px2size(38), bold = true })
        elseif ny + Draw.S(50) < bottom then
            local nh = centered(bb, note, cx, ny, w - Draw.S(60), { size = Draw.px2size(36), face = "serif", color = Draw.DARK })
            if inst.free and ny + nh + Draw.S(60) < bottom then
                centered(bb, string.format(_("%s free on the device. Anything bigger than the essentials leaves %s free for your books."),
                    Installer.formatBytes(inst.free), Installer.formatBytes(Installer.KEEP_FREE)), cx, ny + nh + Draw.S(10), w - Draw.S(60),
                    { size = Draw.px2size(36), face = "serif", color = Draw.DARK })
            end
        end
    elseif inst.stage == "copy" then
        local job = inst.job
        local done = job.done_bytes + (job.part_size or 0)
        if job.phase == "verify" or job.phase == "check" then done = job.done_bytes + (job.part_size or 0) end
        local total = math.max(1, job.bytes_total)
        local hh = centered(bb, string.upper(_("Copying")) .. " " .. inst.lang.name, cx, y + Draw.S(30), w - Draw.S(40), { size = Draw.px2size(56), bold = true })
        local cur = job:current()
        local what = cur and (job.phase == "check" and string.format(_("Checking %s"), job:partName())
            or job.phase == "verify" and string.format(_("Checking %s already here"), job:partName())
            or job.kind == "medicine" and string.format(_("Fetching the medicine articles (%s of %s blocks)"),
                Pack.withCommas(job.blocks_done or 0), Pack.withCommas(job.plan.count))
            or string.format(_("Copying %s (%s)"), job:partName(), Installer.formatBytes(cur.bytes))) or _("Finishing")
        local ty = y + Draw.S(30) + hh + Draw.S(20)
        local th = centered(bb, what, cx, ty, w - Draw.S(60), { size = Draw.px2size(40), face = "serif" })
        local bar_y = ty + th + Draw.S(30)
        local bar_x, bar_w, bar_h = x + Draw.S(40), w - Draw.S(80), Draw.S(36)
        Draw.box(bb, bar_x, bar_y, bar_w, bar_h, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(6) })
        Draw.rect(bb, bar_x + 3, bar_y + 3, math.floor((bar_w - 6) * math.min(1, done / total)), bar_h - 6, Draw.BLACK)
        local elapsed = math.max(1, os.time() - job.started)
        local rate = job.transferred / elapsed
        local line = string.format(_("%s of %s"), Installer.formatBytes(done), Installer.formatBytes(total))
        if rate > 1000 then
            local left = (total - done) / rate
            line = line .. string.format(_("   %s a second   about %s left"), Installer.formatBytes(rate),
                left < 90 and string.format(_("%d seconds"), math.ceil(left)) or string.format(_("%d minutes"), math.ceil(left / 60)))
        end
        centered(bb, line, cx, bar_y + bar_h + Draw.S(16), w - Draw.S(60), { size = Draw.px2size(36), color = Draw.DARK })
        if job.retrying then
            -- The connection dropped and a retry is waiting: say so, so a pause is not read as a stall.
            centered(bb, job.message, cx, bar_y + bar_h + Draw.S(70), w - Draw.S(60), { size = Draw.px2size(36), bold = true })
        end
        centered(bb, _("Keep Wi-Fi on. Stop keeps what has arrived; start again to continue."), cx, y + h - Draw.S(110), w - Draw.S(60),
            { size = Draw.px2size(34), face = "serif", color = Draw.DARK })
    elseif inst.stage == "done" or inst.stage == "failed" then
        local cy = y + h * 0.22
        local head = inst.stage == "done" and (inst.tier == Installer.MEDICINE and _("MEDICINE ARTICLES ARE READY") or _("WIKIPEDIA IS READY"))
            or (inst.job and inst.job.status == "stopped" and _("STOPPED") or _("NOT FINISHED"))
        local hh = centered(bb, head, cx, cy, w - Draw.S(40), { size = Draw.px2size(60), bold = true })
        local body = inst.message or ""
        if inst.stage == "done" then
            body = inst.tier == Installer.MEDICINE
                and string.format(_("The %s medicine and related articles of %s are on the device. You can read them with no network."),
                    Pack.withCommas(inst.job.articles or 0), inst.lang.name)
                or string.format(_("%s is on the device. You can read it with no network."), inst.lang.name)
        end
        centered(bb, body, cx, cy + hh + Draw.S(24), w - Draw.S(60), { size = Draw.px2size(42), face = "serif" })
    end
end

-- Input ------------------------------------------------------------------------------------------

function Wikipedia:onBodyTap(lx, ly, w, h)
    local view = self.view
    if view == "search" then
        for _i, r in ipairs(self:searchRows(w, h)) do
            if r.kind ~= "caption" and r.kind ~= "nomatch" and r.kind ~= "more" and inside(r, lx, ly) then
                if r.kind == "field" then
                    if self.query ~= "" and lx > r.x + r.w - Draw.S(70) then
                        self.query, self.results = "", {}
                        return true
                    end
                    self:editQuery()
                elseif r.kind == "result" then self:openResult(r.i)
                elseif r.kind == "recent" then
                    self.history = {}
                    self:openLocator(r.entry.locator, 0, nil, r.entry.title)
                elseif r.kind == "continue" then
                    if r.enabled then
                        self.history = {}
                        self:openLocator(self.state.current.locator, self.state.current_page or 0, nil, self.state.current.title)
                    end
                elseif r.kind == "random" then self:openRandom()
                elseif r.kind == "install" or r.kind == "parts" then self:enterInstall(self.summary and self.summary.pack)
                end
                return false
            end
        end
    elseif view == "chooser" then
        local row_h = Draw.S(84)
        local i = math.floor(ly / row_h) + 1
        if self.packs[i] then
            if not self:openPack(i) then
                self:enterInstall(self.packs[i].pack)
            else
                self:go("search")
            end
        elseif ly > #self.packs * row_h + Draw.S(20) and ly < #self.packs * row_h + Draw.S(80) then
            self:enterInstall(nil)
        end
    elseif view == "article" then
        if not self.layout then return false end
        local side, top = self:pageGeometry(w, h)
        local px, py = lx - side, ly - top
        for _i, l in ipairs(self.layout:links(self.page)) do
            local tol = Draw.S(4)
            if px >= l.x - tol and px < l.x + l.w + tol and py >= l.y - tol and py < l.y + l.h + tol then
                self:followLink(l.href)
                return false
            end
        end
        if lx > w / 3 then return self:turnPage(1) else return self:turnPage(-1) end
    elseif view == "contents" then
        local row_h, rows = self:contentsGeometry(w, h)
        local i = math.floor(ly / row_h)
        local count = #self.article.headings + 1
        local first = self.contents_first or 0
        if i >= 0 and i < rows and first + i < count then
            local idx = first + i
            if idx == 0 then
                self.target_page = 1
                self.reading_at = nil -- the top was asked for, also when the screen turned on this list
            else
                self.pending_anchor = "s" .. idx
            end
            self:go("article")
        elseif i >= rows and count > rows then
            self.contents_first = (first + rows < count) and (first + rows) or 0
            return true
        end
    elseif view == "install" then
        local inst = self.inst
        for _i, r in ipairs(self:installRows(w, h)) do
            if inside(r, lx, ly) then
                if r.kind == "lang" then self:installPickLanguage(inst.langs[r.i])
                elseif r.kind == "retry" then self:installLoadLanguages()
                elseif r.kind == "tier" then self:installStart(r.tier)
                end
                return false
            end
        end
    end
    return false
end

function Wikipedia:onBodySwipe(direction)
    if self.view == "article" then
        if direction == "west" then return self:turnPage(1) end
        if direction == "east" then return self:turnPage(-1) end
    end
    return false
end

function Wikipedia:onKeyNext()
    if self.view == "article" then return self:turnPage(1) end
    return false
end

function Wikipedia:onKeyPrev()
    if self.view == "article" then return self:turnPage(-1) end
    return false
end

function Wikipedia:getButtons()
    local function btn(text, fn) return { text = text, callback = fn } end
    local view = self.view
    if view == "search" then
        return {
            btn(_("Search"), function() self:editQuery() end),
            btn(_("Random"), function() self:openRandom() end),
            btn(_("Get Wikipedia"), function() self:enterInstall(self.summary and self.summary.pack) end),
        }
    elseif view == "article" then
        return {
            btn(_("Back"), function() self:popHistory() end),
            btn(_("Contents"), function() self:openContents() end),
            btn("<", function() if self:turnPage(-1) then self:refreshBody() end end),
            btn(">", function() if self:turnPage(1) then self:refreshBody() end end),
        }
    elseif view == "contents" then
        local row_h, rows = self:contentsGeometry(self:safeBodySize())
        local count = self.article and (#self.article.headings + 1) or 0
        local r = { btn(_("Close"), function() self:go("article") end) }
        if count > rows then
            r[#r + 1] = btn(_("More"), function()
                local first = self.contents_first or 0
                self.contents_first = (first + rows < count) and (first + rows) or 0
                self:refreshBody()
            end)
        end
        return r
    elseif view == "notice" then
        return { btn(_("Back"), function() self:close() end) }
    elseif view == "chooser" then
        return nil
    elseif view == "install" then
        local inst = self.inst or {}
        if inst.stage == "copy" then
            return { btn(_("Stop"), function() if inst.job then inst.job:stop() end end) }
        elseif inst.stage == "failed" then
            local r = {}
            if inst.job then
                r[#r + 1] = btn(inst.job.status == "stopped" and _("Continue") or _("Try again"), function() self:installRun(inst.tier) end)
            end
            r[#r + 1] = btn(_("Back"), function() inst.stage = "langs"; self:installLoadLanguages() end)
            return r
        elseif inst.stage == "done" then
            return { btn(_("Open Wikipedia"), function() self:installOpenPack() end) }
        elseif inst.stage == "loading" then
            return { btn(_("Back"), function() self:installBack() end) }
        else
            return { btn(inst.stage == "detail" and _("Back") or _("Close"), function() self:close() end) }
        end
    end
    return nil
end

-- Body size, or a close guess before the first layout (the footer is built before the body exists).
function Wikipedia:safeBodySize()
    if self.body_dimen then return self.body_dimen.w, self.body_dimen.h end
    local Screen = require("device").screen
    return Screen:getWidth(), Screen:getHeight() - Draw.S(110) - Draw.S(60)
end

function Wikipedia:getMenuItems()
    local items = {}
    if self.pack then
        items[#items + 1] = { text = _("Search"), callback = function()
            if self.view ~= "search" then self.article, self.layout = nil, nil self:go("search") end
            self:editQuery()
        end }
    end
    if #(self.packs or {}) > 1 then
        items[#items + 1] = { text = _("Languages"), callback = function() self:closePack() self:go("chooser") end }
    end
    items[#items + 1] = { text = _("Get Wikipedia"), callback = function() self:enterInstall(self.summary and self.summary.pack) end }
    items[#items + 1] = { text = _("Text size: larger"), callback = function() self:changeTextSize(4) end }
    items[#items + 1] = { text = _("Text size: smaller"), callback = function() self:changeTextSize(-4) end }
    return items
end

function Wikipedia:changeTextSize(delta)
    self.text_px = math.max(28, math.min(60, self.text_px + delta))
    self._faces = nil
    self.layout = nil
    self:refreshBody()
end

return Wikipedia
