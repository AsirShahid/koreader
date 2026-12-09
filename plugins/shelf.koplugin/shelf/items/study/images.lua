--[[--
The sentence photographs in images.dat, port of StudyImages.cpp. One-bit images up to 448x620, stored
row by row with byte-padded rows; a bit set means black. Read a band of rows at a time.
]]

local B = require("shelf/items/study/bytes")

local Images = {}
Images.__index = Images

Images.MAGIC = "XSTUDYI\0"
Images.VERSION = 1
Images.HEADER = 16
Images.ENTRY = 10
Images.MAX_WIDTH = 448
Images.MAX_HEIGHT = 620
Images.ROW_BYTES = 56
Images.BAND_ROWS = 16

--- Returns an Images object, or nil for a missing or malformed file (a deck simply has no photographs).
function Images.open(src)
    local size = src:size()
    if size < Images.HEADER then return nil end
    local h = src:read(0, Images.HEADER)
    if not h or h:sub(1, 8) ~= Images.MAGIC then return nil end
    if B.u16(h, 8) ~= Images.VERSION then return nil end
    local count = B.u32(h, 12)
    if count == 0 or count > 4000000 then return nil end
    if Images.HEADER + count * Images.ENTRY > size then return nil end
    return setmetatable({ src = src, count = count, size = size }, Images)
end

--- The entry for one note index (0-based) or nil when it has no picture or the entry is corrupt.
function Images:at(index)
    if index < 0 or index >= self.count then return nil end
    local e = self.src:read(Images.HEADER + index * Images.ENTRY, Images.ENTRY)
    if not e then return nil end
    local offset, width, height, stride = B.u32(e, 0), B.u16(e, 4), B.u16(e, 6), B.u16(e, 8)
    if width == 0 or height == 0 then return nil end
    if width > Images.MAX_WIDTH or height > Images.MAX_HEIGHT then return nil end
    if stride < math.floor((width + 7) / 8) or stride > Images.ROW_BYTES then return nil end
    if offset < Images.HEADER or offset + stride * height > self.size then return nil end
    return { offset = offset, width = width, height = height, stride = stride }
end

--- Reads up to BAND_ROWS rows from first_row. Returns (bytes string, rows) or nil, 0.
function Images:readBand(img, first_row)
    if not img or first_row < 0 or first_row >= img.height then return nil, 0 end
    local rows = math.min(img.height - first_row, Images.BAND_ROWS)
    local s = self.src:read(img.offset + first_row * img.stride, rows * img.stride)
    if not s then return nil, 0 end
    return s, rows
end

return Images
