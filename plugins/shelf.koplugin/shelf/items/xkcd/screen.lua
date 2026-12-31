--[[--
xkcd screen. Port of CrossPlay's XkcdActivity and XkcdScreens.

Home (latest, browse, go to number, random, favourites, search, update, download the pack, a mosaic of what you
have read), a newest-first browse list, the reader with panning in reading order and the alt text on its own
screen, and a number pad. Comics come from three places:
  * the offline pack (index.dat, images.dat, text.dat in <home>/xkcd, downloaded here in resumable chunks);
  * pictures fetched from xkcd.com and cached in <home>/xkcd/img (for comics newer than the pack, and the
    "Sharper" button, which swaps a pack picture for the original);
  * metadata from https://xkcd.com/<n>/info.0.json cached in <home>/xkcd/meta.
Pack pictures are 1-bit dither made for the X4's 480 px panel: they are drawn at a whole-number scale (2x for
the usual 480 px ones) so the dither stays crisp, sideways ones are turned upright, and wider ones (up to
3504 px) are walked in columns, then rows, like the C++ does. Original pictures are gray and scale smoothly.

Read marks are kept in read.bin (the C++ file format), favourites in favorites.txt, both in <home>/xkcd.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Core = require("shelf/items/xkcd/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local NetworkMgr = require("ui/network/manager")
local Net = require("shelf/items/xkcd/net")
local RenderImage = require("ui/renderimage")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local rapidjson = require("rapidjson")
local _ = require("gettext")

local XKCD = GameScreen:extend{
    item_id = "xkcd",
    title = _("xkcd"),
    rules = _([[xkcd, a webcomic of romance, sarcasm, math, and language.

Read the latest comic, browse them newest first, go to a number, search the titles, or take a random one. Everything you open is marked as read, and the home screen shows what you have read as a mosaic.

In a comic: tap the lower half of the picture, swipe up, or press the page button to go on; tap the upper half or swipe down to go back. A comic that does not fit is walked in reading order (across, then down), and when it ends the next tap opens the next comic. Swipe left or right, or use Older and Newer, to change comics. Tap the title under the picture, or Alt text, for the joke hidden in the hover text.

Favourite keeps a comic in your list. Whole comic shows a big comic on one screen when the pack has a small version. Sharper downloads the original picture from xkcd.com, which is clearer than the pack's black and white version.

The offline pack is about 140 MB of black and white pictures for all comics up to the one it was built, kept in the xkcd folder. Get the comics downloads it in pieces and carries on where it stopped if the connection drops. Update fetches comics newer than the pack from xkcd.com, one at a time, and Stop keeps what has arrived.]]),
}

local CHUNK_BYTES = 4 * 1024 * 1024

-- Files ------------------------------------------------------------------------------------------------

local function homeDir()
    local dir = G_reader_settings and G_reader_settings:readSetting("home_dir")
    if not dir or dir == "" then dir = require("device").home_dir end
    return dir or "."
end

local function exists(path) return lfs.attributes(path, "mode") ~= nil end
local function fsize(path) return lfs.attributes(path, "size") end

local function ensureDir(path)
    local cur = ""
    for part in path:gmatch("[^/]+") do
        cur = cur .. "/" .. part
        if lfs.attributes(cur, "mode") ~= "directory" then lfs.mkdir(cur) end
    end
    return lfs.attributes(path, "mode") == "directory"
end

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local d = f:read("*a")
    f:close()
    return d
end

local function writeFile(path, data)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then return false end
    local ok = f:write(data)
    f:close()
    if not ok then os.remove(tmp) return false end
    if not os.rename(tmp, path) then os.remove(path); os.rename(tmp, path) end
    return exists(path)
end

-- Setup and state ----------------------------------------------------------------------------------------

function XKCD:dataDir() return self.data_dir or (homeDir() .. "/xkcd") end

function XKCD:setup()
    self.dir = self:dataDir()
    ensureDir(self.dir)
    ensureDir(self.dir .. "/meta")
    ensureDir(self.dir .. "/img")
    local saved = Store.load(self.item_id) or {}
    self.last_num = tonumber(saved.last)
    self.list_page = 0
    self.latest_seen = tonumber(saved.latest) or 0
    self.read = Core.parseReadBits(readFile(self.dir .. "/read.bin") or "")
    self.read_dirty = false
    self.favs = Core.parseFavorites(readFile(self.dir .. "/favorites.txt"))
    self.titles = {}
    self.metas = {}
    self.hits = {}
    self.view = "menu"
    self:openPack()
    self:buildCatalog()
    self:updateStatus()
end

function XKCD:save()
    self:saveRead()
    Store.save(self.item_id, { last = self.last_num, latest = self.latest_seen })
end

function XKCD:saveRead()
    if self.read_dirty then
        writeFile(self.dir .. "/read.bin", Core.serializeReadBits(self.read))
        self.read_dirty = false
    end
end

function XKCD:onCloseWidget()
    self:closePack()
    GameScreen.onCloseWidget(self)
end

-- The pack ------------------------------------------------------------------------------------------------

function XKCD:closePack()
    if self.pack and self.pack.images then self.pack.images:close() end
    self.pack = nil
end

--- Opens index.dat, text.dat and images.dat if they are all there and the index is a pack this build reads.
function XKCD:openPack()
    self:closePack()
    local index_data = readFile(self.dir .. "/index.dat")
    local text_data = readFile(self.dir .. "/text.dat")
    local images = Core.fileSource(self.dir .. "/images.dat")
    if not index_data or not text_data or not images then
        if images then images:close() end
        return false
    end
    local index = Core.stringSource(index_data)
    local arch = Core.openArchive(index)
    if not arch then
        images:close()
        logger.warn("xkcd: index.dat is not a pack this build can read")
        return false
    end
    self.pack = { arch = arch, index = index, text = Core.stringSource(text_data), images = images }
    return true
end

--- Whether the pack's pictures for this record are all inside images.dat (a partial download may not reach).
function XKCD:packHasImage(rec)
    if not self.pack then return false end
    local size = self.pack.images:size()
    local r = Core.renditionFor(rec, Core.ART)
    if r.offset + r.bytes > size then return false end
    if Core.hasOverview(rec) then
        local w = Core.renditionFor(rec, Core.WHOLE)
        if w.offset + w.bytes > size then return false end
    end
    return true
end

-- Catalog: every comic number this device can show, ascending ---------------------------------------------------

function XKCD:buildCatalog()
    local nums, pack_max = {}, 0
    local seen = {}
    if self.pack then
        local arch, index = self.pack.arch, self.pack.index
        for i = 1, arch.count do
            local rec = index:read(Core.HEADER_BYTES + (i - 1) * Core.RECORD_BYTES, 2)
            local n = Core.rd16(rec, 1)
            nums[#nums + 1] = n
            seen[n] = true
            pack_max = math.max(pack_max, n)
        end
    end
    -- Comics fetched from xkcd.com (newer than the pack, or not in it).
    for name in lfs.dir(self.dir .. "/meta") do
        local n = tonumber(name:match("^(%d+)%.json$"))
        if n and not seen[n] then
            nums[#nums + 1] = n
            seen[n] = true
        end
    end
    table.sort(nums)
    self.catalog = nums
    self.pack_max = pack_max
    self.latest_seen = math.max(self.latest_seen, nums[#nums] or 0)
end

function XKCD:catalogIndex(num)
    local lo, hi = 1, #self.catalog
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local v = self.catalog[mid]
        if v == num then return mid end
        if v < num then lo = mid + 1 else hi = mid - 1 end
    end
    return nil
end

function XKCD:metaPath(num) return string.format("%s/meta/%d.json", self.dir, num) end

function XKCD:loadMeta(num)
    if self.metas[num] ~= nil then return self.metas[num] or nil end
    local data = readFile(self:metaPath(num))
    local info
    if data then
        local ok, t = pcall(rapidjson.decode, data)
        if ok then info = Core.parseInfo(t) end
    end
    self.metas[num] = info or false
    return info
end

--- Everything known about comic `num`: { num, title, alt, date, rec (pack record) or nil, meta or nil }.
function XKCD:getComic(num)
    if self.pack then
        local _pos, rec = Core.find(self.pack.arch, self.pack.index, num)
        if rec then
            return { num = num, rec = rec, title = Core.readTitle(self.pack.text, rec, 80), alt = Core.readAlt(self.pack.text, rec, 600),
                date = Core.dateText(rec), meta = self:loadMeta(num) }
        end
    end
    local meta = self:loadMeta(num)
    if meta then
        return { num = num, title = meta.title, alt = meta.alt, date = Core.dateText(meta), meta = meta }
    end
    return nil
end

function XKCD:titleOf(num)
    local t = self.titles[num]
    if t then return t end
    local c = self:getComic(num)
    t = c and c.title or ""
    self.titles[num] = t
    return t
end

function XKCD:originalPath(num)
    for _i, ext in ipairs({ "png", "jpg", "gif" }) do
        local p = string.format("%s/img/%d.%s", self.dir, num, ext)
        if exists(p) then return p end
    end
    return nil
end

-- Read marks and favourites -----------------------------------------------------------------------------------------

function XKCD:markRead(num)
    if Core.markRead(self.read, num) then self.read_dirty = true end
end

function XKCD:isFavorite(num)
    for _i, n in ipairs(self.favs) do if n == num then return true end end
    return false
end

function XKCD:toggleFavorite()
    if not self.comic then return end
    local now
    self.favs, now = Core.toggleFavorite(self.favs, self.comic.num)
    writeFile(self.dir .. "/favorites.txt", Core.serializeFavorites(self.favs))
    self:rebuild()
    self:refresh()
    return now
end

-- Status -----------------------------------------------------------------------------------------------------------------

function XKCD:updateStatus(text)
    local status = text
    if not status then
        if self.view == "reader" and self.comic then
            status = string.format("#%d", self.comic.num)
            if self.comic.date ~= "" then status = status .. ", " .. self.comic.date end
            if self.pic and self.pic.kind then
                status = status .. (self.pic.kind == "pack" and (", " .. _("pack picture")) or (", " .. _("original")))
            end
        elseif self.view == "list" then
            status = self.list_title or _("Browse")
        elseif self.view == "number" then
            status = _("Go to number")
        elseif self.view == "alt" and self.comic then
            status = string.format(_("Alt text for #%d"), self.comic.num)
        elseif self.view == "menu" then
            status = self.pack and string.format(_("%d comics on this device"), #self.catalog) or _("No archive yet")
        else
            status = ""
        end
    end
    self.status = status
    if self.title_bar then self:setStatus(status) end
end

function XKCD:setView(view)
    self.view = view
    self:updateStatus()
    self:rebuild()
    self:refresh()
end

-- Layout --------------------------------------------------------------------------------------------------------------------

function XKCD:unit(w) return w / 1072 end

function XKCD:hit(x, y, w, h, id, value)
    self.hits[#self.hits + 1] = { x = x, y = y, w = w, h = h, id = id, value = value }
end

function XKCD:findHit(id, value)
    for _i, r in ipairs(self.hits) do
        if r.id == id and (value == nil or r.value == value) then return r end
    end
end

function XKCD:hitAt(lx, ly)
    for i = #self.hits, 1, -1 do
        local r = self.hits[i]
        if lx >= r.x and lx < r.x + r.w and ly >= r.y and ly < r.y + r.h then return r end
    end
end

function XKCD:button(bb, x, y, w, h, label, id, opts)
    opts = opts or {}
    local enabled = opts.enabled ~= false
    Draw.box(bb, x, y, w, h, { fill = opts.filled and Draw.BLACK or Draw.WHITE, border = 3, r = Draw.S(6),
        border_color = enabled and Draw.BLACK or Draw.GRAY })
    Draw.text(bb, label, x + w / 2, y + h / 2, { size = Draw.px2size(opts.px or 40), bold = true, align = "center",
        valign = "middle", maxw = w - 24, color = opts.filled and Draw.WHITE or (enabled and Draw.BLACK or Draw.GRAY) })
    if enabled then self:hit(x, y, w, h, id, opts.value) end
end

-- Painting ------------------------------------------------------------------------------------------------------------------

function XKCD:paintBody(bb, x, y, w, h)
    self.hits = {}
    local view = self.view
    if view == "reader" and self.comic then self:paintReader(bb, x, y, w, h)
    elseif view == "list" then self:paintList(bb, x, y, w, h)
    elseif view == "alt" and self.comic then self:paintAlt(bb, x, y, w, h)
    elseif view == "number" then self:paintNumber(bb, x, y, w, h)
    elseif view == "notice" and self.notice then self:paintNotice(bb, x, y, w, h)
    else self:paintMenu(bb, x, y, w, h) end
    for _i, r in ipairs(self.hits) do r.x = r.x - x; r.y = r.y - y end
end

-- Home ------------------------------------------------------------------------------------------------------------------------

function XKCD:paintMenu(bb, x, y, w, h)
    local u = self:unit(w)
    local margin = math.floor(36 * u)
    local cx = x + w / 2
    local ty = y + math.floor(30 * u)
    if self.pack or #self.catalog > 0 then
        local newest = self.catalog[#self.catalog]
        Draw.text(bb, "#" .. newest, cx, ty, { size = Draw.px2size(110 * u), bold = true, align = "center" })
        Draw.text(bb, self:titleOf(newest), cx, ty + math.floor(130 * u),
            { size = Draw.px2size(46 * u), align = "center", maxw = w - 2 * margin })
        Draw.text(bb, _("newest on this device"), cx, ty + math.floor(190 * u),
            { size = Draw.px2size(30 * u), align = "center", color = Draw.DARK })
    else
        Draw.text(bb, _("No archive"), cx, ty + math.floor(20 * u), { size = Draw.px2size(96 * u), bold = true, align = "center" })
        Draw.text(bb, _("One download away"), cx, ty + math.floor(150 * u), { size = Draw.px2size(46 * u), align = "center" })
    end
    local by = ty + math.floor(250 * u)
    local bw = math.floor((w - 2 * margin - 24 * u) / 2)
    local bh = math.floor(104 * u)
    local gap = math.floor(20 * u)
    local have = #self.catalog > 0
    local items = {
        { _("Read the latest"), "latest", { filled = true, enabled = true, span = true } },
        { self.last_num and string.format(_("Continue #%d"), self.last_num) or _("Continue"), "continue", { enabled = self.last_num ~= nil and self:getComic(self.last_num) ~= nil } },
        { _("Browse"), "browse", { enabled = have } },
        { _("Go to number"), "number", { enabled = true } },
        { _("Random"), "random", { enabled = have } },
        { string.format(_("Favourites (%d)"), #self.favs), "favorites", { enabled = #self.favs > 0 } },
        { _("Search titles"), "search", { enabled = have } },
        { self.pack and _("Update") or _("Get the comics"), "update", {} },
    }
    local col, row = 0, 0
    for _i, it in ipairs(items) do
        local opts = it[3]
        if opts.span then
            if col ~= 0 then col = 0; row = row + 1 end
            self:button(bb, x + margin, by + row * (bh + gap), w - 2 * margin, bh, it[1], it[2], opts)
            row = row + 1
        else
            self:button(bb, x + margin + col * (bw + math.floor(24 * u)), by + row * (bh + gap), bw, bh, it[1], it[2], opts)
            col = col + 1
            if col == 2 then col = 0; row = row + 1 end
        end
    end
    if col ~= 0 then row = row + 1 end
    local my = by + row * (bh + gap) + math.floor(10 * u)
    local read_line = string.format(_("%d read of %d"), self.read.count, #self.catalog)
    Draw.text(bb, read_line, cx, my, { size = Draw.px2size(32 * u), align = "center", color = Draw.DARK })
    self:paintMosaic(bb, x + margin, my + math.floor(50 * u), w - 2 * margin, y + h - (my + math.floor(50 * u)) - math.floor(16 * u), u)
    if not self.pack and exists(self.dir .. "/images.dat.part") then
        local have_bytes = fsize(self.dir .. "/images.dat.part") or 0
        Draw.text(bb, string.format(_("Download paused: %d MB so far. Get the comics carries on."), math.floor(have_bytes / 1048576)),
            cx, y + h - math.floor(60 * u), { size = Draw.px2size(30 * u), align = "center", maxw = w - 2 * margin })
    end
end

--- The comics as small boxes at their own aspect, newest first; filled when read.
function XKCD:paintMosaic(bb, x, y, w, h, u)
    if h < 40 * u or #self.catalog == 0 then return end
    local cell_h = math.floor(26 * u)
    local gap = math.floor(5 * u)
    local cx, cy = x, y
    local placed = 0
    for i = #self.catalog, 1, -1 do
        if placed >= 400 then break end
        local n = self.catalog[i]
        local cw = math.floor(34 * u)
        if self.pack then
            local _p, rec = Core.find(self.pack.arch, self.pack.index, n)
            if rec then
                local rw, rh = rec.width, rec.height
                if Core.sideways(rec) then rw, rh = rh, rw end
                cw = math.max(math.floor(8 * u), math.min(math.floor(60 * u), math.floor(cell_h * rw / math.max(1, rh))))
            end
        end
        if cx + cw > x + w then
            cx = x
            cy = cy + cell_h + gap
            if cy + cell_h > y + h then break end
        end
        if Core.isRead(self.read, n) then
            Draw.rect(bb, cx, cy, cw, cell_h, Draw.BLACK)
        else
            Draw.frame(bb, cx, cy, cw, cell_h, 2, Draw.BLACK)
        end
        cx = cx + cw + gap
        placed = placed + 1
    end
end

-- Browse list -------------------------------------------------------------------------------------------------------------------

function XKCD:listNums()
    if self.list_filter then return self.list_filter end
    local out = {}
    for i = #self.catalog, 1, -1 do out[#out + 1] = self.catalog[i] end
    return out
end

function XKCD:listLayout(w, h)
    local u = self:unit(w)
    local L = { u = u, margin = math.floor(32 * u) }
    L.head_h = math.floor(70 * u)
    L.label_h = math.floor(52 * u)
    L.rows = 12
    L.row_h = math.floor((h - L.head_h - L.label_h) / L.rows)
    return L
end

function XKCD:listPages()
    local L = self:listLayout(self:bodySize())
    return math.max(1, math.ceil(#self:listNums() / L.rows))
end

function XKCD:paintList(bb, x, y, w, h)
    local L = self:listLayout(w, h)
    local nums = self:listNums()
    local pages = self:listPages()
    if self.list_page >= pages then self.list_page = pages - 1 end
    if self.list_page < 0 then self.list_page = 0 end
    Draw.text(bb, (#nums == 1 and _("1 comic, tap it to read it") or string.format(_("%d comics, tap one to read it"), #nums)), x + L.margin, y + L.head_h / 2,
        { size = Draw.px2size(34 * L.u), valign = "middle", color = Draw.DARK, maxw = w - 2 * L.margin })
    Draw.rect(bb, x, y + L.head_h - 3, w, 3, Draw.BLACK)
    if #nums == 0 then
        Draw.text(bb, self.list_empty or _("Nothing here yet"), x + w / 2, y + h * 0.3,
            { size = Draw.px2size(46 * L.u), align = "center", maxw = w - 2 * L.margin })
        return
    end
    local first = self.list_page * L.rows
    for slot = 0, L.rows - 1 do
        local n = nums[first + slot + 1]
        if not n then break end
        local ry = y + L.head_h + slot * L.row_h
        Draw.rect(bb, x + L.margin, ry + L.row_h - 2, w - 2 * L.margin, 2, Draw.LIGHT)
        Draw.text(bb, "#" .. n, x + L.margin, ry + L.row_h / 2, { size = Draw.px2size(36 * L.u), bold = true, valign = "middle" })
        local marks = ""
        if self:isFavorite(n) then marks = _("Favourite") end
        local right_w = 0
        if Core.isRead(self.read, n) then
            local tw = Draw.text(bb, _("Read"), x + w - L.margin, ry + L.row_h / 2,
                { size = Draw.px2size(28 * L.u), align = "right", valign = "middle", color = Draw.DARK })
            right_w = tw + math.floor(20 * L.u)
        end
        if marks ~= "" then
            local tw = Draw.text(bb, "\u{2605}", x + w - L.margin - right_w, ry + L.row_h / 2,
                { face = "symbol", size = Draw.px2size(36 * L.u), align = "right", valign = "middle" })
            right_w = right_w + tw + math.floor(16 * L.u)
        end
        Draw.text(bb, self:titleOf(n), x + L.margin + math.floor(150 * L.u), ry + L.row_h / 2,
            { size = Draw.px2size(38 * L.u), valign = "middle", maxw = w - 2 * L.margin - math.floor(150 * L.u) - right_w })
        self:hit(x, ry, w, L.row_h, "open", n)
    end
    Draw.text(bb, string.format(_("Page %d of %d"), self.list_page + 1, pages), x + w / 2, y + h - L.label_h / 2,
        { size = Draw.px2size(30 * L.u), align = "center", valign = "middle", color = Draw.DARK })
end

function XKCD:openList(nums, title, empty_text)
    self.list_filter = nums
    self.list_title = title
    self.list_empty = empty_text
    self.list_page = 0
    self:setView("list")
end

function XKCD:turnList(delta)
    local pages = self:listPages()
    if pages <= 1 then return end
    self.list_page = (self.list_page + delta) % pages
    self:refreshBody()
end

-- The reader ----------------------------------------------------------------------------------------------------------------------

function XKCD:readerGeometry(w, h)
    local u = self:unit(w)
    local caption_h = math.floor(132 * u)
    return { u = u, caption_h = caption_h, vw = w, vh = h - caption_h }
end

function XKCD:pictureKind(comic)
    if self:originalPath(comic.num) then return "original" end
    if comic.rec and self:packHasImage(comic.rec) then return "pack" end
    return nil
end

-- Builds the scaled picture for the current comic and lens: self.pic.
function XKCD:buildPicture(vw, vh)
    local comic = self.comic
    local kind = self:pictureKind(comic)
    local pic = { key = table.concat({ comic.num, self.lens, vw, vh, kind or "none" }, ":"), kind = kind, vw = vw, vh = vh }
    if self.pic and self.pic.bb then self.pic.bb:free() end
    self.pic = pic
    if not kind then return pic end
    local gray, gw, gh, gstride, scale, crisp
    local scaled
    if kind == "pack" then
        local r = Core.renditionFor(comic.rec, self.lens)
        local data = self.pack.images:read(r.offset, r.bytes)
        if not data then
            pic.error = _("This picture is not in the downloaded part of the pack.")
            pic.kind = nil
            return pic
        end
        gray, gw, gh = Core.toGray(data, r.width, r.height, r.stride, r.sideways)
        gstride = gw
        scale, crisp = Core.chooseScale(gw, gh, vw, vh)
        local src = Blitbuffer.new(gw, gh, Blitbuffer.TYPE_BB8)
        for row = 0, gh - 1 do ffi.copy(ffi.cast("uint8_t*", src.data) + row * src.stride, gray + row * gw, gw) end
        local sw, sh = math.max(1, math.floor(gw * scale + 0.5)), math.max(1, math.floor(gh * scale + 0.5))
        if scale == 1 then
            scaled = src
        elseif crisp then
            scaled = src:scale(sw, sh)
            src:free()
        else
            scaled = RenderImage:scaleBlitBuffer(src, sw, sh, true)
        end
    else
        local path = self:originalPath(comic.num)
        local data = readFile(path)
        local bb = data and RenderImage:renderImageData(data, #data, false)
        if not bb then
            pic.error = _("The downloaded picture could not be read.")
            pic.kind = nil
            return pic
        end
        gw, gh = bb:getWidth(), bb:getHeight()
        scale, crisp = Core.chooseScale(gw, gh, vw, vh,
            { smooth = true, min_whole = Core.minWholeScale(require("device").screen:getDPI()) })
        local sw, sh = math.max(1, math.floor(gw * scale + 0.5)), math.max(1, math.floor(gh * scale + 0.5))
        -- keep an 8-bit copy for finding gaps when the picture will need more than one panel
        if sh > vh then
            local g8 = Blitbuffer.new(gw, gh, Blitbuffer.TYPE_BB8)
            g8:blitFrom(bb, 0, 0, 0, 0, gw, gh)
            gray, gstride = ffi.cast("uint8_t*", g8.data), g8.stride
            pic.g8 = g8
        end
        if sw == gw and sh == gh then scaled = bb else scaled = RenderImage:scaleBlitBuffer(bb, sw, sh, true) end
    end
    pic.bb = scaled
    pic.coloured = kind == "original" and Draw.pictureHasColour(scaled) -- the pack's pictures are black and white
    pic.w, pic.h = scaled:getWidth(), scaled:getHeight()
    pic.scale = scale
    pic.crisp = crisp
    pic.layout = Core.newLayout(pic.w, pic.h, vw, vh)
    if pic.layout.rows > 1 and gray then
        pic.gaps = Core.grayGapFlags(gray, gw, gh, gstride)
    end
    if pic.g8 then pic.g8:free(); pic.g8 = nil end
    pic.pos = self.start_at_end and Core.endPos(pic.layout) or Core.startPos()
    if self.map_from then
        -- Switching between the whole comic and the zoomed one keeps your place.
        pic.pos = Core.mapAcross(self.map_from.layout, pic.layout, self.map_from.pos)
        self.map_from = nil
    end
    self.start_at_end = nil
    return pic
end

function XKCD:isGapFn()
    local pic = self.pic
    if not pic or not pic.gaps then return nil end
    local gaps, scale = pic.gaps, pic.scale
    return function(y) return gaps[math.floor(y / scale) + 1] ~= false end
end

function XKCD:paintReader(bb, x, y, w, h)
    local G = self:readerGeometry(w, h)
    local comic = self.comic
    if not self.pic or self.pic.key ~= table.concat({ comic.num, self.lens, G.vw, G.vh, self:pictureKind(comic) or "none" }, ":") then
        local ok, err = pcall(self.buildPicture, self, G.vw, G.vh)
        if not ok then
            logger.err("xkcd: building the picture failed", err)
            self.pic = { error = _("The picture could not be drawn."), key = "failed" }
        end
    end
    local pic = self.pic
    if pic and pic.bb then
        local L, pos = pic.layout, pic.pos
        local sx = Core.columnX(L, pos.col)
        local sy = pos.scrollY
        local vw_used = math.min(L.vw, pic.w - sx)
        local vh_used = math.min(L.vh, pic.h - sy)
        local dx = pic.w < L.vw and math.floor((L.vw - pic.w) / 2) or 0
        local dy = pic.h < L.vh and math.floor((L.vh - pic.h) / 2) or 0
        bb:blitFrom(pic.bb, x + dx, y + dy, sx, sy, vw_used, vh_used)
        if pic.coloured then
            Draw.picturePainted(table.concat({ pic.key, sx, sy }, ":"), x + dx, y + dy, vw_used, vh_used)
        end
        -- A thin rule marks the picture's bottom edge when it is shorter than the screen.
        self:hit(x, y, w, math.floor(G.vh / 2), "pan_back")
        self:hit(x, y + math.floor(G.vh / 2), w, G.vh - math.floor(G.vh / 2), "pan_fwd")
    else
        local msg
        if pic and pic.error then
            msg = pic.error
        elseif not self:pictureKind(comic) then
            msg = _("This comic's picture is not on this device yet.")
        else
            msg = _("Loading\u{2026}")
        end
        Draw.para(bb, msg, x + math.floor(80 * G.u), y + math.floor(G.vh * 0.3), w - math.floor(160 * G.u),
            { size = Draw.px2size(42 * G.u), align = "center" })
        if not self:pictureKind(comic) then
            self:button(bb, x + w / 2 - math.floor(260 * G.u), y + math.floor(G.vh * 0.3) + math.floor(180 * G.u),
                math.floor(520 * G.u), math.floor(104 * G.u), _("Download it"), "fetch_picture", { filled = true })
        end
    end
    -- caption: number and title, date, favourite; tap for the alt text
    local cy = y + G.vh
    Draw.rect(bb, x, cy, w, 3, Draw.BLACK)
    local star_w = 0
    if self:isFavorite(comic.num) then
        star_w = Draw.text(bb, "\u{2605}", x + w - math.floor(30 * G.u), cy + math.floor(G.caption_h * 0.36),
            { face = "symbol", size = Draw.px2size(44 * G.u), align = "right", valign = "middle" }) + math.floor(16 * G.u)
    end
    Draw.text(bb, string.format("#%d  %s", comic.num, comic.title), x + math.floor(30 * G.u), cy + math.floor(G.caption_h * 0.36),
        { size = Draw.px2size(42 * G.u), bold = true, valign = "middle", maxw = w - math.floor(60 * G.u) - star_w })
    local sub = {}
    if comic.date ~= "" then sub[#sub + 1] = comic.date end
    sub[#sub + 1] = _("tap for the alt text")
    Draw.text(bb, table.concat(sub, ", "), x + math.floor(30 * G.u), cy + math.floor(G.caption_h * 0.77),
        { size = Draw.px2size(30 * G.u), valign = "middle", color = Draw.DARK })
    -- where you are in a picture that takes more than one screen
    if pic and pic.layout and pic.layout.cols * pic.layout.rows > 1 then
        local L, pos = pic.layout, pic.pos
        Draw.text(bb, string.format(_("Part %d of %d"), pos.row * L.cols + pos.col + 1, L.cols * L.rows),
            x + w - math.floor(30 * G.u), cy + math.floor(G.caption_h * 0.77),
            { size = Draw.px2size(32 * G.u), bold = true, align = "right", valign = "middle" })
    end
    self:hit(x, cy, w, G.caption_h, "alt")
end

-- Alt text ------------------------------------------------------------------------------------------------------------------------

function XKCD:paintAlt(bb, x, y, w, h)
    local u = self:unit(w)
    local margin = math.floor(60 * u)
    local comic = self.comic
    local ty = y + math.floor(60 * u)
    Draw.text(bb, "#" .. comic.num, x + w / 2, ty, { size = Draw.px2size(90 * u), bold = true, align = "center" })
    local th = Draw.para(bb, comic.title, x + margin, ty + math.floor(130 * u), w - 2 * margin,
        { size = Draw.px2size(50 * u), bold = true, align = "center" })
    Draw.rect(bb, x + margin, ty + math.floor(150 * u) + th, w - 2 * margin, 3, Draw.BLACK)
    local alt = comic.alt ~= "" and comic.alt or _("This comic has no alt text.")
    Draw.para(bb, alt, x + margin, ty + math.floor(190 * u) + th, w - 2 * margin,
        { size = Draw.px2size(48 * u), face = "serif", align = "left" })
    self:hit(x, y, w, h, "alt_back")
end

-- Number pad --------------------------------------------------------------------------------------------------------------------------

function XKCD:typedNum() return tonumber(self.typed or "") end

function XKCD:numberAvailable(n)
    if not n or n < 1 or n > 65535 then return false, "invalid" end
    if n == 404 then return false, "404" end
    if self:catalogIndex(n) then return true, "device" end
    if n <= self.latest_seen then return true, "online" end
    return false, "future"
end

function XKCD:paintNumber(bb, x, y, w, h)
    local u = self:unit(w)
    local margin = math.floor(60 * u)
    local n = self:typedNum()
    local shown = "#" .. (self.typed or "")
    Draw.text(bb, shown, x + w / 2, y + math.floor(120 * u), { size = Draw.px2size(120 * u), bold = true, align = "center", valign = "middle" })
    local ok, why = self:numberAvailable(n)
    local msg
    if not n then msg = string.format(_("Type a number from 1 to %d"), self.latest_seen)
    elseif why == "device" then msg = self:titleOf(n)
    elseif why == "online" then msg = _("Not on this device yet. It will be fetched (needs a connection).")
    elseif why == "404" then msg = _("404 is not a comic, and that is the joke.")
    elseif why == "future" then msg = string.format(_("The newest comic I know of is #%d. Use Update for newer ones."), self.latest_seen)
    else msg = _("Not a comic number.") end
    Draw.para(bb, msg, x + margin, y + math.floor(215 * u), w - 2 * margin, { size = Draw.px2size(38 * u), align = "center" })
    local keys = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "<", "0", "GO" }
    local top = y + math.floor(340 * u)
    local gap = math.floor(20 * u)
    local kw = math.floor((w - 2 * margin - 2 * gap) / 3)
    local kh = math.floor(math.min(150 * u, (h - 340 * u - 30 * u - 3 * gap) / 4))
    for i, k in ipairs(keys) do
        local col, row = (i - 1) % 3, math.floor((i - 1) / 3)
        local enabled = k ~= "GO" or ok
        local label = k == "<" and "\u{232B}" or k
        self:button(bb, x + margin + col * (kw + gap), top + row * (kh + gap), kw, kh, label, "key", {
            value = k, enabled = k ~= "<" and enabled or (self.typed or "") ~= "", filled = k == "GO" and ok, px = 56,
        })
    end
end

-- Notice ---------------------------------------------------------------------------------------------------------------------------------

function XKCD:showNotice(headline, message, actions)
    self.notice = { headline = headline, message = message, actions = actions or {} }
    self:setView("notice")
end

function XKCD:paintNotice(bb, x, y, w, h)
    local u = self:unit(w)
    local n = self.notice
    local cx = x + w / 2
    local top = y + math.floor(h * 0.14)
    Draw.text(bb, n.headline, cx, top, { size = Draw.px2size(64 * u), bold = true, align = "center", maxw = w - 80 })
    local ph = Draw.para(bb, n.message, x + math.floor(80 * u), top + math.floor(110 * u), w - math.floor(160 * u),
        { size = Draw.px2size(40 * u), align = "center" })
    local by = top + math.floor(110 * u) + ph + math.floor(60 * u)
    local bw, bh = math.floor(640 * u), math.floor(110 * u)
    for i, a in ipairs(n.actions) do
        self:button(bb, cx - bw / 2, by + (i - 1) * (bh + math.floor(30 * u)), bw, bh, a.text, "notice" .. i, { filled = i == 1 })
    end
end

-- Input ---------------------------------------------------------------------------------------------------------------------------------------

function XKCD:onBodyTap(lx, ly)
    local r = self:hitAt(lx, ly)
    if not r then return false end
    return self:activate(r.id, r.value)
end

function XKCD:activate(id, value)
    if id == "latest" then self:openLatest()
    elseif id == "continue" then self:openComic(self.last_num)
    elseif id == "browse" then self:openList(nil, _("Newest first"))
    elseif id == "number" then self.typed = ""; self:setView("number")
    elseif id == "random" then self:openRandom()
    elseif id == "favorites" then self:openFavorites()
    elseif id == "search" then self:askSearch()
    elseif id == "update" then self:startUpdateOrDownload()
    elseif id == "open" then self:openComic(value)
    elseif id == "pan_fwd" then self:pan(1)
    elseif id == "pan_back" then self:pan(-1)
    elseif id == "alt" then self:setView("alt")
    elseif id == "alt_back" then self:setView("reader")
    elseif id == "fetch_picture" then self:fetchPicture(self.comic)
    elseif id == "key" then self:typeKey(value)
    elseif id == "notice1" or id == "notice2" then
        local a = self.notice and self.notice.actions[id == "notice1" and 1 or 2]
        if a then a.callback() end
    end
    return false
end

function XKCD:typeKey(k)
    self.typed = self.typed or ""
    if k == "<" then
        self.typed = self.typed:sub(1, -2)
    elseif k == "GO" then
        local n = self:typedNum()
        if self:numberAvailable(n) then self:openComic(n) end
        return
    elseif #self.typed < 5 and not (self.typed == "" and k == "0") then
        self.typed = self.typed .. k
    end
    self:refreshBody()
end

function XKCD:onShelfClose()
    if self.dl then self.dl.cancel = true end
    if self.view == "alt" then
        self:setView("reader")
    elseif self.view ~= "menu" then
        self:goMenu()
    else
        self:close()
    end
    return true
end

function XKCD:goMenu()
    self.dl, self.upd = nil, nil
    self:setView("menu")
end

function XKCD:onKeyNext()
    if self.view == "reader" then self:stepComic(1) elseif self.view == "list" then self:turnList(1) end
    return false
end

function XKCD:onKeyPrev()
    if self.view == "reader" then self:stepComic(-1) elseif self.view == "list" then self:turnList(-1) end
    return false
end

function XKCD:onBodySwipe(direction)
    if self.view == "reader" then
        if direction == "west" then self:stepComic(1)
        elseif direction == "east" then self:stepComic(-1)
        elseif direction == "north" then self:pan(1)
        elseif direction == "south" then self:pan(-1) end
    elseif self.view == "list" then
        if direction == "north" or direction == "west" then self:turnList(1)
        elseif direction == "south" or direction == "east" then self:turnList(-1) end
    end
    return false
end

-- Footer ------------------------------------------------------------------------------------------------------------------------------------------

function XKCD:getButtons()
    if self.view == "reader" and self.comic then
        local c = self.comic
        local fav = self:isFavorite(c.num)
        local row1 = {
            { text = "\u{2039} " .. _("Older"), callback = function() self:stepComic(-1) end },
            { text = _("Alt text"), callback = function() self:setView("alt") end },
            { text = fav and _("Unfavourite") or _("Favourite"), callback = function() self:toggleFavorite() end },
            { text = _("Newer") .. " \u{203A}", callback = function() self:stepComic(1) end },
        }
        local row2 = {
            { text = _("Random"), callback = function() self:openRandom() end },
            { text = _("List"), callback = function() self:openListAt(c.num) end },
        }
        if c.rec and Core.hasOverview(c.rec) then
            row2[#row2 + 1] = { text = self.lens == Core.WHOLE and _("Zoomed in") or _("Whole comic"), callback = function() self:toggleLens() end }
        end
        if self:pictureKind(c) == "pack" then
            row2[#row2 + 1] = { text = _("Sharper"), callback = function() self:fetchPicture(c, true) end }
        end
        return { row1, row2 }
    elseif self.view == "list" then
        return {
            { text = "\u{2039} " .. _("Newer"), callback = function() self:turnList(-1) end },
            { text = _("Home"), callback = function() self:goMenu() end },
            { text = _("Older") .. " \u{203A}", callback = function() self:turnList(1) end },
        }
    elseif self.view == "alt" then
        return { { text = _("Back to the comic"), callback = function() self:setView("reader") end } }
    elseif self.view == "number" then
        return { { text = _("Cancel"), callback = function() self:goMenu() end } }
    end
    return nil
end

function XKCD:getMenuItems()
    local items = {}
    local n, bytes = 0, 0
    for name in lfs.dir(self.dir .. "/img") do
        if name:sub(1, 1) ~= "." then n = n + 1; bytes = bytes + (fsize(self.dir .. "/img/" .. name) or 0) end
    end
    table.insert(items, { text = _("Home"), callback = function() self:goMenu() end })
    table.insert(items, { text = string.format(_("Forget downloaded pictures (%d, %.1f MB)"), n, bytes / 1048576),
        callback = function()
            for name in lfs.dir(self.dir .. "/img") do
                if name:sub(1, 1) ~= "." then os.remove(self.dir .. "/img/" .. name) end
            end
            self.pic = nil
            self:message(_("Pictures forgotten. The pack and the comics' text are kept."), 3)
        end })
    return items
end

-- Opening comics -----------------------------------------------------------------------------------------------------------------------------------------

--- Shows comic `num` from whatever this device has; fetches what is missing.
function XKCD:openComic(num, opts)
    opts = opts or {}
    if not num then return end
    local comic = self:getComic(num)
    if not comic then
        return self:fetchComic(num)
    end
    if not self:pictureKind(comic) then
        -- text is known but the picture is not on the device (a partial pack, or text from the pack only)
        self.comic = comic
        self.pic = nil
        self.lens = Core.ART
        self.start_at_end = opts.at_end
        return self:fetchPicture(comic, false, true)
    end
    self:showComic(comic, opts)
end

function XKCD:showComic(comic, opts)
    opts = opts or {}
    self.comic = comic
    self.lens = Core.ART
    self.last_num = comic.num
    self.start_at_end = opts.at_end
    if self.pic and self.pic.bb then self.pic.bb:free() end
    self.pic = nil
    self:markRead(comic.num)
    self.view = "reader"
    self:updateStatus()
    self:rebuild()
    self:refresh()
end

--- The comic number one step older (-1) or newer (+1), skipping 404. Walks by number so the comics between the
-- pack and the latest can be fetched; offline it only walks over what is on the device.
function XKCD:neighbour(num, delta)
    local n = num + delta
    if n == 404 then n = n + delta end
    if n < 1 or n > self.latest_seen then return nil end
    if not self:catalogIndex(n) and not NetworkMgr:isOnline() then
        local i = self:catalogIndex(num)
        if not i then return nil end
        return self.catalog[i + delta]
    end
    return n
end

function XKCD:stepComic(delta)
    if not self.comic then return end
    local n = self:neighbour(self.comic.num, delta)
    if not n then
        self:message(delta > 0 and _("That is the newest comic I know of. Update to look for newer ones.") or _("That is the oldest comic."), 3)
        return
    end
    self:openComic(n, { at_end = delta < 0 })
end

function XKCD:openRandom()
    if #self.catalog == 0 then return end
    self:openComic(self.catalog[math.random(#self.catalog)])
end

function XKCD:openFavorites()
    local nums = {}
    for i = #self.favs, 1, -1 do nums[#nums + 1] = self.favs[i] end
    self:openList(nums, string.format(_("Favourites (%d)"), #nums), _("No favourites yet. Open a comic and tap Favourite."))
end

function XKCD:openListAt(num)
    self:openList(nil, _("Newest first"))
    local nums = self:listNums()
    for i, n in ipairs(nums) do
        if n == num then self.list_page = math.floor((i - 1) / self:listLayout(self:bodySize()).rows) break end
    end
    self:refreshBody()
end

function XKCD:openLatest()
    local function show_local()
        local newest = self.catalog[#self.catalog]
        if newest then self:openComic(newest) else self:startUpdateOrDownload() end
    end
    if not NetworkMgr:isOnline() then return show_local() end
    self:think(function()
        local body = Net.get(Core.LATEST_URL)
        local info
        if body then
            local ok, t = pcall(rapidjson.decode, body)
            if ok then info = Core.parseInfo(t) end
        end
        if not info then return show_local() end
        self.latest_seen = math.max(self.latest_seen, info.num)
        if not self:getComic(info.num) then self:storeMeta(info, body) end
        self:openComic(info.num)
    end, _("Asking xkcd.com\u{2026}"))
end

function XKCD:askSearch()
    self:input(_("Search titles"), "", function(text)
        text = text:gsub("^%s+", ""):gsub("%s+$", "")
        if text == "" then return end
        self:search(text)
    end, _("Part of a title"))
end

function XKCD:search(needle)
    local nums = {}
    for i = #self.catalog, 1, -1 do
        local n = self.catalog[i]
        if Core.titleMatches(self:titleOf(n), needle) then nums[#nums + 1] = n end
    end
    self:openList(nums, string.format(_("Titles with \"%s\": %d"), needle, #nums), string.format(_("No title has \"%s\" in it."), needle))
end

function XKCD:toggleLens()
    local comic = self.comic
    if not (comic and comic.rec and Core.hasOverview(comic.rec) and self.pic and self.pic.layout) then return end
    self.map_from = { layout = self.pic.layout, pos = self.pic.pos }
    self.lens = self.lens == Core.WHOLE and Core.ART or Core.WHOLE
    if self.pic.bb then self.pic.bb:free() end
    self.pic = nil
    self:rebuild()
    self:refresh()
end

function XKCD:pan(dir)
    local pic = self.pic
    if not (pic and pic.layout) then
        return self:stepComic(dir)
    end
    local L = pic.layout
    if dir > 0 then
        if Core.canStepForward(L, pic.pos) then
            pic.pos = Core.stepForward(L, pic.pos, self:isGapFn())
            self:refreshBody()
        else
            self:stepComic(1)
        end
    else
        if Core.canStepBack(L, pic.pos) then
            pic.pos = Core.stepBack(L, pic.pos, self:isGapFn())
            self:refreshBody()
        else
            self:stepComic(-1)
        end
    end
end

-- Network: metadata and pictures ---------------------------------------------------------------------------------------------------------------------------------

function XKCD:storeMeta(info, raw)
    writeFile(self:metaPath(info.num), raw)
    self.metas[info.num] = info
end

--- Downloads the original picture for `comic` (needs its metadata) into img/, then shows it.
-- `quiet` skips the "Loading" status when called from openComic.
function XKCD:fetchPicture(comic, sharper, show_after)
    local meta = comic.meta or self:loadMeta(comic.num)
    self:online(sharper and _("Fetching the sharper picture\u{2026}") or _("Fetching the picture\u{2026}"), function()
        if not meta then
            local body, err = Net.get(Core.infoUrl(comic.num))
            local info
            if body then
                local ok, t = pcall(rapidjson.decode, body)
                if ok then info = Core.parseInfo(t) end
            end
            if not info then return self:fetchFailed(comic.num, err or _("xkcd.com sent something unreadable")) end
            self:storeMeta(info, body)
            meta = info
            comic.meta = info
        end
        local ok, err = self:downloadPicture(meta)
        if not ok then return self:fetchFailed(comic.num, err) end
        local fresh = self:getComic(comic.num) or comic
        self:buildCatalog()
        self:showComic(fresh, { at_end = self.start_at_end })
    end)
end

function XKCD:downloadPicture(meta)
    local ext = (meta.img:match("%.(%w+)$") or "png"):lower()
    if ext == "jpeg" then ext = "jpg" end
    if ext ~= "png" and ext ~= "jpg" and ext ~= "gif" then ext = "png" end
    local data, err = Net.get(meta.img, { max_bytes = 12 * 1024 * 1024, total_timeout = 90 })
    if not data then return false, err end
    local path = string.format("%s/img/%d.%s", self.dir, meta.num, ext)
    if not writeFile(path, data) then return false, _("the storage is full or cannot be written") end
    return true
end

function XKCD:fetchFailed(num, err)
    self:showNotice(_("No answer"), string.format(_("Could not get comic #%d: %s."), num, tostring(err or "unknown problem")), {
        { text = _("Back to the home screen"), callback = function() self:goMenu() end },
    })
end

--- Fetches a comic that is neither in the pack nor cached: its text, then its picture.
function XKCD:fetchComic(num)
    self:fetchPicture({ num = num, alt = "", title = "" })
end

function XKCD:online(label, fn)
    require("shelf/lib/netmeter").runOnline(function() self:think(fn, label) end, label or "xkcd")
end

-- Update --------------------------------------------------------------------------------------------------------------------------------------------------------------

function XKCD:startUpdateOrDownload()
    if not self.pack then
        return self:showNotice(_("The archive"), _("The whole xkcd archive is about 3300 comics, a download of about 140 MB onto this device. It takes a few minutes on Wi-Fi, once. If the connection drops, it carries on where it stopped."), {
            { text = _("Download"), callback = function() self:startDownload() end },
            { text = _("Not now"), callback = function() self:goMenu() end },
        })
    end
    self:online(_("Asking xkcd.com what is new\u{2026}"), function() self:runUpdate() end)
end

function XKCD:runUpdate()
    local body, err = Net.get(Core.LATEST_URL)
    local info
    if body then
        local ok, t = pcall(rapidjson.decode, body)
        if ok then info = Core.parseInfo(t) end
    end
    if not info then
        return self:showNotice(_("No answer"), _("xkcd.com did not answer. What is on this device is unchanged.") .. (err and ("\n\n(" .. err .. ")") or ""), {
            { text = _("Home"), callback = function() self:goMenu() end },
        })
    end
    self.latest_seen = math.max(self.latest_seen, info.num)
    -- Everything after the pack that is not already here (picture and text both).
    local have = self.pack_max
    local missing = {}
    for _i, n in ipairs(Core.missingNumbers(have, info.num)) do
        if not (self:loadMeta(n) and self:originalPath(n)) then missing[#missing + 1] = n end
    end
    if #missing == 0 then
        self.updated_none = true
        local newest = self.catalog[#self.catalog]
        return self:showNotice(_("Up to date"), _("Nothing new since the last one on this device."), {
            { text = _("Read the latest"), callback = function() self:openComic(newest) end },
            { text = _("Home"), callback = function() self:goMenu() end },
        })
    end
    if self.update_cap then
        local trimmed = {}
        for i = 1, math.min(#missing, self.update_cap) do trimmed[i] = missing[i] end
        missing = trimmed
    end
    self.upd = { list = missing, i = 0, got = 0, total = #missing, cancel = false, latest_body = body, latest_info = info }
    self:showNotice(_("Updating"), "", { { text = _("Stop"), callback = function() if self.upd then self.upd.cancel = true end end } })
    self:later(0.05, function() self:updateStep() end)
end

function XKCD:updateStep()
    local u = self.upd
    if not u then return end
    local function finish(cancelled, why)
        self.upd = nil
        self:buildCatalog()
        local newest = self.catalog[#self.catalog]
        local msg
        if cancelled then
            msg = string.format(_("Stopped. %d of %d kept; the rest are still there next time."), u.got, u.total)
        elseif u.got == 0 then
            msg = why or _("Nothing was added.")
        else
            msg = string.format(_("Added %d. The newest on this device is now #%d."), u.got, newest)
        end
        self:showNotice(cancelled and _("Stopped") or (u.got == 0 and _("Nothing new") or _("Updated")), msg, {
            { text = _("Read the latest"), callback = function() if newest then self:openComic(newest) end end },
            { text = _("Home"), callback = function() self:goMenu() end },
        })
    end
    if u.cancel then return finish(true) end
    u.i = u.i + 1
    local n = u.list[u.i]
    if not n then return finish(false) end
    self.notice.message = string.format(_("Comic %d of %d: #%d. Stop keeps what has arrived."), u.i, u.total, n)
    self:refreshBody()
    UIManager:forceRePaint()
    local body, err = Net.get(Core.infoUrl(n))
    local info
    if body then
        local ok, t = pcall(rapidjson.decode, body)
        if ok then info = Core.parseInfo(t) end
    end
    if not info then
        return finish(false, string.format(_("Could not get #%d: %s."), n, tostring(err or "unreadable")))
    end
    local ok, perr = self:downloadPicture(info)
    if not ok then return finish(false, string.format(_("Could not download the picture for #%d: %s."), n, tostring(perr))) end
    self:storeMeta(info, body)
    u.got = u.got + 1
    self:later(0.05, function() self:updateStep() end)
end

-- Downloading the pack, in resumable chunks ---------------------------------------------------------------------------------------------------------------------------------

function XKCD:startDownload()
    self:online(_("Starting the download\u{2026}"), function()
        self.dl = { i = 1, cancel = false, totals = {}, chunk = self.pack_chunk or CHUNK_BYTES, started = os.time() }
        self:showNotice(_("Downloading"), _("Starting\u{2026}"), {
            { text = _("Stop"), callback = function() if self.dl then self.dl.cancel = true end end },
        })
        self:later(0.05, function() self:downloadStep() end)
    end)
end

function XKCD:downloadStopped(headline, message)
    self.dl = nil
    self:showNotice(headline, message, {
        { text = _("Carry on"), callback = function() self:startDownload() end },
        { text = _("Home"), callback = function() self:goMenu() end },
    })
end

function XKCD:downloadStep()
    local dl = self.dl
    if not dl then return end
    if dl.cancel then
        return self:downloadStopped(_("Stopped"), _("Download stopped. What arrived is kept, and the next download carries on from there."))
    end
    local file = Core.PACK_FILES[dl.i]
    if not file then return self:finishDownload() end
    local part = self.dir .. "/" .. file .. ".part"
    local have = fsize(part) or 0
    local from, to = Core.nextChunk(have, dl.totals[file], dl.chunk)
    if not from then
        dl.i = dl.i + 1
        return self:later(0.02, function() self:downloadStep() end)
    end
    local ok, info = Net.range(Core.PACK_BASE .. file, part, from, to)
    if not ok then
        return self:downloadStopped(_("No answer"), string.format(_("The download did not answer: %s. What arrived is kept; try again later."), tostring(info)))
    end
    dl.totals[file] = info.total
    local now = fsize(part) or (have + info.got)
    dl.fetched = (dl.fetched or 0) + (info.got or 0)
    self.notice.message = string.format(_("Fetching %s: %d of %d MB%s. Stop keeps what has arrived."),
        file == "index.dat" and _("the index") or file == "text.dat" and _("the text") or _("the comics"),
        math.floor(now / 1048576), math.ceil((info.total or now) / 1048576),
        require("shelf/lib/netmeter").speed(dl, dl.fetched))
    self:refreshBody()
    if info.complete then dl.i = dl.i + 1 end
    self:later(0.05, function() self:downloadStep() end)
end

function XKCD:finishDownload()
    -- Renamed only when all three are complete, so a torn download leaves what was there exactly as it was.
    for _i, file in ipairs(Core.PACK_FILES) do
        local part, final = self.dir .. "/" .. file .. ".part", self.dir .. "/" .. file
        os.remove(final)
        if not os.rename(part, final) then
            return self:downloadStopped(_("Storage trouble"), _("Downloaded, but the final rename failed. Try again."))
        end
    end
    self.dl = nil
    self.titles, self.metas = {}, {}
    if not self:openPack() then
        return self:showNotice(_("Bad pack"), _("Downloaded, but the pack did not open. Try again later."), {
            { text = _("Home"), callback = function() self:goMenu() end },
        })
    end
    self:buildCatalog()
    self:showNotice(_("All of it"), string.format(_("%d comics, through #%d. Update fetches anything newer."), self.pack.arch.count, self.pack.arch.maxNum), {
        { text = _("Read the latest"), callback = function() self:openComic(self.catalog[#self.catalog]) end },
        { text = _("Home"), callback = function() self:goMenu() end },
    })
end

return XKCD
