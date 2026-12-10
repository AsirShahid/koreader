--[[--
Sync Books: the KOReader side of reader-inbox's /inbox/manifest.

The server lists every book the reader should have ({v = 1, books = {{id, path, url, bytes, title, author}}}).
The reader diffs that list against its books folder and downloads what is missing, the same contract
the CrossPlay firmware's Settings > Network > Sync Books follows. Nothing on the card is ever deleted.

Pure logic plus network calls; no UI, so the network half runs inside a Trapper subprocess.
]]

local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local Net = require("crossplay_net")

local BookSync = {}

-- Characters FAT/exFAT storage refuses in a name.
local FORBIDDEN = '[%c\\:%*%?"<>|]'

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
    local body, err = Net.getJSON(target, BookSync.authHeaders(creds), "MANIFEST")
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
                title = type(b.title) == "string" and b.title or nil,
                author = type(b.author) == "string" and b.author or nil,
            })
        end
    end
    return { ok = true, books = books }
end

--- Which books are missing from the folder.
-- @treturn table missing books (each with .dest set), number already present, number skipped (bad paths)
function BookSync.plan(books, books_dir)
    local missing, have, skipped = {}, 0, 0
    local seen = {}
    for _, book in ipairs(books) do
        local dest = BookSync.localPath(books_dir, book)
        if not dest or seen[dest] then
            skipped = skipped + 1
        else
            seen[dest] = true
            if lfs.attributes(dest, "mode") == "file" then
                have = have + 1
            else
                book.dest = dest
                table.insert(missing, book)
            end
        end
    end
    return missing, have, skipped
end

--- Downloads one book to book.dest. Runs in a subprocess.
-- @treturn boolean ok, string|nil error
function BookSync.download(creds, book)
    local dir = book.dest:match("^(.*)/[^/]+$")
    if dir and lfs.attributes(dir, "mode") ~= "directory" then
        local ok, err = util.makePath(dir)
        if not ok then return false, "could not create " .. dir .. ": " .. tostring(err) end
    end
    return Net.download(Net.absolute(creds.server .. "/", book.url), book.dest, BookSync.authHeaders(creds), book.bytes, "BOOK")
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

return BookSync
