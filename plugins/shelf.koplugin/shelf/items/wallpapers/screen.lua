--[[--
Wallpapers screen. Port of CrossPlay's WallpapersActivity: browse a library of pictures, pick one (or
several that take turns) as the sleep screen, preview and delete, and fetch the 21 built-in wallpapers.

What differs from the X4 (which copies BMP files to /sleep.bmp and /.sleep): here the pictures are PNG
files sized for the 1072x1448 screen, the choice is written into KOReader's sleep screen settings
(see sleep.lua), and "Add a picture" copies a picture already on the device (or you drop files in the
folder) instead of serving a web page to a phone. The phone "Live" feed needs a cloud service and is left out.

Tap a picture to use it. Hold one for Preview and Delete. "Pick several" makes taps add and remove
pictures from a set that takes turns. Page buttons and swipes turn the page.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Convert = require("shelf/items/wallpapers/convert")
local Core = require("shelf/items/wallpapers/core")
local DataStorage = require("datastorage")
local Device = require("device")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Sleep = require("shelf/items/wallpapers/sleep")
local Ship = require("shelf/items/wallpapers/ship")
local Store = require("shelf/lib/store")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local Screen = Device.screen

-- ---------------------------------------------------------------------------
-- Preview: the picture as the sleep screen draws it, nothing else on the screen.
-- ---------------------------------------------------------------------------

local Preview = InputContainer:extend{
    name = "shelf_wallpaper_preview",
    covers_fullscreen = true,
    file = nil,
    files = nil,
    idx = 1,
    show_overlay = false,
}

function Preview:build()
    local FrameContainer = require("ui/widget/container/framecontainer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local OverlapGroup = require("ui/widget/overlapgroup")
    local TextWidget = require("ui/widget/textwidget")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local Font = require("ui/font")
    local ImageWidget = require("ui/widget/imagewidget")
    local W, H = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = W, h = H }
    local cur_file = (self.files and self.files[self.idx]) or self.file
    -- The same settings the sleep screen reads.
    local bg = G_reader_settings:readSetting("screensaver_img_background")
    local background = bg == "black" and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
    local image = ImageWidget:new{
        file = cur_file,
        file_do_cache = false,
        width = W,
        height = H,
        scale_factor = G_reader_settings:isFalse("screensaver_stretch_images") and 0 or nil,
        crop_to_fit = G_reader_settings:isTrue("screensaver_images_crop_to_fit"),
        stretch_limit_percentage = G_reader_settings:readSetting("screensaver_stretch_limit_percentage"),
        alpha = true,
    }
    local content = CenterContainer:new{ dimen = self.dimen, image }
    if self.show_overlay then
        local clock = FrameContainer:new{
            background = Blitbuffer.COLOR_WHITE,
            bordersize = 2,
            padding = Draw.S(12),
            margin = Draw.S(24),
            VerticalGroup:new{
                align = "center",
                TextWidget:new{ face = Font:getFace("cfont", 32), text = os.date("%H:%M") },
                TextWidget:new{ face = Font:getFace("smallinfofont", 16), text = _("Sleeping · Hold to hide overlay") },
            },
        }
        content = OverlapGroup:new{
            dimen = self.dimen,
            content,
            CenterContainer:new{ dimen = self.dimen, clock },
        }
    end
    self[1] = FrameContainer:new{
        background = background,
        bordersize = 0,
        padding = 0,
        margin = 0,
        width = W,
        height = H,
        content,
    }
end

function Preview:init()
    self:build()
    -- The ranges ask for the size when a touch comes: build() makes a new one when the screen is turned.
    local function whole() return self.dimen end
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = whole } },
        Hold = { GestureRange:new{ ges = "hold", range = whole } },
    }
    if Device:hasKeys() then
        local group = Device.input.group
        self.key_events = { Close = { { group.Back } }, Next = { { group.PgFwd } }, Prev = { { group.PgBack } } }
    end
end

--- The screen was turned (a held page button, Button shortcuts' Core.rotate): the picture as the sleep screen
-- draws it that way round.
function Preview:onScreenResize()
    self:build()
    UIManager:setDirty(self, "full")
end
Preview.onSetRotationMode = Preview.onScreenResize

function Preview:onTap()
    UIManager:close(self, "full")
    return true
end
function Preview:onHold()
    self.show_overlay = not self.show_overlay
    self:build()
    UIManager:setDirty(self, "ui")
    return true
end
Preview.onClose = Preview.onTap
function Preview:step(delta)
    if not self.files or #self.files <= 1 then return self:onTap() end
    self.idx = ((self.idx - 1 + delta) % #self.files) + 1
    self:build()
    UIManager:setDirty(self, "full")
    return true
end
function Preview:onNext() return self:step(1) end
function Preview:onPrev() return self:step(-1) end

-- ---------------------------------------------------------------------------

local Wallpapers = GameScreen:extend{
    item_id = "wallpapers",
    title = _("Wallpapers"),
    -- Tests point this at a throwaway folder instead of the real storage root.
    TEST_ROOT = nil,
    Preview = Preview,
}

local HOW_IT_WORKS = _([[Wallpapers puts a picture on your sleep screen.

Tap a picture to use it. A black corner tick marks the pictures in use.

Hold a picture for Preview (it fills the screen exactly as the sleep screen will draw it) and Delete.

Pick several, then tap pictures to add or remove them. The ones you choose take turns, one each time the device sleeps, in name order.

Your own pictures: put PNG, JPG, BMP or GIF files in the wallpapers folder, or tap the + tile to copy one from elsewhere on the device. Your own pictures come first, the built-in ones after.

The built-in set is 21 pictures. They download once (about 1 MB over Wi-Fi) and are kept, so a deleted one comes back with Get missing, without Wi-Fi.

Seventeen pictures come with CrossPlay (Pokémon 1 to 14, Peeking Cat, Humpback Whale, Starry Night). They are copied into the folder the first time the app opens, and all of them are see-through: the page shows around and through them, in either orientation. REFRESH, at the bottom left of the grid, looks at the folder again.

Choosing a picture sets the sleep screen to "random image from a folder" and turns the sleep message off. Stop using wallpapers (in the menu) puts your old settings back.

The chosen pictures are copies in the folder .sleep inside wallpapers, so deleting a picture from the library leaves it on the sleep screen until you pick another.

Picture size: Fill the screen (the default) covers the whole screen with no margin; the top and bottom of the built-in art lose a strip, except that a picture whose subject would be cut (Dragonflies, Adam and Eve) keeps it and may leave a thin margin. Sharp doubles each pixel of the built-in art exactly (the top and bottom lose a thin strip, the sides get a white margin). Smooth shows the whole picture a little smaller, filtered.

Your own pictures are cropped to fill the screen too, and see-through pictures (like the Pokémon ones) are drawn over the page as large as they go without cutting off the picture itself, in either orientation.

Held in landscape, the sleep screen uses the landscape copy of a supplied picture (a character at the foot of the wide screen; Pikachu across its width; the cat peeking in from the left). Charizard vs Blastoise, Humpback Whale and Starry Night are made for the portrait page only: in landscape they are skipped and the page stays as it is.]])

local function storageRoot()
    return Device.home_dir or G_reader_settings:readSetting("home_dir") or DataStorage:getDataDir()
end

local function toBB(img)
    local bb = Blitbuffer.new(img.w, img.h, Blitbuffer.TYPE_BB8)
    ffi.copy(bb.data, img.buf, img.w * img.h)
    return bb
end

local function fileSize(path) return lfs.attributes(path, "size") or 0 end

local function readSlice(path, offset, length)
    local f = io.open(path, "rb")
    if not f then return nil end
    f:seek("set", offset)
    local data = f:read(length)
    f:close()
    return data
end

local function screenAspect()
    local W, H = Screen:getWidth(), Screen:getHeight()
    if W > H then W, H = H, W end
    return W / H, W, H
end

-- ---------------------------------------------------------------------------
-- Setup and state
-- ---------------------------------------------------------------------------

function Wallpapers:setup()
    local saved = Store.load(self.item_id) or {}
    -- "fill" is the default from CrossPlay 0.4.2 (Asir, Dec 14: "Wallpapers should fit the screen properly").
    -- A store from before (no fit_rev) was on the old default, "sharp", unless "smooth" was picked: it moves
    -- to "fill", and the built-ins it made at the old size are made again once (see remakeIfStale).
    if saved.fit_rev then
        self.size_mode = (saved.size_mode == "sharp" or saved.size_mode == "smooth") and saved.size_mode or "fill"
        self.made_mode = saved.made_mode or self.size_mode
    else
        self.size_mode = saved.size_mode == "smooth" and "smooth" or "fill"
        self.made_mode = saved.size_mode == "smooth" and "smooth" or "sharp"
    end
    self.prev = saved.prev
    self.root = Wallpapers.TEST_ROOT or storageRoot()
    self.paths = Sleep.paths(self.root)
    self.env = { root = self.root, settings = G_reader_settings, lfs = lfs }
    self.page = 1
    self.choosing = false
    self.thumbs = {}
    self.colour = Ship.colour(self.env) -- thumbnails in colour, and the colour files of the supplied set
    self.selected_session = false
    self.sheet = nil
    self.notice = nil
    self.fetch = nil
    self.view = "grid"
    Sleep.mkdirs(self.env, self.paths.library)
    Sleep.sweepPartFiles(self.env, self.paths)
    if self.colour then self:dropGrayThumbs() end
    self.shipped = Ship.install(self.env, self.paths)
    self:computeWarning()
    self:scan()
    -- Ship.install also refreshes the chosen files, even on landscape-only updates.
    self.view = #self.names == 0 and "offer" or "grid"
    self:refreshStatus()
    -- The sleep screen was already ours: bring its settings up to date (crop to fill, Core.choiceFor).
    local ours = self.settings.screensaver_type == "random_image" and self.settings.screensaver_dir == self.paths.sleep
    if ours and self.prev and not self.settings.screensaver_images_crop_to_fit then
        self.choice, self.prev = Sleep.applySettings(self.env, self.paths, #self.chosen, self.prev)
        self:scan()
        self:save()
    end
    self:later(0.3, function() self:remakeIfStale() end)
end

--- Built-ins made at another size than the one set (an update changed the default, or "Later" was picked):
-- made again once, with the usual progress, and the chosen copies refreshed when done.
function Wallpapers:remakeIfStale()
    if self._closed or self.fetch or self.made_mode == self.size_mode then return end
    if self.missing >= Core.BUILTIN_COUNT or not self.pack_on_card then return end
    logger.info(string.format("wallpapers: built-ins were made %s, set to %s: making them again",
        tostring(self.made_mode), tostring(self.size_mode)))
    self:startFetch{ force = true }
end

function Wallpapers:save()
    Store.save(self.item_id, { size_mode = self.size_mode, made_mode = self.made_mode, fit_rev = 1, prev = self.prev })
end

function Wallpapers:computeWarning()
    local free = Sleep.freeBytes(self.env)
    local room = Core.roomFor(free, Core.CARD_FLOOR_BYTES)
    self.warning = nil
    if room == "full" then self.warning = _("Storage is low on space. Saves may fail.") end
end

--- Reads the library and the sleep folder from storage.
function Wallpapers:scan()
    self.names = Sleep.listLibrary(self.env, self.paths)
    self.chosen = Sleep.listChosen(self.env, self.paths)
    local have = {}
    local count = 0
    for _i, n in ipairs(self.names) do
        local stem = n:gsub("%.[^.]*$", "")
        if Core.isBuiltInFile(n) and not have[stem] then have[stem] = true; count = count + 1 end
    end
    self.missing = Core.BUILTIN_COUNT - count
    self.settings = Sleep.readSettings(self.env)
    self.reach = Core.reachOf(self.settings, self.paths.sleep)
    self.ordered = self.settings.screensaver_cycle_images_alphabetically == true
    self.pack_on_card = Core.packCount(fileSize(self.paths.pack_file)) ~= nil
    self.page = Core.clampPage(self.page, self:pageCount())
end

function Wallpapers:specialCount()
    return self.missing > 0 and 2 or 1
end

function Wallpapers:pageCount()
    return Core.pageCountFor(self:specialCount(), #self.names, 6)
end

function Wallpapers:isChosen(name) return Core.contains(self.chosen, name) end

function Wallpapers:activeIndex()
    if #self.chosen ~= 1 then return -1 end
    for i, n in ipairs(self.names) do
        if Core.sameFileName(n, self.chosen[1]) then return i end
    end
    return -1
end

--- A one-off line under the title (good news that must not need a tap to dismiss).
function Wallpapers:setFlash(text)
    self.flash = text
    self:refreshStatus()
    self:refresh()
end

function Wallpapers:hintText()
    if self.flash then return self.flash end
    local line = Core.hintLine{
        choosing = self.choosing, chosenCount = #self.chosen, reach = self.reach, ordered = self.ordered,
        selectedThisSession = self.selected_session, choice = self.choice, warning = self.warning,
    }
    if Screen:getWidth() > Screen:getHeight() then
        local note = _("Portrait orientation recommended for sleep-screen previews.")
        line = line and (line .. " · " .. note) or note
    end
    return line
end

--- Sets the line under the title for the current view (the caller repaints).
function Wallpapers:refreshStatus()
    local text = ""
    if self.view == "grid" then text = self:hintText()
    elseif self.view == "offer" then text = self.warning or ""
    elseif self.view == "fetching" then text = _("Getting the wallpapers")
    elseif self.view == "add" then text = _("Your own pictures") end
    self.status = text
    if self.title_bar then self.title_bar:setSubTitle(text, true) end
end

function Wallpapers:setView(view)
    self.view = view
    self:refreshStatus()
    self:rebuild()
    self:refresh()
end

-- ---------------------------------------------------------------------------
-- Footer buttons
-- ---------------------------------------------------------------------------

function Wallpapers:getButtons()
    if self.view == "grid" then
        return {
            { text = "\u{2039} " .. _("Previous"), callback = function() self:turnPage(-1) end },
            { text = self.choosing and _("Done") or _("Pick several"), callback = function() self:toggleChoosing() end },
            { text = _("Next") .. " \u{203A}", callback = function() self:turnPage(1) end },
        }
    elseif self.view == "fetching" then
        return { { text = _("Stop"), callback = function() self:cancelFetch() end } }
    end
    return nil
end

--- Re-reads the library and copies in any shipped picture that is missing. What the REFRESH control runs.
function Wallpapers:rescanAll()
    local added = Ship.install(self.env, self.paths)
    self:scan()
    self:rebuild()
    if added > 0 then
        self.flash = string.format(_("%d pictures added or updated."), added)
    else
        self.flash = _("List refreshed.")
    end
    self:refreshStatus()
    self:refresh()
end

function Wallpapers:toggleChoosing()
    self.flash = nil
    self.choosing = not self.choosing
    self:refreshStatus()
    self:rebuild()
    self:refresh()
end

function Wallpapers:turnPage(delta)
    local page = Core.clampPage(self.page + delta, self:pageCount())
    if page ~= self.page then
        self.page = page
        self:refreshBody()
    end
end

-- ---------------------------------------------------------------------------
-- Geometry (body-local coordinates)
-- ---------------------------------------------------------------------------

local COLS, ROWS = 3, 2

function Wallpapers:gridLayout(w, h)
    local margin, gap = Draw.S(10), Draw.S(8)
    local dots_h = Draw.S(22)
    -- REFRESH is a button, not a word: a 22-px text strip is thinner than a finger and reads as a label
    -- (Asir, Dec 15: "sync button isn't really a button"). The strip is tall enough for a framed button now,
    -- and the dots centre in what is left of it.
    local refresh_h = Draw.S(54)
    local bottom_h = math.max(dots_h, refresh_h)
    local caption_h = Draw.S(22)
    local cell_w = math.floor((w - 2 * margin - (COLS - 1) * gap) / COLS)
    local avail_row = math.floor((h - 2 * margin - bottom_h - (ROWS - 1) * gap) / ROWS)
    local aspect = screenAspect()
    -- the thumbnail shows the picture as the screen shows it: the screen's shape
    local thumb_w = math.min(cell_w, math.floor((avail_row - caption_h - Draw.S(4)) * aspect))
    local thumb_h = math.floor(thumb_w / aspect)
    local row_h = thumb_h + caption_h + Draw.S(4)
    local block = ROWS * row_h + (ROWS - 1) * gap
    local top = margin + math.max(0, math.floor((h - 2 * margin - bottom_h - block) / 2))
    -- The refresh control lives on the dots row, at the left edge, so the list can be re-read without
    -- leaving the grid (pictures copied over USB appear; a shipped set is copied in again).
    local refresh = { x = margin, y = h - margin - bottom_h, w = Draw.S(210), h = refresh_h }
    local dots_y = h - margin - bottom_h + math.floor((bottom_h - dots_h) / 2)
    return { margin = margin, gap = gap, cell_w = cell_w, row_h = row_h, thumb_w = thumb_w, thumb_h = thumb_h,
             caption_h = caption_h, dots_y = dots_y, dots_h = dots_h, top = top, refresh = refresh,
             bottom_h = bottom_h }
end

--- Rectangles of the six cells on the page: { cell = {x,y,w,h}, thumb = {x,y,w,h}, caption = {x,y,w,h} }.
function Wallpapers:cellRects(w, h)
    local L = self:gridLayout(w, h)
    local rects = {}
    for slot = 0, COLS * ROWS - 1 do
        local c, r = slot % COLS, math.floor(slot / COLS)
        local x = L.margin + c * (L.cell_w + L.gap)
        local y = L.top + r * (L.row_h + L.gap)
        local tx = x + math.floor((L.cell_w - L.thumb_w) / 2)
        rects[slot + 1] = {
            cell = { x = x, y = y, w = L.cell_w, h = L.row_h },
            thumb = { x = tx, y = y, w = L.thumb_w, h = L.thumb_h },
            caption = { x = x, y = y + L.thumb_h + Draw.S(2), w = L.cell_w, h = L.caption_h },
        }
    end
    return rects, L
end

--- What is in cell `slot` (1..6) of the current page: nil, { special = "add"|"missing" } or { index, name }.
function Wallpapers:cellContent(slot)
    local combined = (self.page - 1) * (COLS * ROWS) + slot
    local specials = self:specialCount()
    local total = specials + #self.names
    if combined > total then return nil end
    if combined <= specials then
        return { special = combined == 1 and "add" or "missing" }
    end
    return { index = combined - specials, name = self.names[combined - specials] }
end

function Wallpapers:cellAt(lx, ly, w, h)
    local rects = self:cellRects(w, h)
    for slot, r in ipairs(rects) do
        local c = r.cell
        if lx >= c.x and lx < c.x + c.w and ly >= c.y and ly < c.y + c.h then return slot, self:cellContent(slot) end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Thumbnails
-- ---------------------------------------------------------------------------

function Wallpapers:thumbPath(name, bw, bh)
    local size = fileSize(self.paths.library .. "/" .. name)
    return string.format("%s/%s.%d.%dx%d%s.png", self.paths.thumbs, name, size, bw, bh, self.colour and ".c" or "")
end

--- Gray thumbnails from before a colour screen showed them in colour (their names lack the ".c").
function Wallpapers:dropGrayThumbs()
    if lfs.attributes(self.paths.thumbs, "mode") ~= "directory" then return end
    local old = {}
    for f in lfs.dir(self.paths.thumbs) do
        if f:sub(-4) == ".png" and f:sub(-6) ~= ".c.png" then old[#old + 1] = f end
    end
    for _i, f in ipairs(old) do os.remove(self.paths.thumbs .. "/" .. f) end
end

--- A library file as a BlitBuffer in the screen's colour order, or nil. On a BGR screen (a colour Kobo) only
--- MuPDF decodes into that order; lodepng and KOReader's JPEG reader would swap red and blue.
local function decodeColour(path)
    local RenderImage = require("ui/renderimage")
    if Device:hasBGRFrameBuffer() then
        local f = io.open(path, "rb")
        if not f then return nil end
        local data = f:read("*a")
        f:close()
        return data and #data > 0 and RenderImage:renderImageDataWithMupdf(data, #data) or nil
    end
    return RenderImage:renderImageFile(path, false)
end

--- The colour thumbnail of `name` that fits bw x bh (from the thumbs folder `path`, else made), or nil.
--- Clear areas come out white, as in the gray thumbnails.
function Wallpapers:colourThumb(name, path, bw, bh)
    if lfs.attributes(path, "mode") == "file" then
        local bb = decodeColour(path)
        if bb then return bb end
    end
    local src = decodeColour(self.paths.library .. "/" .. name)
    if not src then return nil end
    local w, h = src:getWidth(), src:getHeight()
    local flat = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB24)
    flat:fill(Blitbuffer.COLOR_WHITE)
    local kind = src:getType()
    if kind == Blitbuffer.TYPE_BB8A or kind == Blitbuffer.TYPE_BBRGB32 then
        -- Blended at 32 bits, then copied: KOReader 411 (the Verta's) cannot blend onto 24 bits and its C code ends
        -- the whole program there ("BB_pmulalpha_blit_from: incompatible bb").
        local page = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
        page:fill(Blitbuffer.COLOR_WHITE)
        page:pmulalphablitFrom(src, 0, 0, 0, 0, w, h)
        flat:blitFrom(page, 0, 0, 0, 0, w, h)
        page:free()
    else
        flat:blitFrom(src, 0, 0, 0, 0, w, h)
    end
    src:free()
    local s = math.min(1, bw / w, bh / h)
    local bb = require("ui/renderimage"):scaleBlitBuffer(flat,
        math.max(1, math.floor(w * s + 0.5)), math.max(1, math.floor(h * s + 0.5)), true)
    Sleep.mkdirs(self.env, self.paths.thumbs)
    -- the second argument turns a BGR buffer back into the RGB a PNG holds
    if pcall(bb.writePNG, bb, path .. ".part", Device:hasBGRFrameBuffer()) then os.rename(path .. ".part", path) end
    return bb
end

--- A gray image of any library file, or nil. PNG goes through lodepng; the rest through RenderImage.
function Wallpapers:loadGray(path)
    local ext = path:match("%.([^.]+)$")
    if ext and ext:lower() == "png" then
        local img = Convert.loadPng(path)
        if img then return img end
    end
    local RenderImage = require("ui/renderimage")
    local bb = RenderImage:renderImageFile(path, false)
    if not bb then return nil end
    local w, h = bb:getWidth(), bb:getHeight()
    local gray = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    gray:blitFrom(bb, 0, 0, 0, 0, w, h)
    local img = Convert.new(w, h)
    ffi.copy(img.buf, gray.data, w * h)
    gray:free()
    bb:free()
    return img
end

--- The thumbnail bitmap for a library file (cached in memory and in the thumbs folder), or nil.
function Wallpapers:thumbFor(name, bw, bh)
    local size = fileSize(self.paths.library .. "/" .. name)
    local cached = self.thumbs[name]
    if cached and cached.bw == bw and cached.bh == bh and cached.size == size then
        return cached.bb or nil
    end
    local path = self:thumbPath(name, bw, bh)
    if self.colour then
        local bb = self:colourThumb(name, path, bw, bh)
        if cached and cached.bb then cached.bb:free() end
        self.thumbs[name] = { bw = bw, bh = bh, size = size, bb = bb or false }
        return bb
    end
    local img
    if lfs.attributes(path, "mode") == "file" then img = Convert.loadPng(path) end
    if not img then
        local full = self:loadGray(self.paths.library .. "/" .. name)
        if not full then
            self.thumbs[name] = { bw = bw, bh = bh, size = size, bb = false }
            return nil
        end
        img = Convert.thumb(full, bw, bh)
        Sleep.mkdirs(self.env, self.paths.thumbs)
        if Convert.savePng(img, path .. ".part") then os.rename(path .. ".part", path) end
    end
    local bb = toBB(img)
    if cached and cached.bb then cached.bb:free() end
    self.thumbs[name] = { bw = bw, bh = bh, size = size, bb = bb }
    return bb
end

function Wallpapers:dropThumbs(name)
    local old = self.thumbs[name]
    if old and old.bb then old.bb:free() end
    self.thumbs[name] = nil
    if lfs.attributes(self.paths.thumbs, "mode") == "directory" then
        for f in lfs.dir(self.paths.thumbs) do
            if f:sub(1, #name + 1) == name .. "." then os.remove(self.paths.thumbs .. "/" .. f) end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Drawing
-- ---------------------------------------------------------------------------

local function drawButton(bb, x, y, r, label, filled)
    Draw.box(bb, x + r.x, y + r.y, r.w, r.h, { fill = filled and Draw.BLACK or Draw.WHITE, border = Draw.S(filled and 1 or 3) })
    Draw.text(bb, label, x + r.x + r.w / 2, y + r.y + r.h / 2, {
        size = Draw.px2size(r.h * 0.38), bold = true, align = "center", valign = "middle",
        color = filled and Draw.WHITE or Draw.BLACK, maxw = r.w - Draw.S(16),
    })
end

-- A cheap, deterministic "cover": diagonal line tiles in the manner of a Truchet pattern.
local function drawCover(bb, x, y, w, h)
    local cell = Draw.S(30)
    local t = Draw.S(3)
    local seed = 7
    Draw.rect(bb, x, y, w, h, Draw.WHITE)
    local cols, rows = math.floor(w / cell), math.floor(h / cell)
    local ox = x + math.floor((w - cols * cell) / 2)
    local oy = y + math.floor((h - rows * cell) / 2)
    for r = 0, rows - 1 do
        for c = 0, cols - 1 do
            seed = (seed * 1103515245 + 12345) % 2147483648
            local x0, y0 = ox + c * cell, oy + r * cell
            if math.floor(seed / 65536) % 2 == 0 then
                Draw.line(bb, x0, y0, x0 + cell, y0 + cell, t, Draw.BLACK)
            else
                Draw.line(bb, x0 + cell, y0, x0, y0 + cell, t, Draw.BLACK)
            end
        end
    end
    Draw.frame(bb, x, y, w, h, Draw.S(2), Draw.BLACK)
end

--- The picture-in-use marker: a thick frame and a black corner badge with a tick.
local function drawMarker(bb, t)
    local th = Draw.S(3)
    Draw.frame(bb, t.x - th, t.y - th, t.w + 2 * th, t.h + 2 * th, th, Draw.BLACK)
    local s = Draw.S(30)
    Draw.rect(bb, t.x, t.y, s, s, Draw.WHITE)           -- a white keyline so it shows on a black picture too
    Draw.rect(bb, t.x + 2, t.y + 2, s - 2, s - 2, Draw.BLACK)
    local u = s / 10
    local lw = math.max(2, Draw.S(2))
    Draw.line(bb, t.x + 2 * u, t.y + 5.5 * u, t.x + 4.2 * u, t.y + 7.6 * u, lw, Draw.WHITE)
    Draw.line(bb, t.x + 4.2 * u, t.y + 7.6 * u, t.x + 8 * u, t.y + 2.6 * u, lw, Draw.WHITE)
end

function Wallpapers:paintGrid(bb, x, y, w, h)
    local rects, L = self:cellRects(w, h)
    local cap_size = Draw.px2size(L.caption_h * 0.9)
    local sleep_bg = G_reader_settings:readSetting("screensaver_img_background") == "black" and Draw.BLACK or Draw.WHITE
    for slot = 1, COLS * ROWS do
        local content = self:cellContent(slot)
        if not content then break end
        local r = rects[slot]
        local t = r.thumb
        local ax, ay = x + t.x, y + t.y
        local cx, cy = x + r.caption.x + r.caption.w / 2, y + r.caption.y
        if content.special == "add" then
            Draw.frame(bb, ax, ay, t.w, t.h, Draw.S(3), Draw.BLACK)
            Draw.frame(bb, ax + Draw.S(6), ay + Draw.S(6), t.w - Draw.S(12), t.h - Draw.S(12), 1, Draw.BLACK)
            local len, wgt = math.floor(t.w * 0.4), math.max(6, math.floor(t.w / 12))
            Draw.rect(bb, ax + (t.w - len) / 2, ay + t.h / 2 - wgt / 2, len, wgt, Draw.BLACK)
            Draw.rect(bb, ax + t.w / 2 - wgt / 2, ay + t.h / 2 - len / 2, wgt, len, Draw.BLACK)
            Draw.text(bb, _("Add a picture"), cx, cy, { size = cap_size, align = "center", maxw = r.caption.w })
        elseif content.special == "missing" then
            Draw.frame(bb, ax, ay, t.w, t.h, Draw.S(3), Draw.BLACK)
            Draw.para(bb, string.format(_("Get %d missing"), self.missing), ax + Draw.S(8), ay + t.h * 0.3, t.w - Draw.S(16),
                { size = Draw.px2size(t.w * 0.12), bold = true, align = "center" })
            Draw.para(bb, _("built-in wallpapers"), ax + Draw.S(8), ay + t.h * 0.58, t.w - Draw.S(16),
                { size = Draw.px2size(t.w * 0.09), align = "center" })
            Draw.text(bb, _("Built-in set"), cx, cy, { size = cap_size, align = "center", maxw = r.caption.w })
        else
            local thumb = self:thumbFor(content.name, t.w, t.h)
            -- around a picture that does not fill the screen's shape, the sleep screen shows its background colour
            Draw.rect(bb, ax, ay, t.w, t.h, sleep_bg)
            if thumb then
                bb:blitFrom(thumb, ax + math.floor((t.w - thumb:getWidth()) / 2), ay + math.floor((t.h - thumb:getHeight()) / 2),
                    0, 0, thumb:getWidth(), thumb:getHeight())
            else
                -- could not be decoded: a crossed box
                Draw.line(bb, ax, ay, ax + t.w, ay + t.h, 2, Draw.BLACK)
                Draw.line(bb, ax + t.w, ay, ax, ay + t.h, 2, Draw.BLACK)
            end
            -- a hairline on every cell so a mostly white picture still reads as a tile
            Draw.frame(bb, ax, ay, t.w, t.h, 1, Draw.BLACK)
            if self:isChosen(content.name) then drawMarker(bb, { x = ax, y = ay, w = t.w, h = t.h }) end
            local name = Core.displayName(content.name)
            local label = name.full
            if Draw.textSize(label, { size = cap_size }) > r.caption.w then label = name.brief end
            Draw.text(bb, label, cx, cy, { size = cap_size, align = "center", maxw = r.caption.w })
        end
    end
    -- REFRESH, a framed button left of the page dots
    if L.refresh then
        drawButton(bb, x, y, L.refresh, _("REFRESH"), false)
    end
    -- page dots
    local pages = self:pageCount()
    if pages > 1 then
        if pages <= 12 then
            local dot, dgap = Draw.S(9), Draw.S(8)
            local total = pages * dot + (pages - 1) * dgap
            local left = (L.refresh and (L.refresh.x + L.refresh.w + Draw.S(10))) or 0
            local dx = x + left + (w - left - total) / 2
            for p = 1, pages do
                local dy = y + L.dots_y + (L.dots_h - dot) / 2
                if p == self.page then
                    Draw.rect(bb, dx, dy, dot, dot, Draw.BLACK)
                else
                    Draw.frame(bb, dx, dy, dot, dot, 2, Draw.BLACK)
                end
                dx = dx + dot + dgap
            end
        else
            local left = (L.refresh and (L.refresh.x + L.refresh.w + Draw.S(10))) or 0
            Draw.text(bb, string.format(_("Page %d of %d"), self.page, pages), x + left + (w - left) / 2, y + L.dots_y, {
                size = Draw.px2size(L.dots_h * 0.9), align = "center" })
        end
    end
end

-- Buttons of the non-grid views: { id, label, filled, x, y, w, h } in body-local coordinates. Paint and tap
-- both read this, so what you see is what answers.
function Wallpapers:viewButtons(w, h)
    local margin = Draw.S(16)
    local bh = Draw.S(60)
    local gap = Draw.S(12)
    local view = self.view
    local out = {}
    local function bottomButton(i, count)
        return { x = margin, y = h - margin - (count - i + 1) * bh - (count - i) * gap, w = w - 2 * margin, h = bh }
    end
    if view == "offer" then
        local get = bottomButton(1, 2)
        get.id, get.label, get.filled = "get", self.pack_on_card and _("UNPACK THEM") or _("GET THEM"), true
        local own = bottomButton(2, 2)
        own.id, own.label, own.filled = "own", _("USE MY OWN PICTURE"), false
        out = { get, own }
    elseif view == "notice" and self.notice and self.notice.action then
        local b = bottomButton(1, 1)
        b.id, b.label, b.filled = "notice", self.notice.action, true
        out = { b }
    elseif view == "sheet" or view == "confirm" then
        -- Fixed slots: the Keep button on the confirm sits exactly where Delete was on the sheet,
        -- so a repeated tap cancels instead of deleting.
        local top = Draw.S(210)
        local function slot(i) return { x = margin, y = top + (i - 1) * (bh + gap), w = w - 2 * margin, h = bh } end
        if view == "sheet" then
            local p = slot(1); p.id, p.label, p.filled = "preview", _("PREVIEW"), true
            local d = slot(2); d.id, d.label, d.filled = "delete", _("DELETE"), false
            out = { p, d }
        else
            local k = slot(2); k.id, k.label, k.filled = "keep", _("KEEP IT"), true
            local d = slot(3); d.id, d.label, d.filled = "confirm_delete", _("DELETE IT"), false
            out = { k, d }
        end
    elseif view == "add" then
        local c = bottomButton(1, 2)
        c.id, c.label, c.filled = "choose", _("CHOOSE A PICTURE"), true
        local r = bottomButton(2, 2)
        r.id, r.label, r.filled = "rescan", _("REFRESH THE LIST"), false
        out = { c, r }
    end
    return out
end

function Wallpapers:paintView(bb, x, y, w, h)
    local margin = Draw.S(16)
    local view = self.view
    local buttons = self:viewButtons(w, h)
    local head_size = Draw.px2size(68)
    local body_size = Draw.px2size(Draw.S(18))
    local small_size = Draw.px2size(Draw.S(15))
    local function head(text, ty, size)
        return Draw.para(bb, text, x + margin, y + ty, w - 2 * margin, { size = size or head_size, bold = true })
    end
    if view == "offer" then
        local band_h = math.floor(h * 0.3)
        drawCover(bb, x + margin, y + margin, w - 2 * margin, band_h)
        local ty = margin + band_h + Draw.S(14)
        ty = ty + head(string.format(_("%d WALLPAPERS"), self.missing), ty) + Draw.S(10)
        local blurb
        if self.pack_on_card then
            blurb = _("The built-in set is already on this device. No Wi-Fi needed.")
        else
            blurb = string.format(_("%s, %s, %s and %d more. About %s over Wi-Fi."),
                Core.displayName("durer-horsemen").full, Core.displayName("celestial").full, Core.displayName("bauhaus").full,
                Core.BUILTIN_COUNT - 3, "1 MB")
        end
        ty = ty + Draw.para(bb, blurb, x + margin, y + ty, w - 2 * margin, { size = body_size }) + Draw.S(10)
        Draw.para(bb, _("They are saved in the wallpapers folder on this device, as pictures sized for the screen. The X at the top leaves the app."),
            x + margin, y + ty, w - 2 * margin, { size = small_size, color = Draw.DARK })
        if self.warning then
            Draw.text(bb, self.warning, x + margin, y + buttons[1].y - Draw.S(34), { size = small_size, maxw = w - 2 * margin })
        end
    elseif view == "fetching" then
        local f = self.fetch or {}
        local ty = Draw.S(30)
        ty = ty + head(f.cancelling and _("STOPPING") or _("GETTING THEM"), ty) + Draw.S(14)
        local line
        if f.cancelling then
            line = _("Finishing the current step, then stopping.")
        elseif f.phase == 1 then
            local mb = (f.have or 0) / (1024 * 1024)
            local total = f.total and (f.total / (1024 * 1024)) or nil
            line = total and string.format(_("Downloading: %.1f of %.1f MB%s."), mb, total,
                require("shelf/lib/netmeter").speed(f, f.have or 0)) or _("Starting the download.")
        else
            line = string.format(_("Making wallpaper %d of %d."), math.min(f.index or 1, f.count or 1), f.count or 1)
        end
        ty = ty + Draw.para(bb, line, x + margin, y + ty, w - 2 * margin, { size = body_size }) + Draw.S(20)
        -- one bar over both phases: the download fills the first half, making the pictures the second
        local bar_h = Draw.S(22)
        Draw.frame(bb, x + margin, y + ty, w - 2 * margin, bar_h, Draw.S(2), Draw.BLACK)
        local inner = w - 2 * margin - 2 * Draw.S(4)
        Draw.rect(bb, x + margin + Draw.S(4), y + ty + Draw.S(4), math.floor(inner * self:fetchFraction()), bar_h - 2 * Draw.S(4), Draw.BLACK)
        ty = ty + bar_h + Draw.S(28)
        Draw.para(bb, _("They go onto the device, not into the app. Tap Stop to pause: what has arrived is kept, and the next try carries on from there."),
            x + margin, y + ty, w - 2 * margin, { size = body_size })
    elseif view == "notice" and self.notice then
        local ty = Draw.S(30)
        ty = ty + head(self.notice.head, ty) + Draw.S(14)
        Draw.para(bb, self.notice.body, x + margin, y + ty, w - 2 * margin, { size = body_size })
    elseif view == "sheet" or view == "confirm" then
        local sh = self.sheet or {}
        local size = Draw.fitSize(sh.name or "", w - 2 * margin, Draw.S(40), { bold = true, max = Draw.px2size(68) })
        local nh = Draw.para(bb, sh.name or "", x + margin, y + Draw.S(14), w - 2 * margin, { size = size, bold = true })
        local text
        if view == "sheet" then
            text = sh.active and _("This one is on your sleep screen now. Preview fills the screen the way the sleep screen draws it; tap it to come back.")
                or _("Preview fills the screen the way the sleep screen draws it; tap it to come back.")
        else
            text = sh.detail or ""
        end
        Draw.para(bb, text, x + margin, y + Draw.S(14) + nh + Draw.S(8), w - 2 * margin, { size = small_size })
        Draw.text(bb, view == "sheet" and _("The X at the top goes back.") or _("The X at the top keeps it."),
            x + margin, y + h - Draw.S(40), { size = Draw.px2size(Draw.S(14)), color = Draw.DARK })
    elseif view == "add" then
        local ty = Draw.S(30)
        ty = ty + head(_("YOUR OWN PICTURES"), ty, Draw.px2size(58)) + Draw.S(14)
        ty = ty + Draw.para(bb, _("Any PNG, JPG, BMP or GIF file in this folder shows up here:"), x + margin, y + ty, w - 2 * margin, { size = body_size }) + Draw.S(10)
        ty = ty + Draw.para(bb, self.paths.library, x + margin, y + ty, w - 2 * margin, { size = small_size, face = "mono" }) + Draw.S(14)
        Draw.para(bb, _("Copy files there over USB, or choose a picture that is already on this device and it is copied in. The sleep screen fits each picture to the screen. Your own pictures come before the built-in ones."),
            x + margin, y + ty, w - 2 * margin, { size = body_size })
    end
    for _i, b in ipairs(buttons) do drawButton(bb, x, y, b, b.label, b.filled) end
end

function Wallpapers:paintBody(bb, x, y, w, h)
    if self.setup_error then return GameScreen.paintBody(self, bb, x, y, w, h) end
    if self.view == "grid" then
        self:paintGrid(bb, x, y, w, h)
    else
        self:paintView(bb, x, y, w, h)
    end
end

-- ---------------------------------------------------------------------------
-- Input
-- ---------------------------------------------------------------------------

function Wallpapers:buttonAt(lx, ly, w, h)
    for _i, b in ipairs(self:viewButtons(w, h)) do
        if lx >= b.x and lx < b.x + b.w and ly >= b.y and ly < b.y + b.h then return b.id end
    end
    return nil
end

function Wallpapers:onBodyTap(lx, ly, w, h)
    if self.view == "grid" then
        local r = self:gridLayout(w, h).refresh
        if r and lx >= r.x and lx < r.x + r.w and ly >= r.y and ly < r.y + r.h then
            self:rescanAll()
            return true
        end
        local _slot, content = self:cellAt(lx, ly, w, h)
        if not content then return false end
        return self:activateCell(content, false)
    end
    local id = self:buttonAt(lx, ly, w, h)
    if id then self:press(id) end
    return false
end

function Wallpapers:onBodyHold(lx, ly, w, h)
    if self.view ~= "grid" then return false end
    local _slot, content = self:cellAt(lx, ly, w, h)
    if not content then return false end
    return self:activateCell(content, true)
end

function Wallpapers:onBodySwipe(direction)
    if self.view ~= "grid" then return false end
    if direction == "west" then self:turnPage(1) elseif direction == "east" then self:turnPage(-1) end
    return false
end

function Wallpapers:onKeyNext()
    if self.view == "grid" then self:turnPage(1) end
end

function Wallpapers:onKeyPrev()
    if self.view == "grid" then self:turnPage(-1) end
end

--- What a tap (or hold) on a cell does. Returns true when the body needs repainting.
function Wallpapers:activateCell(content, held)
    if content.special == "add" then
        if not held then self:setView("add") end
        return false
    elseif content.special == "missing" then
        if not held then self:startFetch{} end
        return false
    end
    local action = Core.cellAction(held, self.choosing, content.index, self:activeIndex(), #self.chosen, self.reach ~= "always")
    if action == "sheet" then
        self:openSheet(content.name)
    elseif action == "set" then
        self:commitSelection({ content.name })
        self:refresh()
    elseif action == "toggle" then
        local was_choosing = self.choosing
        self.choosing = true
        self:commitSelection(Core.toggled(self.chosen, content.name))
        -- the footer says Done while choosing
        if not was_choosing and self.view == "grid" then self:rebuild() end
        self:refresh()
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Choosing
-- ---------------------------------------------------------------------------

function Wallpapers:showNotice(head, body, action, on_action)
    self.notice = { head = head, body = body, action = action or _("OK"), on_action = on_action }
    self:setView("notice")
end

function Wallpapers:leaveNotice()
    self.notice = nil
    self:setView(#self.names == 0 and "offer" or "grid")
end

--- Makes the sleep folder hold exactly `want` and points the sleep screen at it. Nothing chosen restores
-- the sleep screen settings from before. Returns true when it worked.
function Wallpapers:commitSelection(want)
    self.flash = nil
    local adding = false
    for _i, n in ipairs(want) do if not self:isChosen(n) then adding = true end end
    if adding then
        local room = Core.roomFor(Sleep.freeBytes(self.env), Core.ADD_FLOOR_BYTES)
        if room == "full" then
            self:showNotice(_("NOT ENOUGH ROOM"),
                _("Your sleep screen was not changed. Free some space on the device and try again."), _("OK"))
            return false
        end
    end
    local ok, err = Sleep.commit(self.env, self.paths, want)
    if not ok then
        logger.warn("wallpapers: commit failed", err)
        self:scan()
        self:showNotice(_("COULD NOT CHANGE THE SET"),
            _("Your sleep screen is unchanged. The storage may be full, or the picture may be damaged."), _("OK"))
        return false
    end
    if #want == 0 then
        Sleep.restoreSettings(self.env, self.prev)
        self.prev = nil
        self.choice = nil
        self.selected_session = false
        self.choosing = false
    else
        self.choice, self.prev = Sleep.applySettings(self.env, self.paths, #want, self.prev)
        self.selected_session = true
    end
    self:scan()
    self:safeSave()
    self:refreshStatus()
    return true
end

function Wallpapers:stopUsing()
    if #self.chosen == 0 and not self.prev then
        self:message(_("Wallpapers are not set as your sleep screen."))
        return
    end
    self:ask(_("Stop using wallpapers? Your earlier sleep screen settings come back."), _("Stop"), function()
        self:commitSelection({})
        self:rebuild()
        self:refresh()
    end)
end

-- ---------------------------------------------------------------------------
-- Sheet, preview, delete
-- ---------------------------------------------------------------------------

function Wallpapers:openSheet(name)
    self.flash = nil
    local active = self:isChosen(name) and (self.reach == "always" or self.reach == "message_over")
    self.sheet = {
        file = name,
        name = Core.displayName(name).full,
        active = active,
        detail = Core.deleteConsequence(Core.isBuiltInFile(name), active),
    }
    self:setView("sheet")
end

function Wallpapers:showPreview()
    local sh = self.sheet
    if not sh then return end
    local path = self.paths.library .. "/" .. sh.file
    if lfs.attributes(path, "mode") ~= "file" then
        self:showNotice(_("CANNOT PREVIEW"), _("This file could not be found. It may have been removed."), _("OK"))
        return
    end
    local files, idx = {}, 1
    local wide_mode = Screen:getRotationMode() % 2 == 1
    for _i, n in ipairs(self.names or {}) do
        local p = self.paths.library .. "/" .. n
        if wide_mode then
            local wp = self.paths.wide .. "/" .. n
            if lfs.attributes(wp, "mode") == "file" then p = wp end
        end
        if lfs.attributes(p, "mode") == "file" then
            files[#files + 1] = p
            if n == sh.file then idx = #files end
        end
    end
    if #files == 0 then files = { path }; idx = 1 end
    UIManager:show(Preview:new{ file = path, files = files, idx = idx }, "full")
end

function Wallpapers:deleteWallpaper()
    local sh = self.sheet
    if not sh then return false end
    local path = self.paths.library .. "/" .. sh.file
    -- resolve by name: the list may have changed under the finger
    local found = false
    for _i, n in ipairs(self.names) do if n == sh.file then found = true end end
    if not found then return false end
    if not os.remove(path) then
        self:showNotice(_("COULD NOT DELETE"), _("The device would not delete the file."), _("OK"))
        return false
    end
    self:dropThumbs(sh.file)
    self.sheet = nil
    self:scan()
    return true
end

-- ---------------------------------------------------------------------------
-- Add: copy a picture that is already on the device into the library
-- ---------------------------------------------------------------------------

function Wallpapers:importPicture(path)
    local base = path:match("([^/]+)$") or path
    if not Core.isSupportedWallpaper(base) then
        self:message(_("That is not a picture file (PNG, JPG, BMP or GIF)."))
        return false
    end
    local name = Core.uniqueName(base, self.names)
    local ok, err = Sleep.copyFile(path, self.paths.library .. "/" .. name)
    if not ok then
        logger.warn("wallpapers: import failed", err)
        self:message(_("The picture could not be copied: ") .. tostring(err))
        return false
    end
    self:scan()
    -- show the page that holds it
    for i, n in ipairs(self.names) do
        if n == name then self.page = Core.clampPage(math.ceil((self:specialCount() + i) / (COLS * ROWS)), self:pageCount()) end
    end
    self:setView("grid")
    self:setFlash(string.format(_("Added %s."), Core.displayName(name).full))
    return true
end

function Wallpapers:choosePicture()
    local PathChooser = require("ui/widget/pathchooser")
    UIManager:show(PathChooser:new{
        title = _("Choose a picture to copy in"),
        select_directory = false,
        select_file = true,
        path = self.root,
        file_filter = function(file) return Core.isSupportedWallpaper(file:match("([^/]+)$") or file) end,
        onConfirm = function(path) self:importPicture(path) end,
    })
end

-- ---------------------------------------------------------------------------
-- Button presses of the non-grid views
-- ---------------------------------------------------------------------------

function Wallpapers:press(id)
    if id == "get" then
        self:startFetch{}
    elseif id == "own" then
        self:setView("add")
    elseif id == "notice" then
        local on = self.notice and self.notice.on_action
        if on then on() else self:leaveNotice() end
    elseif id == "preview" then
        self:showPreview()
    elseif id == "delete" then
        self:setView("confirm")
    elseif id == "keep" then
        self:setView("grid")
    elseif id == "confirm_delete" then
        if self:deleteWallpaper() then
            self:setView(#self.names == 0 and "offer" or "grid")
        end
    elseif id == "choose" then
        self:choosePicture()
    elseif id == "rescan" then
        local added = Ship.install(self.env, self.paths)
        self:scan()
        self:setView(#self.names == 0 and "add" or "grid")
        if added > 0 then self.flash = string.format(_("%d pictures added or updated."), added) end
    end
end

--- X at the top and the Back key: one step back, and out of the app only from the top level.
function Wallpapers:close()
    if self.view == "fetching" then
        self:cancelFetch()
        return
    end
    if self.view == "notice" then return self:leaveNotice() end
    if self.view == "sheet" or self.view == "confirm" then return self:setView("grid") end
    if self.view == "add" then return self:setView(#self.names == 0 and "offer" or "grid") end
    if self.view == "grid" and self.choosing then return self:toggleChoosing() end
    GameScreen.close(self)
end

-- ---------------------------------------------------------------------------
-- Getting the built-in set: download in ranges, then make the pictures
-- ---------------------------------------------------------------------------

function Wallpapers:fetchFraction()
    local f = self.fetch
    if not f then return 0 end
    if f.phase == 1 then
        if f.total and f.total > 0 then return 0.5 * math.min(1, (f.have or 0) / f.total) end
        return 0
    end
    local n = f.count or 1
    return 0.5 + 0.5 * math.min(1, ((f.index or 1) - 1) / n)
end

--- Fetches the pack (unless it is already on the device) and makes the pictures. opts.force makes every
-- built-in again (after a change of picture size).
function Wallpapers:startFetch(opts)
    opts = opts or {}
    if Core.packCount(fileSize(self.paths.pack_file)) then
        return self:beginFetch(opts, true)
    end
    require("shelf/lib/netmeter").runOnline(function()
        -- the screen may have been closed while Wi-Fi came up
        if self._closed then return end
        self:beginFetch(opts, false)
    end, "Wallpaper fetch")
end

function Wallpapers:beginFetch(opts, have_pack)
    local ok = Sleep.mkdirs(self.env, self.paths.library, self.paths.pack, self.paths.thumbs)
    if not ok then
        return self:showNotice(_("NO ROOM"), _("Could not create the wallpapers folder. Is the storage in, and writable?"), _("TRY AGAIN"),
            function() self.notice = nil self:startFetch(opts) end)
    end
    if not have_pack then
        local free = Sleep.freeBytes(self.env)
        local room = Core.roomFor(free, Core.PACK_FLOOR_BYTES)
        if room == "unknown" then
            return self:showNotice(_("CANNOT CHECK SPACE"),
                _("The device did not say how much room is left, so nothing was written. Trying again usually works."), _("TRY AGAIN"),
                function() self.notice = nil self:startFetch(opts) end)
        elseif room == "full" then
            return self:showNotice(_("NOT ENOUGH ROOM"),
                string.format(_("The wallpapers need about %d MB free and the device has %d MB. Delete something, then try again. Nothing was written."),
                    math.ceil(Core.PACK_FLOOR_BYTES / 1048576), math.floor((free or 0) / 1048576)),
                _("TRY AGAIN"), function() self.notice = nil self:startFetch(opts) end)
        end
    end
    local f = { phase = have_pack and 2 or 1, have = 0, total = nil, index = 1, count = 0,
                force = opts.force, cancelling = false, made = 0, skipped = 0 }
    if have_pack then
        f.count = Core.packCount(fileSize(self.paths.pack_file))
    else
        f.dl = require("shelf/items/wallpapers/net").new(Core.PACK_URL, self.paths.pack_file)
        f.have = f.dl.have
    end
    self.fetch = f
    self:setView("fetching")
    self:later(0.2, function() self:fetchStep() end)
end

function Wallpapers:cancelFetch()
    if self.fetch then
        self.fetch.cancelling = true
        self:refreshBody()
    end
end

function Wallpapers:endFetch(head, body, action, on_action)
    self.fetch = nil
    self:scan()
    self:showNotice(head, body, action, on_action)
end

function Wallpapers:fetchStep()
    local f = self.fetch
    if not f then return end
    if f.cancelling then
        return self:endFetch(_("STOPPED"), _("Stopped. Whatever already arrived is kept, and the next try carries on from there."), _("OK"))
    end
    if f.phase == 1 then
        local state, err = f.dl:step()
        f.have, f.total = f.dl.have, f.dl.total
        if state == "more" then
            self:refreshBody("fast")
            return self:later(0.02, function() self:fetchStep() end)
        elseif state == "done" then
            local n = Core.packCount(fileSize(self.paths.pack_file))
            if not n then
                os.remove(self.paths.pack_file)
                return self:endFetch(_("NOT A WALLPAPER SET"), _("The download was not what was expected, so it was thrown away. Try again."), _("TRY AGAIN"),
                    function() self.notice = nil self:startFetch({}) end)
            end
            f.phase, f.count, f.index = 2, n, 1
            self:refreshBody()
            return self:later(0.02, function() self:fetchStep() end)
        else
            logger.warn("wallpapers: download failed", err)
            return self:endFetch(_("NO ANSWER"), tostring(err or _("The download did not answer.")) .. " " .. _("What arrived is kept."), _("TRY AGAIN"),
                function() self.notice = nil self:startFetch({}) end)
        end
    end
    -- phase 2: one picture per tick
    if f.index > f.count then
        local made, failed = f.made, f.failed or 0
        self.fetch = nil
        if failed == 0 and (f.force or f.skipped == 0) then
            self.made_mode = self.size_mode
            self:safeSave()
        end
        -- The sleep screen reads copies: a picture made again must reach them too.
        if made > 0 then
            local okr, n = pcall(Sleep.refreshChosen, self.env, self.paths)
            if okr and n > 0 then logger.info("wallpapers: refreshed " .. n .. " chosen picture(s) for the sleep screen") end
        end
        self:scan()
        self:setView(#self.names == 0 and "offer" or "grid")
        if failed > 0 then
            self:setFlash(string.format(_("%d wallpapers are ready. %d could not be made."), made, failed))
        elseif made > 0 then
            self:setFlash(made == 1 and _("1 wallpaper is ready.") or string.format(_("%d wallpapers are ready."), made))
        end
        return
    end
    local ok, why = pcall(self.makeOne, self, f)
    if not ok then
        logger.warn("wallpapers: making picture failed", f.index, why)
        f.failed = (f.failed or 0) + 1
    end
    f.index = f.index + 1
    self:refreshBody("fast")
    self:later(0.01, function() self:fetchStep() end)
end

--- Makes picture f.index from the pack on the device (skipped when its file is already there).
function Wallpapers:makeOne(f)
    local stem = Core.packStem(f.index)
    local dest = self.paths.library .. "/" .. stem .. ".png"
    if not f.force and lfs.attributes(dest, "mode") == "file" and fileSize(dest) > 0 then
        f.skipped = f.skipped + 1
        return
    end
    -- If the user kept a picture of that name with another extension, leave it alone.
    if not f.force then
        for _i, n in ipairs(self.names) do
            local base = n:gsub("%.[^.]*$", "")
            if Core.sameFileName(base, stem) and not Core.sameFileName(n, stem .. ".png") then
                f.skipped = f.skipped + 1
                return
            end
        end
    end
    local data = readSlice(self.paths.pack_file, Core.packOffset(f.index), Core.IMAGE_BYTES)
    if not data or #data ~= Core.IMAGE_BYTES then error("the pack is cut short") end
    local src, err = Convert.fromBmp(data)
    if not src then error(err) end
    local _aspect, W, H = screenAspect()
    local canvas = Convert.compose(src, W, H, self.size_mode, stem)
    local part = dest .. ".part"
    local ok, perr = Convert.savePng(canvas, part)
    if not ok then os.remove(part) error(perr) end
    os.remove(dest)
    if not os.rename(part, dest) then os.remove(part) error("could not save " .. dest) end
    f.made = f.made + 1
    self:dropThumbs(stem .. ".png")
    -- a thumbnail straight from the picture while it is in memory
    if self.body_dimen then
        local L = self:gridLayout(self.body_dimen.w, self.body_dimen.h)
        Sleep.mkdirs(self.env, self.paths.thumbs)
        local tpath = self:thumbPath(stem .. ".png", L.thumb_w, L.thumb_h)
        if Convert.savePng(Convert.thumb(canvas, L.thumb_w, L.thumb_h), tpath .. ".part") then os.rename(tpath .. ".part", tpath) end
    end
end

-- ---------------------------------------------------------------------------
-- Menu
-- ---------------------------------------------------------------------------

function Wallpapers:setSizeMode(mode)
    if mode == self.size_mode then return end
    self.size_mode = mode
    self:safeSave()
    local has_built = self.missing < Core.BUILTIN_COUNT
    if has_built and Core.packCount(fileSize(self.paths.pack_file)) then
        self:ask(_("Make the built-in pictures again at this size?"), _("Redo them"), function()
            self:startFetch{ force = true }
        end, _("Later"))
    elseif has_built then
        self:message(_("The new size applies to pictures made from now on. To change the built-in ones, delete them and use Get missing."))
    end
end

function Wallpapers:getMenuItems()
    local items = {}
    table.insert(items, {
        text = _("Picture size: Fill the screen") .. (self.size_mode == "fill" and "  \u{2713}" or ""),
        callback = function() self:setSizeMode("fill") end,
    })
    table.insert(items, {
        text = _("Picture size: Sharp (2x)") .. (self.size_mode == "sharp" and "  \u{2713}" or ""),
        callback = function() self:setSizeMode("sharp") end,
    })
    table.insert(items, {
        text = _("Picture size: Smooth (whole picture)") .. (self.size_mode == "smooth" and "  \u{2713}" or ""),
        callback = function() self:setSizeMode("smooth") end,
    })
    if self.missing > 0 and #self.names > 0 then
        table.insert(items, { text = _("Get missing built-in wallpapers"), callback = function() self:startFetch{} end })
    end
    table.insert(items, { text = _("Stop using wallpapers"), callback = function() self:stopUsing() end })
    table.insert(items, { text = _("Look in the folder again"), callback = function()
        self:scan()
        self:refreshStatus()
        self:refresh()
    end })
    table.insert(items, { text = _("How wallpapers work"), callback = function()
        UIManager:show(TextViewer:new{ title = _("Wallpapers"), text = HOW_IT_WORKS })
    end })
    return items
end

function Wallpapers:onCloseWidget()
    self._closed = true
    for _i, t in pairs(self.thumbs or {}) do if t.bb then t.bb:free() end end
    self.thumbs = {}
    GameScreen.onCloseWidget(self)
end

return Wallpapers
