-- A book first opened before the Dec 15 default keeps partial rendering on in its own settings (item 179).
-- Asir, Dec 28: "after I did 2 rotations at once while reading a book, from one horizontal angle to another, the
-- text shifted all of a sudden a few seconds after I stopped ... and started reading". His log has The MVP Machine
-- (first opened Dec 11) opening again 10 to 28 s after every turn made inside it: KOReader's partial-rendering
-- automation (rough layout first, whole book rendered in the background, seamless reload after 5 s idle).
--   1. ReaderUX.bookPartial on its own: off in the book once when the default is off; a default that is on, or a
--      second time, or not a PocketBook: untouched.
--   2. A generated multi-chapter book whose own settings say "on", the default off (the Verta's). One book per run
--      (a second large book in one process crashes this headless build after the first closed mid-rendering):
--      PARTIAL_PHASE=control (the step switched off): a double turn (a held page button's) starts the rendering
--      automation, with partial renderings of the layout: this is what moved his text;
--      default (as shipped, CrossPlay:onReadSettings in its real place in the event order): partial rendering is
--      off in the book and the document, the book is marked, the same turns start no automation and no partial
--      renderings, the book is opened once and not again, and one landscape has the same page count after the
--      other has been seen.
-- Run: tools/crossplay/headless/run.sh tools/crossplay/headless/partial_book_test.lua SHOTS 240
--      PARTIAL_PHASE=control tools/crossplay/headless/run.sh tools/crossplay/headless/partial_book_test.lua SHOTS 240
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local ReaderUI = require("apps/reader/readerui")
local Event = require("ui/event")
local logger = require("logger")
local ReaderUX = require("crossplay_reader_ux")

local PHASE = os.getenv("PARTIAL_PHASE") or "shipped"
local failed, checks = 0, 0
local function check(name, ok, extra)
    checks = checks + 1
    io.stderr:write(string.format("CHECK %-86s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and string.format("PARTIALBOOK PASS (%d checks, %s)\n", checks, PHASE) or ("PARTIALBOOK FAIL " .. failed .. "\n"))
    UIManager:quit()
end

local VERTA = { model = "PB635", isPocketBook = function() return true end }
local NOTPB = { model = "emu", isPocketBook = function() return false end }

-- 1. The step on its own ------------------------------------------------------------------------------------------
local function fakeConfig(t)
    local c = { data = t or {} }
    function c:readSetting(k) return self.data[k] end
    function c:saveSetting(k, v) self.data[k] = v end
    return c
end
local function fakeUI(partial)
    local u = { calls = {}, rolling = { partial_rerendering = partial }, document = { file = "/books/x.epub" } }
    u.document.enablePartialRerendering = function(_self, on) u.calls[#u.calls + 1] = on return true end
    return u
end
if PHASE ~= "control" then
    G_reader_settings:saveSetting("cre_partial_rerendering", false)
    local ui, cfg = fakeUI(true), fakeConfig()
    check("default off, book on: switched off in the book", ReaderUX.bookPartial(ui, cfg, VERTA) == true and ui.rolling.partial_rerendering == false)
    check("... the document is left alone (KOReader turns partial rendering on at ReaderReady, from the flag)", #ui.calls == 0)
    check("... the book is marked", cfg:readSetting("crossplay_partial_rev") == 1)
    ui.rolling.partial_rerendering = true -- he turns it on in the menu, for this book
    check("a second look: his choice for this book stays", ReaderUX.bookPartial(ui, cfg, VERTA) == false and ui.rolling.partial_rerendering == true and #ui.calls == 0)

    local ui2, cfg2 = fakeUI(false), fakeConfig()
    check("book already off: nothing to turn off", ReaderUX.bookPartial(ui2, cfg2, VERTA) == false and #ui2.calls == 0)
    check("... but marked, so a later choice of his is his", cfg2:readSetting("crossplay_partial_rev") == 1)

    G_reader_settings:saveSetting("cre_partial_rerendering", true)
    local ui3, cfg3 = fakeUI(true), fakeConfig()
    check("his own default is on: untouched, not marked", ReaderUX.bookPartial(ui3, cfg3, VERTA) == false and ui3.rolling.partial_rerendering == true
        and cfg3:readSetting("crossplay_partial_rev") == nil)
    G_reader_settings:delSetting("cre_partial_rerendering")
    local ui4, cfg4 = fakeUI(true), fakeConfig()
    check("no default set: untouched", ReaderUX.bookPartial(ui4, cfg4, VERTA) == false and ui4.rolling.partial_rerendering == true)
    G_reader_settings:saveSetting("cre_partial_rerendering", false)
    local ui5, cfg5 = fakeUI(true), fakeConfig()
    check("not a PocketBook: untouched, not marked", ReaderUX.bookPartial(ui5, cfg5, NOTPB) == false and ui5.rolling.partial_rerendering == true
        and cfg5:readSetting("crossplay_partial_rev") == nil)
    check("no reader module (a PDF): untouched", ReaderUX.bookPartial({ document = {} }, fakeConfig(), VERTA) == false)
end

-- 2. A real book --------------------------------------------------------------------------------------------------
local function makeBook(path)
    local Archiver = require("ffi/archiver")
    local w = Archiver.Writer:new()
    assert(w:open(path, "epub"), "cannot write " .. path)
    w:setZipCompression("store")
    local now = os.time()
    w:addFileFromMemory("mimetype", "application/epub+zip", now)
    w:addFileFromMemory("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" '
        .. 'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" '
        .. 'media-type="application/oebps-package+xml"/></rootfiles></container>', now)
    w:setZipCompression("deflate")
    local items, spine = {}, {}
    local N = 40 -- KOReader offers partial rendering only to some books; this size is one it does (probed: 40 x 1000 yes,
                 -- 34 x 450, 10 x 700, 6 x 1000, 4 x 1500 no)
    for c = 1, N do
        items[#items + 1] = string.format('<item id="c%d" href="c%d.html" media-type="application/xhtml+xml"/>', c, c)
        spine[#spine + 1] = string.format('<itemref idref="c%d"/>', c)
    end
    w:addFileFromMemory("OEBPS/content.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" '
        .. 'version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        .. "<dc:title>Partial Book</dc:title><dc:creator>CrossPlay</dc:creator><dc:identifier id=\"id\">partial-book</dc:identifier>"
        .. "<dc:language>en</dc:language></metadata><manifest>" .. table.concat(items) .. "</manifest><spine>"
        .. table.concat(spine) .. "</spine></package>", now)
    for c = 1, N do
        local body = {}
        for k = 1, 1000 do
            body[#body + 1] = string.format("<p>Chapter %d, paragraph %d. The lantern swung over the quiet road while the long afternoon wore on, "
                .. "and nobody in the village thought to ask who had left the gate open, or why the dog had not barked.</p>", c, k)
        end
        w:addFileFromMemory(string.format("OEBPS/c%d.html", c), '<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml">'
            .. "<head><title>c</title></head><body><h1>Chapter " .. c .. "</h1>" .. table.concat(body) .. "</body></html>", now)
    end
    w:close()
end

local opens = 0
local orig_info = logger.info
logger.info = function(...)
    local first = ...
    if type(first) == "string" and first:find("opening file", 1, true) == 1 then opens = opens + 1 end
    return orig_info(...)
end

local steps, si = {}, 0
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function astep(delay, fn) steps[#steps + 1] = { delay, fn, true } end -- fn(done): goes on when it calls done()
local function run()
    si = si + 1
    local s = steps[si]
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2], run)
        if not ok then check("step " .. si .. " ran", false, tostring(err)) end
        if not s[3] or not ok then run() end
    end)
end

local dir = DataStorage:getDataDir() .. "/books"
require("util").makePath(dir)
local book = dir .. "/Partial Book.epub"
makeBook(book)

local real_book_partial = ReaderUX.bookPartial
local function setBookSettings(path)
    local ds = DocSettings:open(path)
    ds:saveSetting("partial_rerendering", true)  -- as KOReader saved it when the book was last closed before Dec 15
    ds:delSetting("crossplay_partial_rev")
    ds:flush()
    local back = DocSettings:open(path)
    return back:readSetting("partial_rerendering") == true and back:readSetting("crossplay_partial_rev") == nil
end
local function rolling() return ReaderUI.instance and ReaderUI.instance.rolling end
local function doc() return ReaderUI.instance and ReaderUI.instance.document end
local pages = {}

local function doubleTurn(tag, done)
    UIManager:broadcastEvent(Event:new("SetRotationMode", 1)) -- landscape, as the Verta had it
    UIManager:scheduleIn(5, function()
        pages[tag .. "-cw"] = doc():getPageCount()
        UIManager:broadcastEvent(Event:new("IterateRotation")) -- the hold turns the screen
        UIManager:scheduleIn(1.7, function()
            UIManager:broadcastEvent(Event:new("IterateRotation")) -- still held 1.5 s: a second turn
            UIManager:scheduleIn(4, function()
                pages[tag .. "-ccw"] = doc():getPageCount()
                done()
            end)
        end)
    end)
end

step(0.5, function()
    G_reader_settings:saveSetting("cre_partial_rerendering", false)
    check("setup: the book's own settings say partial rendering on", setBookSettings(book))
    if PHASE == "control" then
        ReaderUX.bookPartial = function() return false end -- the step switched off
    else
        ReaderUX.bookPartial = function(ui, config) return real_book_partial(ui, config, VERTA) end -- a Verta in the step's eyes
    end
    opens = 0
    ReaderUI:showReader(book)
end)
step(12, function()
    local r = rolling()
    check(PHASE .. ": the book opened", r ~= nil and doc() ~= nil)
    check(PHASE .. ": the fixture can be partially rendered", doc():canBePartiallyRerendered() == true)
    if PHASE == "control" then
        check("control: partial rendering is on, from the book's own settings", r.partial_rerendering == true and doc():isPartialRerenderingEnabled() == true)
    else
        check("shipped: partial rendering is off in the book", r.partial_rerendering == false)
        check("shipped: ... and in the document", doc():isPartialRerenderingEnabled() ~= true)
        check("shipped: the book is marked", ReaderUI.instance.doc_settings:readSetting("crossplay_partial_rev") == 1)
    end
    ReaderUI.instance:handleEvent(Event:new("GotoPage", math.floor(doc():getPageCount() / 3)))
end)
astep(2, function(done) doubleTurn(PHASE, done) end)
if PHASE == "control" then
    step(5, function()
        local r = rolling()
        check("control: the turns started the rendering automation (the reload that moves the text)", r.rendering_state ~= nil, tostring(r.rendering_state))
        check("control: ... after partial renderings of the layout", doc():getPartialRerenderingsCount() > 0, tostring(doc():getPartialRerenderingsCount()))
    end)
else
    step(20, function()
        local r = rolling()
        check("shipped: the turns started no rendering automation", r.rendering_state == nil, tostring(r.rendering_state))
        check("shipped: ... no partial renderings", doc():getPartialRerenderingsCount() == 0, tostring(doc():getPartialRerenderingsCount()))
        check("shipped: ... the book was opened once and not again", opens == 1, tostring(opens))
        check("shipped: ... the pages of a landscape are the same after the other turn", pages["shipped-cw"] == pages["shipped-ccw"],
            tostring(pages["shipped-cw"]) .. " vs " .. tostring(pages["shipped-ccw"]))
        ReaderUI.instance:onClose()
    end)
    step(3, function()
        local back = DocSettings:open(book)
        check("shipped: the book's own settings now say off, marked", back:readSetting("partial_rerendering") == false and back:readSetting("crossplay_partial_rev") == 1)
    end)
end
step(0.1, function() ReaderUX.bookPartial = real_book_partial end)
run()
