-- UI test for Instapaper in headless KOReader, against a local fake bridge (no account, no network).
--   KO_DISPLAY=:117 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/instapaper_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/instapaper/core")
local Store = require("shelf/lib/store")
local ROOT = os.getenv("CROSSPLAY_ROOT")
local PORT = 18117
local BASE = "http://127.0.0.1:" .. PORT

Store.clear("instapaper")
os.execute(string.format("python3 %s/tools/crossplay/shelf/gen/instapaper/fake_bridge.py %d > /dev/null 2>&1 &", ROOT, PORT))
os.execute("sleep 1")

local json = require("rapidjson")
local function curl(path)
    local p = io.popen("curl -s -m 5 " .. BASE .. path)
    local out = p:read("*a")
    p:close()
    return out
end
local function serverState()
    local ok, v = pcall(json.decode, curl("/test/state"))
    return ok and v or nil
end

local Cls = require("shelf/items/instapaper/screen")
Cls.bridge_base = BASE

local S
local function rowCenter(i)
    local w, h = S:bodySize()
    local row_h = S:queueGeometry(w, h)
    return w / 2, (i - 1) * row_h + row_h / 2
end
local function articleAt(i) return Core.visible(S.lib.articles)[i] end

H.run({
    { 1.0, function()
        local up = serverState()
        H.check("fake bridge is up", up ~= nil and up.paired == false)
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local found = false
        for _i, a in ipairs(shelf:items("apps")) do if a.id == "instapaper" then found = true end end
        H.check("Instapaper is listed under Apps", found)
        shelf:showFolder("apps")
    end },
    { 1, function()
        H.shot("ip-00-apps-shelf")
        H.closeDialogs()
        S = H.open("instapaper")
        H.check("screen opened", S and S.item_id == "instapaper")
        H.check("starts on an empty, unpaired queue", S.phase == "queue" and not S:paired() and #S.lib.articles == 0)
        H.shot("ip-01-start-unpaired")
    end },
    { 0.5, function() H.press("Sync") end },
    { 0.5, function()
        if S.phase ~= "pairing" then return "wait" end
        H.check("pairing screen shows the code", S.pair and S.pair.code == "K7QP2XWM")
        H.shot("ip-02-pairing")
        -- Somebody signs in at read.ma-r-s.com and types the code.
        curl("/test/claim?username=reader@example.com")
    end },
    { 0.5, function()
        if S.phase ~= "confirm" then return "wait" end
        H.check("confirm screen names the account", S.pair.pending_user == "reader@example.com")
        H.check("nothing is stored before the confirm tap", S.lib:loadBridgeState() == nil)
        H.shot("ip-03-is-this-you")
        H.press("Yes, pair it")
        H.check("token stored once confirmed", S.lib:loadBridgeState() ~= nil and S.lib:loadBridgeState().user == "reader@example.com")
    end },
    { 0.5, function()
        if S.phase ~= "notice" then return "wait" end
        H.check("first sync downloaded all five articles", S.downloaded == 5, S.downloaded)
        H.check("verdict says mostly (one could not be prepared)", S.notice.headline == "Synced, mostly", S.notice.headline)
        H.check("verdict text", S.notice.message == "5 new or updated. 1 Instapaper could not prepare.", S.notice.message)
        H.shot("ip-04-synced")
        H.press("Back to the list")
    end },
    { 0.5, function()
        H.check("back on the queue with five rows", S.phase == "queue" and #Core.visible(S.lib.articles) == 5)
        H.check("newest article first", articleAt(1).id == 9001)
        H.check("articles are on the card", S.lib:hasArticle(9001) and S.lib:hasArticle(9005))
        H.shot("ip-05-queue")
        local x, y = rowCenter(1)
        H.tapBody(x, y)
    end },
    { 0.5, function()
        H.check("tap opened the first article", S.phase == "reading" and S.open_article.id == 9001)
        H.check("article is wrapped into several pages", S.line_count > S.visible_lines * 2, S.line_count .. " lines, " .. S.visible_lines .. " per page")
        H.shot("ip-06-reading-top")
        H.key("LPgFwd")
    end },
    { 0.5, function()
        local page = Core.pagesFor(S.top_line, S.visible_lines, S.line_count)
        H.check("page button turned a page", page == 2, page)
        local w, h = S:bodySize()
        H.tapBody(w * 0.8, h / 2)
    end },
    { 0.5, function()
        local page = Core.pagesFor(S.top_line, S.visible_lines, S.line_count)
        H.check("tap on the right turned a page", page == 3, page)
        H.press("<")
    end },
    { 0.5, function()
        local page = Core.pagesFor(S.top_line, S.visible_lines, S.line_count)
        H.check("< button went back a page", page == 2, page)
        H.shot("ip-07-reading-mid")
        S:close()   -- Back leaves the article where you are
    end },
    { 0.5, function()
        H.check("Back returned to the queue", S.phase == "queue")
        local a = S.lib:find(9001)
        H.check("position banked and marked unsent", a.progress > 0.05 and a.progress < 0.95 and a.progress_dirty, a.progress)
        H.shot("ip-08-queue-with-progress")
        local x, y = rowCenter(1)
        H.tapBody(x, y)
    end },
    { 0.5, function()
        local page = Core.pagesFor(S.top_line, S.visible_lines, S.line_count)
        H.check("reopening resumes near the same place", page == 2, page)
        H.press("Archive")
    end },
    { 0.5, function()
        H.check("Archive returned to the queue and hid the row", S.phase == "queue" and #Core.visible(S.lib.articles) == 4)
        H.check("archive is pending on the card", S.lib:find(9001).archive_pending)
        H.check("Put back is offered", S.undo_id == 9001)
        H.shot("ip-09-archived-put-back")
        H.press("Put back")
    end },
    { 0.5, function()
        H.check("Put back restored the row", #Core.visible(S.lib.articles) == 5 and not S.lib:find(9001).archive_pending)
        local x, y = rowCenter(1)
        H.tapBody(x, y)
    end },
    { 0.5, function() H.press("Archive") end },
    { 0.5, function()
        H.check("archived again", #Core.visible(S.lib.articles) == 4 and S.lib:find(9001).archive_pending)
        local x, y = rowCenter(2)   -- the medium essay (9003)
        H.tapBody(x, y)
    end },
    { 0.5, function()
        H.check("opened the essay", S.phase == "reading" and S.open_article.id == 9003, S.open_article and S.open_article.id)
        for _i = 1, 10 do H.key("LPgFwd") end
        local page, count = Core.pagesFor(S.top_line, S.visible_lines, S.line_count)
        H.check("paged to the last page", page == count and count >= 2, page .. "/" .. count)
        H.shot("ip-10-reading-end")
        S:close()
    end },
    { 0.5, function()
        local a = S.lib:find(9003)
        H.check("finished article is at 100 percent", a.progress == 1 and a.progress_dirty, a.progress)
        H.check("row says DONE", Core.rowValue(a) == "DONE")
        H.shot("ip-11-queue-done")
        H.press("Sync")
    end },
    { 0.5, function()
        if S.phase ~= "notice" then return "wait" end
        local up = serverState()
        H.check("archive reached the bridge", #up.archived == 1 and up.archived[1] == 9001, json.encode(up.archived))
        H.check("reading position reached the bridge", up.progress["9003"] ~= nil and up.progress["9003"].progress == 1)
        H.check("the position carried a timestamp", up.progress["9003"] and up.progress["9003"].at > 1700000000)
        H.check("verdict reports what went up", S.notice.message:find("Sent up: 1 archived, 2 reading positions%.") ~= nil, S.notice.message)
        H.check("archived article left the card", not S.lib:find(9001) and not S.lib:hasArticle(9001))
        H.check("no article was downloaded twice", #up.downloads == 5, #up.downloads)
        H.shot("ip-12-second-sync")
        H.press("Back to the list")
    end },
    { 0.5, function()
        H.check("four articles remain", #S.lib.articles == 4)
        local idx
        for i, a in ipairs(Core.visible(S.lib.articles)) do if a.id == 9004 then idx = i end end
        local x, y = rowCenter(idx)
        H.tapBody(x, y)
    end },
    { 0.5, function()
        H.check("unreadable article gets its notice", S.phase == "notice" and S.notice.headline == "Not showable here")
        H.shot("ip-13-not-showable")
        H.press("Open anyway")
    end },
    { 0.5, function()
        H.check("Open anyway opens it", S.phase == "reading" and S.open_article.id == 9004)
        S:close()
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("ip-14-menu")
        H.closeDialogs()
        S:showRules()
    end },
    { 0.8, function()
        H.shot("ip-15-rules")
        H.closeDialogs()
        S:close()   -- leaves the app: state is saved on the card
    end },
    { 0.5, function()
        S = H.open("instapaper")
        H.check("reopened: still paired", S:paired() and S.state.user == "reader@example.com")
        H.check("reopened: queue restored", #S.lib.articles == 4 and S.lib:find(9003).progress == 1)
        H.shot("ip-16-reopened")
        -- A revoked pairing: the bridge answers 401 and the reader unpairs itself.
        S._good_token = S.state.token
        S.state.token = "revoked"
        H.press("Sync")
    end },
    { 0.5, function()
        if S.phase ~= "notice" then return "wait" end
        H.check("a dead token gives the unpaired sentence", S.notice.message:find("unpaired") ~= nil, S.notice.message)
        H.check("and clears the pairing", not S:paired() and S.lib:loadBridgeState() == nil)
        H.shot("ip-17-unpaired")
        H.press("Back to the list")
    end },
    { 0.5, function()
        S.state = { token = S._good_token, user = "reader@example.com", last_sync = os.time() }
        S.lib:saveBridgeState(S.state)
        S:setPhase("queue")
    end },
    { 0.8, function()
        H.press("Account")
    end },
    { 0.5, function()
        H.check("Account opens the disconnect confirm", S.phase == "disconnect")
        H.shot("ip-18-disconnect")
        local w, h = S:bodySize()
        local keep = S:disconnectGeometry(w, h)
        H.tapBody(keep.x + keep.w / 2, keep.y + keep.h / 2)
    end },
    { 0.5, function()
        H.check("Keep it keeps the account and articles", S.phase == "queue" and S:paired() and #S.lib.articles == 4)
        S:setPhase("disconnect")
    end },
    { 0.5, function()
        local w, h = S:bodySize()
        local _keep, disc = S:disconnectGeometry(w, h)
        H.tapBody(disc.x + disc.w / 2, disc.y + disc.h / 2)
    end },
    { 0.5, function()
        H.check("Disconnect wipes the account", S.phase == "queue" and not S:paired() and #S.lib.articles == 0)
        local lfs = require("libs/libkoreader-lfs")
        H.check("the folder is gone from the card", lfs.attributes(S.lib.dir, "mode") == nil)
        local up = serverState()
        local revoked = false
        for _i, a in ipairs(up.abandons) do if type(a) == "table" and a.deviceToken then revoked = true end end
        H.check("the bridge was told to forget this reader", revoked)
        H.shot("ip-19-disconnected")
        H.press("Sync")
    end },
    { 0.5, function()
        if S.phase ~= "pairing" then return "wait" end
        H.press("Cancel")
    end },
    { 0.5, function()
        H.check("Cancel returned to the queue", S.phase == "queue" and not S:paired())
        local up = serverState()
        local killed = false
        for _i, a in ipairs(up.abandons) do if type(a) == "table" and a.pollToken == "poll-fixture" then killed = true end end
        H.check("the pending code was abandoned", killed)
        curl("/test/quit")
        S:close()
    end },
})
