--[[--
Little-endian reading and writing on Lua strings, and the byte sources the deck files are read through.

Pure LuaJIT (ffi only). A source is any table with :read(offset, length) -> string or nil (nil means
"did not read length bytes", never a short read), :size(), and for writable ones :write(offset, str)
and :flush(). This mirrors CrossPlay's ByteSource, so tests can use in-memory strings and counted reads.
]]

local ffi = require("ffi")

local B = {}

local f32 = ffi.new("float[1]")
local f32bytes = ffi.cast("uint8_t*", f32)
local i64 = ffi.new("int64_t[1]")
local i64bytes = ffi.cast("uint8_t*", i64)
local sbyte, schar = string.byte, string.char

function B.u8(s, o) return sbyte(s, o + 1) end

function B.u16(s, o)
    local a, b = sbyte(s, o + 1, o + 2)
    return a + b * 256
end

function B.i16(s, o)
    local v = B.u16(s, o)
    return v >= 32768 and v - 65536 or v
end

function B.u32(s, o)
    local a, b, c, d = sbyte(s, o + 1, o + 4)
    return a + b * 256 + c * 65536 + d * 16777216
end

function B.i32(s, o)
    local v = B.u32(s, o)
    return v >= 2147483648 and v - 4294967296 or v
end

--- Signed 64-bit as a Lua number (exact below 2^53, which covers Anki ids and millisecond times).
function B.i64(s, o)
    for i = 0, 7 do i64bytes[i] = sbyte(s, o + 1 + i) end
    return tonumber(i64[0])
end

function B.f32(s, o)
    for i = 0, 3 do f32bytes[i] = sbyte(s, o + 1 + i) end
    return f32[0]
end

function B.pu8(v) return schar(v % 256) end
function B.pu16(v) v = v % 65536; return schar(v % 256, math.floor(v / 256)) end
function B.pi16(v) return B.pu16(v < 0 and v + 65536 or v) end
function B.pu32(v)
    v = v % 4294967296
    return schar(v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216))
end
function B.pi32(v) return B.pu32(v < 0 and v + 4294967296 or v) end
function B.pi64(v)
    i64[0] = v
    return ffi.string(i64bytes, 8)
end
function B.pf32(v)
    f32[0] = v
    return ffi.string(f32bytes, 4)
end

-- Sources ------------------------------------------------------------------

local FileSource = {}
FileSource.__index = FileSource

--- Opens path. mode "rb" (read only), "r+b" (read and write in place), "create" (r+b, or new file).
function B.openFile(path, mode)
    local fh
    if mode == "create" then
        fh = io.open(path, "r+b") or io.open(path, "w+b")
    else
        fh = io.open(path, mode or "rb")
    end
    if not fh then return nil end
    local size = fh:seek("end")
    return setmetatable({ fh = fh, path = path, len = size, reads = 0 }, FileSource)
end

function FileSource:size() return self.len end

function FileSource:read(offset, length)
    if length == 0 then return "" end
    if offset < 0 or offset + length > self.len then return nil end
    self.reads = self.reads + 1
    self.fh:seek("set", offset)
    local s = self.fh:read(length)
    if not s or #s ~= length then return nil end
    return s
end

--- Writes in place, or at the end (offset == size) which grows the file.
function FileSource:write(offset, str)
    self.fh:seek("set", offset)
    local ok = self.fh:write(str)
    if not ok then return false end
    if offset + #str > self.len then self.len = offset + #str end
    return true
end

function FileSource:flush() self.fh:flush(); return true end

function FileSource:close()
    if self.fh then self.fh:close(); self.fh = nil end
end

local StringSource = {}
StringSource.__index = StringSource

--- An in-memory source (tests). Counts reads.
function B.stringSource(str)
    return setmetatable({ data = str, reads = 0 }, StringSource)
end

function StringSource:size() return #self.data end

function StringSource:read(offset, length)
    if length == 0 then return "" end
    if offset < 0 or offset + length > #self.data then return nil end
    self.reads = self.reads + 1
    return self.data:sub(offset + 1, offset + length)
end

function StringSource:write(offset, str)
    if offset > #self.data then return false end
    self.data = self.data:sub(1, offset) .. str .. self.data:sub(offset + #str + 1)
    return true
end

function StringSource:flush() return true end
function StringSource:close() end

return B
