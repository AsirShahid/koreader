-- Pure-logic tests for crossplay_booksync.lua and crossplay_net.lua sha256 verification.
-- Run: tools/crossplay/booksync/run_test.sh
local ltn12 = require("ltn12")
package.loaded["socketutil"] = {
    LARGE_BLOCK_TIMEOUT = 10,
    LARGE_TOTAL_TIMEOUT = 30,
    set_timeout = function(_self, b, t) return b, t end,
    reset_timeout = function() end,
    describe_error = function() return nil end,
    table_sink = function(t) return ltn12.sink.table(t) end,
    file_sink = function(fh) return ltn12.sink.file(fh) end,
}
local lfs = require("libs/libkoreader-lfs")
local sha2 = require("ffi/sha2")
local BookSync = require("crossplay_booksync")
local Net = require("crossplay_net")

local failed, passed = 0, 0
local function check(name, ok, extra)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        io.stderr:write(string.format("FAIL %-66s %s\n", name, tostring(extra or "")))
    end
end

local tmp = os.getenv("BOOKSYNC_TMP") or ("/tmp/booksync-core-" .. tostring(os.time()))
os.execute("rm -rf '" .. tmp .. "' && mkdir -p '" .. tmp .. "/books/Author'")

local function writeFile(path, content)
    local fh = assert(io.open(path, "wb"))
    fh:write(content)
    fh:close()
    return sha2.sha256(content), #content
end

-- 1. normalizeSha
local h_empty = sha2.sha256("")
check("normalizeSha accepts 64-hex lowercase", BookSync.normalizeSha(h_empty) == h_empty)
check("normalizeSha lowercases uppercase hex", BookSync.normalizeSha(h_empty:upper()) == h_empty)
check("normalizeSha rejects short string", BookSync.normalizeSha("abcd") == nil)
check("normalizeSha rejects non-hex", BookSync.normalizeSha(string.rep("g", 64)) == nil)
check("normalizeSha rejects nil/number", BookSync.normalizeSha(nil) == nil and BookSync.normalizeSha(123) == nil)

-- 2. fileSha256 matches sha2.sha256 across chunk boundaries (> 64 KiB)
local big = string.rep("Discworld metadata test payload 0123456789\n", 4000)
local big_path = tmp .. "/books/Author/Big.epub"
local big_sha, big_size = writeFile(big_path, big)
check("fileSha256 matches direct sha256 on >160 KB file", BookSync.fileSha256(big_path) == big_sha)
local missing_sha, missing_err = BookSync.fileSha256(tmp .. "/books/Author/Nope.epub")
check("fileSha256 returns nil on missing file", missing_sha == nil and missing_err ~= nil)

-- 3. plan(): missing, unchanged (cold + warm cache), size-changed fast-path, same-size changed, legacy no-sha, open book
local p_same = tmp .. "/books/Author/Same.epub"
local sha_same, sz_same = writeFile(p_same, "same-content-v1")

local p_diff_size = tmp .. "/books/Author/DiffSize.epub"
local sha_diff_old, _ = writeFile(p_diff_size, "old-short")
local sha_diff_new = sha2.sha256("new-longer-with-series-tag")
local sz_diff_new = #"new-longer-with-series-tag"

local p_same_size = tmp .. "/books/Author/SameSize.epub"
local sha_ss_old, sz_ss = writeFile(p_same_size, "series=Rincewind")
local sha_ss_new = sha2.sha256("series=Discworld") -- identical length (16 B)

local p_open = tmp .. "/books/Author/OpenBook.epub"
local _, _ = writeFile(p_open, "open-v1")
local sha_open_new = sha2.sha256("open-v2-longer")

local p_legacy = tmp .. "/books/Author/Legacy.epub"
writeFile(p_legacy, "legacy-book")

local manifest = {
    { id = "1", path = "Author/Missing.epub", url = "/b/1", bytes = 500, sha256 = sha2.sha256("x"), title = "Missing" },
    { id = "2", path = "Author/Same.epub", url = "/b/2", bytes = sz_same, sha256 = sha_same, title = "Same" },
    { id = "3", path = "Author/DiffSize.epub", url = "/b/3", bytes = sz_diff_new, sha256 = sha_diff_new, title = "DiffSize" },
    { id = "4", path = "Author/SameSize.epub", url = "/b/4", bytes = sz_ss, sha256 = sha_ss_new, title = "SameSize" },
    { id = "5", path = "Author/OpenBook.epub", url = "/b/5", bytes = #"open-v2-longer", sha256 = sha_open_new, title = "OpenBook" },
    { id = "6", path = "Author/Legacy.epub", url = "/b/6", bytes = 9999, sha256 = nil, title = "Legacy" },
    { id = "7", path = "Author/Same.epub", url = "/b/7", bytes = sz_same, sha256 = sha_same, title = "Dup" },
}

local hash_calls = {}
local function spyHash(path)
    hash_calls[path] = (hash_calls[path] or 0) + 1
    return BookSync.fileSha256(path)
end

local hashes = {}
local q, have, skipped, stats, updates = BookSync.plan(manifest, tmp .. "/books", {
    hashes = hashes,
    open_file = p_open,
    hash_fn = spyHash,
})

check("plan cold: 3 queued (1 missing + 2 changed)", #q == 3, "got=" .. #q)
check("plan cold: have == 2 (Same + Legacy)", have == 2, "got=" .. have)
check("plan cold: skipped == 1 (duplicate dest)", skipped == 1, "got=" .. skipped)
check("plan cold: stats counts missing=1, changed=2, open=1",
    stats.missing == 1 and stats.changed == 2 and stats.open == 1,
    string.format("m=%d c=%d o=%d", stats.missing, stats.changed, stats.open))
check("plan cold: DiffSize skipped hashing (size fast-path)", (hash_calls[p_diff_size] or 0) == 0)
check("plan cold: OpenBook skipped hashing (size fast-path)", (hash_calls[p_open] or 0) == 0)
check("plan cold: Legacy skipped hashing (no server sha)", (hash_calls[p_legacy] or 0) == 0)
check("plan cold: Same and SameSize each hashed once",
    hash_calls[p_same] == 1 and hash_calls[p_same_size] == 1 and stats.hashed == 2)
check("plan cold: reasons tagged missing/changed",
    q[1].reason == "missing" and q[2].reason == "changed" and q[3].reason == "changed")
check("plan cold: cache_updates holds Same and SameSize",
    updates[p_same] and updates[p_same].sha256 == sha_same
    and updates[p_same_size] and updates[p_same_size].sha256 == sha_ss_old)

-- Merge updates and re-plan: warm cache must do ZERO file hashing!
local merged = BookSync.mergeHashes(hashes, updates)
check("mergeHashes wrote 2 entries", merged == 2)
hash_calls = {}
local q2, have2, _sk2, stats2, updates2 = BookSync.plan(manifest, tmp .. "/books", {
    hashes = hashes,
    open_file = p_open,
    hash_fn = spyHash,
})
check("plan warm: 0 files hashed on repeat run", stats2.hashed == 0 and next(hash_calls) == nil)
check("plan warm: same 3 queued, 2 have, 1 open", #q2 == 3 and have2 == 2 and stats2.open == 1)
check("plan warm: cache_updates empty", next(updates2) == nil and not stats2.cache_dirty)

-- Close OpenBook: now it must be queued as changed!
local q3, _h3, _s3, stats3 = BookSync.plan(manifest, tmp .. "/books", {
    hashes = hashes,
    open_file = nil,
    hash_fn = spyHash,
})
check("plan with OpenBook closed queues it as changed", #q3 == 4 and stats3.changed == 3 and stats3.open == 0)

-- Modify Same.epub to same-length new bytes with bumped mtime: cache must invalidate and detect mismatch!
local old_mtime = lfs.attributes(p_same, "modification")
writeFile(p_same, "same-content-v2")
hashes[p_same].mtime = old_mtime - 5 -- simulate mtime change
hash_calls = {}
local q4, have4, _s4, stats4 = BookSync.plan({
    { id = "2", path = "Author/Same.epub", url = "/b/2", bytes = sz_same, sha256 = sha_same, title = "Same" },
}, tmp .. "/books", { hashes = hashes, hash_fn = spyHash })
check("plan re-hashes when mtime changes and detects same-size divergence",
    #q4 == 1 and q4[1].reason == "changed" and have4 == 0 and stats4.hashed == 1)

-- 4. pruneHashes drops deleted files only
hashes[tmp .. "/books/Author/Deleted.epub"] = { size = 10, mtime = 10, sha256 = h_empty }
local pruned = BookSync.pruneHashes(hashes)
check("pruneHashes removes vanished file and keeps existing",
    pruned == 1 and hashes[tmp .. "/books/Author/Deleted.epub"] == nil and hashes[p_same] ~= nil)

-- 5. UI text helpers
check("askText: 1 new book bg",
    BookSync.askText(1, 0, 204800, true) == "1 new book is on your server (200 KB).\n\nDownload it in the background?")
check("askText: 2 new books fg",
    BookSync.askText(2, 0, 204800, false) == "2 new books are on your server (200 KB).\n\nDownload them now?")
check("askText: 1 updated book bg",
    BookSync.askText(0, 1, 1024 * 1024, true) == "1 updated book is on your server (1.0 MB).\n\nDownload it in the background?")
check("askText: 37 updated books bg",
    BookSync.askText(0, 37, 25 * 1024 * 1024, true) == "37 updated books are on your server (25.0 MB).\n\nDownload them in the background?")
check("askText: mixed new + updated bg",
    BookSync.askText(11, 37, 40 * 1024 * 1024, true) == "11 new and 37 updated books are on your server (40.0 MB).\n\nDownload them in the background?")

check("summaryLine: missing only",
    BookSync.summaryLine(2, 0, 2, 0) == "Downloaded 2 of 2 missing books.")
check("summaryLine: 1 updated only",
    BookSync.summaryLine(0, 1, 0, 1) == "Updated 1 of 1 changed book.")
check("summaryLine: mixed",
    BookSync.summaryLine(2, 3, 2, 4) == "Synced 5 of 6 books (2 new, 3 updated).")

-- 6. Net.downloadUntracked checksum verification against stubbed socket.http (mismatch leaves old file intact!)
local http = require("socket.http")
local orig_req = http.request
local dest = tmp .. "/books/Author/NetCheck.epub"
writeFile(dest, "original-good-v1")
local v2_body = "updated-good-v2-bytes"
local v2_sha = sha2.sha256(v2_body)

-- 6a: Server sends wrong bytes with same length as expected -> MUST reject and keep original-good-v1!
http.request = function(req)
    req.sink("corrupted-xx-v2-bytes")
    req.sink(nil)
    return 1, 200, {}, "HTTP/1.1 200 OK"
end
local ok_bad, err_bad = Net.downloadUntracked("http://127.0.0.1/b", dest, {}, #v2_body, v2_sha)
local kept = assert(io.open(dest, "rb")):read("*a")
check("Net.downloadUntracked rejects checksum mismatch", not ok_bad and tostring(err_bad):find("checksum", 1, true) ~= nil)
check("Net.downloadUntracked keeps existing file untouched on mismatch", kept == "original-good-v1")
check("Net.downloadUntracked removes .part on mismatch", lfs.attributes(dest .. ".part", "mode") == nil)

-- 6b: Server sends matching bytes (split across chunks) -> replaces file and returns actual_sha!
http.request = function(req)
    req.sink(v2_body:sub(1, 7))
    req.sink(v2_body:sub(8))
    req.sink(nil)
    return 1, 200, {}, "HTTP/1.1 200 OK"
end
local ok_good, err_good, got_sha = Net.downloadUntracked("http://127.0.0.1/b", dest, {}, #v2_body, v2_sha)
local replaced = assert(io.open(dest, "rb")):read("*a")
check("Net.downloadUntracked accepts matching multi-chunk download", ok_good == true and err_good == nil and got_sha == v2_sha)
check("Net.downloadUntracked replaces destination atomically", replaced == v2_body)

-- 6c: Redirect resets hasher so redirect body never pollutes final sha256!
local hop = 0
http.request = function(req)
    hop = hop + 1
    if hop == 1 then
        req.sink("redirect body noise")
        req.sink(nil)
        return 1, 302, { location = "http://127.0.0.1/final" }, "HTTP/1.1 302 Found"
    end
    req.sink(v2_body)
    req.sink(nil)
    return 1, 200, {}, "HTTP/1.1 200 OK"
end
local ok_redir, err_redir, redir_sha = Net.downloadUntracked("http://127.0.0.1/start", dest, {}, #v2_body, v2_sha)
check("Net.downloadUntracked resets sha256 hasher across redirects",
    ok_redir == true and err_redir == nil and redir_sha == v2_sha)

http.request = orig_req
os.execute("rm -rf '" .. tmp .. "'")

print(string.format("booksync core: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
