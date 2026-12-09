--[[--
Incremental SHA-256 for checking downloaded pack files.

Uses libcrypto (the OpenSSL/LibreSSL that ships with KOReader, via EVP) so a 268 MB shard hashes in about a
second; falls back to KOReader's pure-Lua ffi/sha2 (slow, but correct) when libcrypto is not there.

    local Sha = require("shelf/items/wikipedia/sha256")
    local h = Sha.new()
    h:update(chunk) ... h:update(chunk)
    local hex = h:hex()          -- 64 lowercase hex digits; the hasher is finished after this
    Sha.backend()                -- "libcrypto" or "lua"
]]

local ffi = require("ffi")

local lib
do
    pcall(require, "ffi/loadlib")
    if ffi.loadlib then
        local ok, l = pcall(ffi.loadlib, "crypto", "57")
        if ok then lib = l end
    end
    if not lib then
        for _i, name in ipairs({ "libs/libcrypto.so.57", "libcrypto.so.57", "libcrypto.so.3", "libcrypto.so.1.1", "crypto" }) do
            local ok, l = pcall(ffi.load, name)
            if ok then lib = l break end
        end
    end
end

local have_evp = false
if lib then
    local ok, err = pcall(ffi.cdef, [[
void *wk_EVP_MD_CTX_new(void) __asm__("EVP_MD_CTX_new");
void wk_EVP_MD_CTX_free(void *ctx) __asm__("EVP_MD_CTX_free");
const void *wk_EVP_sha256(void) __asm__("EVP_sha256");
int wk_EVP_DigestInit_ex(void *ctx, const void *type, void *engine) __asm__("EVP_DigestInit_ex");
int wk_EVP_DigestUpdate(void *ctx, const void *data, size_t len) __asm__("EVP_DigestUpdate");
int wk_EVP_DigestFinal_ex(void *ctx, unsigned char *md, unsigned *len) __asm__("EVP_DigestFinal_ex");
]])
    if ok or tostring(err):find("attempt to redefine") then
        local probe = pcall(function() return lib.wk_EVP_MD_CTX_new end)
        have_evp = probe
    end
end

local Sha = {}
Sha.__index = Sha

function Sha.backend() return have_evp and "libcrypto" or "lua" end

function Sha.new()
    if have_evp then
        local ctx = lib.wk_EVP_MD_CTX_new()
        assert(ctx ~= nil, "no hash context")
        ctx = ffi.gc(ctx, lib.wk_EVP_MD_CTX_free)
        assert(lib.wk_EVP_DigestInit_ex(ctx, lib.wk_EVP_sha256(), nil) == 1, "hash init failed")
        return setmetatable({ ctx = ctx }, Sha)
    end
    local sha2 = require("ffi/sha2")
    return setmetatable({ append = sha2.sha256() }, Sha)
end

function Sha:update(chunk)
    if self.ctx then
        assert(lib.wk_EVP_DigestUpdate(self.ctx, chunk, #chunk) == 1, "hash update failed")
    else
        self.append(chunk)
    end
end

function Sha:hex()
    if self.ctx then
        local md = ffi.new("unsigned char[32]")
        local len = ffi.new("unsigned[1]")
        assert(lib.wk_EVP_DigestFinal_ex(self.ctx, md, len) == 1, "hash final failed")
        local t = {}
        for i = 0, 31 do t[#t + 1] = string.format("%02x", md[i]) end
        return table.concat(t)
    end
    return self.append()
end

--- SHA-256 of a whole string.
function Sha.of(s)
    local h = Sha.new()
    h:update(s)
    return h:hex()
end

return Sha
