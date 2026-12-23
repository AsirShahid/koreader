--[[--
Sync Books: the KOReader side of reader-inbox's /inbox/manifest.

The server lists every book the reader should have
({v = 1, books = {{id, path, url, bytes, sha256, title, author}}}).
The reader diffs that list against its books folder and downloads books that are missing or whose
content changed (when the server advertises sha256). Existing books are verified through a local
(size, mtime) -> sha256 cache so unchanged libraries do not re-read every file on later syncs, and
downloads verify the expected sha256 before replacing the file on disk. Nothing on the card is ever
deleted.

Pure logic plus network calls; no UI, so the network and hashing work runs inside a subprocess.
]]

local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local sha2 = require("ffi/sha2")
local util = require("util")
local Net = require("crossplay_net")

local BookSync = {}

-- Characters FAT/exFAT storage refuses in a name.
local FORBIDDEN = '[%c\\:%*%?"<>|]'

--- Lowercase 64-character hex sha256, or nil when absent or malformed.
function BookSync.normalizeSha(s)
    if type(s) == "string" and #s == 64 and s:match("^%x+$") then
        return s:lower()
    end
    return nil
end

--- Streaming SHA-256 of a local file. Returns lowercase hex digest, or nil plus error.
function BookSync.fileSha256(path)
    local fh, err = io.open(path, "rb")
    if not fh then return nil, err end
    local update = sha2.sha256()
    while true do
        local chunk = fh:read(65536)
        if not chunk then break end
        update(chunk)
    end
    fh:close()
    return update()
end

--- Builds a cache entry `{size, mtime, sha256}` for a file on disk.
function BookSync.hashEntry(path, sha)
    local norm = BookSync.normalizeSha(sha)
    if not norm then return nil end
    local attr = lfs.attributes(path)
    if not (attr and attr.mode == "file") then return nil end
    return {
        size = attr.size,
        mtime = attr.modification,
        sha256 = norm,
    }
end

--- Makes a server path safe for the card: no absolute paths, no "..", no FAT-forbidden characters,
-- no trailing dots or spaces on a component (FAT strips them, so the file would look missing).
function BookSync.cardPath(rel)
    if type(rel) ~= "string" then return nil end
    local parts = {}
    for comp in rel:gmatch("[^/]+") do
        comp = comp:gsub(FORBIDDEN, "_"):gsub("[%. ]+$", "")
        if comp ~= "" and comp ~= "." and comp ~= ".." then
            table.insert(parts, comp)
        end
    end
    if #parts == 0 then return nil end
    return table.concat(parts, "/")
end

function BookSync.localPath(books_dir, book)
    local rel = BookSync.cardPath(book.path or book.dest)
    if not rel then return nil end
    return books_dir:gsub("/+$", "") .. "/" .. rel
end

function BookSync.authHeaders(creds)
    return {
        ["x-auth-user"] = creds.username,
        ["x-auth-key"] = creds.userkey,
    }
end

--- Fetches the manifest. Runs in a subprocess.
-- @treturn table result {ok = true, books = {...}} or {ok = false, err = "..."}
function BookSync.fetchManifest(creds, opts)
    local query = {}
    if opts.scope == "all" then table.insert(query, "all=1") end
    if opts.originals then table.insert(query, "originals=1") end
    local target = creds.server .. "/inbox/manifest" .. (#query > 0 and ("?" .. table.concat(query, "&")) or "")
    local headers = BookSync.authHeaders(creds)
    local body, err, why = Net.getJSON(target, headers, "MANIFEST", Net.SLOW_LIST)
    -- One more try when the connection was up and the answer did not come in time: the server hashes files
    -- it has not seen inside this request, and goes on to the end of that after the reader has given up, so
    -- the second request finds them done. Not when no connection came up: that network is down, and a
    -- second wait would only double it.
    if not body and type(why) == "table" and why.timeout and why.connected then
        logger.info("CrossPlay SYNC book list: no answer in time (" .. tostring(err) .. "); asking once more")
        body, err = Net.getJSON(target, headers, "MANIFEST", Net.SLOW_LIST)
    end
    if not body then
        return { ok = false, err = err }
    end
    if type(body.books) ~= "table" then
        return { ok = false, err = "the manifest has no book list" }
    end
    -- Keep only what the reader needs, as simple values (subprocess results are serialized).
    local books = {}
    for _, b in ipairs(body.books) do
        if type(b) == "table" and type(b.url) == "string" and (type(b.path) == "string" or type(b.dest) == "string") then
            table.insert(books, {
                id = b.id,
                path = b.path or b.dest,
                url = b.url,
                bytes = tonumber(b.bytes) or 0,
                sha256 = BookSync.normalizeSha(b.sha256),
                title = type(b.title) == "string" and b.title or nil,
                author = type(b.author) == "string" and b.author or nil,
            })
        end
    end
    return { ok = true, books = books }
end

--- Which books are missing or changed compared to the folder.
-- opts (optional):
--   hashes    : { [dest] = { size = n, mtime = n, sha256 = hex } } local hash cache
--   open_file : path currently open in ReaderUI (skip replacing it while open)
--   hash_fn   : override for BookSync.fileSha256 (tests)
-- @treturn table queue (each with .dest and .reason = "missing"|"changed")
-- @treturn number have (up-to-date books already on disk)
-- @treturn number skipped (bad/duplicate paths)
-- @treturn table stats { missing, changed, open, hashed, cache_dirty }
-- @treturn table cache_updates { [dest] = { size, mtime, sha256 } }
function BookSync.plan(books, books_dir, opts)
    opts = opts or {}
    local hashes = type(opts.hashes) == "table" and opts.hashes or {}
    local open_file = type(opts.open_file) == "string" and opts.open_file or nil
    local hash_fn = type(opts.hash_fn) == "function" and opts.hash_fn or BookSync.fileSha256

    local queue, have, skipped = {}, 0, 0
    local stats = { missing = 0, changed = 0, open = 0, hashed = 0, cache_dirty = false }
    local cache_updates = {}
    local seen = {}

    for _, book in ipairs(books) do
        local dest = BookSync.localPath(books_dir, book)
        if not dest or seen[dest] then
            skipped = skipped + 1
        else
            seen[dest] = true
            local attr = lfs.attributes(dest)
            if not (attr and attr.mode == "file") then
                book.dest = dest
                book.reason = "missing"
                stats.missing = stats.missing + 1
                table.insert(queue, book)
            else
                local want_sha = BookSync.normalizeSha(book.sha256)
                if not want_sha then
                    -- Server sent no hash (legacy or test server): presence counts as up to date.
                    have = have + 1
                else
                    local changed = false
                    if book.bytes and book.bytes > 0 and attr.size ~= book.bytes then
                        -- Size differs: no need to hash the old file on disk.
                        changed = true
                    else
                        local cached = hashes[dest]
                        local cached_sha = type(cached) == "table"
                            and cached.size == attr.size
                            and cached.mtime == attr.modification
                            and BookSync.normalizeSha(cached.sha256)
                            or nil
                        local local_sha = cached_sha
                        if not local_sha then
                            local_sha = BookSync.normalizeSha(hash_fn(dest))
                            stats.hashed = stats.hashed + 1
                            if local_sha then
                                cache_updates[dest] = {
                                    size = attr.size,
                                    mtime = attr.modification,
                                    sha256 = local_sha,
                                }
                                stats.cache_dirty = true
                            end
                        end
                        if local_sha ~= want_sha then
                            changed = true
                        end
                    end
                    if changed then
                        if open_file and dest == open_file then
                            stats.open = stats.open + 1
                        else
                            book.dest = dest
                            book.reason = "changed"
                            stats.changed = stats.changed + 1
                            table.insert(queue, book)
                        end
                    else
                        have = have + 1
                    end
                end
            end
        end
    end
    return queue, have, skipped, stats, cache_updates
end

--- Downloads one book to book.dest. Runs in a subprocess.
-- @treturn boolean ok, string|nil error, table|nil hash_entry
function BookSync.download(creds, book)
    local dir = book.dest:match("^(.*)/[^/]+$")
    if dir and lfs.attributes(dir, "mode") ~= "directory" then
        local ok, err = util.makePath(dir)
        if not ok then return false, "could not create " .. dir .. ": " .. tostring(err) end
    end
    local want_sha = BookSync.normalizeSha(book.sha256)
    local ok, err, actual_sha = Net.download(
        Net.absolute(creds.server .. "/", book.url),
        book.dest,
        BookSync.authHeaders(creds),
        book.bytes,
        "BOOK",
        want_sha
    )
    if not ok then return false, err end
    local entry = BookSync.hashEntry(book.dest, actual_sha or want_sha)
    return true, nil, entry
end

--- Merges cache updates into `target` in place. Returns number of entries written.
function BookSync.mergeHashes(target, updates)
    if type(target) ~= "table" or type(updates) ~= "table" then return 0 end
    local n = 0
    for dest, entry in pairs(updates) do
        if type(dest) == "string" and type(entry) == "table" and BookSync.normalizeSha(entry.sha256) then
            target[dest] = {
                size = entry.size,
                mtime = entry.mtime,
                sha256 = BookSync.normalizeSha(entry.sha256),
            }
            n = n + 1
        end
    end
    return n
end

--- Drops hash cache entries whose files are no longer on disk. Returns count removed.
function BookSync.pruneHashes(hashes, exists_fn)
    if type(hashes) ~= "table" then return 0 end
    local check = type(exists_fn) == "function" and exists_fn
        or function(p) return lfs.attributes(p, "mode") == "file" end
    local removed = 0
    for dest in pairs(hashes) do
        if not check(dest) then
            hashes[dest] = nil
            removed = removed + 1
        end
    end
    return removed
end

function BookSync.label(book)
    local title = book.title or (book.path and book.path:match("([^/]+)%.%w+$")) or "?"
    if book.author and book.author ~= "" then
        return title .. ", " .. book.author
    end
    return title
end

function BookSync.humanSize(bytes)
    bytes = tonumber(bytes) or 0
    if bytes >= 1024 * 1024 then
        return string.format("%.1f MB", bytes / (1024 * 1024))
    end
    return string.format("%d KB", math.max(1, math.floor(bytes / 1024 + 0.5)))
end

--- Confirmation question for automatic Wi-Fi sync ("ask" mode).
function BookSync.askText(missing_n, changed_n, total_bytes, background)
    missing_n = tonumber(missing_n) or 0
    changed_n = tonumber(changed_n) or 0
    local total = missing_n + changed_n
    local size = BookSync.humanSize(total_bytes)
    local head
    if missing_n > 0 and changed_n > 0 then
        head = string.format("%d new and %d updated books are on your server (%s).", missing_n, changed_n, size)
    elseif changed_n > 0 then
        head = changed_n == 1
            and string.format("1 updated book is on your server (%s).", size)
            or string.format("%d updated books are on your server (%s).", changed_n, size)
    else
        head = missing_n == 1
            and string.format("1 new book is on your server (%s).", size)
            or string.format("%d new books are on your server (%s).", missing_n, size)
    end
    local pronoun = total == 1 and "it" or "them"
    local tail = background
        and string.format("Download %s in the background?", pronoun)
        or string.format("Download %s now?", pronoun)
    return head .. "\n\n" .. tail
end

--- First line of the interactive Sync Books summary dialog.
function BookSync.summaryLine(got_new, got_changed, want_new, want_changed)
    got_new = tonumber(got_new) or 0
    got_changed = tonumber(got_changed) or 0
    want_new = tonumber(want_new) or 0
    want_changed = tonumber(want_changed) or 0
    if want_new > 0 and want_changed > 0 then
        return string.format("Synced %d of %d books (%d new, %d updated).",
            got_new + got_changed, want_new + want_changed, got_new, got_changed)
    elseif want_changed > 0 then
        return string.format("Updated %d of %d changed %s.",
            got_changed, want_changed, want_changed == 1 and "book" or "books")
    end
    return string.format("Downloaded %d of %d missing %s.",
        got_new, want_new, want_new == 1 and "book" or "books")
end

return BookSync
