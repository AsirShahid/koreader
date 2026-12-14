--[[--
Dictionaries on the Verta (CrossPlay 0.4.x).

Two jobs:

1. AMBOSS Medical Terms answers only in AMBOSS books and in books with a medical tag.
   In every other book the AMBOSS dictionary is left out of the lookup, and the user's other dictionaries answer
   as before. The decision is made per book, at lookup time, from the book itself (its folder, its tags), and
   nothing is written to the settings: not the global dicts_disabled, not the book's own disabled_dicts. Without
   this module KOReader behaves as it always did.

   How it hooks in: ReaderDictionary:rawSdcv is the one place every lookup goes through (the tap on a word, the
   lookup box, Search with preset, the Japanese plugin's own calls). An instance field wraps it for the open book:
   the names handed to sdcv lose the AMBOSS dictionary, and whatever AMBOSS answer comes back anyway (a lookup
   with no names at all asks every dictionary) is dropped. The wrapper lives on the book's ReaderDictionary
   instance and goes away with it. enabled_dict_names is left alone on purpose: dictionary presets are built from
   it and loading one writes the global dicts_disabled, so editing it here would turn AMBOSS off everywhere.

   A book is an AMBOSS book when it sits in <books folder>/AMBOSS (amboss_store's isAmbossPath). It is a medical
   book when a tag (the EPUB's dc:subject, which KOReader shows as the book's Keywords) contains "medic":
   Medical, Medicine, Medical Imaging, Biomedical, Paramedic ... ("Comedic" is not one) The user's own books carry "Medical" (House of God, Overdiagnosed,
   Naked to the Bone, The Emperor of All Maladies).

2. A general English dictionary for every book. The Verta shipped with none (only AMBOSS Medical Terms), so a
   lookup in a novel found nothing. English-English Wiktionary (KOReader's own download list, ui/data/dictionaries)
   is fetched once, inside a sync the user started (Sync everything's "dictionary" stage, Sync books, or the row
   Sync just one > Get the English dictionary) and never on its own: the Verta's Wi-Fi is manual. It is far too
   big for the plugin package (22 MB download, 31 MB on the reader), so it comes from the dictionary's own host
   through the download meter, is checked against the size and sha256 pinned below, unpacked beside the others in
   <data>/data/dict, and ReaderDictionary's cached list of dictionaries is reset (and the open reader's or
   library's own list rebuilt) so it answers at once, without a restart.
]]

local DataStorage = require("datastorage")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = ffiUtil.template

local Dict = {
    AMBOSS_PREFIX = "amboss",       -- a dictionary whose name starts with this (case-insensitive) is AMBOSS's
    MEDICAL_PATTERN = "medic",      -- a tag containing this (case-insensitive) is a medical tag
    last = nil,                     -- the latest per-book decision: { amboss = bool, why = string }
}

--- KOReader's own entry "English-English Wiktionary" in frontend/ui/data/dictionaries.lua (the test checks the URL
-- is still the one in that list). Dictionary: 462,079 headwords plus 394,031 inflected forms (hampered, crouching),
-- Wiktionary's text under CC BY-SA 3.0 and GFDL. The archive is pinned so a changed or damaged file is refused.
Dict.GENERAL = {
    id = "wiktionary-en",
    name = "English-English Wiktionary",
    bookname = "English-English Wiktionary dictionary (en-en)",
    url = "https://github.com/Vuizur/Wiktionary-Dictionaries/raw/master/English-English%20Wiktionary%20dictionary%20stardict.tar.gz",
    bytes = 21839699,
    sha256 = "2800f630d2975ea29a7b5763e7d79ed71dab9abcc6157534d75c7cd721e8b64b",
    license = "CC BY-SA 3.0 and GFDL",
}

-- Which books -----------------------------------------------------------------------------------------------

function Dict.isAmbossName(name)
    return type(name) == "string" and name:lower():sub(1, #Dict.AMBOSS_PREFIX) == Dict.AMBOSS_PREFIX
end

--- True for a book in the AMBOSS folder (the AMBOSS plugin's own test; the folder name alone when it is not loaded).
function Dict.isAmbossBook(file)
    if type(file) ~= "string" or file == "" then return false end
    local ok, Store = pcall(require, "amboss_store")
    if ok and type(Store) == "table" and type(Store.isAmbossPath) == "function" then
        local okp, res = pcall(Store.isAmbossPath, file)
        return okp and res == true
    end
    return file:find("/AMBOSS/", 1, true) ~= nil
end

--- The first tag (of the book's Keywords) containing "medic", or nil. Keywords are one string: the EPUB's
-- dc:subject values, separated by line breaks, commas or semicolons depending on where they came from.
function Dict.medicalTag(keywords)
    if type(keywords) ~= "string" or keywords == "" then return nil end
    for piece in (keywords .. "\n"):gmatch("([^\n;,]*)[\n;,]") do
        local tag = util.trim(piece)
        -- "Comedic" holds "medic" and is not medicine.
        if tag ~= "" and tag:lower():gsub("comedic", ""):find(Dict.MEDICAL_PATTERN, 1, true) then return tag end
    end
    return nil
end

local function keywordsOf(ui)
    local props = ui and ui.doc_props
    local kw = props and props.keywords
    if (kw == nil or kw == "") and ui and ui.document and ui.document.getProps then
        local ok, p = pcall(ui.document.getProps, ui.document)
        if ok and type(p) == "table" then kw = p.keywords or p.Keywords end
    end
    return kw
end

--- Whether AMBOSS answers for the book open in `ui`. Without a book (the library) nothing is left out.
-- @treturn table { amboss = bool, why = string }
function Dict.decide(ui)
    local file = ui and ui.document and ui.document.file
    if not file then return { amboss = true, why = "no book open" } end
    if Dict.isAmbossBook(file) then return { amboss = true, why = "AMBOSS book" } end
    local tag = Dict.medicalTag(keywordsOf(ui))
    if tag then return { amboss = true, why = "tag " .. tag } end
    return { amboss = false, why = "no medical tag" }
end

local function withoutAmboss(names)
    local out = {}
    for _i, n in ipairs(names) do
        if not Dict.isAmbossName(n) then out[#out + 1] = n end
    end
    return out
end

--- Hooks the open book's ReaderDictionary (see the module comment) and logs the decision, one line per book.
-- Safe to call again for the same book.
function Dict.install(ui)
    local rd = ui and ui.dictionary
    if not (rd and ui.document) then return false end
    local decision = Dict.decide(ui)
    Dict.last = decision
    logger.info(string.format("CrossPlay DICT: AMBOSS %s (%s)", decision.amboss and "on" or "off", decision.why))
    if rd._cp_dict_hooked then return true end
    local original = rd.rawSdcv
    if type(original) ~= "function" then return false end
    rd._cp_dict_hooked = true
    rd.rawSdcv = function(self, words, dict_names, fuzzy_search, lookup_progress_msg)
        local d = Dict.decide(self.ui)
        if d.amboss then return original(self, words, dict_names, fuzzy_search, lookup_progress_msg) end
        local names = dict_names
        if names then
            names = withoutAmboss(names)
            -- Only AMBOSS was asked for: sdcv with no names would ask them all, so answer "nothing" here.
            if #names == 0 and #dict_names > 0 then return false, {} end
        end
        local cancelled, results = original(self, words, names, fuzzy_search, lookup_progress_msg)
        if type(results) == "table" then
            for _w, per_word in ipairs(results) do
                for i = #per_word, 1, -1 do
                    if type(per_word[i]) == "table" and Dict.isAmbossName(per_word[i].dict) then table.remove(per_word, i) end
                end
            end
        end
        return cancelled, results
    end
    return true
end

-- The general dictionary --------------------------------------------------------------------------------------

function Dict.dictRoot()
    return G_defaults:readSetting("STARDICT_DATA_DIR") or os.getenv("STARDICT_DATA_DIR")
        or (DataStorage:getDataDir() .. "/data/dict")
end

--- Every dictionary KOReader would find (data/dict and data/dict_ext, "res" folders skipped): { {file, bookname} }.
function Dict.installed()
    local out = {}
    local function walk(path)
        local ok, iter, dir_obj = pcall(lfs.dir, path)
        if not ok then return end
        for name in iter, dir_obj do
            if name ~= "." and name ~= ".." and name ~= "res" then
                local full = path .. "/" .. name
                local mode = lfs.attributes(full, "mode")
                if mode == "directory" then
                    walk(full)
                elseif mode == "file" and full:match("%.ifo$") then
                    local fh = io.open(full, "r")
                    if fh then
                        local content = fh:read("*all")
                        fh:close()
                        local bookname = content:match("\nbookname=(.-)\r?\n")
                        if bookname then out[#out + 1] = { file = full, bookname = bookname } end
                    end
                end
            end
        end
    end
    local root = Dict.dictRoot()
    walk(root)
    walk(root .. "_ext")
    return out
end

--- True when the reader has a dictionary other than AMBOSS's.
function Dict.hasGeneral()
    for _i, d in ipairs(Dict.installed()) do
        if not Dict.isAmbossName(d.bookname) then return true end
    end
    return false
end

--- True when the dictionary `spec` (default the general one) is installed.
function Dict.hasSpec(spec)
    spec = spec or Dict.GENERAL
    for _i, d in ipairs(Dict.installed()) do
        if d.bookname == spec.bookname then return true end
    end
    return false
end

--- Is the one-time fetch due? Not when it was done (or the reader already had a dictionary) before.
function Dict.due(settings)
    if settings and settings.dict_general then return false end
    return not Dict.hasGeneral()
end

--- A StarDict folder is usable when its .ifo has a bookname, its .idx is the size the .ifo says, and the
-- .dict (or .dict.dz) is there. @treturn boolean ok, string|nil why, number|nil wordcount
function Dict.validate(dir, expected_bookname)
    local ifo
    for name in lfs.dir(dir) do
        if name:match("%.ifo$") then ifo = dir .. "/" .. name break end
    end
    if not ifo then return false, "no .ifo in the archive" end
    local base = ifo:gsub("%.ifo$", "")
    local fh = io.open(ifo, "r")
    if not fh then return false, "cannot read the .ifo" end
    local content = fh:read("*all")
    fh:close()
    local bookname = content:match("\nbookname=(.-)\r?\n")
    if not bookname then return false, "the .ifo has no bookname" end
    if expected_bookname and bookname ~= expected_bookname then
        return false, T(_("unexpected dictionary %1"), bookname)
    end
    local idx_size = lfs.attributes(base .. ".idx", "size")
    if not idx_size then return false, "no .idx" end
    local want = tonumber(content:match("\nidxfilesize=(%d+)"))
    if want and want ~= idx_size then return false, "the .idx is not the size the .ifo says" end
    if lfs.attributes(base .. ".dict.dz", "mode") ~= "file" and lfs.attributes(base .. ".dict", "mode") ~= "file" then
        return false, "no .dict"
    end
    return true, nil, tonumber(content:match("\nwordcount=(%d+)"))
end

--- Unpacks `archive` into `into`: files only, nothing outside it.
local function unpack(archive, into)
    local Archiver = require("ffi/archiver")
    local arc = Archiver.Reader:new()
    if not arc:open(archive) then return false, "could not open the dictionary archive" end
    for entry in arc:iterate() do
        local rel = tostring(entry.path or ""):gsub("^/+", "")
        if entry.mode == "file" and rel ~= "" and not rel:find("..", 1, true) then
            local target = into .. "/" .. rel
            local parent = target:match("^(.*)/[^/]+$")
            if parent then util.makePath(parent) end
            if not arc:extractToPath(entry.path, target) then
                local err = arc.err
                arc:close()
                return false, "extract failed: " .. tostring(err)
            end
        end
    end
    local err = arc.err
    arc:close()
    if err then return false, tostring(err) end
    return true
end

local function firstIfoDir(root)
    local function walk(path)
        for name in lfs.dir(path) do
            if name ~= "." and name ~= ".." then
                local full = path .. "/" .. name
                local mode = lfs.attributes(full, "mode")
                if mode == "file" and name:match("%.ifo$") then return path end
                if mode == "directory" then
                    local found = walk(full)
                    if found then return found end
                end
            end
        end
    end
    return walk(root)
end

--- Downloads, checks and installs the dictionary. No UI and no settings: it runs in the meter's subprocess.
-- opts: spec (default Dict.GENERAL), net (a stand-in for crossplay_net).
-- @treturn table { ok, err, dir, wordcount }
function Dict.fetch(opts)
    opts = opts or {}
    local spec = opts.spec or Dict.GENERAL
    local Net = opts.net or require("crossplay_net")
    local work = require("crossplay_tmp").dir() .. "/dict-" .. spec.id
    if lfs.attributes(work, "mode") then ffiUtil.purgeDir(work) end
    util.makePath(work)
    local function fail(err)
        ffiUtil.purgeDir(work)
        return { ok = false, err = tostring(err) }
    end
    local archive = work .. "/archive"
    -- No login headers: this is a third party's server, not the sync server.
    local ok, err = Net.download(spec.url, archive, nil, spec.bytes, "DICT", spec.sha256)
    if not ok then return fail(err or "download failed") end
    local out = work .. "/x"
    util.makePath(out)
    local okU, errU = unpack(archive, out)
    os.remove(archive)
    if not okU then return fail(errU) end
    local dir = firstIfoDir(out)
    if not dir then return fail("no dictionary in the archive") end
    local okV, errV, words = Dict.validate(dir, spec.bookname)
    if not okV then return fail(errV) end
    local root = Dict.dictRoot()
    util.makePath(root)
    local final = root .. "/" .. util.getSafeFilename(spec.name, ffiUtil.realpath(root))
    if lfs.attributes(final, "mode") then ffiUtil.purgeDir(final) end
    local okR, errR = os.rename(dir, final)
    if not okR then return fail("could not install it: " .. tostring(errR)) end
    ffiUtil.purgeDir(work)
    return { ok = true, dir = final, wordcount = words }
end

--- ReaderDictionary caches its list of dictionaries in a file-level upvalue of init(); drop it, then rebuild the
-- list in the open reader's and the library's own dictionary so a new dictionary answers without a restart.
function Dict.refresh()
    local RD = package.loaded["apps/reader/modules/readerdictionary"]
    if type(RD) == "table" and type(RD.init) == "function" and debug and debug.getupvalue then
        for i = 1, 40 do
            local uname = debug.getupvalue(RD.init, i)
            if not uname then break end
            if uname == "available_ifos" then
                debug.setupvalue(RD.init, i, nil)
                break
            end
        end
    end
    for _i, modname in ipairs({ "apps/reader/readerui", "apps/filemanager/filemanager" }) do
        local mod = package.loaded[modname]
        local inst = type(mod) == "table" and mod.instance
        local rd = inst and inst.dictionary
        if rd and type(rd.init) == "function" then
            -- init() starts the list of plugin buttons afresh: keep it.
            local buttons = rd._dict_buttons
            local ok, err = pcall(rd.init, rd)
            if buttons then rd._dict_buttons = buttons end
            if not ok then logger.warn("CrossPlay DICT: could not rebuild the dictionary list:", err) end
        end
    end
end

--- The sync stage and the menu row: fetches the dictionary when it is due (or `force`). Runs inside a Trapper
-- coroutine, after the Wi-Fi question. Returns state, text, detail as crossplay_syncall's stages do.
-- opts: force, fetch (a stand-in for Dict.fetch).
function Dict.stage(cp, opts)
    opts = opts or {}
    local settings = cp.settings
    if not opts.force then
        if settings.dict_general then return "ok", _("Already on this reader.") end
        if Dict.hasGeneral() then
            -- The reader has a dictionary (the user's own): nothing to fetch, and not asked again.
            settings.dict_general = { id = "present", at = os.time() }
            cp:save()
            return "ok", _("Already on this reader.")
        end
    end
    local MeterUI = require("crossplay_meterui")
    local fetch = opts.fetch or Dict.fetch
    local completed, _c, res = MeterUI.run(function() return fetch() end, {
        title = _("English dictionary"), detail = _("Getting a dictionary for every book (22 MB, once)"),
        total = Dict.GENERAL.bytes,
    })
    if not completed then return "skipped", _("Stopped.") end
    if not (res and res.ok) then
        local err = tostring(res and res.err or _("no answer"))
        logger.warn("CrossPlay DICT: English dictionary not installed: " .. err)
        return "failed", T(_("The English dictionary could not be fetched: %1"), err)
    end
    Dict.refresh()
    settings.dict_general = { id = Dict.GENERAL.id, at = os.time() }
    cp:save()
    logger.info(string.format("CrossPlay DICT: installed %s (%s words) in %s", Dict.GENERAL.name,
        tostring(res.wordcount), tostring(res.dir)))
    return "ok", T(_("%1 added (%2 words), for every book."), Dict.GENERAL.name, tostring(res.wordcount or "?")),
        "installed " .. tostring(res.dir)
end

return Dict
