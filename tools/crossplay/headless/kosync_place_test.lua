-- A pulled reading position goes back only when it is really further back (item 75).
-- Asir, Dec 14: "I opened up a book and the page it opened to was behind the page I actually stopped at last
-- night", "going back by a page or maybe 2". BookBridge (the audiobook mirror behind the sync server) answers a
-- pull with the place it last got, re-stamped with the time of the request and as a chapter-level locator
-- ("#_doc_fragment_10_ ch6"). Progress sync calls a place newer when its TIME is later than the last page turn,
-- and CrossPlay sets newer places to be taken silently, so the page went back.
-- Drives KOReader's own Progress sync pull (KOSync:getProgress) in a real book, with the network answer stubbed
-- at the client. Run by tools/crossplay/kosyncplace/run_e2e.sh (KO_TEST_BOOK = a fixture EPUB whose chapter
-- headings are shaped like the Verta's book: <h2 id="chN"><a id="page_N"/><a href=...>Chapter N</a></h2>).
-- KOSYNC_ANCHOR_FRAG / KOSYNC_ANCHOR_ID pick the chapter (defaults 10 and ch6, as on the device).
require("crossplay_quietsync").force = true -- the check is installed where quiet sync is (the Verta)
local UIManager = require("ui/uimanager")
local ReaderUI = require("apps/reader/readerui")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local lfs = require("libs/libkoreader-lfs")

local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-74s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local function finish()
    io.stderr:write(failed == 0 and "KOSYNC PLACE PASS\n" or ("KOSYNC PLACE FAIL " .. failed .. "\n"))
    UIManager:quit()
end

local home = os.getenv("KO_HOME") or "."
local book
for f in lfs.dir(home .. "/books") do if f:match("%.epub$") then book = home .. "/books/" .. f end end
local FRAG = tonumber(os.getenv("KOSYNC_ANCHOR_FRAG") or "10")
local ANCHOR = string.format("#_doc_fragment_%d_ %s", FRAG, os.getenv("KOSYNC_ANCHOR_ID") or "ch6")
local HEADING = string.format("/body/DocFragment[%d]/body/h2/a[2]/text().0", FRAG + 1)

local lines = {}
local logger = require("logger")
local orig_info = logger.info
logger.info = function(...)
    local o = {}
    for i = 1, select("#", ...) do o[i] = tostring(select(i, ...)) end
    lines[#lines + 1] = table.concat(o, " ")
    return orig_info(...)
end
local function logged(pat)
    for i = #lines, 1, -1 do if lines[i]:find(pat, 1, true) then return lines[i] end end
    return nil
end

local function topBox()
    local st = UIManager._window_stack
    for i = #st, 1, -1 do
        local w = st[i].widget
        if getmetatable(w) == ConfirmBox then return w end
    end
end
local function clearBoxes()
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        local mt = e and getmetatable(e.widget)
        if mt == ConfirmBox or mt == InfoMessage then UIManager:close(e.widget) end
    end
end

-- The answer the sync server gives, at the client (below CrossPlay's check, as the network would be).
local answer
local function stubTransport()
    local Quiet = require("crossplay_quietsync")
    local fake = function(_client, _u, _k, _doc, callback) callback(true, answer) end
    if Quiet.transport then Quiet.transport = fake else require("KOSyncClient").get_progress = fake end
end

local ui, doc, kosync, pages, heading_page
local function here() return doc:getCurrentPage() end
local function pct() return kosync:getLastPercent() end
local function goPage(p) ui:handleEvent(require("ui/event"):new("GotoPage", p)) end
local function pull(interactive)
    kosync.pull_timestamp = -1e12 -- past the 25 s debounce between automatic pulls
    lines = {}
    kosync:getProgress(false, interactive)
end
local function remote(percentage, extra)
    answer = {
        document = kosync:getDocumentDigest(), percentage = percentage, progress = ANCHOR,
        device = "Another KOSync server", device_id = "kosync",
        timestamp = os.time() + 60, -- newer than any page turn here: what made the old rule go back
    }
    for k, v in pairs(extra or {}) do answer[k] = v end
end

local steps = {}
local function step(delay, fn) steps[#steps + 1] = { delay, fn } end
local function run(i)
    local s = steps[i]
    if not s then logger.info = orig_info return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without an error", false, tostring(err)) end
        run(i + 1)
    end)
end

step(0, function() ReaderUI:showReader(book) end)
step(5, function()
    ui = ReaderUI.instance
    doc = ui and ui.document
    kosync = ui and ui.kosync
    check("book open with Progress sync", doc ~= nil and kosync ~= nil, tostring(book))
    if not kosync then return end
    -- As CrossPlay's setup leaves it on the Verta: newer silently, older asks.
    kosync.settings.username, kosync.settings.userkey = "test", "key"
    kosync.settings.sync_forward, kosync.settings.sync_backward = 2, 1
    stubTransport()
    pages = doc:getPageCount()
    heading_page = doc:getPageFromXPointer(HEADING)
    local anchor_page = doc:getPageFromXPointer(ANCHOR)
    check("the chapter heading and the server's anchor are found",
        heading_page and heading_page > 2 and anchor_page and anchor_page > 1,
        string.format("heading page %s, anchor %s on page %s, %d pages", tostring(heading_page), ANCHOR, tostring(anchor_page), pages))
end)

-- 1. The reader left the chapter's first page; the server answers the same place a moment later (BookBridge's
-- re-stamped echo), at a percentage a hair off (the two sides round it differently).
step(0.5, function()
    goPage(heading_page)
end)
step(0.5, function()
    local p0 = pct()
    remote(p0 - 0.0001)
    pull(false)
end)
step(0.8, function()
    check("1. echo of this very page, newer time: the page stays", here() == heading_page,
        string.format("page %d, was %d", here(), heading_page))
    check("... no question asked", topBox() == nil)
    check("... logged as already here", logged("CrossPlay SYNC pull") ~= nil and logged("within a page") ~= nil,
        tostring(logged("CrossPlay SYNC pull")))
    clearBoxes()
end)

-- 2. The reader read on two pages (not yet sent); the server answers the chapter's start, newer time.
step(0.3, function() goPage(heading_page + 2) end)
step(0.5, function()
    remote(nil)
    goPage(heading_page)
    answer.percentage = pct()
    goPage(heading_page + 2)
end)
step(0.5, function() pull(false) end)
step(0.8, function()
    check("2. read on two pages, server has the chapter start with a newer time: the page stays",
        here() == heading_page + 2, string.format("page %d, expected %d", here(), heading_page + 2))
    local box = topBox()
    check("... and Progress sync asks before going back (CrossPlay's older-place setting)", box ~= nil,
        box and tostring(box.text):gsub("\n", " ") or "no question")
    check("... logged as behind", logged("is behind your") ~= nil, tostring(logged("CrossPlay SYNC pull")))
    clearBoxes()
end)

-- 3. Further on (an X4 or audiobook handoff): still taken silently.
step(0.3, function()
    goPage(math.max(1, heading_page - 12))
end)
step(0.5, function()
    local back = here()
    goPage(heading_page)
    local p = pct()
    goPage(back)
    remote(p)
    pull(false)
end)
step(0.8, function()
    check("3. a place further on is still taken without a question",
        here() >= heading_page - 1 and here() <= heading_page + 1 and topBox() == nil,
        string.format("page %d, heading %d", here(), heading_page))
    check("... logged as further on, not as behind", logged("is further on than your") ~= nil and logged("is behind your") == nil,
        tostring(logged("CrossPlay SYNC pull")))
    clearBoxes()
end)

-- 4. Pull progress now (by hand) still goes back when told to.
step(0.3, function() goPage(heading_page + 6) end)
step(0.5, function()
    goPage(heading_page)
    local p = pct()
    goPage(heading_page + 6)
    remote(p)
    pull(true)
end)
step(0.8, function()
    check("4. a pull by hand still goes back", here() <= heading_page + 1,
        string.format("page %d, heading %d", here(), heading_page))
    clearBoxes()
end)

-- 5. A server that sends no time (an old one): decided by place, as Progress sync always did.
step(0.3, function() goPage(heading_page + 3) end)
step(0.5, function()
    goPage(heading_page)
    local p = pct()
    goPage(heading_page + 3)
    remote(p, { timestamp = false })
    answer.timestamp = nil
    pull(false)
end)
step(0.8, function()
    check("5. no time from the server, place behind: the page stays and it asks",
        here() == heading_page + 3 and topBox() ~= nil, string.format("page %d", here()))
    clearBoxes()
    ui:onClose()
end)

run(1)
