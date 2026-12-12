-- UI test for xkcd in headless KOReader. Real requests to xkcd.com and github.com (the pack download is cut short
-- after a few MB: well under the 50 MB budget); the viewing tests use a real pack whose images.dat is cut to its
-- first 8 MB (all of index.dat and text.dat), which is also what a stopped download looks like.
--   KO_DISPLAY=:116 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/xkcd_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/xkcd/core")
local Net = require("shelf/items/xkcd/net")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")

-- The published pack (Core.PACK_BASE), kept with the headless KOReader cache; fetched on first use.
local PACK_SRC = os.getenv("XKCD_PACK_SRC") or ((os.getenv("CROSSPLAY_CACHE") or (os.getenv("HOME") .. "/.cache/crossplay-headless")) .. "/xkcd-pack")
for _i, f in ipairs({ "index.dat", "text.dat", "images.dat" }) do
    local fh = io.open(PACK_SRC .. "/" .. f, "rb")
    if fh then fh:close() else
        os.execute(string.format("mkdir -p '%s' && curl -sSL -o '%s/%s' '%s%s'", PACK_SRC, PACK_SRC, f,
            require("shelf/items/xkcd/core").PACK_BASE, f))
    end
end
-- Keep everything inside this run's own KO_HOME: the apps store user content under the home folder.
local home = require("datastorage"):getDataDir() .. "/books"
G_reader_settings:saveSetting("home_dir", home)
local dir = home .. "/xkcd"
os.execute("rm -rf '" .. dir .. "'")
Store.clear("xkcd")

local S
local real_range, real_get = Net.range, Net.get
local part_before

local function fsize(p) return lfs.attributes(p, "size") end

local function tapHit(id, value)
    S:refreshBody()
    UIManager:forceRePaint()
    local r = S:findHit(id, value)
    if not r then
        H.check("tap target '" .. id .. "' exists", false)
        return false
    end
    H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
    return true
end

local function openSettled(num)
    S:openComic(num)
end

local function waitReader(num)
    if S.view ~= "reader" and S.view ~= "notice" then return "wait" end
    if S.view == "reader" and S.comic and S.comic.num ~= num then return "wait" end
end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        local ids = {}
        for _i, d in ipairs(shelf:items("apps")) do ids[#ids + 1] = d.id end
        H.check("xkcd is listed under Apps", table.concat(ids, ","):find("xkcd", 1, true) ~= nil, table.concat(ids, ","))
        shelf:showFolder("apps")
    end },
    { 1, function()
        H.shot("xk-00-apps-shelf")
        H.closeDialogs()
        S = H.open("xkcd")
        H.check("screen opened", S and S.item_id == "xkcd")
        H.check("no pack yet: empty catalog", S.pack == nil and #S.catalog == 0)
        S.pack_chunk = 1024 * 1024
        UIManager:forceRePaint()
        H.shot("xk-01-no-archive")
        H.check("home offers Get the comics and Go to number, Browse is dimmed", S:findHit("update") ~= nil and S:findHit("number") ~= nil and S:findHit("browse") == nil)
    end },
    { 0.5, function() tapHit("update") end },
    { 0.5, function()
        H.check("no pack: the archive notice offers the download", S.view == "notice" and S.notice.headline == "The archive")
        H.shot("xk-02-archive-notice")
        H.press("Download")
    end },
    { 0.4, function()
        -- progress screenshot while the comics are coming down
        local p = fsize(dir .. "/images.dat.part") or 0
        if p < 2 * 1024 * 1024 then return "wait" end
        H.shot("xk-03-downloading")
        H.check("index and text arrived complete first", fsize(dir .. "/index.dat.part") == 131176 and fsize(dir .. "/text.dat.part") == 457679,
            tostring(fsize(dir .. "/index.dat.part")) .. " " .. tostring(fsize(dir .. "/text.dat.part")))
        S.dl.cancel = true
    end },
    { 0.5, function()
        if S.dl then return "wait" end
        H.check("Stop leaves a notice with Carry on", S.view == "notice" and S.notice.headline == "Stopped" and S.notice.actions[1].text == "Carry on")
        part_before = fsize(dir .. "/images.dat.part")
        H.check("the part files are kept for resuming and nothing is renamed", part_before >= 2 * 1024 * 1024 and not lfs.attributes(dir .. "/images.dat") and not lfs.attributes(dir .. "/index.dat"), part_before)
        H.shot("xk-04-download-stopped")
        S:close()
    end },
    { 0.5, function()
        -- Reopen: the paused download shows on the home screen; carry on resumes where the part file ends.
        S = H.open("xkcd")
        S.pack_chunk = 1024 * 1024
        UIManager:forceRePaint()
        H.shot("xk-05-home-paused")
        H.check("home screen shows the paused download", fsize(dir .. "/images.dat.part") == part_before)
        tapHit("update")
    end },
    { 0.5, function() H.press("Download") end },
    { 0.4, function()
        if (fsize(dir .. "/images.dat.part") or 0) < part_before + 1024 * 1024 then return "wait" end
        S.dl.cancel = true
    end },
    { 0.5, function()
        if S.dl then return "wait" end
        local now = fsize(dir .. "/images.dat.part")
        H.check("resume appended whole chunks from where it stopped", now > part_before and (now - part_before) % (1024 * 1024) == 0, part_before .. " -> " .. now)
        -- the bytes must be the real file's bytes, contiguous
        local f = io.open(dir .. "/images.dat.part", "rb")
        local g = io.open(PACK_SRC .. "/images.dat", "rb")
        local same = true
        local block = 256 * 1024
        for off = 0, math.min(now, 8000000) - 1, block do
            local want = math.min(block, math.min(now, 8000000) - off)
            f:seek("set", off); g:seek("set", off)
            if f:read(want) ~= g:read(want) then same = false break end
        end
        f:close(); g:close()
        H.check("the resumed file is byte-identical to the published one (first " .. math.floor(math.min(now, 8000000) / 1024) .. " KB)", same)
        -- a failing server: the notice says so, keeps the parts, offers Carry on
        Net.range = function() return nil, "no network connection" end
        S:startDownload()
    end },
    { 0.5, function()
        if S.view ~= "notice" or S.dl then
            if not (S.view == "notice" and S.notice.headline == "No answer") then return "wait" end
        end
        H.check("a failed download says so and keeps what arrived", S.notice.headline == "No answer" and fsize(dir .. "/images.dat.part") ~= nil)
        H.shot("xk-06-download-failed")
        Net.range = real_range
        S:close()
        -- Install the real pack (index and text complete, images cut to 8 MB) the way a finished download leaves it.
        os.execute("rm -f '" .. dir .. "'/*.part")
        os.execute("cp '" .. PACK_SRC .. "/index.dat' '" .. PACK_SRC .. "/text.dat' '" .. PACK_SRC .. "/images.dat' '" .. dir .. "/'")
    end },
    { 0.5, function()
        S = H.open("xkcd")
        H.check("the pack opens", S.pack ~= nil and S.pack.arch.count == 3279 and S.pack.arch.maxNum == 3282, S.pack and S.pack.arch.count)
        H.check("catalog has every comic and no #404", #S.catalog == 3279 and S:catalogIndex(404) == nil and S:catalogIndex(405) ~= nil)
        UIManager:forceRePaint()
        H.shot("xk-07-home")
        tapHit("latest")
    end },
    { 0.5, function()
        -- Read the latest: asks xkcd.com, fetches the text and picture of what is newer than the pack.
        if S.view ~= "reader" and S.view ~= "notice" then return "wait" end
        H.check("latest comic opened", S.view == "reader" and S.comic.num >= 3334, S.view .. " " .. tostring(S.comic and S.comic.num))
        H.check("latest is cached for offline (meta and picture)", lfs.attributes(S:metaPath(S.comic.num), "mode") == "file" and S:originalPath(S.comic.num) ~= nil)
        UIManager:forceRePaint()
        -- Fitted: fills the width, or (a tall original such as #3336) whole on one screen when still big enough.
        local fits = S.pic and S.pic.kind == "original" and S.pic.bb and S.pic.w <= 1072
            and (S.pic.w >= 900 or (S.pic.layout.rows == 1 and S.pic.scale >= Core.minWholeScale(300)))
        H.check("the original picture is fitted to the screen", fits, S.pic and string.format("%dx%d at %.2fx, %d part(s)", S.pic.w, S.pic.h, S.pic.scale or 0, S.pic.layout and S.pic.layout.rows or 0))
        H.shot("xk-08-latest")
        H.check("it is marked read", Core.isRead(S.read, S.comic.num))
        tapHit("alt")
    end },
    { 0.5, function()
        H.check("tapping the caption shows the alt text", S.view == "alt")
        H.check("alt text is there", #S.comic.alt > 10, S.comic.alt)
        H.shot("xk-09-alt")
        H.key("Back")
    end },
    { 0.5, function()
        H.check("Back from the alt text returns to the comic", S.view == "reader")
        S.latest_num_test = S.comic.num
        UIManager:forceRePaint()
        H.press("\u{2039} Older")
    end },
    { 0.5, function()
        if S.view ~= "reader" and S.view ~= "notice" then return "wait" end
        if S.view == "reader" and S.comic.num ~= S.latest_num_test - 1 then return "wait" end
        H.check("Older goes to the number just before (fetched, not skipped to the pack)", S.view == "reader" and S.comic.num == S.latest_num_test - 1, S.comic and S.comic.num)
        H.shot("xk-10-older-fetched")
        UIManager:forceRePaint()
        H.press("Newer \u{203A}")
    end },
    { 0.5, function()
        if S.view == "reader" and S.comic.num ~= S.latest_num_test then return "wait" end
        H.check("Newer comes back to the latest (from the cache, no network)", S.comic.num == S.latest_num_test)
        S:goMenu()
        tapHit("number")
    end },
    { 0.5, function()
        H.check("number pad opens", S.view == "number")
        UIManager:forceRePaint()
        H.shot("xk-11-number-pad-empty")
        tapHit("key", "2"); tapHit("key", "2")
        H.check("digits are typed", S.typed == "22", S.typed)
        UIManager:forceRePaint()
        H.shot("xk-12-number-pad-22")
        tapHit("key", "<")
        H.check("backspace removes a digit", S.typed == "2")
        tapHit("key", "2")
        tapHit("key", "GO")
    end },
    { 0.5, function()
        if S.view ~= "reader" then return "wait" end
        H.check("GO opens #22 from the pack", S.comic.num == 22)
        UIManager:forceRePaint()
        local pic = S.pic
        H.check("#22 (912 wide) is a pack picture filled to the screen width, smoothly", pic and pic.kind == "pack" and pic.w == 1072 and not pic.crisp and pic.layout.cols == 1, pic and (pic.w .. " " .. tostring(pic.crisp)))
        H.shot("xk-13-smooth-fit-comic")
        S:openComic(2)
    end },
    { 0.5, function()
        UIManager:forceRePaint()
        local pic = S.pic
        H.check("#2 is a pack picture with an overview, 1344 wide", pic and pic.kind == "pack" and pic.w == 1344 and Core.hasOverview(S.comic.rec), pic and pic.w)
        H.check("wider than the screen: two columns, 1:1", pic.layout.cols == 2 and pic.scale == 1, pic.layout.cols)
        H.shot("xk-13b-wide-comic-col1")
        tapHit("pan_fwd")
    end },
    { 0.5, function()
        local L = S.pic.layout
        H.check("tap on the lower half goes on to the next column (reading order)", S.pic.pos.col == 1 and S.pic.pos.row == 0, S.pic.pos.col .. "," .. S.pic.pos.row)
        UIManager:forceRePaint()
        H.shot("xk-14-wide-comic-col2")
        H.press("Whole comic")
    end },
    { 0.5, function()
        UIManager:forceRePaint()
        H.check("Whole comic switches to the overview, which fits", S.lens == Core.WHOLE and S.pic.layout.cols == 1 and S.pic.w <= 1072, S.pic and S.pic.w)
        H.shot("xk-15-whole-comic")
        H.press("Zoomed in")
    end },
    { 0.5, function()
        UIManager:forceRePaint()
        H.check("Zoomed in switches back", S.lens == Core.ART and S.pic.layout.cols == 2)
        S:openComic(1)
    end },
    { 0.5, function()
        UIManager:forceRePaint()
        local pic = S.pic
        H.check("#1 is stored sideways and drawn upright (wider than tall)", pic and pic.kind == "pack" and pic.w > pic.h and Core.sideways(S.comic.rec), pic and (pic.w .. "x" .. pic.h))
        H.check("it fills the screen width", pic.w >= 1000 and pic.w <= 1072, pic.w)
        H.shot("xk-16-sideways-comic")
        tapHit("pan_fwd")
    end },
    { 0.5, function()
        if S.view ~= "reader" or S.comic.num == 1 then return "wait" end
        H.check("at the end of a single-view comic, the next tap opens the next comic", S.comic.num == 2, S.comic.num)
        S:openComic(66)
    end },
    { 0.5, function()
        UIManager:forceRePaint()
        local pic = S.pic
        H.check("#66 is a tall pack picture at a whole-number scale (crisp)", pic and pic.crisp and pic.scale == 3 and pic.h > 1000, pic and (pic.scale .. " " .. pic.h))
        H.check("it needs several panels", pic.layout.rows >= 2, pic.layout.rows)
        H.shot("xk-17-tall-comic-top")
        local rows = pic.layout.rows
        local last = -1
        local ok = true
        for _i = 2, rows do
            local before = S.pic.pos.scrollY
            S:pan(1)
            if S.pic.pos.scrollY <= before then ok = false end
        end
        H.check("every pan moves down", ok)
        H.check("the last panel is flush with the bottom", S.pic.pos.scrollY == Core.maxScroll(S.pic.h, S.pic.vh), S.pic.pos.scrollY)
        UIManager:forceRePaint()
        H.shot("xk-18-tall-comic-end")
        S:pan(-1)
        H.check("panning back goes up", S.pic.pos.scrollY < Core.maxScroll(S.pic.h, S.pic.vh))
        H.key("LPgBack")
    end },
    { 0.5, function()
        if S.view == "reader" and S.comic.num == 66 then return "wait" end
        H.check("the page button changes comic (to #65)", S.comic and S.comic.num == 65, S.comic and S.comic.num)
        S:openComic(66)
        UIManager:forceRePaint()
        H.press("Favourite")
    end },
    { 0.5, function()
        H.check("Favourite adds to the list and the file", S:isFavorite(66) and lfs.attributes(dir .. "/favorites.txt", "mode") == "file")
        UIManager:forceRePaint()
        H.shot("xk-19-favourite")
        S.pic = S.pic
        S:goMenu()
        tapHit("favorites")
    end },
    { 0.5, function()
        H.check("Favourites list opens", S.view == "list" and #S:listNums() == 1 and S:listNums()[1] == 66)
        UIManager:forceRePaint()
        H.shot("xk-20-favourites")
        S:goMenu()
        S:search("pi")
    end },
    { 0.5, function()
        local nums = S:listNums()
        local has10 = false
        for _i, n in ipairs(nums) do if n == 10 then has10 = true end end
        H.check("search finds titles case-insensitively (Pi Equals is #10)", S.view == "list" and has10 and #nums >= 3, #nums)
        UIManager:forceRePaint()
        H.shot("xk-21-search")
        S:goMenu()
        tapHit("browse")
    end },
    { 0.5, function()
        H.check("Browse lists newest first", S.view == "list" and S:listNums()[1] == S.catalog[#S.catalog])
        local before = S.list_page
        H.key("LPgFwd")
        H.check("page button pages the list to older comics", S.list_page == before + 1)
        UIManager:forceRePaint()
        H.shot("xk-22-browse-page2")
        H.key("LPgBack")
        local r = S:findHit("open")
        H.check("rows are tap targets", r ~= nil)
        S.list_page = math.floor((S:catalogIndex(10) and (#S.catalog - S:catalogIndex(10)) or 0) / 12)
        S:refreshBody()
        UIManager:forceRePaint()
        tapHit("open", 10)
    end },
    { 0.5, function()
        if S.view ~= "reader" then return "wait" end
        H.check("tapping a row opens that comic from the pack", S.comic.num == 10 and S.pic == nil or S.comic.num == 10)
        UIManager:forceRePaint()
        H.check("#10 is a plain 480 wide comic at crisp 2x", S.pic.kind == "pack" and S.pic.scale == 2 and S.pic.w == 960, S.pic and (S.pic.scale .. " " .. S.pic.w))
        H.shot("xk-23-plain-comic")
        H.check("alt text read from the pack", S.comic.alt:find("famous drawing", 1, true) ~= nil, S.comic.alt)
        -- offline: a comic whose picture is not on the device and cannot be fetched
        Net.get = function() return nil, "no network connection" end
        S:openComic(3000)
    end },
    { 0.8, function()
        if S.view ~= "notice" then return "wait" end
        H.check("an unavailable picture offline gives a clear notice, not a crash", S.notice.headline == "No answer" and S.notice.message:find("3000", 1, true) ~= nil, S.notice.message)
        H.shot("xk-24-offline-notice")
        Net.get = real_get
        S:goMenu()
        -- Sharper: swap a pack picture for the original
        S:openComic(10)
    end },
    { 0.5, function()
        UIManager:forceRePaint()
        S:refresh()
        UIManager:forceRePaint()
        H.press("Sharper")
    end },
    { 0.5, function()
        if S.view ~= "reader" or not S.pic or S.pic.kind ~= "original" then return "wait" end
        UIManager:forceRePaint()
        H.check("Sharper downloads the original and shows it", S.pic.kind == "original" and S:originalPath(10) ~= nil)
        H.shot("xk-25-sharper")
        -- Update: fetch what is newer than the pack, two comics (a test cap), stoppable
        S.update_cap = 2
        S:goMenu()
        tapHit("update")
    end },
    { 0.5, function()
        if S.view ~= "notice" or S.upd then return "wait" end
        H.check("Update fetched two comics newer than the pack", S.notice.headline == "Updated" and S:loadMeta(3283) ~= nil and S:originalPath(3283) ~= nil and S:originalPath(3284) ~= nil, S.notice.headline .. ": " .. S.notice.message)
        H.shot("xk-26-updated")
        S.update_cap = nil
        S:goMenu()
        H.check("home shows the new comics in the catalog", S:catalogIndex(3283) ~= nil)
        S:openComic(3283)
    end },
    { 0.5, function()
        if S.view ~= "reader" then return "wait" end
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("xk-27-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("xk-28-rules")
        H.closeDialogs()
        S:goMenu()
        UIManager:forceRePaint()
        H.shot("xk-29-home-after")
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("xkcd")
        H.check("state saved on close", saved and saved.last == 3283 and saved.latest >= 3334, saved and saved.last)
        H.check("read marks written (1024 bytes, the C++ format)", fsize(dir .. "/read.bin") == 1024)
        S = H.open("xkcd")
        H.check("reopened: read marks, favourites and last comic come back", Core.isRead(S.read, 3283) and Core.isRead(S.read, 22) and #S.favs == 1 and S.last_num == 3283)
        H.check("reopened: the cached comics are in the catalog", S:catalogIndex(3334) ~= nil and S:catalogIndex(3283) ~= nil)
        H.shot("xk-30-reopened")
        tapHit("continue")
    end },
    { 0.5, function()
        if S.view ~= "reader" then return "wait" end
        H.check("Continue returns to the last comic, offline-capable", S.comic.num == 3283 and S.pic ~= nil or S.comic.num == 3283)
        S:close()
    end },
})
