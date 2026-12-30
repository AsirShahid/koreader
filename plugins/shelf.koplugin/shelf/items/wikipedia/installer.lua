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
    local m = inst:manifest(langs[1])                     -- parsed manifest (+ m.text), or nil, message
    local job = inst:start(m, "essentials", langs[1].dir)     -- nil, message when it cannot start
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
-- A step works on the card no longer than this before the screen gets to read the touches again (Asir, Dec 30: "Stop
-- button in the wiki app isn't working").
Installer.SLICE_S = 0.15
-- A request in the background that has not ended by then is given up and tried again: past every wait of its own.
Installer.REQUEST_S = 150

local ok_socket, socket = pcall(require, "socket")
local clock = ok_socket and socket.gettime or os.clock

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
        background = opts.background, -- requests of a job in a subprocess (see Installer:answer)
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

--- A job's request: code, headers and body. With `background` it runs in a subprocess and this returns nil until the
-- answer is there: the job's step says "working", the screen reads the touches and asks again. The body is held in
-- memory; past `cap` bytes the host is sending something else than was asked for, and the code says "too much data".
function Installer:answer(job, url, headers, cap)
    local function run()
        local body, size = {}, 0
        local function sink(chunk)
            if chunk and #chunk > 0 then
                size = size + #chunk
                if size > cap then return nil, "too much data" end
                body[#body + 1] = chunk
            end
            return 1
        end
        local code, reply = self:get(url, { sink = sink, headers = headers,
            sink_factory = function() body, size = {}, 0 return sink end })
        return code == nil and "no answer" or code, reply, table.concat(body)
    end
    if not self.background then return run() end
    local r = job.request
    if not r then
        r = require("shelf/lib/bgrequest").start(run, { max_s = Installer.REQUEST_S })
        if not r then return run() end
        job.request = r
        return nil
    end
    if not r:poll() then return nil end
    job.request = nil
    if not r.results then return r.err end
    return unpack(r.results, 1, r.results.n)
end

-- Stop, for either job: what is on its way is ended now, not when it has arrived.
local function stopJob(job)
    job.stop_requested = true
    if job.request then job.request:kill() job.request = nil end
end

--- GET a small text. Returns the body, or nil and a sentence.
-- With `opts.meter` ({ title =, detail = }) the request goes behind the CrossPlay download meter, as fetchBlock's does:
-- run from GameScreen:think or netmeter.wrap it is a subprocess, so the screen keeps answering and Back or Cancel stops
-- it (nil, "stopped"); anywhere else it runs in place, as it always did. (Asir, Dec 28: the install screen stuck at
-- "Looking up English" with Back dead, twice, until the reader was reset: the lookup ran in place, and a host that took
-- the connection and then said nothing held the whole reader for every wait of the request in turn.)
function Installer:fetchText(url, opts)
    local ltn12 = require("ltn12")
    local function request()
        local out = {}
        local c = self:get(url, { sink = ltn12.sink.table(out), sink_factory = function() out = {} return ltn12.sink.table(out) end,
            headers = { ["Cache-Control"] = "no-cache" } })
        return c, table.concat(out)
    end
    local code, body
    if opts and opts.meter then
        code, body = require("shelf/lib/netmeter").offload(function()
            local c, b = request()
            return c == nil and "no answer" or c, b
        end, {
            tag = "WIKIPEDIA", url = url, title = opts.meter.title or "Wikipedia", detail = opts.meter.detail, quiet = true,
            outcome = function(t, c)
                if c == 200 then return "complete" end
                return t.status and ("failed (" .. tostring(c) .. ")") or ("no answer (" .. tostring(c) .. ")")
            end,
        })
        if code == nil then return nil, "stopped" end
        if code == "no answer" then code = nil end
    else
        code, body = request()
    end
    if code ~= 200 then
        if type(code) == "number" then return nil, "the pack's host answered " .. code end
        return nil, tostring(code or "the connection dropped")
    end
    return body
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
                if (dir == "" or validCode(dir)) and Pack.supported(l, dir) then
                    out[#out + 1] = { code = l.code, name = l.name, dir = dir }
                end
            end
        end
    end
    if #out == 0 then out[1] = { code = "en", name = "English", dir = "" } end
    return out
end

--- The language list, whether the host could be read, and why not (a sentence, or "stopped").
function Installer:languages(opts)
    local text, why = self:fetchText(self.host .. "languages.json", opts)
    return Installer.parseLanguages(text), text ~= nil, why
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
    if not Pack.supported(m) then return nil, "unsupported language" end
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

function Installer:manifest(lang, opts)
    if not Pack.supported(lang, lang.dir) then return nil, "unsupported language" end
    local url = self.host .. lang.code .. "/manifest.json"
    local text, why = self:fetchText(url, opts)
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
-- under <folder>/fetched that are not `keep` are touched. Returns how many builds were dropped. `checkpoint` is
-- called after every file, so the walk can yield (Job:tidySlice).
function Installer.dropOtherBuilds(folder, keep, checkpoint)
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
            if checkpoint then checkpoint() end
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

--- A part that has arrived holds every block of its range, so the blocks fetched one at a time for it (an article
-- opened with Wi-Fi on, the medicine articles) are on the card twice: this removes them. Returns how many.
-- The folders are listed and only what is in them is removed. Until 0.6.5 every number of the part (some 17,000) was
-- tried as a file name, and looking for a name that is not there reads the whole folder on a FAT card: 94 s to 4 min
-- 16 s after each part on the Libra, with the screen dead (device log, Dec 30), for 92 to 1,994 files.
function Installer.dropFetchedOfPart(folder, m, shard_index, checkpoint)
    local s = m.shards[shard_index + 1]
    if not s or not s.first_block or not s.blocks then return 0 end
    local lfs_ok, lfs = pcall(require, "libs/libkoreader-lfs")
    local root = folder .. "/fetched/" .. Pack.fetchedKeyOf(m)
    if not lfs_ok or lfs.attributes(root, "mode") ~= "directory" then return 0 end
    local first, last = s.first_block, s.first_block + s.blocks - 1
    local n = 0
    for bucket = math.floor(first / 1000), math.floor(last / 1000) do
        local dir = root .. "/" .. bucket
        if lfs.attributes(dir, "mode") == "directory" then
            local names = {}
            for name in lfs.dir(dir) do
                local b = tonumber(name:match("^(%d+)%.blk$"))
                if b and b >= first and b <= last then names[#names + 1] = name end
            end
            for _i, name in ipairs(names) do
                if os.remove(dir .. "/" .. name) then n = n + 1 end
                if checkpoint then checkpoint() end
            end
            lfs.rmdir(dir) -- only when nothing of the next part is in it
        end
        if checkpoint then checkpoint() end
    end
    return n
end

--- The size of the unit the card hands out room in (its cluster on a FAT card, 4096 on most others), by `stat -f`;
-- 4096 when it cannot be told. A file takes a whole number of these: 38,000 blocks of 17 KB in a 32 KB cluster
-- take nearly twice their bytes.
function Installer.blockSize(path)
    local ok, p = pcall(io.popen, "stat -f -c %S '" .. path:gsub("'", "") .. "' 2>/dev/null")
    if not ok or not p then return 4096 end
    local out = p:read("*a") or ""
    p:close()
    local n = tonumber(out:match("%d+"))
    if n and n >= 512 and n <= 1024 * 1024 then return n end
    return 4096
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
function Installer:start(m, tier_name, dir, preview)
    if not Pack.supported(m or {}, dir) then return nil, "unsupported language" end
    if tier_name == Installer.MEDICINE then return self:startMedicine(dir, preview) end
    local folder = Pack.packPath(self.root, dir)
    -- Do not let the English fallback replace a manually installed German root pack.
    local prior = Pack.readWhole(folder .. "/manifest.json", 256 * 1024)
    local installed = prior and Pack.parseManifest(prior)
    if installed and not Pack.supported(installed, dir) then
        return nil, "Another pack already uses this folder. Nothing was changed."
    end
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

Job.stop = stopJob

--- Seconds the screen should wait before the next step: what is left of a retry's wait, a moment while a request is on
-- its way and there is nothing to tidy meanwhile, else 0.
function Job:delay()
    if self.request then return self.tidy and 0 or 0.1 end
    if not self.wait_until then return 0 end
    return math.max(0, self.wait_until - self.inst.now())
end

--- Work on the card that nothing waits for: fn(checkpoint) runs in slices while the next part is on its way, and what
-- is left of it before the copy ends.
function Job:tidyLater(fn)
    self.tidy = self.tidy or {}
    self.tidy[#self.tidy + 1] = coroutine.create(function()
        fn(function() if clock() >= self.tidy_until then coroutine.yield() end end)
    end)
end

--- One slice of it. Returns false when there is none.
function Job:tidySlice()
    local co = self.tidy and self.tidy[1]
    if not co then return false end
    self.tidy_until = clock() + Installer.SLICE_S
    local ok, err = coroutine.resume(co)
    if not ok then log("install: tidying ended with an error:", tostring(err)) end
    if coroutine.status(co) == "dead" then
        table.remove(self.tidy, 1)
        if #self.tidy == 0 then self.tidy = nil end
    end
    return true
end

--- The part holds every block of its range: the ones kept for it one at a time are on the card twice now.
function Job:dropFetched(step)
    if step.kind ~= "shard" or not step.shard then return end
    self:tidyLater(function(checkpoint)
        local n = Installer.dropFetchedOfPart(self.folder, self.m, step.shard, checkpoint)
        if n > 0 then log("install: dropped", n, "blocks fetched one at a time for", step.file) end
    end)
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
    self:dropFetched(step)
end

-- Hashes `path` in slices; returns true when finished (self.hash_hex set).
function Job:hashSlice(path, size)
    if not self.hash then
        self.hash = { h = Sha.new(), fh = io.open(path, "rb"), pos = 0 }
        if not self.hash.fh then return nil, "unreadable" end
    end
    local H = self.hash
    local deadline, stop_at = clock() + Installer.SLICE_S, math.min(H.pos + Installer.HASH_SLICE, size)
    while H.pos < stop_at do
        local want = math.min(1024 * 1024, stop_at - H.pos)
        local piece = H.fh:read(want)
        if not piece or #piece ~= want then H.fh:close() self.hash = nil return nil, "short read" end
        H.h:update(piece)
        H.pos = H.pos + want
        if clock() >= deadline then break end
    end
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
        if not self.manifest_written then
            if not writeAtomic(self.folder .. "/manifest.json", self.m.text) then
                return self:fail("Could not write the manifest to the card.")
            end
            self.manifest_written = true
            -- Articles kept one at a time for a pack this one replaced can no longer be read: drop them.
            self:tidyLater(function(checkpoint) Installer.dropOtherBuilds(self.folder, Pack.fetchedKeyOf(self.m), checkpoint) end)
        end
        if self:tidySlice() then return "working" end
        self.status = "done"
        self.message = "Wikipedia is ready."
        log("install done:", string.format("%d bytes", self.bytes_total))
        return "done"
    end
    local path = self.folder .. "/" .. step.file
    local part = path .. ".part"

    if step.action == "skip" then
        self:dropFetched(step) -- what a Stop left of it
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
        local code, _headers, data = inst:answer(self, Installer.partUrl(self.m, self.m.url, step),
            { Range = string.format("bytes=%d-%d", first, last), ["Accept-Encoding"] = "identity" }, (last - first + 1) + 64 * 1024)
        if code == nil then
            self:tidySlice()
            return "working"
        end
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
    if not self.check_since then
        -- The checksum of a finished part is read back from the card in slices and takes minutes on the reader; the
        -- network is quiet meanwhile, which is why Wi-Fi was switched off under it (device log, Dec 27 21:01).
        self.check_since = os.time()
        log("install: checking", step.file, string.format("(%d bytes)", step.bytes))
    end
    local finished, hex = self:hashSlice(part, step.bytes)
    if finished == nil then
        os.remove(part)
        self.part_size = 0
        self.check_since = nil
        return "working"
    end
    if not finished then return "working" end
    log("install: checked", step.file, string.format("in %d s: %s", os.time() - (self.check_since or os.time()), hex == step.sha256 and "matches" or "does not match"))
    self.check_since = nil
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

-- The medicine set ----------------------------------------------------------------------------------------------

--- The name `start` is given for it. The pack's other tiers are named by the manifest; this one is the set in medicine.lua.
Installer.MEDICINE = "medicine"

-- A request asks for at most this many separate ranges, whatever the slice: a host answers a list of ranges with
-- one multipart body, and the longer the list the longer the header and the work for the host.
Installer.MEDICINE_RANGES = 40

--- The blocks of `set` that are not on the device yet, for the pack on it: { list = { record, ... }, bytes, count,
-- in_set (blocks of the set the pack has), on_parts (already in a part on the device), kept (fetched before) }.
-- A record is { block, shard, offset, csize, usize } as BlocksDir gives it; the list is by part, then offset, so
-- blocks that lie side by side go in one range. The screen supplies a checkpoint so the walk can yield for input.
function Installer.medicinePlan(pack, set, checkpoint)
    if not pack:ensureWarm() then return nil, "the pack's directory could not be read" end
    local count = pack.blocksdir.count
    if set.blocks ~= count then return nil, "the medicine list is for a pack of another size" end
    local lfs_ok, lfs = pcall(require, "libs/libkoreader-lfs")
    local key = pack:fetchedKey()
    local fetched_dir = pack.folder .. "/fetched/" .. key
    local have_dir = lfs_ok and lfs.attributes(fetched_dir, "mode") == "directory"
    local plan = { list = {}, bytes = 0, disk = 0, count = 0, in_set = 0, on_parts = 0, kept = 0, articles = set.articles }
    local bs = Installer.blockSize(pack.folder)
    plan.block_size = bs
    plan.key, plan.folder, plan.present = key, pack.folder, pack.shard_present
    -- Without a downloaded part, only complete files belonging to this build count. Skip absent
    -- thousand-block folders, rather than trying to open tens of thousands of non-existent files.
    local bucket, exists
    local function kept(b, size)
        if not have_dir then return false end
        local next_bucket = math.floor(b / 1000)
        if bucket ~= next_bucket then
            bucket = next_bucket
            exists = lfs.attributes(fetched_dir .. "/" .. bucket, "mode") == "directory"
        end
        return exists and Pack.fileSize(pack:fetchedPath(b)) == size
    end
    local function before(a, b)
        if a.shard ~= b.shard then return a.shard < b.shard end
        return a.offset < b.offset
    end
    local ordered = true
    -- One sequential read per 64 KiB, not one seek/read per tagged block. Same 16-byte
    -- records as BlocksDir:record. Never silently omit a slice that failed to read.
    local per = 4096
    for first = 0, count - 1, per do
        local last = math.min(first + per, count) - 1
        local data = pack.blocksdir.source:read(12 + first * 16, (last - first + 1) * 16)
        if not data then return nil, "the pack's directory could not be read" end
        set:each(function(b)
            local i = (b - first) * 16 + 1
            local shard, size = Pack.u16(data, i), Pack.u32(data, i + 8)
            plan.in_set = plan.in_set + 1
            if pack.shard_present[shard] then
                plan.on_parts = plan.on_parts + 1
            elseif kept(b, size) then
                plan.kept = plan.kept + 1
            else
                local rec = { block = b, shard = shard, offset = Pack.u32(data, i + 4), csize = size, usize = Pack.u32(data, i + 12) }
                local prev = plan.list[#plan.list]
                if prev and before(rec, prev) then ordered = false end
                plan.list[#plan.list + 1] = rec
                plan.bytes = plan.bytes + size
                plan.disk = plan.disk + math.ceil(size / bs) * bs
            end
            if checkpoint then checkpoint() end
        end, first, last)
        if checkpoint then checkpoint() end
    end
    if not ordered then table.sort(plan.list, before) end
    plan.count = #plan.list
    return plan
end

local MJob = {}
MJob.__index = MJob
Installer.MJob = MJob

--- Starts fetching the medicine set for the pack in <root>/<dir>. Returns the job, or nil and a sentence. The job
-- answers what the install screen asks of any job (step, stop, delay, bytesDone, the counts and `retrying`).
function Installer:startMedicine(dir, preview)
    local pack, why = Pack.open(self.root, dir or "")
    if not pack then return nil, "Wikipedia is not on the device yet (" .. tostring(why) .. ")." end
    local function out(msg) pack:close() return nil, msg end
    local ok, werr = pack:warm()
    if not ok then return out("The pack's directory could not be read (" .. tostring(werr) .. ").") end
    local Medicine = require("shelf/items/wikipedia/medicine")
    local set, swhy = Medicine.load(pack:fetchedKey())
    if not set then return out(swhy) end
    -- Reuse only this screen's completed count. Check the installed build, parts and free
    -- space again before writing. Continue after Stop makes a fresh count, not this one.
    local plan, pwhy = preview
    if plan then
        local changed = "The pack changed. Open Get Wikipedia again."
        if plan.folder ~= pack.folder or plan.key ~= pack:fetchedKey() or plan.block_size ~= Installer.blockSize(pack.folder)
                or set.blocks ~= pack.blocksdir.count then return out(changed) end
        for i, present in pairs(pack.shard_present) do
            if plan.present[i] ~= present then return out(changed) end
        end
    else
        plan, pwhy = Installer.medicinePlan(pack, set)
    end
    if not plan then return out(pwhy) end
    if plan.count == 0 then return out("The medicine articles are all on the device already.") end
    local keep = Installer.keepFree("medicine")
    local free = Installer.freeBytes(pack.folder)
    -- Each block is a file of its own, and a card hands room out in clusters: what the files take, not their bytes.
    local need = plan.disk
    if free and free < need + keep then
        return out(string.format("Not enough room. This needs %s and keeps %s free for books; there is %s left.",
            Installer.formatBytes(need), Installer.formatBytes(keep), Installer.formatBytes(free)))
    end
    local name = pack.manifest.pack ~= "" and pack.manifest.pack or Pack.packLanguage(pack.manifest)
    local base = self.host .. name .. "/manifest.json"
    local urls = {}
    for i, shard in ipairs(pack.manifest.shards) do urls[i - 1] = Installer.partUrl(pack.manifest, base, shard) end
    local job = setmetatable({
        inst = self, pack = pack, plan = plan, urls = urls, kind = "medicine", set = set,
        pos = 1, done = {}, blocks_done = 0, status = "working", message = "", done_bytes = 0, part_size = 0,
        bytes_total = plan.bytes, started = os.time(), transferred = 0, chunk = self.chunk, failures = 0, ok_run = 0,
        articles = set.articles, requests = 0,
    }, MJob)
    log("medicine started:", string.format("%d blocks, %d bytes to fetch (%d on the card in %d byte units); %d in parts on the device, %d kept before",
        plan.count, plan.bytes, plan.disk, plan.block_size, plan.on_parts, plan.kept))
    return job
end

function MJob:bytesDone() return self.done_bytes end

--- What the screen reads for "Copying <name> (<size>)": the whole fetch is one step.
function MJob:current() return { file = "medicine", bytes = self.bytes_total, kind = "medicine" } end
function MJob:partName() return "the medicine articles" end

function MJob:close()
    if self.pack then self.pack:close() self.pack = nil end
end

function MJob:fail(message)
    self.status = "error"
    self.message = message
    self.wait_until, self.retrying = nil, nil
    log("medicine ended with an error", string.format("(%d of %d blocks done):", self.blocks_done, self.plan.count), message)
    self:close()
    return "error"
end

MJob.stop = stopJob

function MJob:delay()
    if self.request then return 0.1 end
    if not self.wait_until then return 0 end
    return math.max(0, self.wait_until - self.inst.now())
end

--- A request failed on the way: the same waits and smaller slices as a part's copy (Job:retryLater).
function MJob:retryLater(code)
    self.failures = self.failures + 1
    local waits = self.inst.retry_waits
    local wait = waits[self.failures]
    if not wait then return false end
    self.chunk = math.max(math.min(self.inst.min_chunk, self.inst.chunk), math.floor(self.chunk / 2))
    self.ok_run = 0
    if wait > 0 then self.wait_until = self.inst.now() + wait end
    self.retrying = { file = "medicine", try = self.failures, of = #waits, wait = wait }
    self.changed = true
    self.message = string.format("The connection dropped. Trying again in %d s (%d of %d).", wait, self.failures, #waits)
    log("medicine:", tostring(code), string.format("after %d of %d blocks; try %d of %d in %d s, slice %d bytes",
        self.blocks_done, self.plan.count, self.failures, #waits, wait, self.chunk))
    return true
end

--- The next request's blocks: from `pos`, the blocks of one part that are not done, up to the slice and the range
-- limit. Returns { shard, blocks = { record, ... }, ranges = { {first, last}, ... }, bytes } or nil when none is left.
function MJob:nextBatch()
    local list, done = self.plan.list, self.done
    while self.pos <= #list and done[self.pos] do self.pos = self.pos + 1 end
    if self.pos > #list then return nil end
    local first = list[self.pos]
    local batch = { shard = first.shard, blocks = {}, ranges = {}, bytes = 0 }
    local i = self.pos
    while i <= #list do
        local rec = list[i]
        if rec.shard ~= first.shard then break end
        if not done[i] then
            local last = batch.ranges[#batch.ranges]
            if last and rec.offset == last[2] + 1 then
                last[2] = rec.offset + rec.csize - 1
            else
                if #batch.ranges >= Installer.MEDICINE_RANGES then break end
                batch.ranges[#batch.ranges + 1] = { rec.offset, rec.offset + rec.csize - 1 }
            end
            batch.blocks[#batch.blocks + 1] = { rec = rec, i = i }
            batch.bytes = batch.bytes + rec.csize
            if batch.bytes >= self.chunk then break end
        end
        i = i + 1
    end
    return batch
end

--- Splits a multipart/byteranges body into { { first, last, data }, ... }, or a single range's body. nil and why when
-- the answer is not what was asked for.
function Installer.parseRanges(headers, body)
    headers = headers or {}
    local ctype = tostring(headers["content-type"] or "")
    local boundary = ctype:match('[Bb]oundary="?([^";%s]+)"?')
    if not boundary then
        local a, b = tostring(headers["content-range"] or ""):match("bytes (%d+)%-(%d+)/")
        if not a then return nil, "the pack's host sent no range" end
        a, b = tonumber(a), tonumber(b)
        if #body ~= b - a + 1 then return nil, "the download was cut short" end
        return { { a, b, body } }
    end
    local parts = {}
    local delim = "--" .. boundary
    local pos = body:find(delim, 1, true)
    while pos do
        local after = pos + #delim
        if body:sub(after, after + 1) == "--" then break end -- the closing boundary
        local head_end = body:find("\r\n\r\n", after, true)
        if not head_end then return nil, "the download was cut short" end
        local head = body:sub(after, head_end - 1)
        local a, b = head:match("[Cc]ontent%-[Rr]ange:%s*bytes (%d+)%-(%d+)/")
        if not a then return nil, "the pack's host sent a part with no range" end
        a, b = tonumber(a), tonumber(b)
        local data_from = head_end + 4
        if data_from + (b - a) > #body then return nil, "the download was cut short" end
        parts[#parts + 1] = { a, b, body:sub(data_from, data_from + (b - a)) }
        pos = body:find(delim, data_from + (b - a) + 1, true)
    end
    if #parts == 0 then return nil, "the pack's host sent no range" end
    return parts
end

local ZSTD_MAGIC = "\40\181\47\253"

--- One request: ranges of one part, the blocks inside them written to the folder of fetched blocks. Returns "working"
-- (more to do), "done", "stopped" or "error".
function MJob:step()
    if self.stop_requested then
        self.stop_requested = nil
        self.wait_until, self.retrying = nil, nil
        self.status = "stopped"
        self.message = "Stopped. What was fetched is kept; start again to continue."
        log("medicine stopped by Stop at", string.format("%d of %d blocks", self.blocks_done, self.plan.count))
        self:close()
        return "stopped"
    end
    if self.wait_until then
        if self.inst.now() < self.wait_until then return "working" end
        self.wait_until, self.retrying, self.message = nil, nil, ""
        self.changed = true
    end
    if self.arrived then return self:keepArrived() end
    local inst = self.inst
    local batch = self:nextBatch()
    if not batch then
        self.status = "done"
        self.message = "The medicine articles are ready."
        log("medicine done:", string.format("%d blocks, %d bytes, %d requests", self.blocks_done, self.done_bytes, self.requests))
        self:close()
        return "done"
    end
    local ranges = {}
    for _i, r in ipairs(batch.ranges) do ranges[#ranges + 1] = r[1] .. "-" .. r[2] end
    -- A host that ignores Range would send the whole part (268 MB): stop at what was asked for, and the multipart
    -- framing (a boundary, two headers and a blank line a range, under 250 bytes).
    if not self.request then self.requests = self.requests + 1 end
    local code, headers, body = inst:answer(self, self.urls[batch.shard], { Range = "bytes=" .. table.concat(ranges, ",") },
        batch.bytes + #ranges * 250 + 2048)
    if code == nil then return "working" end
    if code ~= 206 then
        if code == 200 then return self:fail("The pack's host does not send parts of a file, so the medicine articles cannot be fetched.") end
        if code == 404 or code == 410 then return self:fail("This pack is no longer on the pack's host.") end
        if tostring(code):find("too much data", 1, true) then
            return self:fail("The pack's host sent more than was asked for.")
        end
        if transient(code) and self:retryLater(code) then return "working" end
        if type(code) == "number" then return self:fail("The pack's host answered " .. code .. ".") end
        return self:fail("The connection dropped while fetching the medicine articles, and " .. self.failures .. " tries did not get through. What arrived is kept; start again to continue.")
    end
    local parts, why = Installer.parseRanges(headers, body)
    if not parts then
        -- A body cut short is a connection that dropped; a host that answers in another shape is not asked again.
        if why == "the download was cut short" and self:retryLater("cut short") then return "working" end
        return self:fail(why .. ".")
    end
    self.arrived = { blocks = batch.blocks, parts = parts, bytes = #body, at = 1, kept = 0 }
    return self:keepArrived()
end

--- Each wanted block that lies whole inside a received range is checked and kept. A request brings a hundred or more,
-- each a file of its own, so they are written in slices; a Stop in between keeps the ones that are written.
function MJob:keepArrived()
    local inst, pack, arrived = self.inst, self.pack, self.arrived
    local deadline = clock() + Installer.SLICE_S
    while arrived.at <= #arrived.blocks do
        local item = arrived.blocks[arrived.at]
        local rec = item.rec
        for _j, p in ipairs(arrived.parts) do
            local a, b, data = p[1], p[2], p[3]
            if rec.offset >= a and rec.offset + rec.csize - 1 <= b then
                local frame = data:sub(rec.offset - a + 1, rec.offset - a + rec.csize)
                if #frame ~= rec.csize or frame:sub(1, 4) ~= ZSTD_MAGIC then
                    return self:fail("What the pack's host sent is not the pack's blocks. Nothing wrong was kept.")
                end
                -- The first block of every request is decoded with the pack's dictionary: a host that has rebuilt
                -- the pack serves other blocks at these places, and the check says so before any is kept.
                if arrived.kept == 0 then
                    local okd, raw = pcall(pack.zstd.decompress, pack.dict, frame, rec.usize)
                    if not (okd and raw) then
                        return self:fail("What the pack's host sent is not this build of the pack (it was rebuilt). Nothing wrong was kept.")
                    end
                end
                local path = pack:fetchedPath(rec.block)
                local dir = path:gsub("/[^/]*$", "")
                if dir ~= arrived.dir then mkdirs(dir) arrived.dir = dir end
                local fh = io.open(path, "wb")
                local ok = fh and fh:write(frame)
                if fh then fh:close() end
                if not ok then
                    os.remove(path)
                    return self:fail("A block could not be written to the device. Is it full? What was fetched is kept.")
                end
                pack:noteFetched(rec.block)
                self.done[item.i] = true
                self.blocks_done = self.blocks_done + 1
                self.done_bytes = self.done_bytes + rec.csize
                arrived.kept = arrived.kept + 1
                break
            end
        end
        arrived.at = arrived.at + 1
        if clock() >= deadline and arrived.at <= #arrived.blocks then return "working" end
    end
    self.arrived = nil
    self.transferred = self.transferred + arrived.bytes
    if arrived.kept == 0 then
        -- Answered 206 and gave none of the blocks asked for: do not ask for the same thing for ever.
        if self:retryLater("no block in the answer") then return "working" end
        return self:fail("The pack's host did not send the blocks asked for.")
    end
    self.failures = 0
    self.ok_run = self.ok_run + 1
    if self.ok_run >= 6 and self.chunk < inst.chunk then
        self.chunk = math.min(inst.chunk, self.chunk * 2)
        self.ok_run = 0
    end
    self.changed = true
    return "working"
end

return Installer
