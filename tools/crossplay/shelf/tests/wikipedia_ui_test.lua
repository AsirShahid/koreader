-- UI test for Wikipedia in headless KOReader: install over HTTP from a local fake pack host (resume, checksums, a part
-- that arrives damaged), search with the keyboard dialog, articles, links, history, contents, long article, languages.
--   KO_DISPLAY=:117 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/wikipedia_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Store = require("shelf/lib/store")
local Pack = require("shelf/items/wikipedia/pack")
local ROOT = os.getenv("CROSSPLAY_ROOT")
local PORT = 18118
local BASE = "http://127.0.0.1:" .. PORT
local TMP = (os.getenv("TMPDIR") or "/tmp") .. "/wikipedia-ui-test"
local HOST, CARD = TMP .. "/host", TMP .. "/card/wikipedia"

Store.clear("wikipedia")
os.execute("rm -rf '" .. TMP .. "' && mkdir -p '" .. TMP .. "/card'")
-- Prefer the committed fixture (built by gen/wikipedia/build_test_packs.py), as the core test does: building needs a
-- crosspoint-reader checkout ($CROSSPLAY_SRC) that not every machine has.
local FIXTURE = ROOT .. "/tools/crossplay/shelf/gen/wikipedia/fixture-host"
local built
if io.open(FIXTURE .. "/en/manifest.json", "rb") then
    built = os.execute("cp -r '" .. FIXTURE .. "' '" .. HOST .. "' > " .. TMP .. "/build.out 2>&1")
else
    built = os.execute("python3 " .. ROOT .. "/tools/crossplay/shelf/gen/wikipedia/build_test_packs.py " .. HOST .. " > " .. TMP .. "/build.out 2>&1")
end
os.execute(string.format("python3 %s/tools/crossplay/shelf/gen/wikipedia/pack_server.py %d %s > /dev/null 2>&1 &", ROOT, PORT, HOST))
os.execute("sleep 1")

local json = require("rapidjson")
local function curl(path)
    local p = io.popen("curl -s -m 5 '" .. BASE .. path .. "'")
    local out = p:read("*a")
    p:close()
    return out
end
local function serverLog()
    local ok, v = pcall(json.decode, curl("/test/log"))
    return ok and v or {}
end
local function logCount(pattern)
    local n = 0
    for _i, line in ipairs(serverLog()) do if line:find(pattern) then n = n + 1 end end
    return n
end

local Cls = require("shelf/items/wikipedia/screen")
Cls.root_dir = CARD
Cls.pack_host = BASE .. "/"
Cls.chunk = 16000

local S
local STOP_PART, STOP_T0, STOP_BEATS
local NOT_YET, BASE_000, READ_AT, READ_PAGE, SEVEN_FIT
local FOUND, LOG0, OTHER, LOOK_T0
local function waitFor(cond) if not cond() then return "wait" end end

local Installer = require("shelf/items/wikipedia/installer")
local Medicine = require("shelf/items/wikipedia/medicine")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local Device = require("device")
local SleepStatus = require("shelf/lib/sleepstatus")
local real_middle

-- The medicine set for the test pack: blocks 2 and 5 are in part 0 (the essentials), the others in parts 1 and 2.
local SETS = TMP .. "/sets"
os.execute("mkdir -p '" .. SETS .. "'")
local KEY = Pack.fetchedKeyOf(assert(Pack.parseManifest(Pack.readWhole(HOST .. "/en/manifest.json"))))
do
    local f = assert(io.open(SETS .. "/" .. KEY .. ".bin", "wb"))
    f:write(Medicine.encode(KEY, 26, { 2, 5, 11, 12, 13, 17, 21, 22, 25 }, 31))
    f:close()
    Medicine.DIR = SETS
end

-- CrossPlay's Wi-Fi saver: a copy holds it (as Sync everything does) so Wi-Fi is not switched off under it. The real
-- one when the harness has it, else a stand-in with the same hold and release; either way `holds` says who holds.
local okws, WIFISAVER = pcall(require, "crossplay_wifisaver")
if not okws or type(WIFISAVER) ~= "table" or not WIFISAVER.hold then
    WIFISAVER = { holds = {} }
    function WIFISAVER.hold(k) WIFISAVER.holds[k] = (WIFISAVER.holds[k] or 0) + 1 end
    function WIFISAVER.release(k) local n = (WIFISAVER.holds[k] or 0) - 1 WIFISAVER.holds[k] = n > 0 and n or nil end
    package.loaded["crossplay_wifisaver"] = WIFISAVER
end

-- The Verta's Wi-Fi, for an article fetched when it is opened (items 164 and 165, Dec 27): on a reader with
-- PocketBook's own Wi-Fi menu, crossplay_nativewifi asks "Turn on Wi-Fi?" first, as for Sync & update. The emulator
-- has no such menu, so the test says it has one and keeps the connection in NET.
local ok_nw, NW = pcall(require, "crossplay_nativewifi")
local NetworkMgr = require("ui/network/manager")
local NET = { online = true, enabled = 0 }
local wifi_saved
local function wifiOff()
    if not ok_nw then return end
    wifi_saved = wifi_saved or { NW.applies, NetworkMgr.isOnline, NetworkMgr.enableWifi }
    NET.online, NET.enabled = false, 0
    NW.applies = function() return true end
    NetworkMgr.isOnline = function() return NET.online end
    NetworkMgr.enableWifi = function(_self, cb)
        NET.enabled = NET.enabled + 1
        NET.online = true
        if cb then cb() end
    end
end
local function wifiRestore()
    if not wifi_saved then return end
    NW.applies, NetworkMgr.isOnline, NetworkMgr.enableWifi = wifi_saved[1], wifi_saved[2], wifi_saved[3]
    wifi_saved = nil
end
--- The "Turn on Wi-Fi?" box, when it is on top.
local function wifiBox()
    local top = H.top()
    if top and type(top.text) == "string" and top.text:find("Turn on Wi-Fi", 1, true) then return top end
    return nil
end

-- Every install row inside the body and below the one before it, and six of them.
local function sixRowsFit()
    local w, h = S:bodySize()
    local rows = S:installRows(w, h)
    if #rows ~= 6 then return false, #rows .. " rows" end
    for i, r in ipairs(rows) do
        if r.y < 0 or r.y + r.h > h then return false, "row " .. i .. " ends at " .. (r.y + r.h) .. " of " .. h end
        if i > 1 and r.y < rows[i - 1].y + rows[i - 1].h then return false, "row " .. i .. " overlaps the one above" end
    end
    return true, w .. "x" .. h .. ", rows " .. rows[1].h .. " high"
end

-- Taps the centre of a search/install row of `kind` (optionally with a field filter).
local function tapRow(kind, filter)
    local w, h = S:bodySize()
    local rows = S.view == "install" and S:installRows(w, h) or S:searchRows(w, h)
    for _i, r in ipairs(rows) do
        if r.kind == kind and (not filter or filter(r)) then
            H.tapBody(r.x + r.w / 2, r.y + r.h / 2)
            return r
        end
    end
end

local function tapLink(href)
    local side, top = S:pageGeometry(S:bodySize())
    for _i, l in ipairs(S.layout:links(S.page)) do
        if l.href == href then
            H.tapBody(side + l.x + l.w / 2, top + l.y + l.h / 2)
            return true
        end
    end
    return false
end

local function search(text)
    S:editQuery()
    local dlg = H.top()
    dlg:setInputText(text)
end

H.run({
    { 1.0, function()
        H.check("test packs were built", built == 0 or built == true)
        local shelf = H.shelf()
        local found = false
        for _i, a in ipairs(shelf:items("apps")) do if a.id == "wikipedia" then found = true end end
        H.check("Wikipedia is listed under Apps", found)
        local Device = require("device")
        H.say("storage root would be", tostring(Device.home_dir), "->", tostring(Device.home_dir) .. "/wikipedia")
        H.check("a default storage root exists", (Device.home_dir or G_reader_settings:readSetting("home_dir")) ~= nil)
    end },
    { 0.5, function()
        S = H.open("wikipedia")
        H.check("opens on the install screen when no pack is installed", S.view == "install" or S.inst ~= nil)
    end },
    { 0.5, function()
        if S.inst.stage ~= "detail" then return "wait" end
        H.check("only English, straight to sizes despite Deutsch in the catalog", #S.inst.langs == 1 and S.inst.langs[1].code == "en" and S.inst.reachable)
        H.shot("wk-01-english-direct")
        H.check("the English manifest loaded with both tiers", S.inst.manifest.pack == "en" and #S.inst.manifest.tiers == 2)
        local tiers = {}
        for _i, r in ipairs(S:installRows(S:bodySize())) do tiers[#tiers + 1] = r.tier end
        H.check("the essentials with every title, then a middle size, sit between the essentials and everything",
            table.concat(tiers, ",") == "essentials,index,parts:2,all", table.concat(tiers, ","))
        H.check("the screen knows what is free on the device", S.inst.free ~= nil and S.inst.free > 0, S.inst.free)
        H.shot("wk-02-install-detail")
        -- Six rows, as the real English pack has (the essentials with every title and three middle sizes), with a
        -- refusal showing: in portrait and turned.
        real_middle = Installer.middleSizes
        Installer.middleSizes = function(m)
            local b = Installer.tierBytes(m, "parts:2")
            return { { name = "parts:2", shards = 2, bytes = b, target = 1e9, articles = 214629 },
                     { name = "parts:2", shards = 2, bytes = b, target = 2e9, articles = 804037 },
                     { name = "parts:2", shards = 2, bytes = b, target = 4e9, articles = 2272056 } }
        end
        S.inst.sizes_for = nil
        S.inst.message = "Not enough room. This needs 3.4 GB and keeps 1.0 GB free for books; there is 2.9 GB left."
        H.check("six rows inside the body, apart, in portrait", sixRowsFit())
        S:refreshBody()
    end },
    { 0.6, function()
        H.shot("wk-02b-six-rows-portrait")
        UIManager:broadcastEvent(Event:new("SetRotationMode", Device.screen.DEVICE_ROTATED_CLOCKWISE or 1))
    end },
    { 0.8, function()
        local w, h = S:bodySize()
        H.check("the screen is turned", w > h, w .. "x" .. h)
        H.check("six rows inside the body, apart, in landscape", sixRowsFit())
        local rows = S:installRows(w, h)
        local last = rows[#rows]
        H.check("room under the rows for the refusal in landscape", last and h - (last.y + last.h) >= 100, last and (h - (last.y + last.h)))
        H.shot("wk-02c-six-rows-landscape")
        UIManager:broadcastEvent(Event:new("SetRotationMode", Device.screen.DEVICE_ROTATED_UPRIGHT or 0))
    end },
    { 0.8, function()
        Installer.middleSizes = real_middle
        S.inst.sizes_for, S.inst.message = nil, ""
        local w, h = S:bodySize()
        H.check("upright again", h > w, w .. "x" .. h)
        tapRow("tier", function(r) return r.tier == "essentials" end)
    end },
    { 0.6, function()
        S.tick_delay = 0.25   -- slow the copy down so the test can press Stop in the middle of a part
        local top = H.top()
        H.check("a confirm names the size", top and top.text and tostring(top.text):find("the essentials", 1, true) ~= nil, top and top.text)
        H.press("Download")
    end },
    { 0.1, function()
        -- Stop in the middle of the dictionary.
        if S.inst.stage ~= "copy" then return "wait" end
        local job = S.inst.job
        if not (job.idx == 1 and (job.part_size or 0) >= 32000) then return "wait" end
        H.shot("wk-03-copying")
        -- While a copy runs the reader is held awake and Wi-Fi on (Asir, Dec 27: "I keep having it like stop while its
        -- downloading": the idle lock slept it after ten minutes and Wi-Fi went off with the sleep).
        H.check("a copy holds the reader awake", SleepStatus.awake() == true)
        H.check("and holds Wi-Fi on", WIFISAVER.holds.wikipedia_install == 1, tostring(WIFISAVER.holds.wikipedia_install))
        -- The connection dies on the next two slices: the copy waits and tries again instead of ending.
        curl("/test/drop?prefix=dict.zst&times=2")
        S.tick_delay = nil
    end },
    { 0.3, function()
        if not (S.inst.stage == "copy" and S.inst.job.retrying) then return "wait" end
        local job = S.inst.job
        H.check("a dropped connection is waited out, not an end", S.inst.stage == "copy" and job.status == "working")
        H.check("the screen says it is trying again", job.message:find("Trying again in 2 s (1 of 6)", 1, true) ~= nil, job.message)
        H.check("the copy still holds the reader and Wi-Fi", SleepStatus.awake() == true and WIFISAVER.holds.wikipedia_install == 1)
        H.shot("wk-03b-trying-again")
        -- Stop answers during the wait.
        H.press("Stop")
    end },
    { 0.5, function()
        if S.inst.stage ~= "failed" then return "wait" end
        H.check("Stop leaves a stopped copy", S.inst.job.status == "stopped" and S.inst.message:find("Stopped", 1, true) ~= nil, S.inst.message)
        H.check("the dropped slice was asked for", logCount("dict.zst dropped") >= 1)
        H.check("a stopped copy lets the reader sleep again", SleepStatus.awake() == false)
        H.check("and lets go of Wi-Fi", WIFISAVER.holds.wikipedia_install == nil, tostring(WIFISAVER.holds.wikipedia_install))
        curl("/test/drop?prefix=dict.zst&times=0")
        local part = Pack.fileSize(CARD .. "/dict.zst.part")
        H.check("what arrived is kept as a part file", part ~= nil and part >= 32000 and part < 110000, part)
        H.check("no manifest yet", Pack.fileSize(CARD .. "/manifest.json") == nil)
        H.shot("wk-04-stopped")
        -- A host that takes 6 s over a slice: the screen goes on answering, and Stop ends the request at once (Asir,
        -- Dec 30: "Stop button in the wiki app isn't working").
        curl("/test/delay?prefix=dict.zst&seconds=6")
        STOP_PART = part
        H.press("Continue")
        STOP_T0, STOP_BEATS = require("socket").gettime(), 0
        local function beat()
            STOP_BEATS = STOP_BEATS + 1
            if STOP_BEATS < 1000 then UIManager:scheduleIn(0.1, beat) end
        end
        UIManager:scheduleIn(0.1, beat)
    end },
    { 1.5, function()
        local took = require("socket").gettime() - STOP_T0
        H.check("the screen goes on while a slice is on its way", took < 3 and STOP_BEATS >= 8, string.format("%.1f s, %d beats", took, STOP_BEATS))
        H.check("the copy is running", S.inst.stage == "copy" and S.inst.job.status == "working")
        STOP_T0 = require("socket").gettime()
        H.press("Stop")
    end },
    { 0.4, function()
        local took = require("socket").gettime() - STOP_T0
        H.check("Stop answers in the middle of a slice", S.inst.stage == "failed" and S.inst.job.status == "stopped" and took < 1.5,
            string.format("%s after %.1f s", tostring(S.inst.stage), took))
        H.check("nothing of the slice was kept", Pack.fileSize(CARD .. "/dict.zst.part") == STOP_PART, Pack.fileSize(CARD .. "/dict.zst.part"))
        STOP_BEATS = 1000
        curl("/test/delay?prefix=dict.zst&seconds=0")
    end },
    { 1.5, function()
        local ok, Bg = pcall(require, "shelf/lib/bgrequest")
        H.check("no process of it is left behind", ok and #Bg.left == 0, ok and #Bg.left)
        H.press("Continue")
    end },
    { 0.5, function()
        if S.inst.stage ~= "done" then return "wait" end
        H.check("the essentials install finished", S.inst.job.status == "done", S.inst.message)
        H.check("a finished copy lets the reader sleep again and lets go of Wi-Fi", SleepStatus.awake() == false and WIFISAVER.holds.wikipedia_install == nil)
        -- The hold is balanced: letting go twice, or holding twice, is one hold.
        S:installHold(true)
        S:installHold(true)
        H.check("holding twice is one hold", WIFISAVER.holds.wikipedia_install == 1 and SleepStatus.awake() == true)
        S:installHold(false)
        S:installHold(false)
        H.check("letting go twice leaves none", WIFISAVER.holds.wikipedia_install == nil and SleepStatus.awake() == false)
        H.check("the resumed copy asked for the rest by range", logCount("dict.zst bytes=[1-9]") >= 1)
        H.check("the manifest is on the card", Pack.fileSize(CARD .. "/manifest.json") ~= nil)
        H.check("the second tier was not downloaded", logCount("shards/001") == 0)
        H.shot("wk-05-install-done")
        H.press("Open Wikipedia")
    end },
    { 0.5, function()
        H.check("Open Wikipedia lands on the search home", S.view == "search" and S.pack ~= nil, S.view)
        H.check("one of three parts is on the device", S.parts_line == "1 of 3 parts on the device", S.parts_line)
        H.shot("wk-06-search-home")
        search("test h")
    end },
    { 0.8, function()
        H.shot("wk-07-keyboard")
        -- A held backspace deletes one character, not the whole query (on the Verta a press past its 900 ms
        -- long-press interval emptied the field); a tap still deletes one, also after the keys are rebuilt.
        local dlg = H.top()
        local kb = dlg and dlg._input_widget and dlg._input_widget.keyboard
        local function backspace()
            for _i, row in ipairs(kb and kb.layout or {}) do
                for _j, key in ipairs(row) do if key.label == "\238\157\173" then return key end end
            end
        end
        local key = backspace()
        H.check("the search keyboard has a backspace key", key ~= nil)
        if key then
            dlg:setInputText("test h", nil, false) -- the cursor at the end, where typing leaves it
            -- The gesture handlers as KOReader calls them; without the key flash, which needs the key drawn.
            local function press(k, how)
                k.flash_keyboard = false
                if how == "hold" then k:onHoldSelect() k:onHoldReleaseKey() else k:onTapSelect() end
            end
            press(key, "hold")
            H.check("holding backspace deletes one character", dlg:getInputText() == "test ", dlg:getInputText())
            kb:setLayer("Shift")
            press(backspace(), "hold")
            H.check("and one again after the keys are rebuilt (shift)", dlg:getInputText() == "test", dlg:getInputText())
            kb:setLayer("Shift")
            press(backspace(), "tap")
            H.check("a tap deletes one character", dlg:getInputText() == "tes", dlg:getInputText())
            dlg:setInputText("test h")
        end
        H.press("OK")
    end },
    { 0.5, function()
        H.check("the query is applied", S.query == "test h")
        H.check("matches appear", #S.results >= 1 and S.results[1].title == "Test hub", S.results[1] and S.results[1].title)
        H.shot("wk-08-results")
        tapRow("result", function(r) return r.i == 1 end)
    end },
    { 0.5, function()
        H.check("tapping a match opens the article", S.view == "article" and S.article.title == "Test hub", S.view)
        H.check("the layout has the article's pages", S.layout and #S.layout.pages >= 1)
        H.shot("wk-09-article-hub")
        local ok = tapLink("Second page")
        H.check("the hub has a tappable link to the second page", ok)
    end },
    { 0.5, function()
        H.check("the link opened its article", S.view == "article" and S.article.title == "Second page", S.article and S.article.title)
        H.check("the trail has one step", #S.history == 1)
        H.shot("wk-10-article-second")
        H.press("Back")
    end },
    { 0.5, function()
        H.check("Back returns along the trail", S.article.title == "Test hub" and #S.history == 0)
        local ok = tapLink("Atlantis")
        H.check("a link to Atlantis exists", ok)
    end },
    { 0.5, function()
        H.check("a link to nowhere says not found", S.view == "notice" and S.notice.headline == "Not found", S.notice and S.notice.headline)
        H.shot("wk-11-not-found")
        H.press("Back")
    end },
    { 0.5, function()
        H.check("Back from the notice returns to the article", S.view == "article" and S.article.title == "Test hub")
        -- The link to an article that is only in the second tier.
        local target
        for _i, l in ipairs(S.layout:links(S.page)) do if l.href ~= "Second page" and l.href ~= "Atlantis" and l.href ~= "Long essay" and l.href ~= "Test hub" then target = l.href end end
        NOT_YET = target
        H.check("the hub links to a second-tier article", target ~= nil, target)
        if target then H.check("followed through a link", tapLink(target)) end
    end },
    { 0.5, function()
        H.check("an article whose index has not arrived is not found (as on the X4)", S.view == "notice" and S.notice.headline == "Not found", S.notice and S.notice.body)
        H.shot("wk-12-second-tier-not-found")
        H.press("Back")
    end },
    { 0.5, function()
        -- Contents.
        H.press("Contents")
    end },
    { 0.5, function()
        H.check("Contents opens", S.view == "contents")
        H.shot("wk-13-contents")
        local row_h = S:contentsGeometry(S:bodySize())
        H.tapBody(200, row_h * 3 + row_h / 2)   -- Top, Quick facts, Where to go, History
    end },
    { 0.5, function()
        H.check("a heading jumps into the article", S.view == "article", S.view)
        local k = S:headingForPage(S.page)
        H.check("the page is in the History section", k == 3, tostring(k))
        H.shot("wk-14-after-jump")
        H.key("LPgBack")
    end },
    { 0.5, function()
        search("long")
    end },
    { 0.8, function() H.press("OK") end },
    { 0.5, function()
        -- Back to the search first (the article is open): the field lives on the home.
        H.check("a menu search from an article lands on the home", S.view == "search" or S.view == "article")
        S.article, S.layout = nil, nil
        S:go("search")
        S.query = "long ess"
        S:refreshResults()
        H.check("the long essay matches", #S.results >= 1 and S.results[1].title == "Long essay")
        tapRow("result", function(r) return r.i == 1 end)
    end },
    { 0.8, function()
        H.check("the long essay opens", S.view == "article" and S.article.title == "Long essay")
        S.layout:buildAll()
        local pages = #S.layout.pages
        H.check("sections start on fresh pages (many pages)", pages >= 9, pages)
        local starts = {}
        for k = 1, 8 do starts[S.layout.anchors["s" .. k]] = true end
        local n = 0
        for _k in pairs(starts) do n = n + 1 end
        H.check("every section has its own page", n == 8, n)
        for _i = 1, 3 do H.key("LPgFwd") end
        H.check("page buttons turn pages", S.page == 4, S.page)
        H.shot("wk-15-long-essay")
        -- A held page button turns the screen with the app open (Asir, Dec 26: "holding the side buttons doesn't let
        -- me change wikipedia orientation"). Core.rotate is what the hold runs (the keys themselves are driven in
        -- headless/hold_rotate_cases_test.lua). The article stays open where it was being read: the pages have
        -- another size, so it is found by the block at the top of the page, not by the page number.
        local Core = require("apps/filemanager/filemanager").instance.buttonshortcuts.Core
        H.check("a held page button may turn the screen in this app", Core.turnableApp() == S)
        -- Further in, where the page numbers of two layouts are well apart. First another text size: the same case.
        for _i = 1, 9 do H.key("LPgFwd") end
        READ_AT, READ_PAGE = S.layout.pages[S.page].at, S.page
        H.check("the page being read says what it starts with", S.page == 13 and READ_AT ~= nil and READ_AT.block ~= nil and READ_AT.block > 1,
            "page " .. S.page .. ", block " .. tostring(READ_AT and READ_AT.block))
        S:changeTextSize(8)
    end },
    { 0.5, function()
        H.check("a larger text size keeps the place: the page that holds what was at the top", S.layout.starts[READ_AT.block] == S.page,
            "block " .. READ_AT.block .. " starts on page " .. tostring(S.layout.starts[READ_AT.block]) .. ", showing " .. S.page)
        H.check("... which is another page number now", S.page > READ_PAGE, READ_PAGE .. " -> " .. S.page)
        READ_AT, READ_PAGE = S.layout.pages[S.page].at, S.page
        H.shot("wk-15a-long-essay-before-turn")
        require("apps/filemanager/filemanager").instance.buttonshortcuts.Core.rotate(1)
    end },
    { 0.8, function()
        local w, h = S:bodySize()
        H.check("the hold's turn reaches the app: turned right, laid out wide", Device.screen:getRotationMode() == 1 and w > h, w .. "x" .. h)
        H.check("the article is still open", S.view == "article" and S.article.title == "Long essay", S.view)
        H.check("... on the page that holds what was at the top", S.layout.starts[READ_AT.block] == S.page,
            "block " .. READ_AT.block .. " starts on page " .. tostring(S.layout.starts[READ_AT.block]) .. ", showing " .. S.page)
        H.say("the turn, by page number:", READ_PAGE, "->", S.page, "(pages of much the same capacity here; the text size above moves it)")
        H.shot("wk-15b-long-essay-turned")
        local before = S.page
        H.key("LPgFwd")
        H.check("a page button still turns a page there", S.page == before + 1, S.page)
        READ_AT, READ_PAGE = S.layout.pages[S.page].at, S.page
        require("apps/filemanager/filemanager").instance.buttonshortcuts.Core.rotate(-1)
    end },
    { 0.8, function()
        local w, h = S:bodySize()
        H.check("turned back: upright", Device.screen:getRotationMode() == 0 and h > w, w .. "x" .. h)
        H.check("... still the article, on the page that holds what was at the top", S.view == "article"
            and S.layout.starts[READ_AT.block] == S.page, "block " .. READ_AT.block .. ", page " .. READ_PAGE .. " -> " .. S.page)
        S:changeTextSize(-8)
    end },
    { 0.5, function()
        H.press("Contents")
    end },
    { 0.5, function()
        H.shot("wk-16-contents-long")
        local row_h = S:contentsGeometry(S:bodySize())
        H.tapBody(200, row_h * 5 + row_h / 2)   -- Top, Section 1 .. Section 5
    end },
    { 0.5, function()
        H.check("Contents jumps to Section 5", S.view == "article" and S.article.headings[S:headingForPage(S.page)] == "Section 5", S.article.headings[S:headingForPage(S.page) or 1])
        H.shot("wk-17-section-5")
        -- Leave the article: the home shows CONTINUE.
        S:close()
    end },
    { 0.5, function()
        H.check("Back with no trail returns to the search, with the query and matches kept", S.view == "search" and S.query == "long ess" and #S.results >= 1)
        H.shot("wk-17a-back-to-results")
        -- The X in the field clears the query and shows the home again.
        local w, h = S:bodySize()
        local f = S:searchRows(w, h)[1]
        H.tapBody(f.x + f.w - 20, f.y + f.h / 2)
    end },
    { 0.5, function()
        H.check("the X clears the query", S.query == "" and #S.results == 0)
        H.check("CONTINUE names the article and its page", S.state.current.title == "Long essay" and S.state.current_page >= 4, S.state.current_page)
        H.shot("wk-18-home-with-continue")
        tapRow("continue")
    end },
    { 0.5, function()
        H.check("CONTINUE returns to the same page", S.view == "article" and S.article.title == "Long essay" and S.page >= 5, S.view .. " " .. tostring(S.article and S.article.title) .. " " .. S.page)
        S:close()
    end },
    { 0.5, function()
        tapRow("random")
    end },
    { 0.5, function()
        H.check("RANDOM opens an essentials article", S.view == "article" and S.article ~= nil, S.view)
        S:close()
    end },
    { 0.5, function()
        H.check("RECENT lists what was read", #S.state.recent >= 3)
        local r = tapRow("recent")
        H.check("a recent row exists", r ~= nil)
    end },
    { 0.5, function()
        H.check("a recent row opens its article", S.view == "article")
        S:close()
        H.shot("wk-19-home-recent")
        -- Install the slow-card probe before the single language opens automatically.
        local socket = require("socket")
        local each = Medicine.each
        S.test_walk = { calls = 0, original = each }
        local walk = S.test_walk
        Medicine.each = function(set, fn, first, last)
            return each(set, function(b)
                walk.calls = walk.calls + 1
                if walk.calls == 1 then
                    walk.t0 = socket.gettime()
                    UIManager:scheduleIn(0.05, function()
                        walk.elapsed, walk.at_back = socket.gettime() - walk.t0, walk.calls
                        walk.ready = S.inst.stage == "detail" and H.top() == S and #S:installRows(S:bodySize()) >= 3
                        H.shot("wk-19a-checking-card")
                        H.press("Back")
                    end)
                end
                socket.sleep(0.12)
                fn(b)
            end, first, last)
        end
        tapRow("parts")
    end },
    { 0.3, function()
        local walk = S.test_walk
        if not walk.elapsed then return "wait" end
        H.check("English shows the sizes and handles Back before the slow count finishes", walk.ready and walk.elapsed < 0.8 and walk.at_back < 9,
            string.format("%.2f s, %d of 9", walk.elapsed, walk.at_back))
        H.check("Back leaves the English sizes and cancels the scan", S.view == "search" and walk.calls == walk.at_back and walk.calls < 9)
        Medicine.each = walk.original
        S.test_walk = nil
    end },
    { 0.5, function()
        S:enterInstall("en")
    end },
    { 0.5, function()
        if S.inst.stage ~= "detail" then return "wait" end
        if S.inst.med_scan then return "wait" end
        -- With the essentials on the device the detail screen offers the medicine articles as a last row.
        local w, h = S:bodySize()
        local rows = S:installRows(w, h)
        H.check("the medicine row is offered once the pack is on the device", #rows >= 2 and rows[#rows].tier == "medicine", #rows .. " rows")
        local info = rows[#rows].info
        H.check("it counts what is still to fetch: seven of nine blocks", info.medicine and info.count == 7 and info.articles == 31 and info.bytes > 0, info.count)
        H.check("the room it needs is what the files take on the card (whole units, never under the bytes)", S.inst.need.medicine == info.disk and info.disk >= info.bytes and info.disk % 512 == 0, tostring(S.inst.need.medicine))
        H.shot("wk-20a-medicine-row")
        -- The pack's real layout has three sizes between the essentials and everything: seven rows with this one.
        real_middle = Installer.middleSizes
        Installer.middleSizes = function(m)
            local b = Installer.tierBytes(m, "parts:2")
            return { { name = "parts:2", shards = 2, bytes = b, target = 1e9, articles = 214629 },
                     { name = "parts:2", shards = 2, bytes = b, target = 2e9, articles = 804037 },
                     { name = "parts:2", shards = 2, bytes = b, target = 4e9, articles = 2272056 } }
        end
        S.inst.sizes_for = nil
        local function sevenFit()
            local ww, hh = S:bodySize()
            local rs = S:installRows(ww, hh)
            if #rs ~= 7 or rs[7].tier ~= "medicine" then return false, #rs .. " rows" end
            for i, r in ipairs(rs) do
                if r.y < 0 or r.y + r.h > hh then return false, "row " .. i .. " ends at " .. (r.y + r.h) .. " of " .. hh end
                if i > 1 and r.y < rs[i - 1].y + rs[i - 1].h then return false, "row " .. i .. " overlaps the one above" end
            end
            return true, ww .. "x" .. hh .. ", rows " .. rs[1].h .. " high"
        end
        SEVEN_FIT = sevenFit
        H.check("seven rows inside the body, apart, in portrait", sevenFit())
        S:refreshBody()
    end },
    { 0.6, function()
        H.shot("wk-20a2-seven-rows-portrait")
        UIManager:broadcastEvent(Event:new("SetRotationMode", Device.screen.DEVICE_ROTATED_CLOCKWISE or 1))
    end },
    { 0.8, function()
        local w, h = S:bodySize()
        H.check("the screen is turned", w > h, w .. "x" .. h)
        H.check("seven rows inside the body, apart, in landscape", SEVEN_FIT())
        H.shot("wk-20a3-seven-rows-landscape")
        UIManager:broadcastEvent(Event:new("SetRotationMode", Device.screen.DEVICE_ROTATED_UPRIGHT or 0))
    end },
    { 0.8, function()
        Installer.middleSizes = real_middle
        S.inst.sizes_for = nil
        local w, h = S:bodySize()
        H.check("upright again", h > w, w .. "x" .. h)
        -- installSizes starts the table of needs over: the medicine row's need must be put back, so that a card
        -- with no room is still told so.
        S:installSizes()
        local free = S.inst.free
        S.inst.free = 1
        H.check("a card with no room is told the medicine articles do not fit, after the sizes were worked out again", S:installFits("medicine") == false)
        S.inst.free = free
        tapRow("tier", function(r) return r.tier == "medicine" end)
    end },
    { 0.5, function()
        local top = H.top()
        if not (top and type(top.text) == "string" and top.text:find("Fetch the 31 medicine", 1, true)) then return "wait" end
        H.check("the question names the articles, the language and the size", top.text:find("of English", 1, true) ~= nil and top.text:find("KB", 1, true) ~= nil, top.text)
        H.shot("wk-20b-medicine-ask")
        local original, scans = Installer.medicinePlan, 0
        Installer.medicinePlan = function(...) scans = scans + 1 return original(...) end
        H.press("Fetch")
        Installer.medicinePlan = original
        H.check("Fetch starts from the counted plan without another blocking scan", scans == 0 and S.inst.stage == "copy", scans)
        H.press("Stop")
    end },
    { 0.3, function()
        if S.inst.stage == "copy" then return "wait" end
        H.check("Stop releases the medicine copy", S.inst.stage == "failed" and S.inst.job.status == "stopped" and not S.inst.held)
        H.press("Continue")
        H.check("Continue schedules a fresh count before resuming", S.inst.stage == "loading" and S.inst.med_scan ~= nil and S.inst.medicine == nil)
    end },
    { 0.3, function()
        if S.inst.stage ~= "done" and S.inst.stage ~= "failed" then return "wait" end
        H.check("the medicine fetch finishes", S.inst.stage == "done" and S.inst.tier == "medicine", S.inst.message)
        local blocks = 0
        for _i, b in ipairs({ 11, 12, 13, 17, 21, 22, 25 }) do
            if Pack.fileSize(CARD .. "/fetched/" .. KEY .. "/0/" .. b .. ".blk") ~= nil then blocks = blocks + 1 end
        end
        H.check("seven blocks are in the folder of fetched blocks", blocks == 7, blocks)
        H.check("none of the other blocks were fetched", Pack.fileSize(CARD .. "/fetched/" .. KEY .. "/0/14.blk") == nil and Pack.fileSize(CARD .. "/fetched/" .. KEY .. "/0/2.blk") == nil)
        H.check("each part was asked for once, with a list of ranges", logCount("shards/001.blk bytes=[0-9]+%-[0-9]+,") == 1 and logCount("shards/002.blk bytes=[0-9]+%-[0-9]+,") == 1)
        H.check("the copy let go of the reader and Wi-Fi", SleepStatus.awake() == false and WIFISAVER.holds.wikipedia_install == nil)
        H.shot("wk-20c-medicine-done")
        -- The later steps test an article that is not on the device and fetch it by itself: start them from a card
        -- with nothing fetched.
        os.execute("rm -rf '" .. CARD .. "/fetched'")
        -- Get the rest of the pack; one part arrives damaged the first time.
        curl("/test/corrupt?path=en/shards/001.blk&times=1")
        BASE_000 = logCount("shards/000.blk")
        S:close()
        S:enterInstall("en")
    end },
    { 0.5, function()
        if S.inst.stage ~= "detail" then return "wait" end
        H.check("English sizes know what is on the device", S.inst.have[""] ~= nil and S.inst.have[""].shards_present == 1)
        H.shot("wk-20-install-with-pack")
    end },
    { 0.5, function()
        if S.inst.stage ~= "detail" then return "wait" end
        tapRow("tier", function(r) return r.tier == "all" end)
    end },
    { 0.6, function() H.press("Download") end },
    { 0.3, function()
        if S.inst.stage ~= "done" and S.inst.stage ~= "failed" then return "wait" end
        H.check("the rest installs", S.inst.stage == "done", S.inst.message)
        H.check("the damaged part was fetched again", logCount("shards/001.blk bytes=0%-") >= 2, logCount("shards/001.blk bytes=0%-"))
        H.check("the first shard was verified from its marker, not downloaded again", logCount("shards/000.blk") == BASE_000, logCount("shards/000.blk") - BASE_000)
        H.shot("wk-21-rest-done")
        H.press("Open Wikipedia")
    end },
    { 0.5, function()
        H.check("the pack is complete now", S.view == "search" and S.parts_line == nil, tostring(S.parts_line))
        -- A previously not-yet article now opens.
        H.check("the not-yet article now opens", NOT_YET ~= nil and S:openTitle(NOT_YET))
    end },
    { 0.5, function()
        H.check("it is open", S.view == "article" and S.article.title == NOT_YET)
        H.shot("wk-22-second-tier-article")
        S:close()
        local copy = os.execute("cp -r '" .. HOST .. "/de' '" .. CARD .. "/'")
        H.check("a legacy German pack is present", (copy == 0 or copy == true) and Pack.fileSize(CARD .. "/de/manifest.json") ~= nil)
        S:enterInstall("en")
    end },
    { 0.5, function()
        if S.inst.stage ~= "detail" then return "wait" end
        H.check("no German card or network option", #S.packs == 1 and #S.inst.langs == 1 and S.inst.lang.code == "en" and logCount("/de/") == 0)
        H.press("Back")
    end },
    { 0.5, function()
        H.check("Back goes directly to the English search", S.view == "search" and S.pack.manifest.pack == "en" and S.state.current.title == NOT_YET)
        local menu = S:getMenuItems()
        for _, item in ipairs(menu) do H.check("no language switch: " .. item.text, not item.text:lower():find("language", 1, true)) end
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("wk-26-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("wk-27-rules")
        H.closeDialogs()
        S:close()
    end },
    { 0.8, function()
        S = H.open("wikipedia")
        H.check("reopens in English, no chooser and no deletion", S.view == "search" and #S.packs == 1 and Pack.fileSize(CARD .. "/de/manifest.json") ~= nil)
        H.check("English continues on the last article after a restart", S.state.current.title == NOT_YET)
        H.shot("wk-28-reopened")
    end },
    { 0.5, function()
        -- Parts missing from the card, as in a pack cut at a middle size or the essentials with every title: search
        -- lists the article and says how it comes; without Wi-Fi a notice says how to get it and nothing is asked.
        for _i, name in ipairs({ "shards/001.blk", "shards/002.blk" }) do
            os.rename(CARD .. "/" .. name, CARD .. "/" .. name .. ".away")
        end
        S:openStart()
        S:openPack(1)
        S.wifi_up = false
        S.query = NOT_YET
        S:refreshResults()
        FOUND = nil
        for i, e in ipairs(S.results) do if e.title == NOT_YET then FOUND = i end end
        H.check("search lists an article whose part is not on the device", FOUND ~= nil, #S.results .. " result(s) for " .. NOT_YET)
        H.check("... and the pack knows it is not here", FOUND ~= nil and not S.pack:onCard(S.results[FOUND].locator))
        H.check("and the home counts the parts", S.parts_line ~= nil)
        S:go("search")
    end },
    { 0.5, function()
        H.shot("wk-29a-search-says-wifi")
        LOG0 = #serverLog()
        H.check("the Wi-Fi question and the download meter are loaded", ok_nw and require("shelf/lib/netmeter").available == true)
        -- As on the Verta: Wi-Fi off. Asir, Dec 27: "Instead it should open a turn in wifi button like what happens
        -- when I try and update. And then just download/open the page when wifi is connected."
        wifiOff()
        S:openResult(FOUND)
    end },
    { 0.5, function()
        H.check("without Wi-Fi: the Turn on Wi-Fi question comes, as for Sync & update", wifiBox() ~= nil, tostring(H.top() and H.top().name))
        H.check("... and nothing was asked of the host, nothing opened", #serverLog() == LOG0 and S.view == "search" and not S.fetching,
            (#serverLog() - LOG0) .. " request(s), " .. S.view)
        H.shot("wk-29b-asks-wifi")
        H.press("Cancel")
    end },
    { 0.5, function()
        H.check("declined: no Wi-Fi, no request, still on the search", wifiBox() == nil and NET.enabled == 0 and #serverLog() == LOG0
            and S.view == "search" and not S.fetching, NET.enabled .. " Wi-Fi, " .. (#serverLog() - LOG0) .. " request(s), " .. S.view)
        S:openResult(FOUND)
        H.check("asked again at the next tap", wifiBox() ~= nil)
        H.press("Turn on Wi-Fi")
    end },
    { 0.5, function()
        if S.fetching or (S.view ~= "article" and NET.enabled == 0) then return "wait" end
        H.check("Turn on Wi-Fi: Wi-Fi is turned on once", NET.enabled == 1, tostring(NET.enabled))
        H.check("... then the article comes and opens by itself", S.view == "article" and S.article ~= nil and S.article.title == NOT_YET,
            S.view .. ": " .. tostring(S.notice and S.notice.body))
        wifiRestore()
        local log, new = serverLog(), {}
        for i = LOG0 + 1, #log do new[#new + 1] = log[i] end
        H.check("... by one request to the host, for a piece of its part", #new == 1 and new[1]:find("shards/00%d%.blk bytes=%d+%-%d+") ~= nil,
            table.concat(new, " | "))
        local Pack = require("shelf/items/wikipedia/pack")
        local size = S.locator and Pack.fileSize(S.pack:fetchedPath(Pack.locatorBlock(S.locator)))
        H.check("... kept in the pack's folder", size ~= nil and size > 0, tostring(size))
        H.say("fetched:", tostring(new[1]), "kept:", tostring(size), "bytes")
        H.shot("wk-29c-fetched-article")
        LOG0 = #log
        S.wifi_up = false
        S:go("search")
        S:openResult(FOUND)
    end },
    { 0.6, function()
        H.check("opened again without Wi-Fi: it is on the device now", S.view == "article" and S.article ~= nil and S.article.title == NOT_YET, S.view)
        H.check("... with nothing asked of the host", #serverLog() == LOG0, #serverLog() - LOG0)
        -- The kept block damaged on the card (its size, other bytes): opened with Wi-Fi on it is fetched again.
        local Pack = require("shelf/items/wikipedia/pack")
        local kept = S.pack:fetchedPath(Pack.locatorBlock(S.locator))
        local size = Pack.fileSize(kept)
        local fh = assert(io.open(kept, "wb"))
        fh:write(string.rep("x", size))
        fh:close()
        S.wifi_up = true
        S:go("search")
        S:openResult(FOUND)
    end },
    { 0.8, function()
        if S.fetching then return "wait" end
        local log = serverLog()
        H.check("a kept article damaged on the card is fetched again and opens", S.view == "article" and S.article ~= nil
            and S.article.title == NOT_YET and #log == LOG0 + 1, S.view .. ", " .. (#log - LOG0) .. " request(s)")
        LOG0 = #log
        -- Another article of the missing parts, the host out of reach: a sentence, not a crash, nothing kept.
        local other
        for _i, q in ipairs({ "a", "e", "s", "t", "m", "c", "b", "r" }) do
            for _j, e in ipairs(S.pack:prefix(q, 40, true)) do
                if not e.redirect and not S.pack:onCard(e.locator) then other = e break end
            end
            if other then break end
        end
        H.check("another article of the missing parts is found by search", other ~= nil)
        OTHER = other
        S.wifi_up = true
        S.pack_host = "http://127.0.0.1:1/"
        if other then S:openTitle(other.title) end
    end },
    { 0.8, function()
        if S.fetching then return "wait" end
        H.check("the host out of reach: a sentence, and the article is not opened", S.view == "notice" and S.notice.headline == "Could not get it",
            S.view .. ": " .. tostring(S.notice and S.notice.body))
        H.check("... nothing is kept for it", OTHER ~= nil and not S.pack:onCard(OTHER.locator))
        H.shot("wk-29d-could-not-get")
        S.pack_host = nil
    end },
    -- Back while an article is coming (Asir, Dec 27: "I can't seem to go back while one of these pages is
    -- downloading?"): the host answers 6 s late, and the Verta's Home key, the way he presses it (through
    -- ButtonShortcuts), stops the fetch.
    { 0.3, function()
        curl("/test/delay?prefix=shards/&seconds=6")
        LOG0 = #serverLog()
        S:go("search")
        S.wifi_up = true
        if OTHER then S:openTitle(OTHER.title) end
        H.check("an article not on the device: the fetch starts", S.fetching == true)
    end },
    { 1.6, function()
        local top = H.top()
        -- The box comes a moment after the fetch starts (the request runs in a subprocess): under the gates' load it
        -- was there at about 2 s and not at 1.6 (Dec 27 gate run), so wait for it while the fetch is still coming.
        if not (top ~= nil and top.name == "crossplay_meter") and S.fetching then return "wait" end
        H.check("while it comes, the download box is up, with Cancel", top ~= nil and top.name == "crossplay_meter", tostring(top and top.name))
        H.check("... and the status line says what is coming", tostring(S.status):find("Getting", 1, true) ~= nil, tostring(S.status))
        H.shot("wk-29e-coming")
        H.key("Home")
    end },
    { 0.6, function()
        H.check("Home stops it at once: the box is gone, the search is back", not S.fetching and H.top() == S and S.view == "search",
            tostring(S.fetching) .. ", " .. tostring(H.top() and H.top().name) .. ", " .. S.view)
        H.check("... with its own status line again", not tostring(S.status):find("Getting", 1, true), tostring(S.status))
        H.shot("wk-29f-stopped")
    end },
    { 6.5, function()
        H.check("the late answer opens nothing and keeps nothing", S.view == "search" and OTHER ~= nil and not S.pack:onCard(OTHER.locator), S.view)
        curl("/test/delay?prefix=shards/&seconds=0")
        if OTHER then S:openTitle(OTHER.title) end
    end },
    { 0.5, function()
        if S.fetching then return "wait" end
        H.check("opened again after a stop: it comes and opens", S.view == "article" and S.article ~= nil and OTHER ~= nil
            and S.article.title == OTHER.title, S.view .. ": " .. tostring(S.notice and S.notice.body))
        H.shot("wk-29g-after-stop")
        wifiRestore()
        S.wifi_up = nil
        os.execute("rm -rf '" .. CARD .. "/fetched'")
        for _i, name in ipairs({ "shards/001.blk", "shards/002.blk" }) do
            os.rename(CARD .. "/" .. name .. ".away", CARD .. "/" .. name)
        end
        S:close()
    end },
    -- The two lookups of the install screen (Asir, Dec 28: "Wiki got stuck at looking up English ... back wasn't
    -- responding", twice, until the reader was reset). They ran in place, so a host that took the connection and then
    -- said nothing held the whole reader for every wait of the request. Now they run behind the download meter: the
    -- screen keeps answering, the box is up, and Back (or Cancel) stops the lookup. The host answers 20 s late here.
    { 0.4, function()
        Cls.pack_host = BASE .. "/"
        S = H.open("wikipedia")
        curl("/test/delay?prefix=languages.json&seconds=20")
        LOOK_T0 = require("socket").gettime()
        S:enterInstall("en")
    end },
    { 0.7, function()
        local gap = require("socket").gettime() - LOOK_T0
        local top = H.top()
        if not (top ~= nil and top.name == "crossplay_meter") and S.inst.stage == "loading" and gap < 6 then return "wait" end
        H.check("the pack list is late: the reader kept answering (a step set 0.7 s on ran within 4 s)", gap < 4, string.format("%.1f s", gap))
        H.check("... the download box is up, with Cancel", top ~= nil and top.name == "crossplay_meter", tostring(top and top.name))
        H.check("... and the screen says it is looking up the packs", S.inst.stage == "loading" and (S.inst.message or ""):find("Looking up", 1, true) ~= nil,
            tostring(S.inst.stage) .. ": " .. tostring(S.inst.message))
        H.shot("wk-30-packs-late")
        H.key("Back")
    end },
    { 0.8, function()
        H.check("Back stops the pack list lookup: the box is gone, the install screen is back", H.top() == S and S.inst.stage == "langs",
            tostring(H.top() and H.top().name) .. ", " .. tostring(S.inst.stage))
        H.check("... it says it stopped, and English is still listed", (S.inst.message or ""):find("Stopped", 1, true) ~= nil
            and #S.inst.langs == 1 and S.inst.langs[1].code == "en", tostring(S.inst.message))
        H.shot("wk-31-packs-stopped")
        curl("/test/delay?prefix=languages.json&seconds=0")
        curl("/test/delay?prefix=manifest.json&seconds=20")
        LOOK_T0 = require("socket").gettime()
        S:installLoadLanguages()
    end },
    { 0.7, function()
        local gap = require("socket").gettime() - LOOK_T0
        local top = H.top()
        if not (top ~= nil and top.name == "crossplay_meter") and S.inst.stage == "loading" and gap < 6 then return "wait" end
        H.check("the list reloads with English only", #S.inst.langs == 1 and S.inst.reachable == true)
        H.check("the manifest is late: the reader kept answering (a step set 0.7 s on ran within 4 s)", gap < 4, string.format("%.1f s", gap))
        H.check("... the download box is up, with Cancel", top ~= nil and top.name == "crossplay_meter", tostring(top and top.name))
        H.check("... and the screen says it is looking up English", S.inst.stage == "loading" and (S.inst.message or ""):find("Looking up English", 1, true) ~= nil,
            tostring(S.inst.stage) .. ": " .. tostring(S.inst.message))
        H.shot("wk-32-manifest-late")
        H.press("Cancel")
    end },
    { 0.8, function()
        H.check("Cancel stops the manifest lookup: the box is gone, the language list is back", H.top() == S and S.inst.stage == "langs",
            tostring(H.top() and H.top().name) .. ", " .. tostring(S.inst.stage))
        H.check("... it says it stopped and that nothing was touched", (S.inst.message or ""):find("Stopped", 1, true) ~= nil
            and (S.inst.message or ""):find("Nothing on the device was touched", 1, true) ~= nil, tostring(S.inst.message))
        H.shot("wk-33-manifest-stopped")
        curl("/test/delay?prefix=manifest.json&seconds=0")
        tapRow("lang", function(r) return r.i == 1 end)
    end },
    { 0.8, function()
        if S.inst.stage ~= "detail" then return "wait" end
        H.check("the host answering again: the manifest loads and the detail screen is up", S.inst.manifest ~= nil and S.inst.manifest.pack == "en")
        H.check("the late answers of the two stopped lookups changed nothing", S.inst.stage == "detail" and S.inst.lang ~= nil and S.inst.lang.code == "en")
    end },
    { 0.5, function()
        -- Unreachable host: a sentence, not a crash.
        Cls.pack_host = "http://127.0.0.1:1/"
        S:enterInstall("en")
    end },
    { 0.5, function()
        if S.inst.stage ~= "langs" then return "wait" end
        H.check("an unreachable host says so", (S.inst.message or ""):find("Could not reach", 1, true) ~= nil, S.inst.message)
        H.check("English is still listed", #S.inst.langs == 1 and S.inst.langs[1].code == "en")
        H.shot("wk-29-unreachable")
        S.pack_host = nil
        curl("/test/quit")
        S.inst.stage = "langs"
        S:close()
    end },
    { 0.5, function()
        H.check("closing the install screen returns to the packs", S.view ~= "install", S.view)
    end },
})
