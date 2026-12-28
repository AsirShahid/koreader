--[[--
Reading Stats: a book of the statistics on this reader, and opening it (Asir, Dec 18: "I should be able to open a
book from the stats app").

Finding it. KOReader's statistics hold no path. They name a book by the md5 KOReader keeps in the book's sidecar
(partial_md5_checksum, computed at the first open, and kept when Sync Books replaces the file, so a retitled copy is
still the same book). So a book is found by that md5, in this order: the book open in the reader, then KOReader's
history (every book opened here that was not removed from it), then the books folder (home_dir), where only files
with a sidecar are read. What a search reads is remembered for the rest of the start, so the next book is usually
found at once.

Opening it, the way the screen under Reading Stats opens books:
  * Bookshelf's home in front: Bookshelf's own _openBook, so closing the book comes back to Bookshelf (and a book
    Bookshelf parked reopens at once);
  * a book in front: KOReader's own switch to another book (filemanagerutil.openFile, as History does), or nothing
    when it is that book;
  * the file browser: KOReader's own open.
Reading Stats stays up until the new reader is made, and closes under it (Stats:openInReader).
]]

local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local Files = {
    cache = {},    -- md5 -> path, filled by every search this start
    MAX_DEPTH = 8, -- folders below the books folder that the last search walks
    walked = 0,    -- sidecars read by the last walk (tests)
}

local function isFile(p) return type(p) == "string" and lfs.attributes(p, "mode") == "file" end

local function norm(md5)
    if type(md5) ~= "string" or md5 == "" then return nil end
    return md5:lower()
end

--- The md5 KOReader's statistics know `path` by: its sidecar's, or nil (never opened here).
function Files.sidecarMd5(path)
    local DocSettings = require("docsettings")
    local okh, has = pcall(DocSettings.hasSidecarFile, DocSettings, path)
    if not (okh and has) then return nil end
    local ok, md5 = pcall(function() return DocSettings:open(path):readSetting("partial_md5_checksum") end)
    return ok and norm(md5) or nil
end

--- Reads `path`'s sidecar md5 into the cache; true when it is `md5`.
local function try(path, md5)
    if not isFile(path) then return false end
    local m = Files.sidecarMd5(path)
    if m and not Files.cache[m] then Files.cache[m] = path end
    return m == md5
end

local function roots()
    local out, seen = {}, {}
    local function add(p)
        if type(p) == "string" and p ~= "" and not seen[p] and lfs.attributes(p, "mode") == "directory" then
            seen[p] = true
            out[#out + 1] = p
        end
    end
    add(G_reader_settings and G_reader_settings:readSetting("home_dir"))
    local FM = package.loaded["apps/filemanager/filemanager"]
    add(FM and FM.instance and FM.instance.root_path)
    return out
end

--- Calls visit(path) for each document file under `dir` (hidden and .sdr folders left out); stops at a true.
local function walk(dir, depth, visit)
    if depth > Files.MAX_DEPTH then return false end
    local ok, iter, obj = pcall(lfs.dir, dir)
    if not ok then return false end
    local files, dirs = {}, {}
    for name in iter, obj do
        if name:sub(1, 1) ~= "." then
            local p = dir .. "/" .. name
            local mode = lfs.attributes(p, "mode")
            if mode == "directory" then
                if not name:match("%.sdr$") then dirs[#dirs + 1] = p end
            elseif mode == "file" then
                files[#files + 1] = p
            end
        end
    end
    table.sort(files)
    table.sort(dirs)
    local Registry = require("document/documentregistry")
    for _i, p in ipairs(files) do
        if Registry:hasProvider(p) and visit(p) then return true end
    end
    for _i, d in ipairs(dirs) do
        if walk(d, depth + 1, visit) then return true end
    end
    return false
end

--- The path of the book KOReader's statistics know by `md5`, and where it was found ("cache", "open", "history",
--- "folder"); nil when it is not on this reader.
function Files.find(md5)
    md5 = norm(md5)
    if not md5 then return nil end
    local hit = Files.cache[md5]
    if hit then
        if isFile(hit) and Files.sidecarMd5(hit) == md5 then return hit, "cache" end
        Files.cache[md5] = nil
    end
    local R = package.loaded["apps/reader/readerui"]
    local ui = R and R.instance
    if ui and ui.document and ui.document.file and ui.doc_settings then
        local m = norm(ui.doc_settings:readSetting("partial_md5_checksum"))
        if m == md5 then
            Files.cache[md5] = ui.document.file
            return ui.document.file, "open"
        end
    end
    local okh, RH = pcall(require, "readhistory")
    for _i, item in ipairs(okh and RH and RH.hist or {}) do
        if type(item) == "table" and try(item.file, md5) then
            Files.cache[md5] = item.file
            return item.file, "history"
        end
    end
    Files.walked = 0
    local found
    for _i, root in ipairs(roots()) do
        walk(root, 0, function(p)
            local DocSettings = require("docsettings")
            local okh2, has = pcall(DocSettings.hasSidecarFile, DocSettings, p)
            if not (okh2 and has) then return false end
            Files.walked = Files.walked + 1
            if try(p, md5) then found = p return true end
            return false
        end)
        if found then break end
    end
    if found then
        Files.cache[md5] = found
        return found, "folder"
    end
    return nil
end

--- A book's saved status as KOReader keeps it in the book's sidecar ("Mark as finished" and the end-of-book page set it):
--- { status = "complete" | "reading" | "abandoned", modified = "YYYY-MM-DD" (the day it was set) }, or nil when the
--- book has no sidecar or no status.
function Files.summaryOf(path)
    local DocSettings = require("docsettings")
    local ok, summary = pcall(function() return DocSettings:open(path):readSetting("summary") end)
    if not (ok and type(summary) == "table" and type(summary.status) == "string") then return nil end
    return { status = summary.status, modified = type(summary.modified) == "string" and summary.modified or nil }
end

Files.INDEX_TTL = 120 -- seconds a walk of the books folder stays good for books it did not know
Files.status_paths = {} -- md5 -> path, for the statuses only. Files.cache is the open path's, and stays as the searches leave it.

--- Reads the md5 of every sidecar of the book in the reader, the history and the books folder into
--- Files.status_paths: one walk.
function Files.indexAll()
    Files.indexed_at = os.time()
    local function add(path)
        if not isFile(path) then return end
        local m = Files.sidecarMd5(path)
        if m then Files.status_paths[m] = path end
    end
    local RUI = package.loaded["apps/reader/readerui"]
    add(RUI and RUI.instance and RUI.instance.document and RUI.instance.document.file)
    local okh, RH = pcall(require, "readhistory")
    for _i, item in ipairs(okh and RH and RH.hist or {}) do
        if type(item) == "table" then add(item.file) end
    end
    for _i, root in ipairs(roots()) do
        walk(root, 0, function(p) add(p) return false end)
    end
end

--- The saved statuses of the books in `want` ({ [md5] = true }) that are on this reader: { [md5] = { status, modified } }.
--- Each is read from its sidecar now (a status set a minute ago shows). The path comes from the index; for a book the
--- index does not know there is one walk of the history and the books folder, at most one in Files.INDEX_TTL seconds,
--- so the many titles in the statistics that are no longer on the reader do not each cost a walk.
function Files.statuses(want)
    local out, unknown = {}, false
    for md5 in pairs(want or {}) do
        local key = norm(md5)
        local path = key and Files.status_paths[key]
        if path and isFile(path) then
            out[md5] = Files.summaryOf(path)
        elseif key then
            unknown = true
        end
    end
    if unknown and (not Files.indexed_at or os.time() - Files.indexed_at > Files.INDEX_TTL) then
        Files.indexAll()
        for md5 in pairs(want) do
            if out[md5] == nil then
                local path = Files.status_paths[norm(md5) or ""]
                if path and isFile(path) then out[md5] = Files.summaryOf(path) end
            end
        end
    end
    return out
end

--- What is in front under Reading Stats once it has closed: "bookshelf" (with its widget), "reader", "library".
function Files.front()
    local UIManager = require("ui/uimanager")
    local R = package.loaded["apps/reader/readerui"]
    local FMm = package.loaded["apps/filemanager/filemanager"]
    local reader = R and R.instance
    local fm = FMm and FMm.instance
    local stack = UIManager._window_stack or {}
    for k = #stack, 1, -1 do
        local w = stack[k].widget
        if type(w) == "table" then
            if w.name == "bookshelf" and type(w._openBook) == "function" then return "bookshelf", w end
            if reader and w == reader and reader.document then return "reader", reader end
            if fm and w == fm then return "library", fm end
        end
    end
    if reader and reader.document then return "reader", reader end
    return "library", fm
end

--- Opens `path` the way the screen in front opens books. Returns how: "bookshelf", "reader", "same", "library".
--- `after_open` (optional) runs once the reader for `path` is made, just before KOReader shows it
--- (ReaderUI's after_open_callback, which Bookshelf and the file browser hand on); never for "same".
function Files.open(path, after_open)
    local how, w = Files.front()
    local futil = require("apps/filemanager/filemanagerutil")
    if how == "bookshelf" then
        -- no_effect: Bookshelf's squeeze of the tapped cover starts with a repaint of what is dirty, and that is
        -- Bookshelf itself when the screen over it has closed; there is no cover of Bookshelf's under the tap anyway.
        w:_openBook({ filepath = path }, after_open, { no_effect = true })
    elseif how == "reader" then
        if w.document.file == path then
            how = "same"
        else
            futil.openFile(w, path, nil, true, after_open)
        end
    elseif w then
        futil.openFile(w, path, nil, true, after_open)
    else
        require("apps/reader/readerui"):showReader(path, nil, nil, nil, after_open)
    end
    logger.info("Reading Stats: open " .. how .. ": " .. tostring(path))
    return how
end

return Files
