-- A book whose place came from the other reader (crossplay_history.seedSidecar) starts its chapters on new pages, and
-- one already saved in "legacy" rendering by 0.6.2 to 0.6.4 is put right once, when it opens:
--   tools/crossplay/headless/run.sh tools/crossplay/headless/synced_place_render_test.lua SHOTS 120
-- RENDER_BOOK=<epub> uses that book instead of the small one made here.
local UIManager = require("ui/uimanager")
local ReaderUI = require("apps/reader/readerui")
local DocSettings = require("docsettings")
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-62s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end

local dir = (os.getenv("KO_HOME") or "/tmp") .. "/render-case"
os.execute("rm -rf '" .. dir .. "' && mkdir -p '" .. dir .. "/b/META-INF'")
local book = dir .. "/book.epub"
local function put(name, text) local f = io.open(dir .. "/b/" .. name, "w"); f:write(text); f:close() end
if os.getenv("RENDER_BOOK") then
    os.execute("cp '" .. os.getenv("RENDER_BOOK") .. "' '" .. book .. "'")
else
    put("META-INF/container.xml", [[<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="c.opf" media-type="application/oebps-package+xml"/></rootfiles></container>]])
    local items, spine = {}, {}
    for i = 1, 8 do
        items[i] = string.format('<item id="c%d" href="c%d.xhtml" media-type="application/xhtml+xml"/>', i, i)
        spine[i] = string.format('<itemref idref="c%d"/>', i)
        put("c" .. i .. ".xhtml", '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body><h1>Chapter ' .. i
            .. "</h1>" .. string.rep("<p>A short test paragraph for the page count.</p>", 5) .. "</body></html>")
    end
    put("c.opf", [[<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="i"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Render test</dc:title><dc:identifier id="i">rt</dc:identifier><dc:language>en</dc:language></metadata><manifest>]]
        .. table.concat(items) .. "</manifest><spine>" .. table.concat(spine) .. "</spine></package>")
    put("mimetype", "application/epub+zip")
    -- (KOReader's own library path must not reach the system's python)
    os.execute("cd '" .. dir .. "/b' && env -u LD_LIBRARY_PATH -u PYTHONHOME python3 -m zipfile -c ../book.epub mimetype META-INF c.opf c*.xhtml")
end

local function place() -- a book not opened here yet
    os.execute("rm -rf '" .. dir .. "/book.sdr'")
    require("crossplay_history").seedSidecar({ file = book, md5 = string.rep("a", 32), pct = 0.5, last = os.time(),
        progress = "/body/DocFragment[5]/body/h1/text().0" })
end
local function open(label, setup, want_mode, want_top, nextf)
    local ds = DocSettings:open(book)
    if setup then setup(ds) ds:flush() end
    ReaderUI:showReader(book)
    UIManager:scheduleIn(8, function()
        local ui = ReaderUI.instance
        if not ui then check(label, false, "the book did not open") UIManager:quit() return end
        local d, n, top = ui.document, 0, 0
        for i = 2, 200 do
            local xp = "/body/DocFragment[" .. i .. "]"
            if not d:isXPointerInDocument(xp) then break end
            n = n + 1
            local first = d:getPageXPointer(d:getPageFromXPointer(xp))
            if first and tonumber(first:match("DocFragment%[(%d+)%]")) == i then top = top + 1 end
        end
        local mode = d.configurable.block_rendering_mode
        check(label, mode == want_mode and n >= 7 and (want_top == nil or (top == n) == want_top),
            string.format("mode %s, %d of %d chapters start a page", tostring(mode), top, n))
        ui:onClose()
        UIManager:scheduleIn(2, nextf)
    end)
end

UIManager:scheduleIn(3, function()
    place()
    open("a synced place: chapters start on new pages", nil, 3, true, function()
        place()
        open("saved in legacy by an earlier version: put right", function(ds)
            ds:saveSetting("copt_block_rendering_mode", 0)
        end, 3, true, function()
            open("legacy chosen by hand afterwards: kept", function(ds)
                ds:saveSetting("copt_block_rendering_mode", 0)
            end, 0, nil, function() -- (some books break well in legacy too: only the mode counts)
                check("ALL", failed == 0)
                UIManager:quit()
            end)
        end)
    end)
end)
