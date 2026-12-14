-- Fixtures for the dictionary tests (headless KOReader, LuaJIT): tiny StarDict dictionaries, EPUBs with chosen
-- dc:subject tags and a .tar.gz shaped like the real English-English Wiktionary download.
local Archiver = require("ffi/archiver")
local util = require("util")

local F = {}

local function be32(n)
    return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256)
end

--- Writes <dir>/<base>.ifo, .idx and .dict (plain html entries). entries: { {word, definition}, ... }.
function F.stardict(dir, base, bookname, entries)
    util.makePath(dir)
    local sorted = {}
    for _i, e in ipairs(entries) do sorted[#sorted + 1] = e end
    table.sort(sorted, function(a, b) return a[1] < b[1] end)
    local idx, dict, offset = {}, {}, 0
    for _i, e in ipairs(sorted) do
        idx[#idx + 1] = e[1] .. "\0" .. be32(offset) .. be32(#e[2])
        dict[#dict + 1] = e[2]
        offset = offset + #e[2]
    end
    local idx_s, dict_s = table.concat(idx), table.concat(dict)
    local function put(ext, content)
        local fh = assert(io.open(dir .. "/" .. base .. ext, "wb"))
        fh:write(content)
        fh:close()
    end
    put(".idx", idx_s)
    put(".dict", dict_s)
    put(".ifo", string.format("StarDict's dict ifo file\nversion=3.0.0\nbookname=%s\nwordcount=%d\nidxfilesize=%d\n"
        .. "sametypesequence=h\n", bookname, #sorted, #idx_s))
end

--- A .tar.gz with `files` ({ [relative name] = content }) under one root folder, as the real download is (made with
-- the system tar: the archiver's own writer gives files no read permission).
function F.tarball(path, root, files)
    local src = path .. ".tmp"
    os.execute("rm -rf '" .. src .. "'")
    util.makePath(src .. "/" .. root)
    for name, content in pairs(files) do
        local fh = assert(io.open(src .. "/" .. root .. "/" .. name, "wb"))
        fh:write(content)
        fh:close()
    end
    assert(os.execute("tar -C '" .. src .. "' -czf '" .. path .. "' '" .. root .. "'") == 0, "tar failed")
    os.execute("rm -rf '" .. src .. "'")
end

--- A small EPUB. opts: title, subjects (list of dc:subject values), text.
function F.epub(path, opts)
    local subjects = {}
    for _i, s in ipairs(opts.subjects or {}) do subjects[#subjects + 1] = "<dc:subject>" .. s .. "</dc:subject>" end
    local w = Archiver.Writer:new()
    assert(w:open(path, "epub"), "cannot write " .. path)
    w:setZipCompression("store")
    local now = os.time()
    w:addFileFromMemory("mimetype", "application/epub+zip", now)
    w:addFileFromMemory("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" '
        .. 'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" '
        .. 'media-type="application/oebps-package+xml"/></rootfiles></container>', now)
    w:setZipCompression("deflate")
    w:addFileFromMemory("OEBPS/content.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" '
        .. 'version="2.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        .. "<dc:title>" .. opts.title .. "</dc:title><dc:creator>CrossPlay</dc:creator>"
        .. '<dc:identifier id="id">' .. opts.title:gsub("%W", "-") .. "</dc:identifier><dc:language>en</dc:language>"
        .. table.concat(subjects) .. '</metadata><manifest><item id="c0" href="c0.html" '
        .. 'media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c0"/></spine></package>', now)
    local body = {}
    for k = 1, 20 do body[#body + 1] = "<p>" .. (opts.text or "The lantern swung over the quiet road.") .. " " .. k .. "</p>" end
    w:addFileFromMemory("OEBPS/c0.html", '<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml">'
        .. "<head><title>c0</title></head><body><h1>" .. opts.title .. "</h1>" .. table.concat(body) .. "</body></html>", now)
    w:close()
end

--- Rebuilds ReaderDictionary's list of dictionaries (the open reader's or the library's) the way KOReader's own
-- download does: drop the cached list, call init() again. Independent of the code under test.
function F.resetDictionaries()
    local RD = package.loaded["apps/reader/modules/readerdictionary"]
    for i = 1, 40 do
        local name = debug.getupvalue(RD.init, i)
        if not name then break end
        if name == "available_ifos" then debug.setupvalue(RD.init, i, nil) break end
    end
    for _i, modname in ipairs({ "apps/reader/readerui", "apps/filemanager/filemanager" }) do
        local inst = package.loaded[modname] and package.loaded[modname].instance
        if inst and inst.dictionary then inst.dictionary:init() end
    end
end

--- The general dictionary's fixture (what the stubbed download hands over): bookname as Dict.GENERAL says.
function F.generalTarball(path, bookname, entries)
    local tmp = path .. ".src"
    F.stardict(tmp, "General Dictionary", bookname, entries)
    local files = {}
    for _i, ext in ipairs({ ".ifo", ".idx", ".dict" }) do
        local fh = assert(io.open(tmp .. "/General Dictionary" .. ext, "rb"))
        files["General Dictionary" .. ext] = fh:read("*a")
        fh:close()
    end
    F.tarball(path, "General Dictionary stardict", files)
    os.execute("rm -rf '" .. tmp .. "'")
end

return F
