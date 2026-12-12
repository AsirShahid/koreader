--[[--
xkcd core: the pack format, reading order and panning math, and the small pure helpers around the network.
Port of CrossPlay's XkcdCore (and the format in docs/apps/xkcd-pack-format.md). No KOReader requires;
LuaJIT's own `bit` and `ffi` only.

The pack (three files, written by tools_local/xkcd/build_pack.py):
  index.dat   16-byte header, then one fixed 40-byte record per comic, ascending by number
  images.dat  1-bit bitmaps end to end, MSB first, a SET bit is ink, rows padded to bytes
  text.dat    "title\0alt\0" per comic

What changes on the Verta: the X4 panel is 480 px wide, so the pack stores pictures for 480 px, a few
turned on their side. Here the screen is 1072 px, so `toGray` turns sideways pictures upright again,
and the viewing maths (`newLayout`, `stepForward`, ...) work in scaled screen pixels, with as many
columns as the wider pictures need (usually one). Panels, even spacing and gap snapping are the C++ rules.
]]

local bit = require("bit")
local ffi = require("ffi")

local Core = {}

Core.MAGIC = 0x44434B58 -- "XKCD" little-endian
Core.VERSION = 3
Core.HEADER_BYTES = 16
Core.RECORD_BYTES = 40
Core.PANEL_WIDTH = 480
Core.COLUMN_OVERLAP = 48
Core.COLUMN_STEP = Core.PANEL_WIDTH - Core.COLUMN_OVERLAP
Core.MAX_COLUMNS = 8
Core.MAX_ART_WIDTH = Core.COLUMN_STEP * Core.MAX_COLUMNS + Core.COLUMN_OVERLAP
Core.MAX_HEIGHT = 16384
Core.SIDEWAYS = 1

Core.PACK_BASE = "https://github.com/ma-r-s/crossplay/releases/download/xkcd-pack/"
Core.PACK_FILES = { "index.dat", "text.dat", "images.dat" }
Core.LATEST_URL = "https://xkcd.com/info.0.json"

function Core.infoUrl(num) return string.format("https://xkcd.com/%d/info.0.json", num) end

-- Bytes ---------------------------------------------------------------------------------------------

local byte, char = string.byte, string.char

local function rd16(s, p) return byte(s, p) + byte(s, p + 1) * 256 end
local function rd32(s, p) return byte(s, p) + byte(s, p + 1) * 256 + byte(s, p + 2) * 65536 + byte(s, p + 3) * 16777216 end
local function wr16(v) return char(v % 256, math.floor(v / 256) % 256) end
local function wr32(v)
    return char(v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216) % 256)
end
Core.rd16, Core.rd32, Core.wr16, Core.wr32 = rd16, rd32, wr16, wr32

--- A ByteSource over a string. read(offset, length) returns a string or nil (never a short read).
function Core.stringSource(str)
    return {
        size = function() return #str end,
        read = function(_, offset, length)
            if length == 0 then return "" end
            if offset < 0 or offset + length > #str then return nil end
            return str:sub(offset + 1, offset + length)
        end,
        close = function() end,
    }
end

--- A ByteSource over a file, opened once and read by seeking.
function Core.fileSource(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    return {
        size = function() return size end,
        read = function(_, offset, length)
            if length == 0 then return "" end
            if offset < 0 or offset + length > size then return nil end
            f:seek("set", offset)
            local data = f:read(length)
            if not data or #data ~= length then return nil end
            return data
        end,
        close = function() f:close() end,
    }
end

-- Records ---------------------------------------------------------------------------------------------

function Core.decodeRecord(rec, p)
    p = p or 1
    return {
        num = rd16(rec, p), width = rd16(rec, p + 2), height = rd16(rec, p + 4), stride = rd16(rec, p + 6),
        year = rd16(rec, p + 8), month = byte(rec, p + 10), day = byte(rec, p + 11),
        imageOffset = rd32(rec, p + 12), textOffset = rd32(rec, p + 16), flags = byte(rec, p + 20),
        overviewWidth = rd16(rec, p + 22), overviewHeight = rd16(rec, p + 24), overviewStride = rd16(rec, p + 26),
        overviewOffset = rd32(rec, p + 28),
    }
end

function Core.encodeRecord(c)
    return wr16(c.num) .. wr16(c.width or 0) .. wr16(c.height or 0) .. wr16(c.stride or 0) .. wr16(c.year or 0)
        .. char(c.month or 0, c.day or 0) .. wr32(c.imageOffset or 0) .. wr32(c.textOffset or 0)
        .. char(c.flags or 0, 0) .. wr16(c.overviewWidth or 0) .. wr16(c.overviewHeight or 0)
        .. wr16(c.overviewStride or 0) .. wr32(c.overviewOffset or 0) .. string.rep("\0", 8)
end

function Core.sideways(c) return bit.band(c.flags or 0, Core.SIDEWAYS) ~= 0 end

function Core.hasOverview(c)
    return (c.overviewWidth or 0) > 0 and (c.overviewHeight or 0) > 0 and (c.overviewStride or 0) > 0
end

--- A width of zero is how the index says "this slot is not filled in"; the offsets are meaningless then.
function Core.valid(c)
    if not (c.num > 0 and c.width > 0 and c.height > 0 and c.stride > 0 and c.width <= Core.MAX_ART_WIDTH
        and c.height <= Core.MAX_HEIGHT and c.stride >= math.floor((c.width + 7) / 8)) then
        return false
    end
    if not (c.width <= Core.PANEL_WIDTH or (c.width - Core.COLUMN_OVERLAP) % Core.COLUMN_STEP == 0) then return false end
    if Core.hasOverview(c) then
        if not (c.overviewWidth <= Core.PANEL_WIDTH and c.overviewHeight <= Core.MAX_HEIGHT
            and c.overviewStride >= math.floor((c.overviewWidth + 7) / 8)) then
            return false
        end
    end
    return true
end

-- Archive ---------------------------------------------------------------------------------------------

--- Parses the header. nil for a missing, truncated or wrong-version pack (not a crash: the app offers a download).
function Core.openArchive(index)
    local size = index:size()
    if size < Core.HEADER_BYTES then return nil end
    local head = index:read(0, Core.HEADER_BYTES)
    if not head then return nil end
    if rd32(head, 1) ~= Core.MAGIC then return nil end
    if rd16(head, 5) ~= Core.VERSION then return nil end
    local count = rd32(head, 9)
    local max_num = rd32(head, 13)
    local available = math.floor((size - Core.HEADER_BYTES) / Core.RECORD_BYTES)
    -- A count larger than the file holds is a card pulled mid-write.
    if count == 0 or count > available then return nil end
    return { count = count, maxNum = max_num, size = size }
end

--- The i'th record (1-based position) or nil.
function Core.archiveAt(archive, index, i)
    if i < 1 or i > archive.count then return nil end
    local rec = index:read(Core.HEADER_BYTES + (i - 1) * Core.RECORD_BYTES, Core.RECORD_BYTES)
    if not rec then return nil end
    local c = Core.decodeRecord(rec)
    if not Core.valid(c) then return nil end
    return c
end

--- Position of the first comic at or after `num` (count + 1 when none), or nil on a bad record.
function Core.lowerBound(archive, index, num)
    local lo, hi = 1, archive.count + 1
    while lo < hi do
        local mid = lo + math.floor((hi - lo) / 2)
        local c = Core.archiveAt(archive, index, mid)
        if not c then return nil end
        if c.num < num then lo = mid + 1 else hi = mid end
    end
    return lo
end

--- Position of comic `num`, or nil (404 is, famously, not a comic).
function Core.find(archive, index, num)
    local i = Core.lowerBound(archive, index, num)
    if not i or i > archive.count then return nil end
    local c = Core.archiveAt(archive, index, i)
    if c and c.num == num then return i, c end
    return nil
end

local function readString(text, offset, which, cap)
    local size = text:size()
    if offset >= size then return "" end
    local pos, seen, out = offset, 0, {}
    while pos < size do
        local want = math.min(128, size - pos)
        local buf = text:read(pos, want)
        if not buf then break end
        for i = 1, #buf do
            local b = byte(buf, i)
            if b == 0 then
                if seen == which then return table.concat(out) end
                seen = seen + 1
            elseif seen == which and #out < cap - 1 then
                out[#out + 1] = char(b)
            end
        end
        pos = pos + want
    end
    return table.concat(out)
end

--- The comic's title (truncated to cap - 1 bytes, like the C++ buffer).
function Core.readTitle(text, c, cap) return readString(text, c.textOffset, 0, cap or 64) end
--- The alt text: the joke behind the hover on the website.
function Core.readAlt(text, c, cap) return readString(text, c.textOffset, 1, cap or 512) end

-- Renditions --------------------------------------------------------------------------------------------

Core.ART, Core.WHOLE = "art", "whole"

--- The image for a lens. "whole" falls back to the page rendition when the comic has no overview.
function Core.renditionFor(c, lens)
    local whole = lens == Core.WHOLE and Core.hasOverview(c)
    local r = {
        width = whole and c.overviewWidth or c.width,
        height = whole and c.overviewHeight or c.height,
        stride = whole and c.overviewStride or c.stride,
        offset = whole and c.overviewOffset or c.imageOffset,
        sideways = Core.sideways(c),
    }
    r.bytes = r.stride * r.height
    return r
end

-- Gaps in the artwork -----------------------------------------------------------------------------------

Core.GAP_INK_PERCENT = 3
Core.GAP_INK_FLOOR = 12
Core.MIN_GUTTER_ROWS = 4
Core.GUTTER_PAD = 6
Core.SNAP_TOLERANCE_NUM = 1
Core.SNAP_TOLERANCE_DEN = 5
assert(Core.SNAP_TOLERANCE_NUM * 2 < Core.SNAP_TOLERANCE_DEN, "the snap tolerance must be under half a viewport")

local BITS = {}
for i = 0, 255 do
    local n, v = 0, i
    while v > 0 do n = n + (v % 2); v = math.floor(v / 2) end
    BITS[i] = n
end

--- Ink pixels in [0, width) of a packed row (a string). Bits past the width are padding and never counted.
function Core.rowInk(row, width)
    if not row or width <= 0 then return 0 end
    local ink = 0
    local full = math.floor(width / 8)
    for b = 1, full do ink = ink + BITS[byte(row, b)] end
    local rest = width % 8
    if rest ~= 0 then
        local masked = bit.band(byte(row, full + 1), bit.band(bit.lshift(0xFF, 8 - rest), 0xFF))
        ink = ink + BITS[masked]
    end
    return ink
end

--- Whether the row carries little enough ink to be a gap worth stopping at.
function Core.rowIsGap(row, width)
    if not row or width <= 0 then return true end
    local budget = math.floor(width * Core.GAP_INK_PERCENT / 100)
    if budget < Core.GAP_INK_FLOOR then budget = Core.GAP_INK_FLOOR end
    return Core.rowInk(row, width) <= budget
end

--- Gap flags for every row of an unpacked gray picture (cdata uint8_t, `stride` bytes per row; ink is below 128).
-- Same budget rule as rowIsGap. Table, 1-based, true = gap.
function Core.grayGapFlags(gray, width, height, stride)
    stride = stride or width
    local budget = math.max(math.floor(width * Core.GAP_INK_PERCENT / 100), Core.GAP_INK_FLOOR)
    local flags = {}
    for y = 0, height - 1 do
        local row = gray + y * stride
        local ink = 0
        for x = 0, width - 1 do
            if row[x] < 128 then ink = ink + 1 end
        end
        flags[y + 1] = ink <= budget
    end
    return flags
end

--- Gap flags for every source row of a packed image (table, 1-based, true = gap).
function Core.gapFlags(data, width, height, stride)
    local flags = {}
    for y = 1, height do
        flags[y] = Core.rowIsGap(data:sub((y - 1) * stride + 1, y * stride), width)
    end
    return flags
end

-- Turning a pack picture into pixels --------------------------------------------------------------------

local EXPAND
local function expandTable()
    if EXPAND then return EXPAND end
    EXPAND = ffi.new("uint8_t[2048]")
    for v = 0, 255 do
        for b = 0, 7 do
            EXPAND[v * 8 + b] = bit.band(bit.rshift(v, 7 - b), 1) == 1 and 0x00 or 0xFF -- ink is black on white
        end
    end
    return EXPAND
end

--[[--
Unpacks a 1-bit picture to 8-bit gray (0 = ink, 255 = paper). A sideways picture is stored turned a quarter
turn clockwise (its left-to-right is the stored top-to-bottom, its top-to-bottom the stored right-to-left);
it is turned back so the result is the comic as drawn.
@treturn cdata,number,number  uint8_t[w*h] (row-major, no padding), width, height
]]
function Core.toGray(data, width, height, stride, sideways)
    local ex = expandTable()
    local src = ffi.cast("const uint8_t*", data)
    local row_bytes = math.floor((width + 7) / 8)
    local stored = ffi.new("uint8_t[?]", (width + 8) * height)
    local sw = width + 8
    for y = 0, height - 1 do
        local dst = stored + y * sw
        local base = y * stride
        for b = 0, row_bytes - 1 do
            ffi.copy(dst + b * 8, ex + src[base + b] * 8, 8)
        end
    end
    if not sideways then
        local out = ffi.new("uint8_t[?]", width * height)
        for y = 0, height - 1 do ffi.copy(out + y * width, stored + y * sw, width) end
        return out, width, height
    end
    -- comic (x, y) = stored (width - 1 - y, x); the comic is `height` wide and `width` tall
    local ow, oh = height, width
    local out = ffi.new("uint8_t[?]", ow * oh)
    for y = 0, oh - 1 do
        local sx = width - 1 - y
        local dst = out + y * ow
        for x = 0, ow - 1 do dst[x] = stored[x * sw + sx] end
    end
    return out, ow, oh
end

-- Choosing a scale ---------------------------------------------------------------------------------------

--[[--
Showing a tall original whole. xkcd's lettering is about 13 px tall in the 1x pictures (measured on #3336
"Bank Exchange"), so at 1.8x on a 300 ppi screen capitals stay about 2 mm, the size of 10 pt book text.
An original that fits on one screen at that size or more is shown whole, not as overlapping parts.
]]
Core.MIN_WHOLE_SCALE_300PPI = 1.8

--- The smallest scale an original may be shrunk to so that it fits whole, on a screen of `dpi`.
function Core.minWholeScale(dpi)
    return Core.MIN_WHOLE_SCALE_300PPI * (tonumber(dpi) or 300) / 300
end

--[[--
How big to draw a picture of w x h in a viewport of vw x vh. Wider than the viewport: 1:1 and pan across,
unless shrinking by up to a sixth buys the column away (a sliver of a column is not worth a tap). Narrower:
fill the width, using a whole-number scale (crisp dither) when that is two or more.
Pack pictures are 1-bit dither, which is only crisp at whole-number scales; original pictures are gray and
scale smoothly.
@treturn number,boolean  scale, crisp (whole-number nearest-neighbour)
]]
function Core.chooseScale(w, h, vw, vh, opts)
    opts = opts or {}
    local s
    local crisp = false
    if w > vw then
        if w <= vw * 7 / 6 then s = vw / w else s = 1 end
        if opts.smooth then s = vw / w end
    else
        local fit = vw / w
        if opts.smooth then
            s = math.min(fit, opts.max_scale or 3)
        elseif fit >= 2 then
            s = math.floor(fit)
            crisp = true
        else
            s = fit
        end
    end
    -- A picture that only just overflows the height shrinks to fit rather than gaining a panel.
    if h * s > vh and h * s <= vh * 7 / 6 and w * (vh / h) <= vw then
        s = vh / h
        crisp = false
    end
    -- opts.min_whole: one that still overflows is drawn whole on one screen when that keeps it at least this
    -- big (originals: Core.minWholeScale), instead of being cut into overlapping parts.
    if opts.min_whole and h * s > vh then
        local page = math.min(vw / w, vh / h)
        if page >= opts.min_whole then
            s = page
            crisp = false
        end
    end
    if s == 1 then crisp = true end
    return s, crisp
end

-- Panels: even spacing, gap snapping -------------------------------------------------------------------

local function maxScroll(Hs, vh) return math.max(0, Hs - vh) end
Core.maxScroll = maxScroll

--- How many panels down the picture splits into (at least 1).
function Core.rowsIn(Hs, vh)
    local travel = maxScroll(Hs, vh)
    if travel <= 0 then return 1 end
    local stride = math.max(1, math.floor(vh / 2))
    return 1 + math.ceil(travel / stride)
end

--- Where panel `row` (0-based) starts before snapping; panel 0 is 0 and the last is exactly flush.
function Core.evenTargetY(Hs, vh, row)
    local rows, travel = Core.rowsIn(Hs, vh), maxScroll(Hs, vh)
    if rows <= 1 or travel <= 0 or row <= 0 then return 0 end
    if row >= rows - 1 then return travel end
    return math.floor(travel * row / (rows - 1))
end

--- The rows a step to panel `row` will consult: first (0-based) and count, or 0, 0.
function Core.gapWindowFor(Hs, vh, row)
    local tol = math.floor(vh * Core.SNAP_TOLERANCE_NUM / Core.SNAP_TOLERANCE_DEN)
    local target = Core.evenTargetY(Hs, vh, row)
    local lo = target - tol + Core.GUTTER_PAD - Core.MIN_GUTTER_ROWS
    local hi = target + tol + Core.GUTTER_PAD
    if lo < 0 then lo = 0 end
    if hi > Hs - 1 then hi = Hs - 1 end
    if hi < lo then return 0, 0 end
    return lo, hi - lo + 1
end

function Core.gapRowsFor(vh)
    return 2 * math.floor(vh * Core.SNAP_TOLERANCE_NUM / Core.SNAP_TOLERANCE_DEN) + Core.GUTTER_PAD + Core.MIN_GUTTER_ROWS + 1
end

-- isGap(y) -> true/false for a 0-based row y (nil means "unknown": no snapping).
local function snapToGap(Hs, vh, target, isGap)
    if not isGap then return target end
    local tol = math.floor(vh * Core.SNAP_TOLERANCE_NUM / Core.SNAP_TOLERANCE_DEN)
    local first = math.max(0, target - tol + Core.GUTTER_PAD - Core.MIN_GUTTER_ROWS)
    local last = math.min(Hs - 1, target + tol + Core.GUTTER_PAD)
    local best, best_dist, run = target, nil, 0
    for y = first, last do
        if isGap(y) then
            run = run + 1
        else
            if run >= Core.MIN_GUTTER_ROWS then
                local landing = y - Core.GUTTER_PAD
                if landing < 0 then landing = 0 end
                local d = math.abs(landing - target)
                if d <= tol and (best_dist == nil or d < best_dist) then
                    best_dist = d
                    best = landing
                end
            end
            run = 0
        end
    end
    return best
end

--- Where panel `row` actually starts: its even target pulled onto a gap when one is close enough.
-- The two ends are never pulled, so the comic still finishes flush.
function Core.scrollYFor(Hs, vh, row, isGap)
    local travel = maxScroll(Hs, vh)
    if travel <= 0 then return 0 end
    local rows = Core.rowsIn(Hs, vh)
    if row <= 0 then return 0 end
    if row >= rows - 1 then return travel end
    local y = snapToGap(Hs, vh, Core.evenTargetY(Hs, vh, row), isGap)
    if y < 0 then y = 0 end
    if y > travel then y = travel end
    return y
end

-- Layout and the walk ------------------------------------------------------------------------------------

--- The grid a scaled picture (Ws x Hs) makes in a viewport (vw x vh): columns across, panels down.
function Core.newLayout(Ws, Hs, vw, vh, overlap)
    overlap = overlap or math.floor(vw / 12)
    local cols = 1
    if Ws > vw then cols = 1 + math.ceil((Ws - vw) / math.max(1, vw - overlap)) end
    return { Ws = Ws, Hs = Hs, vw = vw, vh = vh, cols = cols, rows = Core.rowsIn(Hs, vh) }
end

--- Left edge (scaled px) of column `col` (0-based): evenly spread so the last column ends flush.
function Core.columnX(L, col)
    if L.cols <= 1 then return 0 end
    return math.floor((L.Ws - L.vw) * col / (L.cols - 1) + 0.5)
end

function Core.startPos() return { col = 0, row = 0, scrollY = 0 } end

function Core.endPos(L)
    return { col = L.cols - 1, row = L.rows - 1, scrollY = Core.evenTargetY(L.Hs, L.vh, L.rows - 1) }
end

function Core.canStepForward(L, pos) return pos.col < L.cols - 1 or pos.row + 1 < L.rows end
function Core.canStepBack(L, pos) return pos.col > 0 or pos.row > 0 end

--- One view forward in reading order: across the columns of the band, then down and back to the left.
function Core.stepForward(L, pos, isGap)
    local nxt = { col = pos.col, row = pos.row, scrollY = pos.scrollY }
    if pos.col < L.cols - 1 then
        nxt.col = pos.col + 1
    elseif pos.row + 1 < L.rows then
        nxt.col = 0
        nxt.row = pos.row + 1
        nxt.scrollY = Core.scrollYFor(L.Hs, L.vh, nxt.row, isGap)
    end
    return nxt
end

function Core.stepBack(L, pos, isGap)
    local prev = { col = pos.col, row = pos.row, scrollY = pos.scrollY }
    if pos.col > 0 then
        prev.col = pos.col - 1
    elseif pos.row > 0 then
        prev.row = pos.row - 1
        prev.col = L.cols - 1
        prev.scrollY = Core.scrollYFor(L.Hs, L.vh, prev.row, isGap)
    end
    return prev
end

--- The same part of the comic in another rendition (scroll offset scaled by the ratio of heights).
function Core.mapAcross(from_L, to_L, pos)
    local out = Core.startPos()
    local from_travel, to_travel = maxScroll(from_L.Hs, from_L.vh), maxScroll(to_L.Hs, to_L.vh)
    if to_travel > 0 and from_L.Hs > 0 then
        local y = math.max(0, math.min(pos.scrollY, from_travel))
        local scaled = math.floor(y * to_L.Hs / from_L.Hs)
        local row = 0
        if to_L.rows > 1 then row = math.floor((scaled * (to_L.rows - 1) + to_travel / 2) / to_travel) end
        row = math.max(0, math.min(row, to_L.rows - 1))
        out.row = row
        out.scrollY = Core.evenTargetY(to_L.Hs, to_L.vh, row)
    end
    return out
end

-- Search ---------------------------------------------------------------------------------------------------

function Core.foldChar(c) return c:lower() end

--- Case-insensitive substring match (an empty needle matches everything).
function Core.titleMatches(title, needle)
    if not title or not needle then return false end
    if needle == "" then return true end
    return title:lower():find(needle:lower(), 1, true) ~= nil
end

-- Live comic metadata ---------------------------------------------------------------------------------------

--- From the decoded JSON of https://xkcd.com/<n>/info.0.json. Returns nil, reason when it has no artwork.
function Core.parseInfo(t)
    if type(t) ~= "table" then return nil, "unreadable" end
    local num = tonumber(t.num)
    if not num or num <= 0 then return nil, "unreadable" end
    local img = type(t.img) == "string" and t.img or ""
    if img == "" then return nil, string.format("#%d has no artwork", num) end
    local function flat(s) return (tostring(s or ""):gsub("[\t\r\n]+", " ")) end
    local title = type(t.safe_title) == "string" and t.safe_title ~= "" and t.safe_title or t.title
    return {
        num = num, title = flat(title), alt = flat(t.alt), img = img,
        year = tonumber(t.year) or 0, month = tonumber(t.month) or 0, day = tonumber(t.day) or 0,
    }
end

--- The numbers an update has to fetch: have_max + 1 .. latest, skipping 404 (not a comic, and that is the joke).
function Core.missingNumbers(have_max, latest)
    local list = {}
    for n = have_max + 1, latest do
        if n ~= 404 then list[#list + 1] = n end
    end
    return list
end

--- "2026-12-07"
function Core.dateText(c)
    if (c.year or 0) == 0 then return "" end
    return string.format("%04d-%02d-%02d", c.year, c.month or 0, c.day or 0)
end

-- Downloading the pack in resumable chunks --------------------------------------------------------------------

--- "bytes 0-1048575/139590525" -> first, last, total
function Core.parseContentRange(value)
    if type(value) ~= "string" then return nil end
    local first, last, total = value:match("bytes%s+(%d+)%-(%d+)/(%d+)")
    if not first then return nil end
    return tonumber(first), tonumber(last), tonumber(total)
end

--- The next Range to ask for given how many bytes are already on disk: first, last (inclusive), or nil when done.
function Core.nextChunk(have, total, chunk)
    if total and have >= total then return nil end
    local last = have + chunk - 1
    if total and last > total - 1 then last = total - 1 end
    return have, last
end

-- Read marks and favourites -----------------------------------------------------------------------------------

Core.READ_BYTES = 1024 -- one bit per comic number, up to 8191

function Core.newReadBits() return { bytes = {}, count = 0 } end

function Core.isRead(bits, num)
    local b = bits.bytes[math.floor(num / 8)]
    return b ~= nil and bit.band(bit.rshift(b, num % 8), 1) == 1
end

function Core.markRead(bits, num)
    local idx = math.floor(num / 8)
    if idx < 0 or idx >= Core.READ_BYTES then return false end
    local b = bits.bytes[idx] or 0
    local mask = bit.lshift(1, num % 8)
    if bit.band(b, mask) ~= 0 then return false end
    bits.bytes[idx] = bit.bor(b, mask)
    bits.count = bits.count + 1
    return true
end

function Core.serializeReadBits(bits)
    local out = {}
    for i = 0, Core.READ_BYTES - 1 do out[i + 1] = char(bits.bytes[i] or 0) end
    return table.concat(out)
end

function Core.parseReadBits(data)
    local bits = Core.newReadBits()
    for i = 0, math.min(#data, Core.READ_BYTES) - 1 do
        local b = byte(data, i + 1)
        if b ~= 0 then
            bits.bytes[i] = b
            bits.count = bits.count + BITS[b]
        end
    end
    return bits
end

--- favorites.txt: one comic number per line.
function Core.parseFavorites(text)
    local seen, list = {}, {}
    for line in (text or ""):gmatch("[^\r\n]+") do
        local n = tonumber(line:match("^%s*(%d+)%s*$"))
        if n and n > 0 and not seen[n] then
            seen[n] = true
            list[#list + 1] = n
        end
    end
    table.sort(list)
    return list
end

function Core.serializeFavorites(list)
    local out = {}
    for i, n in ipairs(list) do out[i] = tostring(n) end
    return table.concat(out, "\n") .. (#out > 0 and "\n" or "")
end

--- Toggles `num` in a sorted list. Returns the new list and whether it is now a favourite.
function Core.toggleFavorite(list, num)
    local out, found = {}, false
    for _i, n in ipairs(list) do
        if n == num then found = true else out[#out + 1] = n end
    end
    if not found then
        out[#out + 1] = num
        table.sort(out)
    end
    return out, not found
end

return Core
