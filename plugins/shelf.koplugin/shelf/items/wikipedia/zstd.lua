--[[--
zstd with a dictionary, for the Wikipedia pack's blocks (every frame was compressed with dict.zst).

KOReader's own ffi/zstd only decodes frames without a dictionary, so this binds three more entry points
of the same libzstd (ZSTD_createDDict, ZSTD_freeDDict, ZSTD_decompress_usingDDict) under private names
(asm labels), which cannot clash with the declarations ffi/zstd already made. The library is loaded
the way KOReader loads it (ffi.loadlib("zstd", "1"), which also covers the single-file builds); plain
LuaJIT falls back to libs/libzstd.so.1 so the core tests run without the UI.

    local Z = require("shelf/items/wikipedia/zstd")
    local dict = Z.dict(bytes)                  -- keep it; it is freed with the object
    local raw, err = Z.decompress(dict, frame, usize)
]]

local ffi = require("ffi")

local lib
do
    pcall(require, "ffi/loadlib")
    if ffi.loadlib then
        local ok, l = pcall(ffi.loadlib, "zstd", "1")
        if ok then lib = l end
    end
    if not lib then
        for _i, name in ipairs({ "libs/libzstd.so.1", "libzstd.so.1", "zstd" }) do
            local ok, l = pcall(ffi.load, name)
            if ok then lib = l break end
        end
    end
end

local ok_cdef, cdef_err = pcall(ffi.cdef, [[
void *wk_ZSTD_createDDict(const void *dict, size_t size) __asm__("ZSTD_createDDict");
size_t wk_ZSTD_freeDDict(void *ddict) __asm__("ZSTD_freeDDict");
void *wk_ZSTD_createDCtx(void) __asm__("ZSTD_createDCtx");
size_t wk_ZSTD_freeDCtx(void *dctx) __asm__("ZSTD_freeDCtx");
size_t wk_ZSTD_decompress_usingDDict(void *dctx, void *dst, size_t cap, const void *src, size_t size, const void *ddict) __asm__("ZSTD_decompress_usingDDict");
unsigned wk_ZSTD_isError(size_t code) __asm__("ZSTD_isError");
const char *wk_ZSTD_getErrorName(size_t code) __asm__("ZSTD_getErrorName");
]])
-- A second load of this module in one process re-declares the same names: harmless.
if not ok_cdef and not tostring(cdef_err):find("attempt to redefine") then
    error(cdef_err)
end

local Z = { available = lib ~= nil }

--- A dictionary object: { ddict = cdata, dctx = cdata }. Raises when zstd is missing.
function Z.dict(bytes)
    assert(lib, "zstd library not found")
    local ddict = lib.wk_ZSTD_createDDict(bytes, #bytes)
    assert(ddict ~= nil, "could not create the zstd dictionary")
    ddict = ffi.gc(ddict, lib.wk_ZSTD_freeDDict)
    local dctx = lib.wk_ZSTD_createDCtx()
    assert(dctx ~= nil, "could not create the zstd context")
    dctx = ffi.gc(dctx, lib.wk_ZSTD_freeDCtx)
    return { ddict = ddict, dctx = dctx }
end

--- Decompresses one frame. Returns the raw string, or nil and a reason.
-- `usize` is the expected raw size (from blocks.dir); a different size is a damaged block.
function Z.decompress(dict, frame, usize)
    local buf = ffi.new("uint8_t[?]", usize)
    local got = lib.wk_ZSTD_decompress_usingDDict(dict.dctx, buf, usize, frame, #frame, dict.ddict)
    if lib.wk_ZSTD_isError(got) ~= 0 then
        return nil, ffi.string(lib.wk_ZSTD_getErrorName(got))
    end
    if tonumber(got) ~= usize then
        return nil, string.format("decoded %d bytes, expected %d", tonumber(got), usize)
    end
    return ffi.string(buf, usize)
end

return Z
