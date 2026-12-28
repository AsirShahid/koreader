--[[--
Installing a Wikipedia pack over Wi-Fi. Port of the install page (site/wikipedia/wikipedia.js and plan.js): the
page fetches the language list and a pack's manifest from https://packs.ma-r-s.com/wikipedia/, copies the
files of a tier in the manifest's order (dictionary, block directory, then each tier's title index and shards),
checks every file against the manifest's sha256, remembers what it verified in copied.json and writes
manifest.json last (its presence is what tells the reader a pack is there).

Unlike the page this runs on the reader itself, so a download is done in slices (one HTTP Range request of
`chunk` bytes per step) and the screen stays responsive between them; Stop keeps the .part file and the next
start continues from its size. A finished file is hashed in slices too. A file that does not match is deleted
and fetched once more; twice in a row is "arrived damaged twice" (the page's wording). If the pack on the host
was rebuilt while this ran, the copy says so instead of calling it damage.

    local I = require("shelf/items/wikipedia/installer")
    local inst = I.new{ root = "/mnt/ext1/wikipedia" }
    local langs = inst:languages()                    -- { {code, name, dir}, ... }
    local m = inst:manifest("de")                     -- parsed manifest (+ m.text), or nil, message
    local job = inst:start(m, "essentials", "de")     -- nil, message when it cannot start
    repeat local s = job:step() until s ~= "working"  -- "done" | "error" | "stopped"; job.bytes_done, job.message ...

Everything but the network calls is pure Lua over files, so it is tested against a local Range-capable server.
]]

local J = require("shelf/items/wikipedia/json")
local Pack = require("shelf/items/wikipedia/pack")
local Sha = require("shelf/items/wikipedia/sha256")

local Installer = {}
Installer.__index = Installer

Installer.HOST = "https://packs.ma-r-s.com/wikipedia/"
Installer.CHUNK = 2 * 1024 * 1024
Installer.HASH_SLICE = 8 * 1024 * 1024
-- A slice that fails on the way (a timeout, a connection that dropped, a host that says it is busy) is tried again
-- after each of these waits, in seconds: six tries over about two minutes, then the copy stops as it always did.
-- Before 0.5.17 the first failed slice ended the whole copy (Asir, Dec 27: "I keep having it like stop while its
-- downloading").
Installer.RETRY_WAITS = { 2, 5, 10, 20, 30, 60 }
-- A slice is never smaller than this when a retry shrinks it (see Job:retryLater).
Installer.MIN_CHUNK = 256 * 1024

local function log(...)
    local ok, logger = pcall(require, "logger")
    if ok and type(logger) == "table" and logger.info then logger.info("wikipedia:", ...) end
end
Installer.log = log
Installer.MARKER_FILE = "copied.json"
Installer.USER_AGENT = "KOReader-CrossPlay-Wikipedia"

local SHA_RE = "^%x+$"

function Installer.new(opts)
    opts = opts or {}
    return setmetatable({
        host = opts.host or os.getenv("WIKIPEDIA_PACK_HOST") or Installer.HOST,
        root = opts.root,
        chunk = opts.chunk or Installer.CHUNK,
        timeout = opts.timeout or { 15, 60 },
        retry_waits = opts.retry_waits or Installer.RETRY_WAITS,
        min_chunk = opts.min_chunk or Installer.MIN_CHUNK,
        now = opts.now or os.time,
    }, Installer)
end

-- Networking ----------------------------------------------------------------------

local function absolute(base, ref)
    if ref:match("^https?://") then return ref end
    return require("socket.url").absolute(base, ref)
end

--- One GET with manual redirects. `req` is a socket.http request table without url; returns code, headers, status.
function Installer:get(url, req)
    -- Logged by the CrossPlay download meter (quietly when quick); the screen shows its own progress.
    return require("shelf/lib/netmeter").track("WIKIPEDIA", url, function() return self:plainGet(url, req) end, {
        quiet = true,
        outcome = function(t, code)
            if code == 200 or code == 206 then return "complete" end
            return t.status and ("failed (" .. tostring(code) .. ")") or ("no answer (" .. tostring(code) .. ")")
        end,
    })
end

function Installer:plainGet(url, req)
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    req.method = "GET"
    req.headers = req.headers or {}
    req.headers["User-Agent"] = Installer.USER_AGENT
    req.redirect = false
    local current = url
    for _hop = 0, 5 do
        req.url = current
        socketutil:set_timeout(self.timeout[1], self.timeout[2])
        local code, headers, status = socket.skip(1, http.request(req))
        socketutil:reset_timeout()
        if (code == 301 or code == 302 or code == 303 or code == 307 or code == 308) and headers and headers.location then
            local nxt = absolute(current, headers.location)
            if current:match("^https://") and not nxt:match("^https://") then
                return "redirect to an insecure address refused"
            end
            current = nxt
            if req.sink_factory then req.sink = req.sink_factory() end
        else
            return code, headers, status
        end
    end
    return "too many redirects"
end

--- GET a small text. Returns the body, or nil and a sentence.
function Installer:fetchText(url)
    local ltn12 = require("ltn12")
    local out = {}
    local code = self:get(url, { sink = ltn12.sink.table(out), sink_factory = function() out = {} return ltn12.sink.table(out) end,
        headers = { ["Cache-Control"] = "no-cache" } })
    if code ~= 200 then
        if type(code) == "number" then return nil, "the pack's host answered " .. code end
        return nil, tostring(code or "the connection dropped")
    end
    return table.concat(out)
end

local function validCode(code)
    return type(code) == "string" and code:match("^[a-z][a-z0-9%-]*$") ~= nil and #code <= 15
end

--- The language list (languages.json). Falls back to English alone when the host cannot be read.
function Installer.parseLanguages(text)
    local v = J.decode(text or "")
    local out = {}
    if type(v) == "table" then
        for _i, l in ipairs(v) do
            if type(l) == "table" and validCode(l.code) and type(l.name) == "string" and l.name ~= "" then
                local dir = type(l.dir) == "string" and l.dir or (l.code == "en" and "" or l.code)
                if dir == "" or validCode(dir) then
                    out[#out + 1] = { code = l.code, name = l.name, dir = dir }
                end
            end
        end
    end
    if #out == 0 then out[1] = { code = "en", name = "English", dir = "" } end
    return out
end

function Installer:languages()
    local text = self:fetchText(self.host .. "languages.json")
    return Installer.parseLanguages(text), text ~= nil
end

local function safeFile(name)
    return type(name) == "string" and name ~= "" and name:match("^[%w%._/%-]+$") ~= nil
        and not name:find("..", 1, true) and name:sub(1, 1) ~= "/"
end

--- Parses and checks a manifest for installing: file names that cannot leave the pack folder, and checksums.
-- Returns the manifest (with .text, the exact bytes to write last), or nil and why.
function Installer.parseManifest(text)
    local m = Pack.parseManifest(text)
    if not m then return nil, "the manifest is not a pack this reader can read" end
    local function check(f)
        if not safeFile(f.file) then return false end
        if #f.sha256 ~= 64 or not f.sha256:match(SHA_RE) then return false end
        return f.bytes > 0
    end
    if not check(m.dict) or not check(m.blocksdir) then return nil, "the manifest names a bad file" end
    for _i, f in ipairs(m.titles) do if not check(f) then return nil, "the manifest names a bad file" end end
    for _i, f in ipairs(m.shards) do if not check(f) then return nil, "the manifest names a bad file" end end
    m.text = text
    return m
end

function Installer:manifest(lang)
    local dir = lang.dir
    local url = self.host .. lang.code .. "/manifest.json"
    local text, why = self:fetchText(url)
    if not text then return nil, why end
    local m, bad = Installer.parseManifest(text)
    if not m then return nil, bad end
    m.url = url
    return m
end

--- Where a part is fetched from: the build's own directory when the manifest names one (absolute, or relative
-- to the manifest), with the first twelve hex of the checksum as a query so a rebuilt part is a new URL to every cache.
function Installer.partUrl(m, manifest_url, f)
    local base = manifest_url:gsub("[^/]*$", "")
    local dir = base
    if m.base ~= "" then
        dir = absolute(base, m.base:sub(-1) == "/" and m.base or (m.base .. "/"))
    end
    return dir .. f.file .. (f.sha256 ~= "" and ("?v=" .. f.sha256:sub(1, 12)) or "")
end

-- Plan ---------------------------------------------------------------------------

function Installer.tierByName(m, name)
    for i, t in ipairs(m.tiers) do
        if t.name == name then return t, i end
    end
    return nil
end

--- A middle size is named "parts:N": everything, cut after its first N parts (shards). The parts are in
-- importance order, so the first N are the N parts of the most-read articles, and a pack cut there reads like any
-- pack that has not finished arriving. N is never more than the pack has.
function Installer.partsOf(tier_name)
    local n = type(tier_name) == "string" and tonumber(tier_name:match("^parts:(%d+)$"))
    return n and n >= 1 and math.floor(n) or nil
end

--- The size between the essentials and the middle sizes: the essentials and every later title index, with none
-- of the later parts. Every article of the pack can then be found, and one that is not on the device is fetched
-- by itself when it is opened with Wi-Fi on (Installer:fetchBlock).
Installer.INDEX = "index"

--- Every file a tier needs, in the order they are written: dict.zst, blocks.dir, then for each tier up to the
-- one wanted its title index followed by its shards. The manifest is not in this list: it is written last.
-- "parts:N" is the "all" tier up to its Nth part; "index" is the essentials' parts and every title index.
function Installer.filesForTier(m, tier_name)
    local index = tier_name == Installer.INDEX
    local cap = Installer.partsOf(tier_name)
    local _t, wanted = Installer.tierByName(m, (cap or index) and "all" or tier_name)
    if not wanted then return nil, "The pack has no tier called " .. tier_name .. "." end
    if index then
        local ess = Installer.tierByName(m, "essentials")
        if not ess then return nil, "The pack has no tier called essentials." end
        cap = ess.shards
    end
    local out = {
        { file = m.dict.file, bytes = m.dict.bytes, sha256 = m.dict.sha256, kind = "dict" },
        { file = m.blocksdir.file, bytes = m.blocksdir.bytes, sha256 = m.blocksdir.sha256, kind = "blocksdir" },
    }
    local from = 0
    for k = 1, wanted do
        if cap and from >= cap and not index then break end
        for _i, t in ipairs(m.titles) do
            if t.tier == k - 1 then
                out[#out + 1] = { file = t.file, bytes = t.bytes, sha256 = t.sha256, kind = "titles" }
                break
            end
        end
        local up_to = m.tiers[k].shards
        if cap then up_to = math.min(up_to, cap) end
        for i = from, up_to - 1 do
            local s = m.shards[i + 1]
            if s then out[#out + 1] = { file = s.file, bytes = s.bytes, sha256 = s.sha256, kind = "shard", shard = i } end
        end
        from = math.max(from, up_to)
    end
    return out
end

function Installer.tierBytes(m, tier_name)
    local files = Installer.filesForTier(m, tier_name)
    if not files then return 0 end
    local n = 0
    for _i, f in ipairs(files) do n = n + f.bytes end
    return n
end

-- The sizes between the essentials and everything that the install screen offers, as upper bounds in bytes.
Installer.MIDDLE_TARGETS = { 1e9, 2e9, 4e9 }

--- The middle sizes of a pack: for each target, the most parts whose whole download is at most that many bytes.
-- Only sizes strictly between the essentials and everything, each once. Returns
-- { { name = "parts:N", shards = N, bytes = B, target = T }, ... } smallest first.
function Installer.middleSizes(m, targets)
    local ess = Installer.tierByName(m, "essentials")
    local all = Installer.tierByName(m, "all")
    if not ess or not all then return {} end
    local out, seen = {}, {}
    for _i, target in ipairs(targets or Installer.MIDDLE_TARGETS) do
        local best
        for n = ess.shards + 1, all.shards - 1 do
            local bytes = Installer.tierBytes(m, "parts:" .. n)
            if bytes > target then break end
            best = { name = "parts:" .. n, shards = n, bytes = bytes, target = target }
        end
        if best and not seen[best.shards] then
            seen[best.shards] = true
            out[#out + 1] = best
        end
    end
    return out
end

--- Articles in each part, read from the block directory on the card (sixteen bytes a block; the slot count is the
-- second u16). Returns { [shard index from 0] = articles }, or nil when blocks.dir is not on the card at its size.
-- Read in large slices: the full English directory is 10.5 MB.
function Installer.articlesByShard(folder, m)
    local path = folder .. "/" .. m.blocksdir.file
    if Pack.fileSize(path) ~= m.blocksdir.bytes then return nil end
    local f = io.open(path, "rb")
    if not f then return nil end
    local head = f:read(12)
    if not head or #head ~= 12 or head:sub(1, 4) ~= "WKBD" then f:close() return nil end
    local count = Pack.u32(head, 9)
    local out, left = {}, count
    local per = 65536
    while left > 0 do
        local n = math.min(per, left)
        local s = f:read(n * 16)
        if not s or #s ~= n * 16 then f:close() return nil end
        for i = 0, n - 1 do
            local o = i * 16 + 1
            local shard = Pack.u16(s, o)
            out[shard] = (out[shard] or 0) + Pack.u16(s, o + 2)
        end
        left = left - n
    end
    f:close()
    return out
end

--- Articles in the first `shards` parts, from articlesByShard's table; nil without one.
function Installer.articlesInParts(by_shard, shards)
    if not by_shard then return nil end
    local n = 0
    for i = 0, shards - 1 do n = n + (by_shard[i] or 0) end
    return n
end

-- What a download beyond the essentials leaves free on the card, for books and their sync (Asir, 2026-12-26: "I
-- don't have space for everything on my verta and I don't wanna delete my books"). The essentials keep the old
-- 8 MB, so a nearly full card can still take them.
Installer.KEEP_FREE = 1e9
Installer.KEEP_FREE_ESSENTIALS = 8 * 1024 * 1024

function Installer.keepFree(tier_name)
    return tier_name == "essentials" and Installer.KEEP_FREE_ESSENTIALS or Installer.KEEP_FREE
end

--- Bytes still to copy for `tier_name` into `folder` (a .part already on the card counts as copied).
function Installer.bytesNeeded(m, tier_name, folder)
    local files = Installer.filesForTier(m, tier_name)
    if not files then return nil end
    local existing = {}
    for _i, f in ipairs(files) do existing[f.file] = Pack.fileSize(folder .. "/" .. f.file) end
    local markers = Installer.parseMarkers(Pack.readWhole(folder .. "/" .. Installer.MARKER_FILE))
    local plan = Installer.makePlan(m, tier_name, existing, markers)
    local need = plan.bytes_to_copy
    for _i, s in ipairs(plan.steps) do
        if s.action ~= "skip" then
            local part = Pack.fileSize(folder .. "/" .. s.file .. ".part")
            if part then need = need - math.min(part, s.bytes) end
        end
    end
    return need, plan, existing, markers
end

--- What to do with each file, given what is on the card (sizes by file name) and what was verified before.
-- A file with the manifest's size and a marker naming its checksum is skipped; with the size and no marker it is
-- verified (read back and hashed); otherwise copied.
function Installer.makePlan(m, tier_name, existing, markers)
    local files, why = Installer.filesForTier(m, tier_name)
    if not files then return nil, why end
    existing, markers = existing or {}, markers or {}
    local steps, total, skipped = {}, 0, 0
    for _i, f in ipairs(files) do
        local on, mark = existing[f.file], markers[f.file]
        local action = "copy"
        if on and on == f.bytes then
            action = (mark and mark.bytes == f.bytes and mark.sha256 == f.sha256) and "skip" or "verify"
        end
        local step = { file = f.file, bytes = f.bytes, sha256 = f.sha256, kind = f.kind, shard = f.shard, action = action }
        steps[#steps + 1] = step
        total = total + f.bytes
        if action == "skip" then skipped = skipped + f.bytes end
    end
    return { steps = steps, bytes_total = total, bytes_skipped = skipped, bytes_to_copy = total - skipped }
end

function Installer.parseMarkers(text)
    local v = J.decode(text or "")
    local out = {}
    if type(v) == "table" and type(v.files) == "table" then
        for file, m in pairs(v.files) do
            if type(m) == "table" and type(m.bytes) == "number" and type(m.sha256) == "string" and #m.sha256 == 64 then
                out[file] = { bytes = m.bytes, sha256 = m.sha256 }
            end
        end
    end
    return out
end

function Installer.serializeMarkers(markers)
    return J.encode({ format = 1, files = markers })
end

--- "381 MB", "11.5 GB", "1.4 MB"
function Installer.formatBytes(n)
    if n >= 1e9 then return string.format("%.1f GB", n / 1e9) end
    if n >= 1e6 then return string.format("%.0f MB", n / 1e6) end
    if n >= 1e3 then return string.format("%.0f KB", n / 1e3) end
    return string.format("%d bytes", n)
end

-- Files ----------------------------------------------------------------------------

local function mkdirs(path)
    local lfs = require("libs/libkoreader-lfs")
    local cur = path:sub(1, 1) == "/" and "" or "."
    for part in path:gmatch("[^/]+") do
        cur = cur .. "/" .. part
        if lfs.attributes(cur, "mode") ~= "directory" then lfs.mkdir(cur) end
    end
end
Installer.mkdirs = mkdirs

local function dirname(path) return (path:gsub("/[^/]*$", "")) end

local function writeAtomic(path, text)
    mkdirs(dirname(path))
    local part = path .. ".part"
    local f = io.open(part, "wb")
    if not f then return false end
    f:write(text)
    f:close()
    os.remove(path)
    return os.rename(part, path) and true or false
end

-- One article over Wi-Fi ---------------------------------------------------------------

--- Removes what was kept for other builds of the pack in `folder` (Pack:fetchedPath). A newer pack installed
-- over an older one numbers its blocks differently, so those files can never be read again. Only the folders
-- under <folder>/fetched that are not `keep` are touched. Returns how many builds were dropped.
function Installer.dropOtherBuilds(folder, keep)
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    local root = folder .. "/fetched"
    if not ok or lfs.attributes(root, "mode") ~= "directory" then return 0 end
    local modeOf = lfs.symlinkattributes or lfs.attributes
    local function drop(path)
        if modeOf(path, "mode") == "directory" then
            local names = {}
            for name in lfs.dir(path) do
                if name ~= "." and name ~= ".." then names[#names + 1] = name end
            end
            for _i, name in ipairs(names) do drop(path .. "/" .. name) end
            lfs.rmdir(path)
        else
            os.remove(path)
        end
    end
    local others = {}
    for name in lfs.dir(root) do
        if name ~= "." and name ~= ".." and name ~= keep then others[#others + 1] = name end
    end
    for _i, name in ipairs(others) do drop(root .. "/" .. name) end
    return #others
end

--- Fetches one block of a part that is not on the device: a ranged GET of its compressed frame (16 KB on average
-- in the English pack; a block holds a few articles), checked by decoding it with the pack's own dictionary, then
-- kept in the pack's folder (Pack:fetchedPath), where Pack:readBlock finds it from then on. The address is the
-- one the pack on the device was installed from (its manifest's `base`), so a pack the host has since replaced
-- answers 404 and nothing of another build is ever mixed in. Returns true, or nil and a sentence.
function Installer:fetchBlock(pack, block, title)
    if not pack:ensureWarm() then return nil, "the pack's directory could not be read" end
    local rec = pack.blocksdir:record(block)
    local shard = rec and pack.manifest.shards[rec.shard + 1]
    if not rec or not shard then return nil, "the pack does not hold this article" end
    local name = pack.manifest.pack ~= "" and pack.manifest.pack or Pack.packLanguage(pack.manifest)
    local url = Installer.partUrl(pack.manifest, self.host .. name .. "/manifest.json", shard)
    local range = string.format("bytes=%d-%d", rec.offset, rec.offset + rec.csize - 1)
    -- The request alone goes behind the CrossPlay download meter. Run from GameScreen:think it is a subprocess, so
    -- the screen keeps answering and Back, Home or Cancel stops it (Asir, Dec 27: "I can't seem to go back while one
    -- of these pages is downloading?"), which comes back as nil, "stopped". Anywhere else it runs in place, as
    -- before. What arrived is checked and kept here, never in the subprocess.
    local code, frame = require("shelf/lib/netmeter").offload(function()
        local got, n = {}, 0
        local function sink(chunk)
            if chunk then
                n = n + #chunk
                -- A host that ignores Range would send the whole part (268 MB): stop at what was asked for.
                if n > rec.csize then return nil, "the pack's host sent more than the article" end
                got[#got + 1] = chunk
            end
            return 1
        end
        -- self:get, not plainGet: inside the meter its own tracking only passes through, and tests replace it.
        local c = self:get(url, { sink = sink, sink_factory = function() got, n = {}, 0 return sink end,
            headers = { Range = range } })
        return c == nil and "no answer" or c, table.concat(got)
    end, {
        tag = "WIKIPEDIA", url = url, title = "Wikipedia", detail = title, total = rec.csize, quiet = true,
        outcome = function(t, c)
            if c == 200 or c == 206 then return "complete" end
            return t.status and ("failed (" .. tostring(c) .. ")") or ("no answer (" .. tostring(c) .. ")")
        end,
    })
    if code == nil then return nil, "stopped" end
    if code ~= 206 then
        if code == 200 then return nil, "the pack's host does not send parts of a file" end
        if code == 404 or code == 410 then return nil, "this pack is no longer on the pack's host" end
        if type(code) == "number" then return nil, "the pack's host answered " .. code end
        return nil, tostring(code or "the connection dropped")
    end
    frame = frame or ""
    if #frame ~= rec.csize then return nil, "the download was cut short" end
    if not pack.zstd.decompress(pack.dict, frame, rec.usize) then return nil, "what arrived is not this article" end
    if not writeAtomic(pack:fetchedPath(block), frame) then return nil, "it could not be written to the device" end
    pack:noteFetched(block)
    return true
end

--- Free bytes where `path` lives (df), or nil when it cannot be told.
function Installer.freeBytes(path)
    local ok, p = pcall(io.popen, "df -Pk '" .. path:gsub("'", "") .. "' 2>/dev/null")
    if not ok or not p then return nil end
    local out = p:read("*a") or ""
    p:close()
    local avail = out:match("\n%S+%s+%d+%s+%d+%s+(%d+)")
    return avail and tonumber(avail) * 1024 or nil
end

-- The job -------------------------------------------------------------------------

local Job = {}
Job.__index = Job
Installer.Job = Job

--- Starts installing `tier_name` of manifest `m` into <root>/<dir>. Returns the job, or nil and a sentence.
function Installer:start(m, tier_name, dir)
    local folder = Pack.packPath(self.root, dir)
    mkdirs(folder)
    local existing = {}
    local files = Installer.filesForTier(m, tier_name)
    if not files then return nil, "That pack has no " .. tier_name .. " part." end
    for _i, f in ipairs(files) do existing[f.file] = Pack.fileSize(folder .. "/" .. f.file) end
    local markers = Installer.parseMarkers(Pack.readWhole(folder .. "/" .. Installer.MARKER_FILE))
    local plan = Installer.makePlan(m, tier_name, existing, markers)
    local job = setmetatable({
        inst = self, m = m, folder = folder, dir = dir, plan = plan, markers = markers,
        idx = 1, status = "working", message = "", done_bytes = 0, attempt = 0, part_size = 0,
        bytes_total = plan.bytes_total, started = os.time(), transferred = 0,
        chunk = self.chunk, failures = 0, ok_run = 0,
    }, Job)
    log("install started:", tier_name, string.format("%d files, %d of %d bytes to copy", #plan.steps, plan.bytes_to_copy, plan.bytes_total))
    -- Room for what is still to copy (a .part already on the card counts as copied), and what must stay free.
    local need = Installer.bytesNeeded(m, tier_name, folder) or plan.bytes_to_copy
    local keep = Installer.keepFree(tier_name)
    local free = Installer.freeBytes(folder)
    if free and free < need + keep then
        if keep > Installer.KEEP_FREE_ESSENTIALS then
            return nil, string.format("Not enough room. This needs %s and keeps %s free for books; there is %s left.",
                Installer.formatBytes(need), Installer.formatBytes(keep), Installer.formatBytes(free))
        end
        return nil, string.format("The card is full. This needs %s and there is only %s left.",
            Installer.formatBytes(need), Installer.formatBytes(free))
    end
    job.bytes_done_base = plan.bytes_skipped
    return job
end

--- Bytes finished so far, including the file in progress.
function Job:bytesDone()
    return self.done_bytes + (self.part_size or 0) + (self.hashed or 0) * 0
end

function Job:current() return self.plan.steps[self.idx] end

local function partName(step, job)
    if step.kind == "shard" then return string.format("part %d", step.shard + 1) end
    if step.kind == "dict" then return "the dictionary" end
    if step.kind == "titles" then return "the title index" end
    return "the block directory"
end

function Job:partName() local s = self:current() return s and partName(s, self) or "" end

function Job:fail(message)
    self.status = "error"
    self.message = message
    self.wait_until, self.retrying = nil, nil
    local step = self.plan.steps[self.idx]
    log("install ended with an error on", step and step.file or "-", string.format("(%d of %d bytes done):", self:bytesDone(), self.bytes_total), message)
    return "error"
end

function Job:stop()
    self.stop_requested = true
end

--- Seconds the screen should wait before the next step: what is left of a retry's wait, else 0.
function Job:delay()
    if not self.wait_until then return 0 end
    return math.max(0, self.wait_until - self.inst.now())
end

--- Can a second try of the same slice help? A timeout, a connection that dropped, a host that is busy or
-- overloaded: yes. A host that answers 404 or 403 or does not do ranges: no.
local function transient(code)
    if type(code) == "number" then return code == 408 or code == 425 or code == 429 or (code >= 500 and code <= 599) end
    return not tostring(code):find("too much data", 1, true)
end
Installer.transient = transient

--- A slice failed on the way: wait, then try again from where the part file ends, with a smaller slice (one that
-- cannot finish inside the 60 s a request is given is never kept, so on a slow link a smaller one is what gets
-- through; it grows back after a few good ones). Returns false when the tries are used up.
function Job:retryLater(step, code)
    self.failures = self.failures + 1
    local waits = self.inst.retry_waits
    local wait = waits[self.failures]
    if not wait then return false end
    self.chunk = math.max(math.min(self.inst.min_chunk, self.inst.chunk), math.floor(self.chunk / 2))
    self.ok_run = 0
    if wait > 0 then self.wait_until = self.inst.now() + wait end
    self.retrying = { file = step.file, try = self.failures, of = #waits, wait = wait }
    self.changed = true   -- the screen repaints at once to say so, not at its next second
    self.message = string.format("The connection dropped. Trying again in %d s (%d of %d).", wait, self.failures, #waits)
    log("install:", tostring(code), "on", step.file, string.format("at %d of %d bytes; try %d of %d in %d s, slice %d bytes", Pack.fileSize(self.folder .. "/" .. step.file .. ".part") or 0, step.bytes, self.failures, #waits, wait, self.chunk))
    return true
end

function Job:finishFile(step)
    self.markers[step.file] = { bytes = step.bytes, sha256 = step.sha256 }
    writeAtomic(self.folder .. "/" .. Installer.MARKER_FILE, Installer.serializeMarkers(self.markers))
    self.done_bytes = self.done_bytes + step.bytes
    self.idx = self.idx + 1
    self.phase, self.attempt, self.part_size, self.hash = nil, 0, 0, nil
end

-- Hashes `path` in slices; returns true when finished (self.hash_hex set).
function Job:hashSlice(path, size)
    if not self.hash then
        self.hash = { h = Sha.new(), fh = io.open(path, "rb"), pos = 0 }
        if not self.hash.fh then return nil, "unreadable" end
    end
    local H = self.hash
    local want = math.min(Installer.HASH_SLICE, size - H.pos)
    local piece = want > 0 and H.fh:read(want) or ""
    if want > 0 and (not piece or #piece ~= want) then H.fh:close() self.hash = nil return nil, "short read" end
    if #piece > 0 then H.h:update(piece) end
    H.pos = H.pos + #piece
    self.hashed = H.pos
    if H.pos >= size then
        H.fh:close()
        local hex = H.h:hex()
        self.hash = nil
        self.hashed = 0
        return true, hex
    end
    return false
end

--- Does one slice of work: a chunk of a download, a slice of a checksum, or a bookkeeping step.
-- Returns "working", "done", "error" or "stopped".
function Job:step()
    if self.status ~= "working" then return self.status end
    if self.stop_requested then
        self.stop_requested = nil
        self.wait_until, self.retrying = nil, nil
        self.status = "stopped"
        self.message = "Stopped. What was copied is kept; start again to continue."
        log("install stopped by Stop at", string.format("%d of %d bytes", self:bytesDone(), self.bytes_total))
        return "stopped"
    end
    -- Waiting before a retry: nothing to do until the time is up (the screen asks Job:delay for how long).
    if self.wait_until then
        if self.inst.now() < self.wait_until then return "working" end
        self.wait_until, self.retrying, self.message = nil, nil, ""
        self.changed = true
    end
    local inst = self.inst
    local step = self.plan.steps[self.idx]
    if not step then
        -- Every part is on the card: the manifest goes last.
        if not writeAtomic(self.folder .. "/manifest.json", self.m.text) then
            return self:fail("Could not write the manifest to the card.")
        end
        -- Articles kept one at a time for a pack this one replaced can no longer be read: drop them.
        pcall(Installer.dropOtherBuilds, self.folder, Pack.fetchedKeyOf(self.m))
        self.status = "done"
        self.message = "Wikipedia is ready."
        log("install done:", string.format("%d bytes", self.bytes_total))
        return "done"
    end
    local path = self.folder .. "/" .. step.file
    local part = path .. ".part"

    if step.action == "skip" then
        self.done_bytes = self.done_bytes + step.bytes
        self.idx = self.idx + 1
        return "working"
    end

    if step.action == "verify" then
        -- Already on the card at the right size, never verified here: read it back and hash it.
        self.phase = "verify"
        local finished, hex = self:hashSlice(path, step.bytes)
        if finished == nil then
            step.action = "copy"
            return "working"
        end
        if finished then
            if hex == step.sha256 then self:finishFile(step) else
                os.remove(path)
                step.action = "copy"
            end
        end
        return "working"
    end

    -- Copy: slice by slice into the .part, then check it.
    self.phase = "copy"
    local have = Pack.fileSize(part) or 0
    self.part_size = math.min(have, step.bytes)
    if have < step.bytes then
        local first = have
        local last = math.min(have + self.chunk, step.bytes) - 1
        mkdirs(dirname(path))
        -- The body is held in memory (one chunk) and written only once the status says it is the piece we asked
        -- for: an error page must never land in the part file. A host that ignores Range and starts sending the
        -- whole file trips the cap and is reported, not buffered.
        local body, size, cap = {}, 0, (last - first + 1) + 64 * 1024
        local function sink(chunk)
            if chunk and #chunk > 0 then
                size = size + #chunk
                if size > cap then return nil, "too much data" end
                body[#body + 1] = chunk
            end
            return 1
        end
        local url = Installer.partUrl(self.m, self.m.url, step)
        local code = inst:get(url, {
            sink = sink,
            headers = { Range = string.format("bytes=%d-%d", first, last), ["Accept-Encoding"] = "identity" },
        })
        if code == 200 and first > 0 then
            -- The host ignored the range and sent the whole file: start the part over from it.
            os.remove(part)
            self.part_size = 0
            return "working"
        end
        if code == 416 then
            os.remove(part)
            self.part_size = 0
            return "working"
        end
        if code ~= 206 and code ~= 200 then
            if tostring(code):find("too much data", 1, true) then
                return self:fail("The pack's host does not support partial downloads, so " .. step.file .. " cannot be copied here.")
            end
            -- A timeout, a dropped connection or a busy host: wait and try the same slice again before giving up.
            if transient(code) and self:retryLater(step, code) then return "working" end
            if type(code) == "number" then
                return self:fail("The pack's host answered " .. code .. " for " .. step.file .. ".")
            end
            return self:fail("The connection dropped while copying " .. step.file .. ", and " .. self.failures .. " tries did not get through. What arrived is kept; start again to continue.")
        end
        local data = table.concat(body)
        local written = #data
        if written > 0 then
            local fh = io.open(part, have > 0 and "ab" or "wb")
            if not fh then return self:fail("Could not write to the card.") end
            local ok = fh:write(data)
            fh:close()
            if not ok then return self:fail("Could not write to the card. Is it full?") end
        end
        if written == 0 then
            return self:fail("The pack's host sent nothing for " .. step.file .. ".")
        end
        self.transferred = self.transferred + written
        self.part_size = Pack.fileSize(part) or 0
        -- A good slice: the tries start over, and a slice that was made smaller grows back after a few in a row.
        self.failures = 0
        self.ok_run = self.ok_run + 1
        if self.ok_run >= 6 and self.chunk < inst.chunk then
            self.chunk = math.min(inst.chunk, self.chunk * 2)
            self.ok_run = 0
        end
        return "working"
    end

    -- The whole file is here: check it.
    if have > step.bytes then
        os.remove(part)
        self.part_size = 0
        return "working"
    end
    self.phase = "check"
    local finished, hex = self:hashSlice(part, step.bytes)
    if finished == nil then
        os.remove(part)
        self.part_size = 0
        return "working"
    end
    if not finished then return "working" end
    if hex == step.sha256 then
        os.remove(path)
        if not os.rename(part, path) then return self:fail("Could not put " .. step.file .. " into place on the card.") end
        self:finishFile(step)
        return "working"
    end
    -- Damaged: delete it and fetch once more. A rebuilt pack is the pack moving on, not damage.
    os.remove(part)
    self.part_size = 0
    if self.attempt == 0 then
        local fresh = inst:fetchText(self.m.url)
        local fm = fresh and Installer.parseManifest(fresh)
        if fm and fm.built ~= self.m.built then
            return self:fail(string.format("The pack on the host was updated while this copy ran (built %s instead of %s). Start again to get the new one.",
                fm.built ~= "" and fm.built or "later", self.m.built ~= "" and self.m.built or "earlier"))
        end
    end
    self.attempt = self.attempt + 1
    if self.attempt >= 2 then
        return self:fail(step.file .. " arrived damaged twice: its checksum does not match the manifest. What already matches on the card is kept. If it keeps happening, the published pack is broken and this cannot fix that.")
    end
    return "working"
end

return Installer
