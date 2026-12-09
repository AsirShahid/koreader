-- UI test for Hacker News in headless KOReader (real requests to hn.algolia.com and r.jina.ai).
--   KO_DISPLAY=:116 tools/crossplay/headless/run.sh tools/crossplay/shelf/tests/hackernews_ui_test.lua <shots dir> 300
local H = dofile(os.getenv("CROSSPLAY_ROOT") .. "/tools/crossplay/shelf/harness.lua")
local Core = require("shelf/items/hackernews/core")
local Net = require("shelf/items/hackernews/net")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")

-- Keep everything inside this run's own KO_HOME: the apps store user content under the home folder.
local home = require("datastorage"):getDataDir() .. "/books"
G_reader_settings:saveSetting("home_dir", home)
local data_dir = home .. "/hackernews"
os.execute("rm -rf '" .. data_dir .. "'")
Store.clear("hackernews")

local S
local real_get = Net.get
local picked -- the story whose article we read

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

local function waitFor(cond) if not cond() then return "wait" end end

H.run({
    { 0.5, function()
        local shelf = H.shelf()
        H.check("shelf plugin loaded", shelf ~= nil)
        local ids = {}
        for _i, d in ipairs(shelf:items("apps")) do ids[#ids + 1] = d.id end
        H.check("Hacker News is listed under Apps", table.concat(ids, ","):find("hackernews", 1, true) ~= nil, table.concat(ids, ","))
        shelf:showFolder("apps")
    end },
    { 1, function()
        H.shot("hn-00-apps-shelf")
        H.closeDialogs()
        S = H.open("hackernews")
        H.check("screen opened", S and S.item_id == "hackernews")
        H.check("nothing cached yet: the list opens empty, no network needed", #S.stories == 0 and S.view == "list")
        H.check("empty state offers Load", S:findHit("load") ~= nil or (UIManager:forceRePaint() or S:findHit("load") ~= nil))
        H.shot("hn-01-start-empty")
    end },
    { 0.5, function() tapHit("load") end },
    { 0.5, function()
        if #S.stories == 0 and not S.front_failed then return "wait" end
        H.check("front page loaded from Algolia", #S.stories >= 20, #S.stories)
        local s = S.stories[1]
        H.check("story has title, points, comments and a time", s.title ~= "" and s.points >= 0 and s.commentCount >= 0 and s.created > 0)
        H.check("front page cached for offline", S.cache:has("list-front"))
        H.check("status line names the list and count", tostring(S.status):find("Front page", 1, true) and tostring(S.status):find("stories", 1, true), S.status)
        H.shot("hn-02-front-page")
    end },
    { 0.5, function()
        H.key("LPgFwd")
        H.check("page button turns the list page", S.page == 1, S.page)
        H.shot("hn-03-front-page-2")
        H.swipe(500, 700, "south")
        H.check("swipe down goes back a page", S.page == 0, S.page)
        local pages = S:pageCount()
        H.key("LPgBack")
        H.check("previous page wraps to the last page", S.page == pages - 1, S.page .. " of " .. pages)
        H.key("LPgFwd")
        H.check("and forward wraps to the first", S.page == 0, S.page)
    end },
    { 0.5, function() tapHit("comments", 1) end },
    { 0.5, function()
        if S.view ~= "reader" and S.view ~= "notice" then return "wait" end
        H.check("comments opened in the reader", S.view == "reader" and S.doc and S.doc.kind == "thread", S.view)
        H.check("thread document has the story title and a shouted author", S.doc.text:find(S.stories[1].title, 1, true) == 1 and S.doc.text:find("\n\n%u[%u%d_%-]+\n\n") ~= nil)
        H.check("thread cached", S.cache:has("thread-" .. S.stories[1].id))
        H.shot("hn-04-thread")
        local _, pages = S:readerPages()
        H.check("long thread has several pages", pages >= 2, pages)
        H.tapBody(800, 700) -- right side: next page
        local p = S:readerPages()
        H.check("tap on the right side turns the page", p == 2, p)
        H.shot("hn-05-thread-page-2")
        H.tapBody(100, 700) -- left side: back
        H.check("tap on the left side goes back", S:readerPages() == 1)
        H.key("LPgFwd")
        H.check("page button turns the reader page", S:readerPages() == 2)
        H.swipe(500, 700, "south")
        H.check("swipe down goes back in the reader", S:readerPages() == 1)
    end },
    { 0.5, function()
        H.check("not saved yet", not S:docSaved())
        H.press("Save")
    end },
    { 0.5, function()
        H.check("thread saved", S:docSaved() and #S.library.articles == 1)
        H.check("saved under HN's item page as Comments: title", S.library.articles[1].url:find("news.ycombinator.com/item?id=", 1, true) ~= nil and Core.isThreadTitle(S.library.articles[1].title), S.library.articles[1].title)
        H.shot("hn-06-thread-saved")
        H.press("List")
    end },
    { 0.5, function()
        H.check("List button returns to the front page list", S.view == "list" and S.shelf_view == Core.FRONT)
        -- Pick the first story with a normal link and read its article.
        for i, s in ipairs(S.stories) do
            if s.url ~= "" and s.mayBeReadable and i ~= 1 then picked = { i = i, story = s } break end
        end
        H.check("found a story with a readable link", picked ~= nil)
        S.page = math.floor((picked.i - 1) / S:layout(S:bodySize()).rows)
        S:refreshBody()
    end },
    { 0.5, function() tapHit("open", picked.i) end },
    { 0.5, function()
        if S.view ~= "reader" and S.view ~= "notice" then return "wait" end
        if S.view == "notice" then
            H.say("article notice:", S.notice.headline)
            -- r.jina.ai can refuse or time out; the notice must still be sane. Try the next story.
            H.shot("hn-07-article-notice")
            S:returnToList()
            for i, s in ipairs(S.stories) do
                if s.url ~= "" and s.mayBeReadable and i ~= 1 and i ~= picked.i then picked = { i = i, story = s } break end
            end
            S.page = math.floor((picked.i - 1) / S:layout(S:bodySize()).rows)
            S:refreshBody()
            UIManager:forceRePaint()
            tapHit("open", picked.i)
            return "wait"
        end
        H.check("article opened in the reader", S.doc and S.doc.kind == "article" and #S.doc.text > 600, S.doc and #S.doc.text)
        H.check("article cached", S.cache:has(S:articleKey(picked.story)))
        H.shot("hn-08-article")
        local _, pages = S:readerPages()
        H.say("article pages", pages, "url", picked.story.url)
        H.press("Save")
    end },
    { 0.5, function()
        H.check("article saved next to the thread", #S.library.articles == 2 and S:docSaved())
        H.press("Comments")
    end },
    { 0.5, function()
        if S.view == "reader" and S.doc.kind ~= "thread" then return "wait" end
        H.check("Comments button swaps to the discussion", S.doc.kind == "thread", S.doc.kind)
        H.check("this thread is not saved (its own key)", not S:docSaved())
        H.press("Article")
    end },
    { 0.5, function()
        H.check("Article button swaps back (from the cache)", S.doc.kind == "article" and S:docSaved())
        H.key("Back")
    end },
    { 0.5, function()
        H.check("Back returns to the list", S.view == "list")
        tapHit("strip_saved")
    end },
    { 0.5, function()
        UIManager:forceRePaint()
        H.check("Saved shelf shows both", S.shelf_view == Core.SAVED and #S.rows.titles == 2, #S.rows.titles)
        H.shot("hn-09-saved")
        -- The saved shelf opens with no network at all.
        Net.get = function() return nil, "no network connection" end
        tapHit("open", 1)
    end },
    { 0.5, function()
        H.check("saved article opens offline", S.view == "reader" and S.doc.from_saved and #S.doc.text > 100)
        H.check("saved docs cannot swap (they do not know their story)", not S:swapAvailable())
        H.shot("hn-10-saved-reader")
        H.press("Unsave")
    end },
    { 0.5, function()
        H.check("Unsave from a saved document returns to the saved list", S.view == "list" and S.shelf_view == Core.SAVED)
        H.check("one article left", #S.library.articles == 1 and #S.rows.titles == 1, #S.library.articles)
        H.holdBody(300, S:layout(S:bodySize()).list_y + 60)
    end },
    { 0.8, function()
        H.shot("hn-11-remove-confirm")
        H.closeDialogs()
        tapHit("strip_front")
    end },
    { 0.5, function()
        -- Offline: the front page copy and what was opened still work; what was not opened says so.
        H.check("front list is back", S.shelf_view == Core.FRONT and #S.stories > 0)
        local before = #S.stories
        tapHit("comments", 1)
    end },
    { 0.8, function()
        if S.view ~= "reader" and S.view ~= "notice" then return "wait" end
        H.check("an opened thread opens when the network is down (cache)", S.view == "reader" and S.doc.kind == "thread")
        H.closeDialogs()
        S:returnToList()
        -- a thread never opened
        local idx
        for i, s in ipairs(S.stories) do
            if not S.cache:has("thread-" .. s.id) then idx = i break end
        end
        S.page = math.floor((idx - 1) / S:layout(S:bodySize()).rows)
        S:refreshBody()
        UIManager:forceRePaint()
        tapHit("comments", idx)
    end },
    { 0.8, function()
        if S.view ~= "notice" then return "wait" end
        H.check("an unopened thread offline shows the reachable-saved notice", S.notice.headline == Core.UNREACHABLE_HEADLINE and S.notice.message:find("Saved articles still work", 1, true) ~= nil)
        H.shot("hn-12-offline-notice")
        H.press("Back to the list")
    end },
    { 0.5, function()
        H.check("the notice's button returns to the list", S.view == "list")
        H.press("Refresh")
    end },
    { 0.8, function()
        H.dismissInfo()
        H.check("failed refresh keeps the cached list", #S.stories > 0 and S.view == "list")
        H.closeDialogs()
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("hackernews")
        H.check("state saved on close", saved and saved.list == "front" and saved.view == Core.FRONT and saved.page ~= nil)
        -- Reopen with no network: the last list comes from the cache.
        S = H.open("hackernews")
        H.check("reopened with no network: last front page from the cache", #S.stories >= 20 and S.stories_cached == true, #S.stories)
        H.check("status says it is a copy", tostring(S.status):find("copy from", 1, true) ~= nil, S.status)
        H.check("saved shelf survived", #S.library.articles == 1)
        H.shot("hn-13-reopened-offline")
        S.cache:clear()
        S.stories = {}
        S.stories_cached = nil
        Core.invalidateRows(S.rows)
        UIManager:forceRePaint()
        tapHit("load")
    end },
    { 0.8, function()
        if not S.front_failed then return "wait" end
        H.check("no cache and no network: the 'No luck' state offers Try again", S.front_failed and #S.stories == 0)
        H.shot("hn-14-no-luck")
        Net.get = real_get
        UIManager:forceRePaint()
        tapHit("load")
    end },
    { 0.5, function()
        if #S.stories == 0 then return "wait" end
        H.check("Try again works when the network is back", #S.stories >= 20 and not S.front_failed)
        S:chooseList()
    end },
    { 0.8, function()
        H.shot("hn-15-list-chooser")
        H.press("Ask HN")
    end },
    { 0.5, function()
        if S.list_id ~= "ask" or #S.stories == 0 then return "wait" end
        H.check("Ask HN list loaded", S.list_id == "ask" and #S.stories >= 10, #S.stories)
        H.shot("hn-16-ask")
        local idx
        for i, s in ipairs(S.stories) do if s.url == "" then idx = i break end end
        H.check("an Ask HN story has no link of its own", idx ~= nil)
        S.page = math.floor((idx - 1) / S:layout(S:bodySize()).rows)
        S:refreshBody()
        UIManager:forceRePaint()
        tapHit("open", idx)
    end },
    { 0.5, function()
        if S.view ~= "reader" then return "wait" end
        H.check("tapping an Ask HN story opens its discussion with its own text", S.doc.kind == "thread" and #S.doc.text > #S.doc.story.title + 20)
        H.check("no Article button for a text post", not S:swapAvailable())
        H.shot("hn-17-ask-thread")
        S:showMenu()
    end },
    { 0.8, function()
        H.shot("hn-18-menu")
        H.closeDialogs()
        local before = S.text_px
        S:setTextSize(before + 8)
        UIManager:forceRePaint()
        H.shot("hn-19-bigger-text")
        H.check("text size grows", S.text_px == before + 8)
        S:showRules()
    end },
    { 0.8, function()
        H.shot("hn-20-rules")
        H.closeDialogs()
        S:close()
    end },
    { 0.5, function()
        local saved = Store.load("hackernews")
        H.check("list kind and text size are saved", saved.list == "ask" and saved.text_px > 44, saved.list)
        S = H.open("hackernews")
        H.check("reopened on the Ask HN list", S.list_id == "ask" and S.text_px == saved.text_px and #S.stories > 0)
        H.shot("hn-21-reopened")
        S:close()
    end },
})
