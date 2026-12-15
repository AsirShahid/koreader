-- UI test for Wallpapers in headless KOReader. Downloads the real 1 MB pack once (public GitHub release asset),
-- makes the 21 pictures, picks, previews, deletes, restores, and checks KOReader's screensaver settings.
--   KO_DISPLAY=:118 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/wallpapers_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/wallpapers/core")
local Convert = require("shelf/items/wallpapers/convert")
local Sleep = require("shelf/items/wallpapers/sleep")
local Store = require("shelf/lib/store")
local lfs = require("libs/libkoreader-lfs")
local ffi = require("ffi")
pcall(ffi.cdef, "int memcmp(const void *a, const void *b, size_t n);")

local ROOT = (os.getenv("TMPDIR") or "/tmp") .. "/wp-ui-" .. os.time()
os.execute("mkdir -p '" .. ROOT .. "'")
local Wallpapers = require("shelf/items/wallpapers/screen")
-- An empty library is the premise of the offer screen below. The shipped Pokemon set would fill it (17 pictures
-- since 0.4.3), so it is stubbed out here rather than the checks being weakened; wallpapers_ship_test covers the
-- shipped set on its own.
local Ship = require("shelf/items/wallpapers/ship")
Ship.files = {}
Wallpapers.TEST_ROOT = ROOT
local PATHS = Sleep.paths(ROOT)

Store.clear("wallpapers")
G_reader_settings:saveSetting("screensaver_type", "cover")
G_reader_settings:saveSetting("screensaver_show_message", true)
G_reader_settings:delSetting("screensaver_dir")
G_reader_settings:delSetting("screensaver_cycle_images_alphabetically")

local S
local function listLen(t) return #t end

local function tapCell(slot)
    local w, h = S:bodySize()
    local r = S:cellRects(w, h)[slot].thumb
    H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
end
local function holdCell(slot)
    local w, h = S:bodySize()
    local r = S:cellRects(w, h)[slot].thumb
    H.holdBody(r.x + r.w / 2, r.y + r.h / 2)
end
local function tapButton(id)
    local w, h = S:bodySize()
    for _i, b in ipairs(S:viewButtons(w, h)) do
        if b.id == id then H.tapBody(b.x + b.w / 2, b.y + b.h / 2) return true end
    end
    H.check("view button " .. id .. " exists", false)
end
local function readFile(p) local f = io.open(p, "rb") local d = f and f:read("*a") if f then f:close() end return d end
local function count(dir)
    local n = 0
    if lfs.attributes(dir, "mode") == "directory" then
        for f in lfs.dir(dir) do if Core.isSupportedWallpaper(f) then n = n + 1 end end
    end
    return n
end

local fetch_shot_taken = false
local make_shot_taken = false

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found
        for _i, d in ipairs(shelf:items("apps")) do if d.id == "wallpapers" then found = d end end
        H.check("Wallpapers is listed under Apps", found ~= nil)
        shelf:showFolder("apps")
    end },
    { 1, function()
        H.shot("wp-00-apps-shelf")
        H.closeDialogs()
        S = H.open("wallpapers")
        H.check("screen opened", S and S.item_id == "wallpapers")
        H.check("an empty library shows the offer", S.view == "offer", S.view)
        H.check("21 built-ins are missing", S.missing == 21, S.missing)
        H.shot("wp-01-offer")
    end },
    { 0.5, function()
        -- the resumable downloader on its own: stop partway, start again, finish, correct size
        local Net = require("shelf/items/wallpapers/net")
        local dest = ROOT .. "/resume-test.dat"
        local dl = Net.new(Core.PACK_URL, dest)
        for _i = 1, 3 do
            local state, err = dl:step()
            H.check("download step " .. _i .. " goes on", state == "more", tostring(err))
        end
        H.check("a partial file is kept", lfs.attributes(dest .. ".part", "size") == dl.have and dl.have == 3 * Net.CHUNK, tostring(dl.have))
        local again = Net.new(Core.PACK_URL, dest)
        H.check("a new downloader resumes from the partial file", again.have == 3 * Net.CHUNK, tostring(again.have))
        local state, err
        repeat state, err = again:step() until state ~= "more"
        H.check("the resumed download finishes", state == "done", tostring(err))
        local size = lfs.attributes(dest, "size")
        H.check("the pack is 21 pictures of 48062 bytes", Core.packCount(size) == 21, tostring(size))
        os.remove(dest)
    end },
    { 0.5, function()
        -- Get them: download, then make 21 pictures
        tapButton("get")
        H.check("tapping GET THEM starts fetching", S.view == "fetching" or S.fetch ~= nil, S.view)
    end },
    { 0.5, function()
        if S.view == "fetching" then
            if not fetch_shot_taken and S.fetch and S.fetch.phase == 2 and not make_shot_taken then
                make_shot_taken = true
                H.shot("wp-03-making")
            elseif not fetch_shot_taken and S.fetch and S.fetch.phase == 1 and (S.fetch.have or 0) > 0 then
                fetch_shot_taken = true
                H.shot("wp-02-downloading")
            end
            return "wait"
        end
    end },
    { 1.0, function()
        H.check("the fetch ended on the grid", S.view == "grid", S.view .. " " .. tostring(S.notice and S.notice.head))
        H.check("21 pictures are in the library", #S.names == 21, #S.names)
        H.check("none are missing", S.missing == 0, S.missing)
        H.check("the pack was kept for offline repair", S.pack_on_card)
        local bad = 0
        for _i, n in ipairs(S.names) do
            local img = Convert.loadPng(PATHS.library .. "/" .. n)
            if not img or img.w ~= 1072 or img.h ~= 1448 then bad = bad + 1 end
        end
        H.check("every picture is a 1072x1448 PNG", bad == 0, bad)
        H.check("built-in names in the library", Core.contains(S.names, "bauhaus.png") and Core.contains(S.names, "waves.png"))
        H.check("thumbnails were made", count(PATHS.thumbs) >= 6 or lfs.attributes(PATHS.thumbs, "mode") == "directory")
        H.check("no part files left behind", Sleep.sweepPartFiles(S.env, S.paths) == 0)
        H.check("the hint says the wallpapers are ready", S.status == "21 wallpapers are ready.", S.status)
        H.check("no popup is covering the grid", H.top() == S, tostring(H.top() and H.top().name))
        H.shot("wp-04-grid-page1")
    end },
    { 0.5, function()
        -- REFRESH is a button, not a word on the dots row (Asir, Dec 15: "sync button isn't really a button"),
        -- and a tap in the middle of it re-reads the list and says so.
        local w, h = S:bodySize()
        local r = S:gridLayout(w, h).refresh
        H.check("REFRESH is a button-sized control", r and r.h >= 40 and r.w >= 120,
            r and (r.w .. "x" .. r.h))
        H.check("REFRESH does not overlap the cells", r.y >= S:gridLayout(w, h).top, tostring(r.y))
        S.flash = nil
        H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
        H.check("tapping REFRESH re-reads the list", S.view == "grid" and S.flash ~= nil,
            tostring(S.flash))
        H.check("and says what it did", (S.status or ""):find("refreshed") ~= nil
            or (S.status or ""):find("new pictures") ~= nil, S.status)
        H.shot("wp-04b-refresh")
    end },
    { 0.5, function()
        -- cell 1 is the Add tile; cell 2 is the first picture
        local c1, c2 = S:cellContent(1), S:cellContent(2)
        H.check("cell 1 is the add tile", c1 and c1.special == "add")
        H.check("cell 2 is the first picture", c2 and c2.name == "bauhaus.png", c2 and c2.name)
        tapCell(2)
        H.check("tapping a picture chooses it", #S.chosen == 1 and S.chosen[1] == "bauhaus.png", table.concat(S.chosen, ","))
        H.check("a copy is in the sleep folder", count(PATHS.sleep) == 1)
        H.check("sleep screen type is random image", G_reader_settings:readSetting("screensaver_type") == "random_image")
        H.check("sleep screen folder is the sleep folder", G_reader_settings:readSetting("screensaver_dir") == PATHS.sleep)
        H.check("the sleep message is off", G_reader_settings:readSetting("screensaver_show_message") == false)
        H.check("the hint says what was replaced", S.status == "Now wallpapers, sleep message off.", S.status)
        H.shot("wp-05-one-chosen")
    end },
    { 0.5, function()
        -- KOReader's own screensaver code picks our picture
        local Screensaver = require("ui/screensaver")
        local FM = require("apps/filemanager/filemanager")
        Screensaver.ui = Screensaver.ui or FM.instance
        local ok, err = pcall(Screensaver.setup, Screensaver)
        H.check("the screensaver sets up", ok, tostring(err))
        local file = Screensaver.image_file
        H.check("the screensaver would show the chosen picture", file and file:find(PATHS.sleep, 1, true) and file:find("bauhaus.png", 1, true), tostring(file))
        pcall(Screensaver.cleanup, Screensaver)
        -- tapping the same picture again does nothing
        tapCell(2)
        H.check("tapping the picture in use again changes nothing", #S.chosen == 1)
        -- choose another one: it replaces the first
        tapCell(3)
        H.check("tapping another picture replaces it", #S.chosen == 1 and S.chosen[1] == "bulge.png", table.concat(S.chosen, ","))
        H.check("the old copy is gone", count(PATHS.sleep) == 1)
    end },
    { 0.5, function()
        -- pick several
        H.press("Pick several")
        H.check("Pick several enters choosing mode", S.choosing == true)
        H.check("hint explains choosing", S.status == "1 chosen. Pick another.", S.status)
        tapCell(2)
        tapCell(4)
        H.check("three pictures are chosen", #S.chosen == 3, table.concat(S.chosen, ","))
        H.check("three copies are in the sleep folder", count(PATHS.sleep) == 3)
        H.check("the set takes turns in order", G_reader_settings:readSetting("screensaver_cycle_images_alphabetically") == true)
        H.check("the hint counts the set", S.status == "3 chosen. Tap again to remove.", S.status)
        H.shot("wp-06-choosing")
        tapCell(4)
        H.check("tapping a chosen picture removes it", #S.chosen == 2, table.concat(S.chosen, ","))
        H.press("Done")
        H.check("Done leaves choosing mode", S.choosing == false)
        H.check("two take turns", S.status == "2 take turns. Tap to change.", S.status)
        H.shot("wp-07-set-of-two")
    end },
    { 0.5, function()
        -- a live set is never collapsed by one tap: the tap opens it for editing
        tapCell(5)
        H.check("a tap on a set toggles that picture in", #S.chosen == 3 and S.choosing, #S.chosen)
        H.press("Done")
        -- the screensaver cycles the set alphabetically
        local seen = {}
        local Screensaver = require("ui/screensaver")
        for _i = 1, 3 do
            Screensaver:setup()
            seen[#seen + 1] = (Screensaver.image_file or ""):match("([^/]+)$")
            pcall(Screensaver.cleanup, Screensaver)
        end
        table.sort(seen)
        H.check("three sleeps show three different pictures in turn", seen[1] ~= seen[2] and seen[2] ~= seen[3], table.concat(seen, ","))
    end },
    { 0.5, function()
        -- paging: 21 pictures + the add tile = 22 tiles = 4 pages
        H.check("four pages", S:pageCount() == 4, S:pageCount())
        H.press("Next \u{203A}")
        H.check("Next goes to page 2", S.page == 2, S.page)
        H.shot("wp-08-page2")
        H.key("LPgFwd")
        H.check("the page button turns to page 3", S.page == 3, S.page)
        H.swipe(500, 600, "west")
        H.check("a swipe left turns to page 4", S.page == 4, S.page)
        H.shot("wp-09-last-page")
        H.key("LPgFwd")
        H.check("the last page stays last", S.page == 4, S.page)
        H.key("LPgBack")
        H.swipe(500, 600, "east")
        H.press("\u{2039} Previous")
        H.check("back to page 1", S.page == 1, S.page)
    end },
    { 0.5, function()
        -- hold: sheet
        holdCell(2)
        H.check("holding a picture opens its sheet", S.view == "sheet" and S.sheet.file == "bauhaus.png", S.view)
        H.check("the sheet knows it is in use", S.sheet.active == true)
        H.shot("wp-10-sheet")
        tapButton("preview")
    end },
    { 1.0, function()
        local top = H.top()
        H.check("preview is on top", top and top.name == "shelf_wallpaper_preview", top and top.name)
        H.shot("wp-11-preview")
        H.tap(500, 700)
    end },
    { 0.8, function()
        H.check("a tap closes the preview", H.top() == S)
        tapButton("delete")
        H.check("Delete asks first", S.view == "confirm")
        H.shot("wp-12-confirm")
        -- the Keep button sits where Delete was
        local w, h = S:bodySize()
        local keep, del
        for _i, b in ipairs(S:viewButtons(w, h)) do if b.id == "keep" then keep = b end end
        local sheet_delete_y
        S.view = "sheet"
        for _i, b in ipairs(S:viewButtons(w, h)) do if b.id == "delete" then sheet_delete_y = b.y end end
        S.view = "confirm"
        H.check("Keep it is exactly where Delete was", keep and keep.y == sheet_delete_y)
        tapButton("keep")
        H.check("Keep it returns to the grid and keeps the file", S.view == "grid" and lfs.attributes(PATHS.library .. "/bauhaus.png", "mode") == "file")
    end },
    { 0.5, function()
        -- delete a built-in that is NOT in the set (the 6th picture: cell 6 of page 1 is "cubes")
        local c = S:cellContent(6)
        local victim = c.name
        holdCell(6)
        tapButton("delete")
        tapButton("confirm_delete")
        H.check("the picture is deleted", lfs.attributes(PATHS.library .. "/" .. victim, "mode") == nil, victim)
        H.check("back on the grid", S.view == "grid")
        H.check("20 pictures remain, one is missing", #S.names == 20 and S.missing == 1, #S.names .. "/" .. S.missing)
        H.check("the get-missing tile appears", S:cellContent(2).special == "missing")
        H.shot("wp-13-after-delete")
        S.deleted_name = victim
    end },
    { 0.5, function()
        -- bring it back from the kept pack, without the network
        tapCell(2)
        H.check("get-missing starts fetching", S.view == "fetching" or S.fetch ~= nil)
    end },
    { 0.5, function()
        if S.view == "fetching" then return "wait" end
        H.check("back on the grid with all 21", S.view == "grid" and #S.names == 21 and S.missing == 0, S.view .. "/" .. #S.names)
        H.check("the deleted picture is back", lfs.attributes(PATHS.library .. "/" .. S.deleted_name, "mode") == "file")
    end },
    { 0.5, function()
        -- own pictures: a landscape gray PNG, and a real BMP; unsupported files refuse
        local img = Convert.new(640, 480)
        for y = 0, 479 do for x = 0, 639 do img.buf[y * 640 + x] = math.floor(255 * x / 639) end end
        Convert.savePng(img, ROOT .. "/landscape.png")
        local pack = readFile(PATHS.pack_file)
        local f = io.open(ROOT .. "/mybmp.bmp", "wb") f:write(pack:sub(1, Core.IMAGE_BYTES)) f:close()
        local t = io.open(ROOT .. "/notes.txt", "wb") t:write("hi") t:close()
        H.check("a picture on the device is copied in", S:importPicture(ROOT .. "/landscape.png") == true)
        H.check("a BMP is copied in too", S:importPicture(ROOT .. "/mybmp.bmp") == true)
        H.check("a text file is refused", S:importPicture(ROOT .. "/notes.txt") == false)
        H.check("the same picture again gets a new name", S:importPicture(ROOT .. "/landscape.png") == true and Core.contains(S.names, "landscape-2.png"))
        H.closeDialogs()
        S.page = 1
        S:refresh()
        H.check("own pictures come before the built-in ones", S.names[1] == "landscape-2.png" or S.names[1] == "landscape.png" or S.names[1] == "mybmp.bmp", S.names[1])
        local w, h = S:bodySize()
        local r = S:cellRects(w, h)[2].thumb
        local thumb = S:thumbFor(S.names[1], r.w, r.h)
        H.check("an own picture gets a thumbnail", thumb ~= nil)
        local bmpthumb = S:thumbFor("mybmp.bmp", r.w, r.h)
        H.check("a BMP gets a thumbnail through the image decoder", bmpthumb ~= nil)
        H.shot("wp-14-own-pictures")
    end },
    { 0.5, function()
        -- the add screen and the file chooser
        tapCell(1)
        H.check("the + tile opens the add screen", S.view == "add")
        H.shot("wp-15-add")
        tapButton("choose")
    end },
    { 1.0, function()
        H.shot("wp-16-file-chooser")
        H.closeDialogs()
        S:close()
        H.check("the X goes back from the add screen", S.view == "grid")
    end },
    { 0.5, function()
        -- menu
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("wp-17-menu")
        H.closeDialogs()
        -- smooth size: ask to redo, redo
        S:setSizeMode("smooth")
        H.check("the size is smooth", S.size_mode == "smooth")
    end },
    { 0.8, function()
        H.shot("wp-18-redo-question")
        H.press("Redo them")
    end },
    { 0.5, function()
        if S.view == "fetching" or S.fetch then return "wait" end
    end },
    { 0.5, function()
        H.closeDialogs()
        local img = Convert.loadPng(PATHS.library .. "/bauhaus.png")
        local gray = 0
        for i = 0, img.w * img.h - 1, 9 do local v = img.buf[i] if v > 40 and v < 215 then gray = gray + 1 end end
        H.check("smooth pictures are filtered (gray pixels exist)", gray > 0, gray)
        H.check("smooth pictures keep the whole picture (white side margins)", img.buf[700 * img.w + 3] == 255)
        -- preview the smooth one as the sleep screen draws it
        S:openSheet("bauhaus.png")
        tapButton("preview")
    end },
    { 1.0, function()
        H.shot("wp-19-preview-smooth")
        H.tap(500, 700)
    end },
    { 0.8, function()
        S:setSizeMode("sharp")
        H.check("the size is sharp", S.size_mode == "sharp")
        H.check("the redo question is on top", H.top() ~= S, tostring(H.top() and H.top().name))
        require("ui/uimanager"):forceRePaint()   -- buttons only know where they are once painted
        H.press("Redo them")
        H.check("redo started fetching", S.fetch ~= nil and S.fetch.force == true, tostring(S.fetch))
    end },
    { 0.5, function()
        if S.view == "fetching" or S.fetch then return "wait" end
    end },
    { 0.5, function()
        H.closeDialogs()
        S:setView("grid")
        local img = Convert.loadPng(PATHS.library .. "/bauhaus.png")
        local gray = 0
        for i = 0, img.w * img.h - 1, 9 do local v = img.buf[i] if v > 40 and v < 215 then gray = gray + 1 end end
        H.check("sharp pictures are pure black and white again", gray == 0, gray)
    end },
    { 0.5, function()
        -- stop using wallpapers: the old settings come back
        S:stopUsing()
    end },
    { 0.8, function()
        H.shot("wp-20-stop-question")
        H.press("Stop")
    end },
    { 0.5, function()
        H.closeDialogs()
        H.check("nothing is chosen", #S.chosen == 0 and count(PATHS.sleep) == 0)
        H.check("the old sleep screen type is back", G_reader_settings:readSetting("screensaver_type") == "cover")
        H.check("the sleep message is back", G_reader_settings:readSetting("screensaver_show_message") == true)
        H.check("the folder setting is unset again", G_reader_settings:readSetting("screensaver_dir") == nil)
        H.check("the hint is the plain instruction", S.status == "Tap one to set your sleep screen.", S.status)
        -- choose one and close, to test that it all comes back
        S.page = 1
        S:refresh()
        tapCell(3)
        H.check("one chosen again", #S.chosen == 1)
        H.shot("wp-21-chosen-before-close")
        S:showMenu()
    end },
    { 0.8, function()
        H.closeDialogs()
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("wallpapers")
        H.check("state saved on close", saved and saved.size_mode == "sharp" and saved.prev ~= nil,
            saved and ("size_mode=" .. tostring(saved.size_mode) .. " prev=" .. tostring(saved.prev)) or "nothing saved")
        local ids = {}
        for _i, d in ipairs(H.shelf():discover()) do ids[#ids + 1] = d.id end
        io.stderr:write("HARNESS discover: " .. table.concat(ids, ",") .. "\n")
        S = H.open("wallpapers")
        H.check("the reopened app opens on the grid", S.view == "grid")
        H.check("the chosen picture is remembered from the sleep folder", #S.chosen == 1)
        H.check("the library is still 24 pictures (21 built-in and 3 own)", #S.names == 24, #S.names)
        H.check("the hint says nothing about a takeover after reopening", S.status == "Tap Pick several to take turns.", S.status)
        H.shot("wp-22-reopened")
        -- the Add flow's X on the notice and offer: deleting everything shows the offer again
        S:close()
    end },
    { 0.5, function()
        os.execute("rm -rf '" .. ROOT .. "'")
        H.check("test storage removed", lfs.attributes(ROOT, "mode") == nil)
    end },
})
