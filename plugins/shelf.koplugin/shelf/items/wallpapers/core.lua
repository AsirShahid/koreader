--[[--
Wallpapers core: the decisions that need no screen, no files and no KOReader, ported from CrossPlay's
WallpapersCore.cpp (names, ordering, what a tap on a cell means, delete wording, free-space rule, the
pack format) and adapted from the X4's sleep-screen modes to KOReader's screensaver settings.

How the sleep screen is driven here (the C++ copies a picture to /sleep.bmp or a set to /.sleep):

  * <storage>/wallpapers/            the library: every picture the user can choose from
  * <storage>/wallpapers/.sleep/     copies of the chosen pictures. One file: that picture every sleep.
                                     Two or more: they take turns.
  * screensaver_type = "random_image", screensaver_dir = that folder, screensaver_show_message = false,
    and (two or more) screensaver_cycle_images_alphabetically = true so they take turns in order.

The copies are self-contained, as on the X4: deleting a picture from the library leaves it on the sleep
screen until another is chosen.
]]

local Core = {}

-- ---------------------------------------------------------------------------
-- The built-in set and the pack format
-- ---------------------------------------------------------------------------

Core.PACK_URL = "https://github.com/ma-r-s/crossplay/releases/download/wallpapers/wallpapers.dat"

-- Every device wallpaper in the pack is exactly this size: 480x800, 1 bit, uncompressed, 62 byte header.
-- The pack is a bare concatenation: image i (0-based) starts at i * IMAGE_BYTES, nothing carries a name.
Core.IMAGE_BYTES = 48062
Core.SRC_W, Core.SRC_H = 480, 800

-- The order IS the contract: image i is called BUILTINS[i + 1]. Same table and names as the C++
-- (full name, then a shorter name for a narrow cell).
Core.BUILTINS = {
    { "bauhaus", "Bauhaus", "Bauhaus" },
    { "bulge", "Bulge", "Bulge" },
    { "celestial", "Celestial Chart", "Celestial" },
    { "checker", "Checker", "Checker" },
    { "cubes", "Cubes", "Cubes" },
    { "dragonflies", "Dragonflies", "Dragonflies" },
    { "durer-eden", "Duerer: Adam and Eve", "Adam and Eve" },
    { "durer-horsemen", "Duerer: Four Horsemen", "Four Horsemen" },
    { "halftone", "Halftone", "Halftone" },
    { "hatch", "Hatch", "Hatch" },
    { "herringbone", "Herringbone", "Herringbone" },
    { "houndstooth", "Houndstooth", "Houndstooth" },
    { "orb", "Orb", "Orb" },
    { "ornament", "Ornament", "Ornament" },
    { "penrose", "Penrose", "Penrose" },
    { "rings", "Rings", "Rings" },
    { "sunburst", "Sunburst", "Sunburst" },
    { "topography", "Topography", "Topography" },
    { "truchet", "Truchet", "Truchet" },
    { "vortex", "Vortex", "Vortex" },
    { "waves", "Waves", "Waves" },
}
Core.BUILTIN_COUNT = 21

local BUILTIN_BY_STEM = {}
for i, e in ipairs(Core.BUILTINS) do BUILTIN_BY_STEM[e[1]] = i end

--- Stem (file name without extension) of built-in `index` (1-based), or "".
function Core.builtInStem(index)
    local e = Core.BUILTINS[index]
    return e and e[1] or ""
end

--- Number of whole images in a pack of `size` bytes, or nil when the size cannot be a pack.
function Core.packCount(size)
    if type(size) ~= "number" or size < Core.IMAGE_BYTES or size % Core.IMAGE_BYTES ~= 0 then return nil end
    return math.floor(size / Core.IMAGE_BYTES)
end

--- Stem for pack image `index` (1-based). Images past the table get a plain numbered name.
function Core.packStem(index)
    return Core.builtInStem(index) ~= "" and Core.builtInStem(index) or string.format("wallpaper-%02d", index)
end

--- Bytes of the pack up to which image `index` (1-based) starts.
function Core.packOffset(index) return (index - 1) * Core.IMAGE_BYTES end

-- ---------------------------------------------------------------------------
-- File names
-- ---------------------------------------------------------------------------

local EXTENSIONS = { png = true, jpg = true, jpeg = true, bmp = true, gif = true }
Core.EXTENSIONS = EXTENSIONS

local function stemOf(file)
    local dot = file:match("^.*()%.")
    if dot and dot > 1 then return file:sub(1, dot - 1) end
    return file
end

--- A picture the library lists: an image file whose name does not start with a dot.
function Core.isSupportedWallpaper(name)
    if type(name) ~= "string" or name == "" or name:sub(1, 1) == "." then return false end
    local stem, ext = name:match("^(.-)%.([^.]*)$")
    if not stem or stem == "" then return false end
    return EXTENSIONS[ext:lower()] == true
end

--- Is this file one of the built-in set? (Matches on the stem, like the C++.)
function Core.isBuiltInFile(file)
    return BUILTIN_BY_STEM[stemOf(file)] ~= nil
end

--- The name drawn under a thumbnail: { full, brief }. Built-ins have real names; anything else
-- keeps its own name without the extension.
function Core.displayName(file)
    local stem = stemOf(file)
    local i = BUILTIN_BY_STEM[stem]
    if i then return { full = Core.BUILTINS[i][2], brief = Core.BUILTINS[i][3] } end
    return { full = stem, brief = stem }
end

--- Sort order: the user's own pictures first, then the built-ins, each alphabetical.
function Core.sortsBefore(a, b)
    local ab, bb = Core.isBuiltInFile(a), Core.isBuiltInFile(b)
    if ab ~= bb then return not ab end
    -- A number in the name counts as a number: "Pokemon 9 Snorlax" before "Pokemon 10 Piplup", not after it,
    -- now that the shipped set runs past nine.
    local ap, an = a:match("^(.-)(%d+)")
    local bp, bn = b:match("^(.-)(%d+)")
    if ap and bp and ap == bp and an and bn and an ~= bn then
        local na, nb = tonumber(an), tonumber(bn)
        if na and nb and na ~= nb then return na < nb end
    end
    return a < b
end

--- FAT matches names without regard to case, so the picker does too.
function Core.sameFileName(a, b) return a:lower() == b:lower() end

--- A library file name not yet taken by any of `existing`: "photo.jpg" then "photo-2.jpg", "photo-3.jpg"...
function Core.uniqueName(wanted, existing)
    local function taken(n)
        for _i, e in ipairs(existing) do if Core.sameFileName(e, n) then return true end end
        return false
    end
    if not taken(wanted) then return wanted end
    local stem, ext = wanted:match("^(.*)(%.[^.]*)$")
    stem, ext = stem or wanted, ext or ""
    local n = 2
    while taken(stem .. "-" .. n .. ext) do n = n + 1 end
    return stem .. "-" .. n .. ext
end

-- ---------------------------------------------------------------------------
-- Selection: what a tap means, and the membership of the chosen set
-- ---------------------------------------------------------------------------

--- What a tap on a wallpaper cell means. A hold always opens the sheet; while choosing, a tap toggles;
-- with a live set (two or more) a tap opens the set for editing with that tile toggled and never
-- collapses it; tapping the picture already in use does nothing unless the settings block it from
-- reaching the sleep screen (then it re-applies).
-- @treturn string "none" | "set" | "sheet" | "toggle"
function Core.cellAction(held, choosing, index, activeIndex, chosenCount, sleepBlocked)
    if not index or index < 1 then return "none" end
    if held then return "sheet" end
    if choosing then return "toggle" end
    if chosenCount >= 2 then return "toggle" end
    if index == activeIndex and not sleepBlocked then return "none" end
    return "set"
end

--- The shape the sleep folder must have for `n` chosen pictures.
-- @treturn string "none" | "single" | "set"
function Core.shapeFor(n)
    if n <= 0 then return "none" elseif n == 1 then return "single" end
    return "set"
end

--- A new chosen list with `name` added, or removed when already there (case-insensitive).
function Core.toggled(chosen, name)
    local out, found = {}, false
    for _i, c in ipairs(chosen) do
        if Core.sameFileName(c, name) then found = true else out[#out + 1] = c end
    end
    if not found then out[#out + 1] = name end
    return out
end

function Core.contains(list, name)
    for _i, c in ipairs(list) do if Core.sameFileName(c, name) then return true end end
    return false
end

--- What to copy in and what to take out so the sleep folder holds exactly `want`.
-- @treturn table add (names in `want` but not in `have`)
-- @treturn table remove (names in `have` but not in `want`)
function Core.diff(have, want)
    local add, remove = {}, {}
    for _i, w in ipairs(want) do if not Core.contains(have, w) then add[#add + 1] = w end end
    for _i, h in ipairs(have) do if not Core.contains(want, h) then remove[#remove + 1] = h end end
    return add, remove
end

--- Delete confirmation wording. Two clauses, each conditional.
function Core.deleteConsequence(builtIn, isActive)
    local out
    if builtIn then
        out = "A built-in wallpaper. You can bring it back with Get missing."
    else
        out = "Your own picture. This is the only copy, so it cannot be undone."
    end
    if isActive then out = out .. " It stays on your sleep screen until you pick another." end
    return out
end

-- ---------------------------------------------------------------------------
-- Free space
-- ---------------------------------------------------------------------------

Core.CARD_FLOOR_BYTES = 12 * 1024 * 1024
-- A converted picture (screen-sized PNG) is a few hundred KB; this is a deliberate over-estimate.
Core.PNG_ESTIMATE_BYTES = 500 * 1024
-- What must be free before fetching the set: the floor, the pack itself and every picture converted.
Core.PACK_FLOOR_BYTES = Core.CARD_FLOOR_BYTES + Core.IMAGE_BYTES * Core.BUILTIN_COUNT + Core.PNG_ESTIMATE_BYTES * Core.BUILTIN_COUNT
-- What must be free before copying one more picture into the sleep folder.
Core.ADD_FLOOR_BYTES = Core.CARD_FLOOR_BYTES + Core.PNG_ESTIMATE_BYTES

--- "ok", "full" or "unknown". An unanswered question is never read as "empty".
function Core.roomFor(free_bytes, floor_bytes)
    if type(free_bytes) ~= "number" then return "unknown" end
    return free_bytes >= floor_bytes and "ok" or "full"
end

-- ---------------------------------------------------------------------------
-- The grid: pages
-- ---------------------------------------------------------------------------

--- Pages needed for `specials` chrome tiles plus `library` pictures, `per_page` cells per page.
function Core.pageCountFor(specials, library, per_page)
    if per_page <= 0 then return 1 end
    local tiles = specials + library
    if tiles <= 0 then return 1 end
    return math.floor((tiles + per_page - 1) / per_page)
end

function Core.clampPage(page, pages)
    if page < 1 then return 1 end
    if page > pages then return pages end
    return page
end

-- ---------------------------------------------------------------------------
-- Sleep screen settings (KOReader's screensaver_* keys)
-- ---------------------------------------------------------------------------

-- The settings this app changes; the old values are remembered so "Stop using wallpapers" can put them back.
Core.SETTING_KEYS = { "screensaver_type", "screensaver_dir", "screensaver_show_message",
                      "screensaver_cycle_images_alphabetically", "screensaver_images_crop_to_fit" }

local TYPE_NAME = {
    cover = "Book cover",
    document_cover = "Custom image",
    random_image = "Another folder",
    readingprogress = "Reading progress",
    bookstatus = "Book status",
    disable = "As-is",
}

--- Name of a screensaver_type for a sentence.
function Core.typeName(t) return TYPE_NAME[t] or "Another mode" end

--- Does the sleep screen draw our folder? "always", "message_over" (a sleep message is drawn on top of
-- the picture) or "blocked" (the sleep screen is set to something else).
-- @param s table with screensaver_type, screensaver_dir, screensaver_show_message
function Core.reachOf(s, sleep_dir)
    if s.screensaver_type ~= "random_image" or s.screensaver_dir ~= sleep_dir then return "blocked" end
    if s.screensaver_show_message then return "message_over" end
    return "always"
end

function Core.reachHint(reach)
    if reach == "message_over" then return "A sleep message shows over it." end
    if reach == "blocked" then return "Sleep screen is set to something else." end
    return nil
end

--- What the settings must become to show `n` chosen pictures from `sleep_dir`.
-- Returns { values = {key = value...}, tookOver, previousName, clearedMessage }.
function Core.choiceFor(s, sleep_dir, n)
    local ours = s.screensaver_type == "random_image" and s.screensaver_dir == sleep_dir
    local values = {
        screensaver_type = "random_image",
        screensaver_dir = sleep_dir,
        screensaver_show_message = false,
        -- A picture of another shape fills the screen (cropped) instead of sitting between bars (Asir, Dec 14:
        -- "Wallpapers should fit the screen properly"). The built-ins are made screen-sized already.
        screensaver_images_crop_to_fit = true,
    }
    if n >= 2 then values.screensaver_cycle_images_alphabetically = true end
    local choice = {
        values = values,
        tookOver = not ours and s.screensaver_type ~= nil and s.screensaver_type ~= "random_image",
        previousName = Core.typeName(s.screensaver_type),
        clearedMessage = s.screensaver_show_message == true,
    }
    if not ours and s.screensaver_type == "random_image" then
        -- A random-image folder of their own: that is a takeover too.
        choice.tookOver = true
    end
    return choice
end

--- Line under the title after a selection: what changed behind the user's back.
function Core.afterSelectionLine(choice, reach)
    if choice.tookOver then
        if choice.clearedMessage then return "Now wallpapers, sleep message off." end
        return "Was " .. choice.previousName .. ", now wallpapers."
    end
    if choice.clearedMessage then return "Sleep message turned off." end
    return Core.reachHint(reach)
end

--- The hint line (the line under the title) for the picker. Ordered like the C++: a settings caveat,
-- then the set sentences, then what the last tap changed, then the plain instruction.
-- m: choosing, chosenCount, reach, ordered (pictures take turns in order), selectedThisSession, choice,
--    warning
function Core.hintLine(m)
    local n = m.chosenCount
    if n > 0 and m.reach ~= "always" then
        local hint = Core.reachHint(m.reach)
        if hint then return hint end
    end
    if m.choosing then
        if n <= 0 then return "Tap wallpapers to build a set." end
        if n == 1 then return "1 chosen. Pick another." end
        return n .. " chosen. Tap again to remove."
    end
    if n >= 2 then
        if m.ordered == false then return n .. " in the set, shown in any order. Tap to change." end
        return n .. " take turns. Tap to change."
    end
    if n == 1 and m.selectedThisSession and m.choice then
        local line = Core.afterSelectionLine(m.choice, m.reach)
        if line then return line end
    end
    if m.warning then return m.warning end
    if n == 0 then return "Tap one to set your sleep screen." end
    return "Tap Pick several to take turns."
end

-- ---------------------------------------------------------------------------
-- BMP (the pack's image format): 1 bit, bottom-up rows padded to 4 bytes, two palette entries
-- ---------------------------------------------------------------------------

local function u16(s, p) local a, b = s:byte(p, p + 1) return a + b * 256 end
local function u32(s, p) local a, b, c, d = s:byte(p, p + 3) return a + b * 256 + c * 65536 + d * 16777216 end
local function i32(s, p) local v = u32(s, p) if v >= 2147483648 then v = v - 4294967296 end return v end

--- Reads the header of a BMP held in a string. Returns a table or nil plus the reason. Only what the pack
-- uses is accepted: 1 bit per pixel, no compression.
function Core.parseBmp(data)
    if type(data) ~= "string" or #data < 62 then return nil, "too short to be a bitmap" end
    if data:sub(1, 2) ~= "BM" then return nil, "not a bitmap" end
    local offset = u32(data, 11)
    local header = u32(data, 15)
    if header < 40 then return nil, "unsupported bitmap header" end
    local w, h = i32(data, 19), i32(data, 23)
    local bpp, comp = u16(data, 29), u32(data, 31)
    if bpp ~= 1 or comp ~= 0 then return nil, "not a plain 1-bit bitmap" end
    if w <= 0 or h == 0 then return nil, "bad size" end
    local topdown = h < 0
    if topdown then h = -h end
    local rowbytes = math.floor((w + 31) / 32) * 4
    if #data < offset + rowbytes * h then return nil, "bitmap data is cut short" end
    -- Palette: entry 0 is the colour of a 0 bit, entry 1 of a 1 bit (BGRA). Pack images are black/white.
    local function lum(p)
        local b, g, r = data:byte(p, p + 2)
        return math.floor((r * 299 + g * 587 + b * 114) / 1000)
    end
    local pal = 14 + header
    local c0, c1 = 0, 255
    if #data >= pal + 8 then c0, c1 = lum(pal + 1), lum(pal + 5) end
    return { width = w, height = h, offset = offset, rowbytes = rowbytes, topdown = topdown, black = c0, white = c1 }
end

return Core
