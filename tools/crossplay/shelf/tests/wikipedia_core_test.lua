-- Pure-logic tests for the Wikipedia pack reader, article layout and installer (no UI, no network).
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/wikipedia_core_test.lua
-- Builds two small packs with tools_local/wikipedia (python3 and the zstd command line) the first time it runs.
local T = require("testlib")
local J = require("shelf/items/wikipedia/json")
local fold = require("shelf/items/wikipedia/fold")
local P = require("shelf/items/wikipedia/pack")
local A = require("shelf/items/wikipedia/article")
local I = require("shelf/items/wikipedia/installer")
local Sha = require("shelf/items/wikipedia/sha256")

local ROOT = package.path:match("([^;]*)/plugins/shelf%.koplugin/%?%.lua")
local TMP = (os.getenv("TMPDIR") or "/tmp") .. "/wikipedia-core-test"
local HOST = TMP .. "/host"

local function sh(cmd) return os.execute(cmd) end
if not io.open(HOST .. "/en/manifest.json", "rb") then
    sh("mkdir -p " .. TMP)
    -- Prefer the committed fixture (built by gen/wikipedia/build_test_packs.py); CI has no crosspoint-reader
    -- checkout to rebuild it from. Delete fixture-host/ and rerun the builder to refresh it.
    local FIXTURE = ROOT .. "/tools/crossplay/shelf/gen/wikipedia/fixture-host"
    local ok
    if io.open(FIXTURE .. "/en/manifest.json", "rb") then
        ok = sh("rm -rf '" .. HOST .. "' && cp -r '" .. FIXTURE .. "' '" .. HOST .. "'")
    else
        ok = sh("python3 " .. ROOT .. "/tools/crossplay/shelf/gen/wikipedia/build_test_packs.py " .. HOST .. " > " .. TMP .. "/build.out 2>&1")
    end
    assert(ok == 0 or ok == true, "could not set up the test packs (see " .. TMP .. "/build.out)")
end

local function lister(root)
    local out = {}
    local p = io.popen("ls -1 '" .. root .. "'")
    for name in p:lines() do out[#out + 1] = name end
    p:close()
    return out
end

-- JSON ---------------------------------------------------------------------------------
do
    local v = J.decode('{"a":1,"b":[1,2,{"c":"x\\ny"}],"d":null,"e":true,"f":"\\u00e9\\ud83d\\ude00","g":-2.5e1}')
    T.eq(v.a, 1, "json number")
    T.eq(v.b[3].c, "x\ny", "json escapes")
    T.eq(v.d, J.null, "json null inside a table")
    T.eq(v.e, true, "json true")
    T.eq(v.f, "\195\169\240\159\152\128", "json \\u escapes and a surrogate pair")
    T.eq(v.g, -25, "json exponent")
    T.eq(J.decode("{"), nil, "unterminated json is refused")
    T.eq(J.decode("nonsense"), nil, "nonsense is refused")
    T.eq(J.decode('{"a":1} x'), nil, "trailing text is refused")
    T.eq(J.encode({ a = 1, b = { 1, 2 }, c = 'q"\n' }), '{"a":1,"b":[1,2],"c":"q\\"\\n"}', "json encode")
end

-- The fold ------------------------------------------------------------------------------
do
    T.eq(fold("New York City"), "new york city", "fold: ascii")
    T.eq(fold("  New__York  "), "new york", "fold: spaces and underscores")
    T.eq(fold("\195\137mile Zola"), "emile zola", "fold: accent")
    T.eq(fold("\206\169mega"), "\207\137mega", "fold: omega")
    T.eq(fold("\208\153\208\190\208\180"), "\208\184\208\190\208\180", "fold: cyrillic")
    T.eq(fold("\230\157\177\228\186\172"), "\230\157\177\228\186\172", "fold: cjk passes through")
    T.eq(fold("\195\159"), "\195\159", "fold: eszett stays")
    T.eq(fold(""), "", "fold: empty")
    T.eq(fold("a\255b"), "a\255b", "fold: invalid byte passes through")
    local vectors = dofile(ROOT .. "/tools/crossplay/shelf/tests/wikipedia_fold_vectors.lua")
    local wrong = 0
    for _i, v in ipairs(vectors) do if fold(v[1]) ~= v[2] then wrong = wrong + 1 end end
    T.ok(#vectors >= 300, "fold vectors loaded (" .. #vectors .. ")")
    T.eq(wrong, 0, "all fold vectors agree with the builder")
end

-- Manifest, names, folders ------------------------------------------------------------------
do
    local json = [[{"format":1,"pack":"en","snapshot":"2026-05-13","built":"2026-09-11T21:11:33Z","articles":12,"entries":15,"blocks":3,
      "dict":{"file":"dict.zst","bytes":110000,"sha256":"aa"},"blocksdir":{"file":"blocks.dir","bytes":48},
      "titles":[{"file":"titles.0.idx","tier":0,"bytes":100},{"file":"titles.1.idx","tier":1,"bytes":200}],
      "shards":[{"file":"shards/000.blk","tier":0,"bytes":1000,"firstBlock":0,"blocks":2},{"file":"shards/001.blk","tier":1,"bytes":2000,"firstBlock":2,"blocks":1}],
      "tiers":[{"name":"essentials","shards":1,"articles":8,"bytes":5},{"name":"all","shards":2,"articles":12,"bytes":122260}]}]]
    local m = P.parseManifest(json)
    T.ok(m ~= nil and m.valid, "manifest parses")
    T.eq(m.pack, "en", "manifest pack")
    T.eq(m.built, "2026-09-11T21:11:33Z", "manifest built")
    T.ok(m.articles == 12 and m.entries == 15 and m.blocks == 3, "manifest counts")
    T.ok(m.dict.file == "dict.zst" and m.dict.bytes == 110000, "manifest dict")
    T.ok(#m.titles == 2 and m.titles[2].tier == 1 and m.titles[2].file == "titles.1.idx", "manifest titles")
    T.ok(#m.shards == 2 and m.shards[2].first_block == 2 and m.shards[2].blocks == 1, "manifest shards")
    T.ok(#m.tiers == 2 and m.tiers[1].shards == 1 and m.tiers[2].bytes == 122260, "manifest tiers")
    T.eq(P.parseManifest('{"format":2}'), nil, "format 2 is refused")
    T.eq(P.parseManifest("nonsense"), nil, "nonsense is refused")
    T.eq(P.parseManifest('{"format":1}'), nil, "a manifest with no files is refused")
    local esc = P.parseManifest('{"format":1,"pack":"a\\"b","snapshot":"\\u00e9","dict":{"file":"d","bytes":1},"blocksdir":{"file":"b","bytes":1},"titles":[{"file":"t","bytes":1}],"shards":[{"file":"s","bytes":1}]}')
    T.ok(esc ~= nil and esc.pack == 'a"b' and esc.snapshot == "\195\169" and esc.built == "", "manifest escapes and defaults")

    local de = P.parseManifest('{"format":1,"pack":"de","lang":"de","name":"Deutsch","facts":"Kurzinfo","dict":{"file":"d","bytes":1},"blocksdir":{"file":"b","bytes":1},"titles":[{"file":"t","bytes":1}],"shards":[{"file":"s","bytes":1}]}')
    T.ok(P.packName(de) == "Deutsch" and P.factsHeading(de) == "Kurzinfo" and P.packLanguage(de) == "de", "German manifest fields")
    T.ok(P.packName(m) == "English" and P.factsHeading(m) == "Quick facts" and P.packLanguage(m) == "en", "English defaults")
    local fr = P.parseManifest('{"format":1,"pack":"fr","dict":{"file":"d","bytes":1},"blocksdir":{"file":"b","bytes":1},"titles":[{"file":"t","bytes":1}],"shards":[{"file":"s","bytes":1}]}')
    T.eq(P.packName(fr), "FR", "a pack with no name is called by its code")

    T.eq(P.packPath("/w", ""), "/w", "root pack path")
    T.eq(P.packPath("/w", "de"), "/w/de", "language pack path")
    for _i, ok in ipairs({ "de", "pt-br" }) do T.ok(P.isPackDirName(ok), "pack folder " .. ok) end
    for _i, bad in ipairs({ "shards", "overlay", "DE", ".hidden", "", "a-name-far-too-long", "2026", "-de" }) do
        T.ok(not P.isPackDirName(bad), "not a pack folder: '" .. bad .. "'")
    end
    T.eq(P.snapshotMonth("2026-10-10"), "October 2026", "snapshot month")
    T.eq(P.snapshotMonth("someday"), "someday", "snapshot month passes odd text")
    T.eq(P.withCommas(7183042), "7,183,042", "thousands separators")
    T.eq(P.withCommas(999), "999", "no separator under a thousand")
    T.eq(P.locatorBlock(P.makeLocator(1048575, 4095)), 1048575, "locator block")
    T.eq(P.locatorSlot(P.makeLocator(1048575, 4095)), 4095, "locator slot")
    T.eq(P.makeLocator(5, 7), 5 * 4096 + 7, "locator layout")
end

-- State ----------------------------------------------------------------------------------------
do
    local s = P.newState()
    s:touch({ title = "Dog", locator = 2 })
    s:touch({ title = "Cat", locator = 1 })
    s:touch({ title = "Dog", locator = 2 })
    T.ok(#s.recent == 2 and s.recent[1].title == "Dog" and s.recent[2].title == "Cat", "touch moves to the front without duplicates")
    for i = 1, 20 do s:touch({ title = "A" .. i, locator = 100 + i }) end
    T.eq(#s.recent, P.MAX_RECENT, "recent is capped at ten")
    s.current = { title = 'Say "hi"', locator = 9 }
    s.current_page = 3
    local back = P.newState()
    T.ok(back:fromJson(s:toJson()), "state round trip parses")
    T.ok(back.current.title == 'Say "hi"' and back.current.locator == 9 and back.current_page == 3, "continue point round trips")
    T.ok(#back.recent == #s.recent and back.recent[1].title == s.recent[1].title, "recent round trips")
    T.ok(not P.newState():fromJson("{"), "damaged state is refused")
end

-- Index and block layout from a hand-built file ---------------------------------------------------
local function le32(n) return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256) end
local function le16(n) return string.char(n % 256, math.floor(n / 256) % 256) end

do
    -- A block with two articles.
    local function article(title, headings, xhtml)
        local parts = { le16(#title), title, le16(#headings) }
        for _i, h in ipairs(headings) do parts[#parts + 1] = string.char(#h) .. h end
        parts[#parts + 1] = le32(#xhtml)
        parts[#parts + 1] = xhtml
        return table.concat(parts)
    end
    local a1 = article("Cat", { "Quick facts", "Etymology" }, "<html><body><p>A cat.</p></body></html>")
    local a2 = article("Dog", {}, "<html><body><p>A dog.</p></body></html>")
    local head = 4 + 3 * 4
    local block = le16(2) .. le16(0) .. le32(head) .. le32(head + #a1) .. le32(head + #a1 + #a2) .. a1 .. a2
    T.eq(P.blockSlots(block), 2, "block has two slots")
    local v = P.blockArticle(block, 0)
    T.ok(v.title == "Cat" and #v.headings == 2 and v.headings[2] == "Etymology" and v.xhtml:find("A cat.", 1, true), "block article 0")
    local d = P.blockArticle(block, 1)
    T.ok(d.title == "Dog" and #d.headings == 0, "block article 1")
    T.eq(P.blockArticle(block, 2), nil, "no slot 2")
    T.eq(P.blockArticle(block:sub(1, #block - 10), 1), nil, "a torn block is refused")
end

do
    local entries = {
        { title = "Color", locator = 5, redirect = false }, { title = "Colour", locator = 5, redirect = true },
        { title = "NYC", locator = 7, redirect = true }, { title = "New York City", locator = 7, redirect = false },
        { title = "A1", locator = 11, redirect = false },
    }
    local rows = P.oneRowPerArticle(entries, 8)
    T.eq(#rows, 3, "redirects fold into one row per article")
    T.ok(rows[1].title == "Color" and not rows[1].redirect, "the article's own title wins")
    T.ok(rows[2].title == "New York City" and not rows[2].redirect, "an article replaces its redirect in the redirect's place")
    T.eq(#P.oneRowPerArticle(entries, 2), 2, "capped at max")
end

-- The real packs ------------------------------------------------------------------------------------------
local en = assert(P.open(HOST .. "/en", ""))
do
    T.ok(en.manifest.articles == 39 and #en.indexes == 2 and en.shards_present == 3, "the english test pack opens whole")
end
en:close()

-- Install the english pack from the host folder into a card folder through the installer with a fake network.
local CARD = TMP .. "/card"
sh("rm -rf '" .. CARD .. "' && mkdir -p '" .. CARD .. "'")

local function fakeInstaller(opts)
    opts = opts or {}
    local inst = I.new{ root = CARD .. "/wikipedia", host = "http://host.test/wikipedia/", chunk = opts.chunk or 40000,
        retry_waits = opts.retry_waits or { 0, 0, 0 }, min_chunk = opts.min_chunk, now = opts.now }
    inst.requests = {}
    inst.corrupt = {}
    function inst:fetchText(url)
        local path = url:match("^http://host%.test/wikipedia/([^?]*)")
        return P.readWhole(HOST .. "/" .. path)
    end
    function inst:get(url, req)
        local path = url:match("^http://host%.test/wikipedia/([^?]*)")
        local rng = req.headers and req.headers.Range
        self.requests[#self.requests + 1] = path .. " " .. (rng or "")
        if self.down then return "connection refused" end
        -- A part's request that fails on the way: `faults` is a list taken one a request (a code, or a sentence such
        -- as "timeout"), `fault_fn(n, path)` decides by the request's number.
        if path:find("shards/", 1, true) then
            if self.faults and #self.faults > 0 then return table.remove(self.faults, 1) end
            local f = self.fault_fn and self.fault_fn(#self.requests, path)
            if f then return f end
        end
        local f = io.open(HOST .. "/" .. path, "rb")
        if not f then return 404 end
        local data = f:read("*a")
        f:close()
        if self.corrupt[path] and self.corrupt[path] > 0 then
            self.corrupt[path] = self.corrupt[path] - 1
            local mid = math.floor(#data / 2)
            data = data:sub(1, mid - 1) .. string.char((data:byte(mid) + 1) % 256) .. data:sub(mid + 1)
        end
        local code = 200
        local reply_headers = {}
        if rng and rng:find(",", 1, true) and not self.ignore_range then
            -- A list of ranges: one multipart/byteranges body, as the pack's host answers it.
            local parts = {}
            for a, b in rng:gmatch("(%d+)%-(%d+)") do
                a, b = tonumber(a), tonumber(b)
                if a >= #data then return 416 end
                b = math.min(b, #data - 1)
                local body = data:sub(a + 1, b + 1)
                -- A host that rebuilt the pack: a frame's magic and nothing that decodes.
                if self.rebuilt then body = "\40\181\47\253" .. string.rep("x", math.max(0, #body - 4)) end
                parts[#parts + 1] = string.format("--BOUND0001\r\nContent-Type: application/octet-stream\r\nContent-Range: bytes %d-%d/%d\r\n\r\n%s\r\n",
                    a, b, #data, body)
            end
            data = table.concat(parts) .. "--BOUND0001--\r\n"
            reply_headers = { ["content-type"] = "multipart/byteranges; boundary=BOUND0001" }
            code = 206
            rng = nil
        elseif rng and not self.ignore_range then
            local a, b = rng:match("bytes=(%d+)%-(%d*)")
            a = tonumber(a)
            b = tonumber(b) or #data - 1
            if a >= #data then return 416 end
            b = math.min(b, #data - 1)
            reply_headers = { ["content-range"] = string.format("bytes %d-%d/%d", a, b, #data) }
            data = data:sub(a + 1, b + 1)
            code = 206
        end
        if self.chop and #data > 0 and code == 206 and rng == nil and reply_headers["content-type"] then
            -- A multipart answer that stops in the middle: the connection dropped.
            self.chop = self.chop - 1
            if self.chop >= 0 then data = data:sub(1, math.floor(#data * 0.6)) end
        end
        if req.sink then
            req.sink(data)
            req.sink(nil)
        end
        return code, reply_headers, ""
    end
    return inst
end

do
    -- Parsing and checks.
    local text = P.readWhole(HOST .. "/en/manifest.json")
    local m, why = I.parseManifest(text)
    T.ok(m ~= nil, "installer accepts the manifest " .. tostring(why))
    T.eq(I.parseManifest(text:gsub("shards/000.blk", "../x"):gsub("shards/000.blk", "../x")), nil, "a file name that leaves the folder is refused")
    T.eq(I.parseManifest((text:gsub('"sha256": "%x+"', '"sha256": "zz"', 1))), nil, "a bad checksum is refused")

    local files = I.filesForTier(m, "essentials")
    T.eq(#files, 4, "essentials: dict, directory, first index, first shard")
    T.ok(files[1].kind == "dict" and files[2].kind == "blocksdir" and files[3].file == "titles.0.idx" and files[4].file == "shards/000.blk", "essentials order")
    files = I.filesForTier(m, "all")
    T.eq(#files, 7, "all: seven files")
    T.ok(files[5].file == "titles.1.idx" and files[6].file == "shards/001.blk" and files[7].file == "shards/002.blk", "the second index precedes the second tier's shards")
    T.eq(I.filesForTier(m, "nope"), nil, "an unknown tier has no files")
    local sum = m.dict.bytes + m.blocksdir.bytes + m.titles[1].bytes + m.shards[1].bytes
    T.eq(I.tierBytes(m, "essentials"), sum, "essentials bytes are dict + directory + first index + first shard")

    -- Middle sizes: everything cut after its first N parts.
    T.eq(I.partsOf("parts:2"), 2, "parts:2 names two parts")
    T.ok(I.partsOf("all") == nil and I.partsOf("parts:0") == nil and I.partsOf("parts:x") == nil, "other names are not middle sizes")
    files = I.filesForTier(m, "parts:2")
    T.eq(#files, 6, "parts:2: dict, directory, first index, first shard, second index, second shard")
    T.ok(files[5].file == "titles.1.idx" and files[6].file == "shards/001.blk", "parts:2 is the order of all, cut after the second shard")
    T.eq(#I.filesForTier(m, "parts:1"), #I.filesForTier(m, "essentials"), "one part is the essentials' files")
    T.eq(I.tierBytes(m, "parts:3"), I.tierBytes(m, "all"), "as many parts as the pack has is everything")
    T.eq(I.tierBytes(m, "parts:99"), I.tierBytes(m, "all"), "more parts than the pack has is everything")
    -- The essentials with every title: the files of the essentials and the later title index, no later part.
    files = I.filesForTier(m, I.INDEX)
    T.eq(#files, 5, "index: the essentials' four files and the second title index")
    T.ok(files[3].file == "titles.0.idx" and files[4].file == "shards/000.blk" and files[5].file == "titles.1.idx", "index: no part after the essentials'")
    T.eq(I.tierBytes(m, I.INDEX), I.tierBytes(m, "essentials") + m.titles[2].bytes, "index is the essentials plus the later titles")
    T.ok(I.tierBytes(m, I.INDEX) < I.tierBytes(m, "parts:2"), "index is smaller than the smallest middle size")
    T.eq(I.keepFree(I.INDEX), 1e9, "index leaves 1 GB free, as every size beyond the essentials")
    local mid = I.middleSizes(m, { 1e15 })
    T.ok(#mid == 1 and mid[1].name == "parts:2" and mid[1].bytes == I.tierBytes(m, "parts:2"), "the one size strictly between essentials and all")
    T.eq(#I.middleSizes(m, { 1 }), 0, "a target smaller than any middle size offers none")
    T.eq(#I.middleSizes(m, { 1e15, 1e15 }), 1, "two targets that land on the same part count offer it once")
    T.eq(#I.middleSizes({ tiers = {} }, nil), 0, "a pack without the two tiers has no middle sizes")
    T.ok(I.keepFree("essentials") < 10 * 1024 * 1024 and I.keepFree("parts:2") == 1e9 and I.keepFree("all") == 1e9,
        "the essentials keep the old 8 MB; bigger sizes keep 1 GB free")

    local plan = I.makePlan(m, "all", {}, {})
    T.ok(plan.bytes_total == I.tierBytes(m, "all") and plan.bytes_skipped == 0, "plan: nothing on the card")
    for _i, s in ipairs(plan.steps) do T.eq(s.action, "copy", "plan copies " .. s.file) end
    local existing = { ["dict.zst"] = m.dict.bytes, ["blocks.dir"] = m.blocksdir.bytes + 1 }
    local markers = { ["dict.zst"] = { bytes = m.dict.bytes, sha256 = m.dict.sha256 } }
    plan = I.makePlan(m, "all", existing, markers)
    T.eq(plan.steps[1].action, "skip", "right size and a marker: skip")
    T.eq(plan.steps[2].action, "copy", "wrong size: copy")
    existing["titles.0.idx"] = m.titles[1].bytes
    plan = I.makePlan(m, "all", existing, markers)
    T.eq(plan.steps[3].action, "verify", "right size and no marker: verify")
    T.eq(plan.bytes_skipped, m.dict.bytes, "skipped bytes")

    local round = I.parseMarkers(I.serializeMarkers({ ["a"] = { bytes = 3, sha256 = string.rep("a", 64) } }))
    T.ok(round.a and round.a.bytes == 3, "markers round trip")
    T.eq(next(I.parseMarkers("garbage")), nil, "garbage markers are ignored")

    T.eq(I.partUrl(m, "http://h/wikipedia/en/manifest.json", m.shards[1]), "http://h/wikipedia/en/shards/000.blk?v=" .. m.shards[1].sha256:sub(1, 12), "part url beside the manifest, keyed by checksum")
    local m2 = { base = "https://packs.example/wikipedia/en-2026-05-b3/" }
    T.eq(I.partUrl(m2, "http://h/wikipedia/en/manifest.json", { file = "dict.zst", sha256 = string.rep("a", 64) }),
        "https://packs.example/wikipedia/en-2026-05-b3/dict.zst?v=aaaaaaaaaaaa", "part url in the build's own directory")
    T.eq(I.formatBytes(381275792), "381 MB", "format MB")
    T.eq(I.formatBytes(11.5e9), "11.5 GB", "format GB")

    local langs = I.parseLanguages('[{"code":"en","name":"English","dir":""},{"code":"de","name":"Deutsch","dir":"de"},{"code":"../x","name":"bad"}]')
    T.ok(#langs == 1 and langs[1].code == "en", "German and a bad code are dropped from the host list")
    local alt = I.parseLanguages('[{"code":"de-at","name":"Deutsch"},{"code":"fr","name":"French"}]')
    T.ok(#alt == 1 and alt[1].code == "fr", "German variants excluded, unrelated languages preserved")
    local blocked = I.new{}
    local contacted = false
    blocked.fetchText = function() contacted = true end
    local skip = blocked:manifest({code="de", dir="de"})
    T.ok(not skip and not contacted, "a stale selection never requests a German manifest")
    T.eq(I.parseLanguages("not json")[1].code, "en", "an unreadable list falls back to English")
end

-- sha256 -----------------------------------------------------------------------------------------------------
do
    T.eq(Sha.of("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha256 of abc (" .. Sha.backend() .. ")")
    local h = Sha.new()
    h:update("a") h:update("") h:update("bc")
    T.eq(h:hex(), Sha.of("abc"), "sha256 in pieces")
    T.eq(Sha.of(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "sha256 of nothing")
end

-- A whole install with a fake network, resumed, damaged and finished ----------------------------------------------------
local function run(job, limit)
    local n = 0
    while n < (limit or 1000) do
        local s = job:step()
        n = n + 1
        if s ~= "working" then return s, n end
    end
    return "working", n
end

do
    local inst = fakeInstaller()
    local m = assert(I.parseManifest(P.readWhole(HOST .. "/en/manifest.json")))
    m.url = "http://host.test/wikipedia/en/manifest.json"
    local job = assert(inst:start(m, "essentials", ""))
    T.eq(job.bytes_total, I.tierBytes(m, "essentials"), "job knows what it will copy")
    -- Stop after a few slices, as the Stop button does; what arrived is kept.
    for _i = 1, 3 do job:step() end
    job:stop()
    T.eq(job:step(), "stopped", "Stop stops between slices")
    T.ok(P.fileSize(CARD .. "/wikipedia/manifest.json") == nil, "no manifest until everything is on the card")

    -- Start again: a new job continues from the part file.
    local before = #inst.requests
    job = assert(inst:start(m, "essentials", ""))
    local status = run(job)
    T.eq(status, "done", "the install finishes (" .. tostring(job.message) .. ")")
    local ranged = 0
    for i = before + 1, #inst.requests do if inst.requests[i]:find("bytes=[1-9]") then ranged = ranged + 1 end end
    T.ok(ranged >= 1, "a resumed copy asks for the rest by range, not from the start")
    T.ok(P.fileSize(CARD .. "/wikipedia/manifest.json") == #m.text, "the manifest is written last")
    T.ok(P.fileSize(CARD .. "/wikipedia/shards/000.blk") == m.shards[1].bytes, "the first shard is on the card whole")
    T.eq(P.fileSize(CARD .. "/wikipedia/shards/001.blk"), nil, "the second shard was not asked for (essentials only)")
    T.eq(P.fileSize(CARD .. "/wikipedia/shards/000.blk.part"), nil, "no part file is left behind")
    local markers = I.parseMarkers(P.readWhole(CARD .. "/wikipedia/copied.json"))
    T.ok(markers["shards/000.blk"] and markers["shards/000.blk"].sha256 == m.shards[1].sha256, "copied.json remembers what was verified")

    -- The reader opens it and finds things.
    local p = assert(P.open(CARD .. "/wikipedia", ""))
    T.eq(p.shards_present, 1, "one of three shards is on the card")
    T.eq(#p.indexes, 1, "the second title index has not arrived yet")
    p:close()

    -- Nothing changed: a second run skips everything.
    inst = fakeInstaller()
    job = assert(inst:start(m, "essentials", ""))
    T.eq(run(job), "done", "installing again finishes")
    T.eq(#inst.requests, 0, "and downloads nothing: every file is verified from its marker")

    -- The rest of the pack, with the second shard arriving damaged once: fetched again, then fine.
    inst = fakeInstaller()
    inst.corrupt["en/shards/001.blk"] = 1
    job = assert(inst:start(m, "all", ""))
    T.eq(run(job), "done", "a part that arrives damaged once is fetched again (" .. tostring(job.message) .. ")")
    local hits = 0
    for _i, r in ipairs(inst.requests) do if r:find("shards/001.blk", 1, true) then hits = hits + 1 end end
    T.ok(hits >= 2, "the damaged part was requested again")

    -- Damaged twice: an error that says so, and what matched stays.
    sh("rm -f '" .. CARD .. "/wikipedia/shards/001.blk' '" .. CARD .. "/wikipedia/manifest.json'")
    local markers2 = I.parseMarkers(P.readWhole(CARD .. "/wikipedia/copied.json"))
    markers2["shards/001.blk"] = nil
    P.readWhole(CARD)
    local f = io.open(CARD .. "/wikipedia/copied.json", "wb") f:write(I.serializeMarkers(markers2)) f:close()
    inst = fakeInstaller()
    inst.corrupt["en/shards/001.blk"] = 5
    job = assert(inst:start(m, "all", ""))
    T.eq(run(job), "error", "damaged twice is an error")
    T.ok(job.message:find("damaged twice", 1, true) ~= nil, "the error names the damage: " .. job.message)
    T.eq(P.fileSize(CARD .. "/wikipedia/shards/001.blk"), nil, "a bad file is not kept")
    T.eq(P.fileSize(CARD .. "/wikipedia/manifest.json"), nil, "and no manifest is written")

    -- Network down: a sentence, not a crash. A failed slice is tried again after each wait, then the copy stops.
    inst = fakeInstaller()
    inst.down = true
    job = assert(inst:start(m, "all", ""))
    T.eq(run(job), "error", "a lost connection is an error")
    T.ok(job.message:find("connection dropped", 1, true) ~= nil, "it says the connection dropped: " .. job.message)
    T.eq(#inst.requests, 4, "the first slice was asked for once and tried again after each of the three waits")
    T.ok(job.message:find("4 tries", 1, true) ~= nil, "it says how many tries did not get through: " .. job.message)

    -- Room: anything bigger than the essentials keeps 1 GB free for books; the essentials only need to fit.
    local real_free = I.freeBytes
    I.freeBytes = function() return 500 * 1000 * 1000 end
    inst = fakeInstaller()
    local nojob, why = inst:start(m, "parts:2", "")
    T.ok(nojob == nil and tostring(why):find("keeps 1.0 GB free", 1, true) ~= nil,
        "a middle size that would leave less than 1 GB free is refused: " .. tostring(why))
    nojob, why = inst:start(m, "all", "")
    T.ok(nojob == nil and tostring(why):find("keeps 1.0 GB free", 1, true) ~= nil, "so is everything: " .. tostring(why))
    T.ok(inst:start(m, "essentials", "") ~= nil, "the essentials still start with 500 MB free")
    I.freeBytes = function() return 2e9 end
    T.ok(inst:start(m, "parts:2", "") ~= nil, "with room to spare a middle size starts")
    -- A middle size installs to the end: its parts, both indexes and the manifest, and nothing after its last part.
    sh("rm -f '" .. CARD .. "/wikipedia/shards/002.blk'")
    inst = fakeInstaller()
    job = assert(inst:start(m, "parts:2", ""))
    T.eq(run(job), "done", "a middle size installs (" .. tostring(job.message) .. ")")
    local asked_002 = 0
    for _i, r in ipairs(inst.requests) do if r:find("shards/002.blk", 1, true) then asked_002 = asked_002 + 1 end end
    T.eq(asked_002, 0, "the part after its last was not asked for")
    T.ok(P.fileSize(CARD .. "/wikipedia/shards/001.blk") == m.shards[2].bytes and P.fileSize(CARD .. "/wikipedia/manifest.json") == #m.text,
        "its last part and the manifest are on the card")
    local mp = assert(P.open(CARD .. "/wikipedia", ""))
    T.ok(mp.shards_present == 2 and #mp.indexes == 2, "the reader opens it: two of three parts, both title indexes")
    mp:close()
    I.freeBytes = real_free

    -- A host that answers 404.
    inst = fakeInstaller()
    local bad = {}
    for k, v in pairs(m) do bad[k] = v end
    bad.shards = { { file = "shards/zzz.blk", bytes = 10, sha256 = string.rep("a", 64), tier = 0, first_block = 0, blocks = 1 } }
    job = assert(inst:start(bad, "essentials", "x"))
    local s = run(job)
    T.eq(s, "error", "a missing file is an error")
    T.ok(job.message:find("404", 1, true) ~= nil, "it names the host's answer: " .. job.message)
end

-- A slice that fails on the way is tried again, smaller, and the copy goes on (Asir, Dec 27: "I keep having it like
-- stop while its downloading"; before, the first failed slice ended the whole copy) ---------------------------------------
do
    local m = assert(I.parseManifest(P.readWhole(HOST .. "/en/manifest.json")))
    m.url = "http://host.test/wikipedia/en/manifest.json"
    local function fresh() sh("rm -rf '" .. CARD .. "/wikipedia'") end
    local function shardRequests(inst)
        local n = 0
        for _i, r in ipairs(inst.requests) do if r:find("shards/000.blk", 1, true) then n = n + 1 end end
        return n
    end

    T.ok(I.transient("timeout") and I.transient("closed") and I.transient("connection refused"), "a timeout or a dropped connection is worth another try")
    T.ok(I.transient(503) and I.transient(429) and I.transient(408) and I.transient(502), "so is a host that is busy")
    T.ok(not I.transient(404) and not I.transient(403) and not I.transient("too much data"), "a host that says no, or ignores ranges, is not asked again")

    -- Three slices in a row fail: the copy waits, asks again from where the part file ends, and finishes.
    fresh()
    local inst = fakeInstaller({ chunk = 4000, min_chunk = 1000 })
    inst.faults = { "timeout", "closed", 503 }
    local job = assert(inst:start(m, "essentials", ""))
    T.eq(run(job, 3000), "done", "slices that failed on the way are tried again and the copy finishes (" .. tostring(job.message) .. ")")
    T.ok(P.fileSize(CARD .. "/wikipedia/shards/000.blk") == m.shards[1].bytes and P.fileSize(CARD .. "/wikipedia/manifest.json") == #m.text,
        "the part is whole (its checksum matched) and the manifest is written")
    T.ok(shardRequests(inst) >= math.ceil(m.shards[1].bytes / 4000) + 3, "the part took its slices and three more for the three failures")
    T.eq(job.failures, 0, "the tries start over after a good slice")
    T.eq(job.chunk, 4000, "the slice the failures made smaller grew back after good ones")

    -- A host that says 404 is not asked again.
    fresh()
    inst = fakeInstaller({ chunk = 4000 })
    inst.faults = { 404 }
    job = assert(inst:start(m, "essentials", ""))
    T.eq(run(job, 3000), "error", "a 404 ends the copy")
    T.ok(job.message:find("answered 404", 1, true) ~= nil, "and says so: " .. job.message)
    T.eq(shardRequests(inst), 1, "the part was asked for once")

    -- A host that stays busy: the tries run out and it says what the host answered.
    fresh()
    inst = fakeInstaller({ chunk = 4000 })
    inst.faults = { 503, 503, 503, 503, 503 }
    job = assert(inst:start(m, "essentials", ""))
    T.eq(run(job, 3000), "error", "a host that stays busy ends the copy after the tries")
    T.ok(job.message:find("answered 503", 1, true) ~= nil, "and says what it answered: " .. job.message)
    T.eq(shardRequests(inst), 4, "the first ask and three tries")

    -- A failure now and then, never more than one in a row, does not add up: the tries start over after each good slice.
    fresh()
    inst = fakeInstaller({ chunk = 4000, retry_waits = { 0 } })
    local k = 0
    inst.fault_fn = function() k = k + 1 if k % 2 == 1 then return "timeout" end end
    job = assert(inst:start(m, "essentials", ""))
    T.eq(run(job, 3000), "done", "one failure in every two slices never adds up to giving up (" .. tostring(job.message) .. ")")

    -- The wait is real: nothing is asked until it is over, the screen can see it, and Stop answers during it.
    fresh()
    local now = 1000
    inst = fakeInstaller({ chunk = 4000, retry_waits = { 5 }, now = function() return now end })
    inst.faults = { "timeout" }
    job = assert(inst:start(m, "essentials", ""))
    local guard = 0
    while not job.retrying and guard < 500 do job:step() guard = guard + 1 end
    T.ok(job.retrying and job.retrying.file == "shards/000.blk" and job.retrying.wait == 5 and job.retrying.try == 1, "the screen can see a retry is waiting")
    T.ok(job.message:find("Trying again in 5 s (1 of 1)", 1, true) ~= nil, "and what to say about it: " .. job.message)
    T.eq(job:delay(), 5, "five seconds to wait")
    local asked = #inst.requests
    T.eq(job:step(), "working", "waiting is still working")
    T.eq(#inst.requests, asked, "nothing is asked during the wait")
    now = 1003
    T.eq(job:delay(), 2, "two seconds left")
    T.eq(job:step(), "working", "still waiting")
    T.eq(#inst.requests, asked, "still nothing asked")
    job:stop()
    T.eq(job:step(), "stopped", "Stop answers during the wait")
    T.eq(job:delay(), 0, "and the wait is gone")
    -- A new copy continues from the part file once the connection is back.
    inst = fakeInstaller({ chunk = 4000 })
    job = assert(inst:start(m, "essentials", ""))
    T.eq(run(job, 3000), "done", "starting again finishes (" .. tostring(job.message) .. ")")
end

-- The medicine set: the blocks of the articles of medicine and related projects, fetched with the parts the device lacks --------
do
    local Medicine = require("shelf/items/wikipedia/medicine")
    local m = assert(I.parseManifest(P.readWhole(HOST .. "/en/manifest.json")))
    m.url = "http://host.test/wikipedia/en/manifest.json"
    local KEY = P.fetchedKeyOf(m)
    local SETS = TMP .. "/sets"
    sh("rm -rf '" .. SETS .. "' && mkdir -p '" .. SETS .. "'")
    Medicine.DIR = SETS
    local real_free = I.freeBytes
    I.freeBytes = function() return 5e9 end
    local function put(bytes, name)
        local f = assert(io.open(SETS .. "/" .. (name or KEY) .. ".bin", "wb"))
        f:write(bytes)
        f:close()
    end

    -- The file: header, bitmap, lookups.
    local blocks = { 2, 5, 11, 12, 13, 17, 21, 22, 25, 25 }
    local bytes = Medicine.encode(KEY, 26, blocks, 31)
    T.eq(#bytes, 36 + 4, "a set of 26 blocks is a 36 byte header and 4 bytes of bitmap")
    local set = assert(Medicine.parse(bytes))
    T.ok(set.key == KEY and set.blocks == 26 and set.articles == 31 and set.count == 9, "the header reads back (a block listed twice counts once)")
    local seen = {}
    set:each(function(b) seen[#seen + 1] = b end)
    T.eq(table.concat(seen, ","), "2,5,11,12,13,17,21,22,25", "each walks the blocks of the set in order")
    T.ok(set:has(2) and set:has(25) and not set:has(0) and not set:has(3) and not set:has(26) and not set:has(-1), "has answers for each block and none outside")
    local part = {}
    set:each(function(b) part[#part + 1] = b end, 11, 17)
    T.eq(table.concat(part, ","), "11,12,13,17", "each can walk a stretch")
    T.eq(Medicine.parse("nonsense"), nil, "nonsense is not a set")
    T.eq(Medicine.parse(bytes:sub(1, 38)), nil, "a set cut short is refused")
    put(bytes)
    T.ok(Medicine.load(KEY) ~= nil, "a set is found by its build key")
    local none, why = Medicine.load("0000000000000000")
    T.ok(none == nil and why:find("no medicine list", 1, true) ~= nil, "no set for another build: " .. tostring(why))
    put(Medicine.encode("ffffffffffffffff", 26, { 1 }), "aaaaaaaaaaaaaaaa")
    local wrong, why2 = Medicine.load("aaaaaaaaaaaaaaaa")
    T.ok(wrong == nil and why2:find("another build", 1, true) ~= nil, "a set that names another build is refused: " .. tostring(why2))
    local old = Medicine.DIR
    Medicine.DIR = SETS .. "/nowhere"
    T.eq((Medicine.load(KEY)), nil, "a missing folder is no set, not a crash")
    Medicine.DIR = old

    -- Answers split into ranges.
    local multi = "--B\r\nContent-Type: x\r\nContent-Range: bytes 10-12/100\r\n\r\nabc\r\n--B\r\nContent-Type: x\r\nContent-Range: bytes 40-41/100\r\n\r\nde\r\n--B--\r\n"
    local parts = assert(I.parseRanges({ ["content-type"] = 'multipart/byteranges; boundary="B"' }, multi))
    T.ok(#parts == 2 and parts[1][1] == 10 and parts[1][2] == 12 and parts[1][3] == "abc" and parts[2][3] == "de", "a multipart answer splits into its ranges")
    local one = assert(I.parseRanges({ ["content-range"] = "bytes 5-7/50" }, "xyz"))
    T.ok(#one == 1 and one[1][1] == 5 and one[1][3] == "xyz", "a single range's answer is one part")
    T.eq((I.parseRanges({ ["content-range"] = "bytes 5-9/50" }, "xyz")), nil, "a single range cut short is refused")
    local cut, cwhy = I.parseRanges({ ["content-type"] = "multipart/byteranges; boundary=B" }, multi:sub(1, 90))
    T.ok(cut == nil and cwhy == "the download was cut short", "a multipart answer cut short is refused: " .. tostring(cwhy))
    T.eq((I.parseRanges({}, "xyz")), nil, "an answer with no range is refused")

    -- Install the essentials (part 0), then plan the set: parts 1 and 2 are missing.
    local function fresh()
        sh("rm -rf '" .. CARD .. "/wikipedia'")
        local inst = fakeInstaller({ chunk = 40000 })
        local job = assert(inst:start(m, "essentials", ""))
        T.eq(run(job, 3000), "done", "the essentials are on the card")
    end
    fresh()
    local pack = assert(P.open(CARD .. "/wikipedia", ""))
    assert(pack:warm())
    local plan = assert(I.medicinePlan(pack, assert(Medicine.load(KEY))))
    T.eq(plan.in_set, 9, "nine blocks of the set are in the pack")
    T.eq(plan.on_parts, 2, "two are in the part on the card (blocks 2 and 5)")
    T.eq(plan.count, 7, "seven are to fetch")
    local order = {}
    for _i, r in ipairs(plan.list) do order[#order + 1] = r.block end
    T.eq(table.concat(order, ","), "11,12,13,17,21,22,25", "in order by part and place")
    local sum = 0
    for _i, r in ipairs(plan.list) do sum = sum + r.csize end
    T.eq(plan.bytes, sum, "the bytes to fetch are the blocks' compressed sizes")
    T.ok(plan.block_size >= 512 and plan.disk >= plan.bytes and plan.disk % plan.block_size == 0, "what the files take is whole units of the card, never under the bytes")
    T.ok(I.blockSize(CARD) >= 512, "the card's unit is read")
    -- On a FAT card a cluster is 32 KB: each small block takes one whole cluster, and the room it needs says so.
    local real_bs = I.blockSize
    I.blockSize = function() return 32768 end
    local plan32 = assert(I.medicinePlan(pack, assert(Medicine.load(KEY))))
    T.eq(plan32.block_size, 32768, "a card of 32 KB clusters is read as such")
    T.eq(plan32.disk, 7 * 32768, "seven blocks under 32 KB take seven clusters")
    I.freeBytes = function() return 1e9 + 7 * 32768 - 1 end
    local tight = fakeInstaller()
    local no_room, no_room_why = tight:start(m, I.MEDICINE, "")
    T.ok(no_room == nil and no_room_why:find("Not enough room", 1, true) ~= nil, "a card with room for the bytes but not for the clusters is told so: " .. tostring(no_room_why))
    I.freeBytes = function() return 5e9 end
    I.blockSize = real_bs
    -- A set made for a pack of another size is refused.
    local bad_plan, bad_why = I.medicinePlan(pack, assert(Medicine.parse(Medicine.encode(KEY, 30, { 1 }))))
    T.ok(bad_plan == nil and bad_why:find("another size", 1, true) ~= nil, "a list for a pack of another size is refused: " .. tostring(bad_why))
    pack:close()

    -- The fetch: two requests (one a part), each with two ranges (11 to 13 lie side by side), then every block reads.
    local inst = fakeInstaller({ chunk = 2 * 1024 * 1024 })
    local job = assert(inst:start(m, I.MEDICINE, ""))
    T.eq(job.kind, "medicine", "the job says what it is")
    T.eq(job.bytes_total, plan.bytes, "it knows how many bytes it will fetch")
    T.eq(run(job, 3000), "done", "the fetch finishes (" .. tostring(job.message) .. ")")
    T.eq(job.blocks_done, 7, "seven blocks were kept")
    T.eq(job.done_bytes, plan.bytes, "and their bytes counted")
    local reqs = {}
    for _i, r in ipairs(inst.requests) do if r:find("shards/", 1, true) then reqs[#reqs + 1] = r end end
    T.eq(#reqs, 2, "two requests, one for each part")
    T.ok(reqs[1]:find("shards/001.blk", 1, true) ~= nil and reqs[1]:find(",", 1, true) ~= nil, "the first asks for several ranges of part 1: " .. tostring(reqs[1]))
    local _a, ncomma = reqs[1]:gsub(",", ",")
    T.eq(ncomma, 1, "two ranges for part 1 (blocks 11 to 13 side by side, then 17)")
    local after = assert(P.open(CARD .. "/wikipedia", ""))
    assert(after:warm())
    for _i, b in ipairs({ 11, 12, 13, 17, 21, 22, 25 }) do
        local raw, err = after:readBlock(b)
        T.ok(raw ~= nil and #raw > 0, "block " .. b .. " reads from the fetched folder (" .. tostring(err) .. ")")
    end
    local mis, mwhy = after:readBlock(14)
    T.ok(mis == nil and mwhy == "not on the card", "a block that was not in the set is still not on the card")
    after:close()
    T.ok(Medicine.load(KEY) ~= nil, "the set file was not touched")

    -- Nothing left: a start says so and fetches nothing.
    inst = fakeInstaller()
    local again, awhy = inst:start(m, I.MEDICINE, "")
    T.ok(again == nil and awhy:find("all on the device already", 1, true) ~= nil, "a second start has nothing to do: " .. tostring(awhy))
    T.eq(#inst.requests, 0, "and asks the host for nothing")

    -- A request that fails on the way is tried again; nothing is kept twice.
    fresh()
    inst = fakeInstaller({ chunk = 2 * 1024 * 1024, retry_waits = { 0, 0 } })
    inst.faults = { "timeout", 503 }
    job = assert(inst:start(m, I.MEDICINE, ""))
    T.eq(run(job, 3000), "done", "a dropped request is tried again and the fetch finishes (" .. tostring(job.message) .. ")")
    T.eq(job.blocks_done, 7, "all seven blocks are kept")

    -- An answer that stops in the middle (the connection dropped while the body came) is tried again.
    fresh()
    inst = fakeInstaller({ chunk = 2 * 1024 * 1024, retry_waits = { 0, 0 } })
    inst.chop = 1
    job = assert(inst:start(m, I.MEDICINE, ""))
    T.eq(run(job, 3000), "done", "a body cut short is tried again (" .. tostring(job.message) .. ")")

    -- A host that says 404 ends it, once.
    fresh()
    inst = fakeInstaller({ chunk = 2 * 1024 * 1024 })
    inst.faults = { 404 }
    job = assert(inst:start(m, I.MEDICINE, ""))
    T.eq(run(job, 3000), "error", "404 ends the fetch")
    T.ok(job.message:find("no longer on the pack's host", 1, true) ~= nil, "and says why: " .. job.message)

    -- A host that ignores Range would send a whole part: refused, nothing kept.
    fresh()
    inst = fakeInstaller({ chunk = 2 * 1024 * 1024 })
    inst.ignore_range = true
    job = assert(inst:start(m, I.MEDICINE, ""))
    T.eq(run(job, 3000), "error", "a host that ignores ranges ends the fetch")
    T.ok(job.message:find("does not send parts of a file", 1, true) ~= nil, "and says why: " .. job.message)
    T.eq(job.blocks_done, 0, "nothing was kept")

    -- A host that has rebuilt the pack serves other bytes at these places: refused before anything is kept.
    fresh()
    inst = fakeInstaller({ chunk = 2 * 1024 * 1024 })
    inst.rebuilt = true
    job = assert(inst:start(m, I.MEDICINE, ""))
    T.eq(run(job, 3000), "error", "blocks that do not decode with the pack's dictionary end the fetch")
    T.ok(job.message:find("was rebuilt", 1, true) ~= nil and job.message:find("Nothing wrong was kept", 1, true) ~= nil, "and it says so: " .. job.message)
    T.eq(job.blocks_done, 0, "nothing was kept")
    T.ok(P.fileSize(CARD .. "/wikipedia/fetched/" .. KEY .. "/0/11.blk") == nil, "and no block file was written")

    -- Stop keeps what arrived; a new start fetches only the rest. The first step writes all its request brought,
    -- however slow the machine is (a slow one ran out of the slice after one block, and the rest took two requests).
    fresh()
    inst = fakeInstaller({ chunk = 2 * 1024 * 1024 })
    job = assert(inst:start(m, I.MEDICINE, ""))
    local slice = I.SLICE_S
    I.SLICE_S = 60
    T.eq(job:step(), "working", "the first request is made")
    I.SLICE_S = slice
    local first_done = job.blocks_done
    T.ok(first_done > 0 and first_done < 7, "it kept the blocks of one part (" .. first_done .. ")")
    job:stop()
    T.eq(job:step(), "stopped", "Stop answers")
    T.ok(job.message:find("kept", 1, true) ~= nil, "and says what was kept: " .. job.message)
    inst = fakeInstaller({ chunk = 2 * 1024 * 1024 })
    job = assert(inst:start(m, I.MEDICINE, ""))
    T.eq(job.plan.count, 7 - first_done, "a new start plans only the rest")
    T.eq(run(job, 3000), "done", "and finishes it")
    local reqs2 = 0
    for _i, r in ipairs(inst.requests) do if r:find("shards/", 1, true) then reqs2 = reqs2 + 1 end end
    T.eq(reqs2, 1, "with one request")

    -- A part that arrives holds its blocks: the ones fetched one at a time for it are dropped, so the card does not
    -- keep them twice. A block fetched for a part that is still missing stays.
    fresh()
    inst = fakeInstaller({ chunk = 2 * 1024 * 1024 })
    job = assert(inst:start(m, I.MEDICINE, ""))
    T.eq(run(job, 3000), "done", "the medicine blocks are fetched again on a fresh card")
    local function kept(b) return P.fileSize(CARD .. "/wikipedia/fetched/" .. KEY .. "/0/" .. b .. ".blk") ~= nil end
    T.ok(kept(11) and kept(17) and kept(21) and kept(25), "they are on the card")
    inst = fakeInstaller({ chunk = 40000 })
    local rest = assert(inst:start(m, "parts:2", ""))
    T.eq(run(rest, 5000), "done", "part 1 arrives (" .. tostring(rest.message) .. ")")
    T.ok(not kept(11) and not kept(12) and not kept(13) and not kept(17), "the blocks fetched for part 1 are gone")
    T.ok(kept(21) and kept(22) and kept(25), "the blocks fetched for part 2, which has not arrived, stay")
    inst = fakeInstaller({ chunk = 40000 })
    rest = assert(inst:start(m, "all", ""))
    T.eq(run(rest, 5000), "done", "part 2 arrives")
    T.ok(not kept(21) and not kept(22) and not kept(25), "and then those are gone too")

    -- Only what is in the folders is removed, in slices, and a Stop in between leaves the rest for the next start
    -- (Asir, Dec 30: "Stop button in the wiki app isn't working": 17,000 names were tried after each part, up to
    -- 4 min 16 s with the screen dead).
    fresh()
    inst = fakeInstaller({ chunk = 2 * 1024 * 1024 })
    T.eq(run(assert(inst:start(m, I.MEDICINE, "")), 3000), "done", "the medicine blocks are on the card once more")
    local real_remove, tried = os.remove, 0
    os.remove = function(path) if path:find("/fetched/", 1, true) then tried = tried + 1 end return real_remove(path) end
    local slice_s = I.SLICE_S
    I.SLICE_S = 0
    inst = fakeInstaller({ chunk = 40000 })
    rest = assert(inst:start(m, "all", ""))
    local guard = 0
    while not (tried > 0) and guard < 5000 do rest:step() guard = guard + 1 end
    T.eq(tried, 1, "one step removes one file when its time is up")
    rest:stop()
    T.eq(rest:step(), "stopped", "Stop answers in the middle of it")
    local left = 0
    for _i, b in ipairs({ 11, 12, 13, 17, 21, 22, 25 }) do if kept(b) then left = left + 1 end end
    T.eq(left, 6, "the others are still there")
    inst = fakeInstaller({ chunk = 40000 })
    rest = assert(inst:start(m, "all", ""))
    T.eq(run(rest, 5000), "done", "the next start ends")
    os.remove = real_remove
    I.SLICE_S = slice_s
    T.eq(tried, 7, "each file is removed once and no other name is tried")
    T.ok(not kept(11) and not kept(17) and not kept(21) and not kept(25), "nothing is on the card twice")
    T.eq(#inst.requests, 0, "and nothing was downloaded for it")
    local whole = assert(P.open(CARD .. "/wikipedia", ""))
    assert(whole:warm())
    local raw = whole:readBlock(17)
    T.ok(raw ~= nil and #raw > 0, "a block still reads, now from its part")
    whole:close()

    -- Room: the card must keep a gigabyte for books besides the blocks (and a tenth for sectors).
    fresh()
    I.freeBytes = function() return 1e9 + 100 end
    inst = fakeInstaller()
    local nofit, nwhy = inst:start(m, I.MEDICINE, "")
    T.ok(nofit == nil and nwhy:find("Not enough room", 1, true) ~= nil, "a card without room is told so: " .. tostring(nwhy))
    T.eq(#inst.requests, 0, "and nothing is fetched")

    -- No list for this build: the sentence says so.
    I.freeBytes = function() return 5e9 end
    Medicine.DIR = SETS .. "/empty"
    sh("mkdir -p '" .. SETS .. "/empty'")
    inst = fakeInstaller()
    local nolist, lwhy = inst:start(m, I.MEDICINE, "")
    T.ok(nolist == nil and lwhy:find("no medicine list", 1, true) ~= nil, "no list for the build: " .. tostring(lwhy))
    Medicine.DIR = SETS

    -- A pack that is not on the card yet.
    sh("rm -rf '" .. CARD .. "/wikipedia'")
    inst = fakeInstaller()
    local nopack, npwhy = inst:start(m, I.MEDICINE, "")
    T.ok(nopack == nil and npwhy:find("not on the device yet", 1, true) ~= nil, "no pack on the card: " .. tostring(npwhy))
    I.freeBytes = real_free
    Medicine.DIR = nil
    -- The set that ships with the plugin, found through the module's own folder (no override): the English pack of
    -- May 2026 (its block directory's checksum starts 5dc5f5064f3bc917), 657,085 blocks, 56,415 of them in the set.
    T.ok(Medicine.dir():find("/sets$") ~= nil, "the sets are in a folder beside the module: " .. Medicine.dir())
    local shipped, swhy = Medicine.load("5dc5f5064f3bc917")
    T.ok(shipped ~= nil, "the shipped set loads: " .. tostring(swhy))
    if shipped then
        T.ok(shipped.blocks == 657085 and shipped.count == 56415 and shipped.articles == 95676, "it is the set of 95,676 articles in 56,415 of 657,085 blocks")
        local n = 0
        shipped:each(function() n = n + 1 end)
        T.eq(n, shipped.count, "its bitmap holds as many blocks as its header says")
        T.ok(shipped:has(621) and shipped:has(1419) and shipped:has(278532) and not shipped:has(0), "Myocardial infarction (block 621), Aspirin (1419) and Glioblastoma (278532) are in it; Earth (block 0) is not")
    end
end

-- Open the full pack now (both shards) and read like the app does --------------------------------------------------------------
do
    -- Finish the install of "all" cleanly first.
    local inst = fakeInstaller()
    local m = assert(I.parseManifest(P.readWhole(HOST .. "/en/manifest.json")))
    m.url = "http://host.test/wikipedia/en/manifest.json"
    local job = assert(inst:start(m, "all", ""))
    T.eq(run(job), "done", "the whole pack installs")

    local p = assert(P.open(CARD .. "/wikipedia", ""))
    T.ok(p.shards_present == 3 and #p.indexes == 2, "all shards and both indexes are open")
    T.ok(p:warm(), "dictionary and directory load")
    T.eq(p.blocksdir.count, en.manifest.blocks, "directory counts the blocks")

    -- Every title of both indexes round-trips through find, and every article reads and parses.
    local count, redirects, titles = 0, 0, {}
    for _i, idx in ipairs(p.indexes) do
        for b = 0, idx.blocks - 1 do
            local ord = 0
            while true do
                local e = idx:entryAt(b, ord)
                if not e then break end
                ord = ord + 1
                count = count + 1
                if e.redirect then redirects = redirects + 1 else titles[#titles + 1] = e end
                local found = p:find(e.title)
                if not (found and found.locator == e.locator) then T.ok(false, "find " .. e.title) end
            end
        end
    end
    T.eq(count, en.manifest.entries, "every index entry was visited (" .. count .. ")")
    T.eq(#titles, en.manifest.articles, "one non-redirect entry per article")
    T.eq(redirects, 3, "three redirects")
    local read_ok, linked, anchors_ok = 0, 0, true
    local function countLinks(b)
        local n = 0
        for _k, r in ipairs(b.runs or {}) do if r.href then n = n + 1 end end
        for _k, row in ipairs(b.rows or {}) do for _c, cell in ipairs(row) do for _r, r in ipairs(cell.runs) do if r.href then n = n + 1 end end end end
        return n
    end
    local width_measure = function(text) return #text * 11 end
    for _i, e in ipairs(titles) do
        local art, err = p:readArticle(e.locator)
        if art then
            read_ok = read_ok + 1
            T.ok(art.title == e.title, "article title matches its index entry: " .. e.title)
            local blocks = A.parse(art.xhtml)
            local h2 = 0
            for _j, b in ipairs(blocks) do
                if b.kind == "h2" then h2 = h2 + 1 end
                linked = linked + countLinks(b)
            end
            if h2 ~= #art.headings then anchors_ok = false T.ok(false, e.title .. ": " .. h2 .. " h2 for " .. #art.headings .. " headings") end
        else
            T.ok(false, "read " .. e.title .. ": " .. tostring(err))
        end
    end
    T.eq(read_ok, 39, "all 39 articles decode and parse")
    T.ok(anchors_ok, "every article has one h2 per heading")
    T.ok(linked >= 10, "the hand-made articles carry links (" .. linked .. ")")

    -- Search.
    local rows = p:prefix("a", 9)
    T.ok(#rows >= 1 and #rows <= 9, "prefix search answers")
    for i = 2, #rows do T.ok(fold(rows[i - 1].title) <= fold(rows[i].title), "results are sorted by folded title") end
    local sample = titles[7]
    local typed = sample.title:sub(1, 4):lower()
    local hit = false
    for _i, r in ipairs(p:prefix(typed, 9)) do if r.locator == sample.locator then hit = true end end
    T.ok(hit, "typing the start of '" .. sample.title .. "' finds it")
    T.eq(#p:prefix("zzzzqq", 9), 0, "no match gives no rows")
    T.eq(#p:prefix("", 9), 0, "an empty query gives no rows")
    local exact = p:find(sample.title:upper())
    T.ok(exact and exact.locator == sample.locator, "find ignores case")
    T.eq(p:find("There is no such article"), nil, "find of a missing title")
    T.ok(p:onCard(sample.locator), "an article of a present shard is on the card")
    local r = p:random()
    T.ok(r ~= nil and r.locator ~= nil, "random gives an article")
    local seen = {}
    for _i = 1, 30 do local x = p:random() if x then seen[x.title] = true end end
    local n = 0
    for _k in pairs(seen) do n = n + 1 end
    T.ok(n >= 3, "random varies (" .. n .. " different in 30)")

    -- Missing part: the index is there, the article says it is not on the card yet.
    sh("rm -f '" .. CARD .. "/wikipedia/shards/001.blk'")
    local q = assert(P.open(CARD .. "/wikipedia", ""))
    local missing
    for _i, e in ipairs(titles) do
        if q:warm() and not q:onCard(e.locator) then missing = e break end
    end
    T.ok(missing ~= nil, "an article of the missing shard is not on the card")
    local art, err = q:readArticle(missing.locator)
    T.ok(art == nil and err == "not on the card", "reading it says so: " .. tostring(err))
    -- Search keeps to what is on the card: the missing article is not offered, the others still are.
    local offered_missing, offered_present, all_on_card = false, 0, true
    for _i, e in ipairs(titles) do
        for _j, row in ipairs(q:prefix(e.title, 9)) do
            if not q:onCard(row.locator) then all_on_card = false end
            if row.locator == missing.locator then offered_missing = true end
            if row.locator == e.locator then offered_present = offered_present + 1 end
        end
    end
    T.ok(all_on_card, "no search row is an article that is not on the card")
    T.ok(not offered_missing, "searching the missing article's own title does not offer it")
    local present = 0
    for _i, e in ipairs(titles) do if q:onCard(e.locator) then present = present + 1 end end
    T.eq(offered_present, present, "every article on the card is still found by its own title (" .. present .. ")")
    T.ok(present < #titles, "the test pack really is missing some (" .. present .. " of " .. #titles .. ")")

    -- An article that is not on the card is fetched by itself when it is opened with Wi-Fi on (Asir, Dec 26:
    -- "Let's do it"): search may list it, one ranged request brings its block, the block is kept in the pack's
    -- folder, and from then on the article reads like any other.
    local listed = false
    for _j, row in ipairs(q:prefix(missing.title, 9, true)) do
        if row.locator == missing.locator then listed = true end
    end
    T.ok(listed, "asked for every title, search lists the missing article")
    T.ok(q:hasMoreTitles(), "the pack knows titles beyond its parts")
    local block = P.locatorBlock(missing.locator)
    local r0 = q.blocksdir:record(block)
    local rec = { shard = r0.shard, offset = r0.offset, csize = r0.csize, usize = r0.usize }
    local net = fakeInstaller()
    net.down = true
    local okf, whyf = net:fetchBlock(q, block)
    T.ok(okf == nil and not q:onCard(missing.locator), "the host out of reach: nothing is kept (" .. tostring(whyf) .. ")")
    net.down = false
    -- What arrives is checked by decoding it: bytes that are not this block are not kept.
    local bad = fakeInstaller()
    local plain_get = bad.get
    function bad:get(url, req)
        local sink = req.sink
        req.sink = function(chunk) return sink(chunk and string.rep("x", #chunk) or nil) end
        return plain_get(self, url, req)
    end
    okf, whyf = bad:fetchBlock(q, block)
    T.ok(okf == nil and whyf == "what arrived is not this article" and P.fileSize(q:fetchedPath(block)) == nil,
        "bytes that do not decode are not kept (" .. tostring(whyf) .. ")")
    -- A host that ignores Range would send the whole part: refused, nothing kept.
    local whole = fakeInstaller()
    local ranged_get = whole.get
    function whole:get(url, req)
        req.headers.Range = nil
        return ranged_get(self, url, req)
    end
    okf, whyf = whole:fetchBlock(q, block)
    T.ok(okf == nil and P.fileSize(q:fetchedPath(block)) == nil, "a host that sends the whole part is refused (" .. tostring(whyf) .. ")")
    okf, whyf = net:fetchBlock(q, block)
    T.ok(okf == true, "the host in reach: fetched (" .. tostring(whyf) .. ")")
    T.eq(net.requests[#net.requests], string.format("en/shards/001.blk bytes=%d-%d", rec.offset, rec.offset + rec.csize - 1),
        "by one request, for the bytes of its block")
    T.eq(P.fileSize(q:fetchedPath(block)), rec.csize, "the block is kept in the pack's folder (" .. rec.csize .. " bytes of a " ..
        q.manifest.shards[rec.shard + 1].bytes .. " byte part)")
    T.ok(q:onCard(missing.locator), "the article is on the card now")
    local got, ref = q:readArticle(missing.locator), en:readArticle(missing.locator)
    T.ok(got ~= nil and ref ~= nil and got.title == missing.title and got.xhtml == ref.xhtml, "and reads word for word as in the whole pack")
    local asked = #net.requests
    local q2 = assert(P.open(CARD .. "/wikipedia", ""))
    T.ok(q2:warm() and q2:onCard(missing.locator) and q2:readArticle(missing.locator) ~= nil and #net.requests == asked,
        "the pack opened again later: still there, nothing asked of the host")
    local still_missing = 0
    for _i, e in ipairs(titles) do if not q2:onCard(e.locator) then still_missing = still_missing + 1 end end
    T.ok(still_missing > 0, "the other articles of that part are still not on the card (" .. still_missing .. ")")
    q2:close()
    -- A kept block that is not whole (a write cut short) does not count.
    local fh = assert(io.open(q:fetchedPath(block), "wb"))
    fh:write("short")
    fh:close()
    local q3 = assert(P.open(CARD .. "/wikipedia", ""))
    local a3, e3 = q3:readArticle(missing.locator)
    T.ok(q3:warm() and not q3:onCard(missing.locator) and a3 == nil and e3 == "not on the card", "a kept block that is not whole does not count")
    q3:close()
    -- Kept blocks belong to the build of the pack they were fetched for.
    local key = string.sub(q.manifest.blocksdir.sha256, 1, 16)
    T.ok(#key == 16 and q:fetchedPath(block):find("/fetched/" .. key .. "/", 1, true) ~= nil, "a kept block lies under its pack's build (" .. key .. ")")
    -- One of the right size that does not decode (damaged on the card): dropped by the read, then fetched again.
    fh = assert(io.open(q:fetchedPath(block), "wb"))
    fh:write(string.rep("x", rec.csize))
    fh:close()
    local q4 = assert(P.open(CARD .. "/wikipedia", ""))
    T.ok(q4:warm() and q4:onCard(missing.locator), "a damaged block of the right size looks kept at first")
    local a4, e4 = q4:readArticle(missing.locator)
    T.ok(a4 == nil and e4 == "not on the card" and P.fileSize(q4:fetchedPath(block)) == nil and not q4:onCard(missing.locator),
        "reading it drops it, so that it is fetched again (" .. tostring(e4) .. ")")
    T.ok(net:fetchBlock(q4, block) == true and q4:readArticle(missing.locator) ~= nil, "... and fetched again it reads")
    -- The same block kept for another build of the pack is not this pack's.
    local good = assert(io.open(q4:fetchedPath(block), "rb"))
    local frame = good:read("*a")
    good:close()
    os.remove(q4:fetchedPath(block))
    q4:close()
    local other = string.format("%s/wikipedia/fetched/0000000000000000/%d", CARD, math.floor(block / 1000))
    sh("mkdir -p '" .. other .. "'")
    fh = assert(io.open(other .. "/" .. block .. ".blk", "wb"))
    fh:write(frame)
    fh:close()
    local q5 = assert(P.open(CARD .. "/wikipedia", ""))
    T.ok(q5:warm() and not q5:onCard(missing.locator), "a block kept for another build of the pack is not read as this one's")
    T.ok(net:fetchBlock(q5, block) == true, "(this build's is fetched beside it)")
    T.eq(I.dropOtherBuilds(CARD .. "/wikipedia", key), 1, "what was kept for the other build is dropped ...")
    T.ok(P.fileSize(other .. "/" .. block .. ".blk") == nil and P.fileSize(q5:fetchedPath(block)) == rec.csize, "... and this build's stays")
    q5:close()
    sh("rm -rf '" .. CARD .. "/wikipedia/fetched'")
    q:close()

    -- Article counts per part, from the block directory on the card, for the middle sizes' rows.
    local by = I.articlesByShard(CARD .. "/wikipedia", p.manifest)
    T.ok(by ~= nil, "the block directory on the card gives counts per part")
    local total = 0
    for _k, n in pairs(by) do total = total + n end
    T.eq(total, p.manifest.articles, "the parts' counts add up to the pack's articles")
    T.eq(I.articlesInParts(by, I.tierByName(p.manifest, "essentials").shards), I.tierByName(p.manifest, "essentials").articles,
        "the first part's count is the essentials' count from the manifest")
    T.eq(I.articlesInParts(nil, 2), nil, "no directory, no count")
    T.eq(I.articlesByShard(CARD .. "/nowhere", p.manifest), nil, "no directory on the card gives nil, not an error")

    -- State on the card.
    local st = p:loadState()
    st.current = { title = sample.title, locator = sample.locator }
    st:touch(st.current)
    T.ok(p:saveState(st), "state saves")
    T.eq(p:loadState().current.title, sample.title, "state loads back")

    -- Discovery over several packs.
    local sub = CARD .. "/wikipedia/de"
    sh("rm -rf '" .. sub .. "' && cp -r '" .. HOST .. "/de' '" .. sub .. "'")
    sh("mkdir -p '" .. CARD .. "/wikipedia/shards-extra'")
    local packs = P.discover(CARD .. "/wikipedia", lister)
    T.eq(#packs, 1, "a previous German install does not add a chooser")
    T.ok(packs[1].dir == "" and packs[1].name == "English", "root English remains available")
    T.eq(packs[1].continue_title, sample.title, "the summary carries the CONTINUE title")
    T.ok(not P.open(CARD .. "/wikipedia", "de"), "direct open ignores a previous German install")
    local old = assert(P.readWhole(sub .. "/manifest.json"))
    T.ok(not I.parseManifest(old), "a German manifest under another code cannot be installed")
    T.ok(not fakeInstaller():start(assert(P.parseManifest(old)), "essentials", "de"), "no German copy job")
    T.ok(P.readWhole(sub .. "/manifest.json") == old, "old files untouched")
    T.ok(not P.open(sub, ""), "a German pack at the root is also ignored")
    p:close()
end

-- The essentials with every title, installed from nothing: its files and no later part, and the pack it makes
-- knows every title, so an article of a later part is found and fetched by itself.
do
    local CARD2 = TMP .. "/card-index"
    sh("rm -rf '" .. CARD2 .. "' && mkdir -p '" .. CARD2 .. "'")
    local inst = fakeInstaller()
    inst.root = CARD2 .. "/wikipedia"
    local m = assert(inst:manifest({ code = "en", dir = "" }))
    -- Something kept for a pack that was in this folder before: the install drops it.
    sh("mkdir -p '" .. CARD2 .. "/wikipedia/fetched/stale/0' && echo x > '" .. CARD2 .. "/wikipedia/fetched/stale/0/1.blk'")
    local job, why = inst:start(m, I.INDEX, "")
    T.ok(job ~= nil, "the essentials with every title starts (" .. tostring(why) .. ")")
    T.eq(job and run(job), "done", "... and installs (" .. tostring(job and job.message) .. ")")
    local folder = CARD2 .. "/wikipedia"
    T.ok(P.fileSize(folder .. "/fetched/stale/0/1.blk") == nil, "... what was kept for a pack before it is dropped")
    T.ok(P.fileSize(folder .. "/titles.1.idx") == m.titles[2].bytes and P.fileSize(folder .. "/shards/000.blk") == m.shards[1].bytes
        and P.fileSize(folder .. "/shards/001.blk") == nil and P.fileSize(folder .. "/shards/002.blk") == nil,
        "... the later titles are on the card, the later parts are not")
    local ip = assert(P.open(folder, ""))
    T.ok(ip:warm() and ip:hasMoreTitles(), "the pack it makes knows titles beyond its parts")
    local far
    for _i, q in ipairs({ "a", "e", "s", "t", "m", "c", "b", "r" }) do
        for _j, e in ipairs(ip:prefix(q, 40, true)) do
            if not e.redirect and not ip:onCard(e.locator) then far = e break end
        end
        if far then break end
    end
    T.ok(far ~= nil, "search lists an article of a part that was not installed")
    local asked = #inst.requests
    T.ok(far ~= nil and inst:fetchBlock(ip, P.locatorBlock(far.locator)) == true and #inst.requests == asked + 1,
        "it is fetched by one request")
    local art = far and ip:readArticle(far.locator)
    T.ok(art ~= nil and art.title == far.title, "... and reads as itself: " .. tostring(far and far.title))
    ip:close()
    sh("rm -rf '" .. CARD2 .. "'")
end

-- Article parsing and layout ------------------------------------------------------------------------------------------
local function fakeOpts(extra)
    local o = {
        width = 400, height = 300,
        measure = function(text, style) return #text * (style == "b" and 11 or 10) end,
        line_h = { body = 20, h1 = 30, h2 = 26, h3 = 24, h4 = 22 }, gap = 8, skip_h1 = false,
    }
    for k, v in pairs(extra or {}) do o[k] = v end
    return o
end

do
    local xhtml = '<html><body><h1>Title</h1><p><b>Title</b> is a &quot;thing&quot; with <a href="Other Title">a link</a>, <i>italics</i> &amp; more.</p>'
        .. '<h2 id="s1">Quick facts</h2><table><tr><th>Born</th><td>1956</td></tr><tr><th>Role</th><td>Rector of a polytechnic</td></tr></table>'
        .. '<h2 id="s2">History</h2><p>Text.</p><ul><li>One</li><li>Two</li></ul><h3>Sub</h3><p>More &#233;&#x41;.</p></body></html>'
    local blocks = A.parse(xhtml)
    T.eq(#blocks, 10, "blocks: h1, p, h2, table, h2, p, li, li, h3, p")
    T.eq(blocks[1].kind, "h1", "first block is the title")
    local p1 = blocks[2]
    T.eq(A.plainText(p1.runs), 'Title is a "thing" with a link, italics & more.', "entities and spacing are decoded")
    T.ok(p1.runs[1].b and not p1.runs[2].b, "the subject is bold, the rest is not")
    local link
    for _i, r in ipairs(p1.runs) do if r.href then link = r end end
    T.ok(link and link.href == "Other Title" and link.text == "a link", "a link keeps its href and text")
    local ital
    for _i, r in ipairs(p1.runs) do if r.i then ital = r end end
    T.ok(ital and ital.text == "italics", "italics are marked")
    T.ok(blocks[3].kind == "h2" and blocks[3].anchor == "s1" and blocks[5].anchor == "s2", "h2 carries its anchor")
    T.eq(#blocks[4].rows, 2, "a table has two rows")
    T.ok(blocks[4].rows[1][1].th and A.plainText(blocks[4].rows[1][1].runs) == "Born" and A.plainText(blocks[4].rows[2][2].runs) == "Rector of a polytechnic", "table cells")
    T.eq(blocks[7].kind, "li", "list items are blocks")
    T.eq(A.plainText(blocks[10].runs), "More \195\169A.", "numeric character references")
    T.eq(#A.parse(""), 0, "an empty article has no blocks")
    T.eq(#A.parse("<html><body></body></html>"), 0, "an empty body has no blocks")

    -- Layout with fake metrics.
    local layout = A.layout(blocks, fakeOpts())
    layout:buildAll()
    T.ok(layout.complete and #layout.pages >= 1, "layout completes")
    for n, page in ipairs(layout.pages) do
        for _i, it in ipairs(page.items) do
            if it.t == "text" then
                T.ok(it.x + it.w <= 400 + 1, "text stays inside the width (page " .. n .. ": " .. it.text .. ")")
                T.ok(it.y >= 0 and it.y + 20 <= 300 + 10, "text stays inside the height (page " .. n .. ")")
            end
        end
    end
    T.ok(layout.anchors.s1 == 1 and layout.anchors.s2 ~= nil, "anchors are placed")
    local links = layout:links(1)
    T.ok(#links >= 1 and links[1].href == "Other Title" and links[1].w > 0, "link boxes come from the page")
end

do
    -- Pagination: a long article makes many pages; none overflows; headings are not stranded at the bottom.
    local parts = { "<html><body>" }
    for i = 1, 12 do
        parts[#parts + 1] = string.format('<h2 id="s%d">Section %d</h2>', i, i)
        for j = 1, 5 do
            parts[#parts + 1] = "<p>" .. string.rep("lorem ipsum dolor sit amet ", 12) .. "</p>"
        end
    end
    parts[#parts + 1] = "</body></html>"
    local blocks = A.parse(table.concat(parts))
    local layout = A.layout(blocks, fakeOpts())
    T.eq(#layout.pages, 0, "nothing is laid out before it is asked for")
    T.ok(layout:buildTo(3), "buildTo(3) reaches page 3")
    T.ok(#layout.pages >= 3 and not layout.complete, "the layout is lazy: the article is not finished")
    local p = layout:buildAnchor("s6")
    T.ok(p ~= nil and p > 3, "buildAnchor places a later heading on a later page")
    T.ok(not layout.complete, "and still not everything")
    layout:buildAll()
    T.ok(layout.complete, "buildAll finishes")
    local many = #layout.pages
    T.ok(many > 12, "a long article has many pages (" .. many .. ")")
    for n, page in ipairs(layout.pages) do
        local maxy = 0
        for _i, it in ipairs(page.items) do maxy = math.max(maxy, it.y + (it.t == "text" and 20 or 0)) end
        T.ok(maxy <= 300, "page " .. n .. " fits its height")
    end
    -- A heading is never the last thing on a page.
    for n, page in ipairs(layout.pages) do
        local last
        for _i, it in ipairs(page.items) do if it.t == "text" and (not last or it.y >= last.y) then last = it end end
        if last then T.ok(not last.text:find("^Section %d+$"), "page " .. n .. " does not end on a heading") end
    end
    for i = 1, 12 do T.ok(layout.anchors["s" .. i] ~= nil, "anchor s" .. i .. " is placed") end

    -- Fresh pages: with fresh anchors every heading in the set starts a page.
    local fresh = {}
    for i = 1, 12 do fresh["s" .. i] = true end
    local l2 = A.layout(blocks, fakeOpts{ fresh_anchors = fresh })
    l2:buildAll()
    local pages_seen = {}
    local distinct = true
    for i = 1, 12 do
        local pg = l2.anchors["s" .. i]
        if pages_seen[pg] then distinct = false end
        pages_seen[pg] = true
        local first = l2.pages[pg].items[1]
        T.ok(first and first.text:find("^Section %d+$"), "fresh page " .. pg .. " starts with its heading")
    end
    T.ok(distinct, "every fresh heading is on its own page")

    -- The place being read, kept when the pages change size (the screen turned, another text size): every page
    -- says which block is at its top, and another layout of the same article finds the page where that block
    -- starts. Portrait pages here are 400x300, the turned ones 560x140.
    local function blockOf(text)
        for bi, b in ipairs(blocks) do
            if b.runs and A.plainText(b.runs) == text then return bi end
        end
    end
    local function firstText(page)
        for _i, it in ipairs(page.items) do if it.t == "text" then return it.text end end
    end
    local TURNED = { width = 560, height = 140 }
    local wide = A.layout(blocks, fakeOpts(TURNED))
    T.eq(#wide.pages, 0, "the turned layout starts empty")
    T.eq(layout.pages[1].at.block, 1, "the first page starts with the first block")
    local moved, lazy_ok = 0, true
    for n = 2, many do
        local at = layout.pages[n].at
        T.ok(at and at.block and at.block >= layout.pages[n - 1].at.block, "page " .. n .. " starts at or after the page before it")
        local w2 = A.layout(blocks, fakeOpts(TURNED))
        local p = w2:buildBlock(at.block, at.row)
        T.ok(p ~= nil and w2.pages[p] ~= nil, "the block at the top of page " .. n .. " is found in the turned layout")
        if p and w2.pages[p] then
            if p ~= n then moved = moved + 1 end
            -- The page found holds the start of that block: its text begins there.
            local want = A.plainText(blocks[at.block].runs):match("^(%S+)")
            local found = false
            for _i, it in ipairs(w2.pages[p].items) do
                if it.t == "text" and it.text:find(want, 1, true) == 1 then found = true end
            end
            T.ok(found, "turned page " .. p .. " holds the start of the block that topped page " .. n)
            T.eq(w2.starts[at.block], p, "... and that is where the block starts")
            if n <= 3 and w2.complete then lazy_ok = false end
        end
    end
    T.ok(moved > many / 2, "the same page number is another place once the pages have another size (" .. moved .. " of " .. (many - 1) .. ")")
    T.ok(lazy_ok, "finding an early block does not lay out the whole article")
    T.eq(A.layout(blocks, fakeOpts()):buildBlock(#blocks + 5), nil, "a block the article does not have is not found")
    -- A section heading on its own fresh page is found at the top of its page, either way round.
    local l3 = A.layout(blocks, fakeOpts{ width = 560, height = 140, fresh_anchors = fresh })
    local s7 = blockOf("Section 7")
    T.ok(s7 ~= nil and l2.pages[l2.anchors.s7].at.block == s7, "a fresh section's page starts with its heading block")
    local p7 = l3:buildBlock(s7)
    T.ok(p7 == l3.anchors.s7 and l3.pages[p7] ~= nil and firstText(l3.pages[p7]) == "Section 7", "and the turned layout opens on that heading")
end

do
    -- A table keeps the place by its row.
    local rows = {}
    for i = 1, 40 do rows[#rows + 1] = "<tr><th>Key " .. i .. "</th><td>value " .. i .. "</td></tr>" end
    local tb = A.parse("<html><body><p>Intro.</p><table>" .. table.concat(rows) .. "</table><p>After.</p></body></html>")
    local tall = A.layout(tb, fakeOpts())
    tall:buildAll()
    local at = tall.pages[3].at
    T.ok(at.block == 2 and at.row ~= nil and at.row > 1, "a page inside a table says which row it starts with (" .. tostring(at.row) .. ")")
    local short = A.layout(tb, fakeOpts{ width = 560, height = 200 })
    local p = short:buildBlock(at.block, at.row)
    T.ok(p ~= nil and p > 3, "the row is further on in the shorter pages (page " .. tostring(p) .. ")")
    local seen = false
    for _i, it in ipairs(short.pages[p].items) do if it.t == "text" and it.text == "Key " .. at.row then seen = true end end
    T.ok(seen, "and that page holds the row")
    T.eq(short:buildBlock(2), short.starts[2], "without a row, the table is found where it begins")
    T.eq(short:buildBlock(2), 1, "... on the first page")
end

do
    -- Long words break between characters; links in tables work; a table row never splits.
    local xhtml = "<html><body><p>" .. string.rep("w", 120) .. " end</p></body></html>"
    local layout = A.layout(A.parse(xhtml), fakeOpts())
    layout:buildAll()
    local widest = 0
    for _i, it in ipairs(layout.pages[1].items) do widest = math.max(widest, it.x + it.w) end
    T.ok(widest <= 400, "an overlong word is broken to fit")
    local rows = {}
    for i = 1, 40 do rows[#rows + 1] = "<tr><th>Key " .. i .. "</th><td>value " .. i .. "</td></tr>" end
    local tl = A.layout(A.parse("<html><body><table>" .. table.concat(rows) .. "</table></body></html>"), fakeOpts())
    tl:buildAll()
    T.ok(#tl.pages > 1, "a long table runs over several pages")
    for n, page in ipairs(tl.pages) do
        for _i, it in ipairs(page.items) do
            if it.t == "text" then T.ok(it.y + 20 <= 300, "table text fits page " .. n) end
        end
    end
end

T.done()
