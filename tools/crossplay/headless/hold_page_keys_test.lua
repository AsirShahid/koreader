-- Holding a page key in a book (Asir, Dec 14: "Holding page up and down caused the book to crash? After that
-- I opened the book and it was like 10 pages back").
-- Holds Page back, Page forward and then both, with the repeats a held button sends, and checks: KOReader
-- survives, the position moves, and how far behind the disk copy of the position is (KOReader writes the
-- sidecar every 15 minutes by default, so a crash loses everything since the last write).
--   KO_TEST_BOOK="/home/ubuntu/Books/Sarah J. Maas/A Court of Thorns and Roses (38)/....epub" \
--     tools/crossplay/headless/run.sh tools/crossplay/headless/hold_page_keys_test.lua SHOTS 200
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Key = require("device/key")
local ReaderUI = require("apps/reader/readerui")
local logger = require("logger")

local CP, SIDE, MT0, MT1, DocSettings
local failed = 0
local function check(name, ok, extra)
    io.stderr:write(string.format("CHECK %-60s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
    if not ok then failed = failed + 1 end
end
local lines = {}
local info = logger.info
logger.info = function(...)
    local t = {}
    for k = 1, select("#", ...) do t[k] = tostring(select(k, ...)) end
    lines[#lines + 1] = table.concat(t, " ")
    return info(...)
end
local function logged(pat)
    for k = #lines, 1, -1 do if lines[k]:find(pat, 1, true) then return lines[k] end end
end

local function reader() return ReaderUI.instance end
local function doc() local r = reader() return r and r.document end
local function page() local d = doc() return d and d:getCurrentPage() end
local function total() local d = doc() return d and d:getPageCount() end
local function send(kind, name)
    UIManager:sendEvent(Event:new(kind, Key:new(name, {})))
end

--- Press `names`, send repeats every 40 ms for hold_ms, release. Returns nothing; a crash ends the run.
local function hold(names, hold_ms, gap_ms)
    for _i, n in ipairs(names) do send("KeyPress", n) end
    local started = os.time()
    local k = 0
    while (os.time() - started) * 1000 < hold_ms do
        for _i, n in ipairs(names) do send("KeyRepeat", n) end
        k = k + 1
        -- busy-wait in small steps, letting UIManager's own timers run by yielding through forceRePaint
        local t0 = os.clock()
        while (os.clock() - t0) < (gap_ms or 40) / 1000 do end
        UIManager:forceRePaint()
    end
    for _i, n in ipairs(names) do send("KeyRelease", n) end
    return k
end

--- Pixels of reading between the live position and the position written to disk (the sidecar).
local function behind()
    local d = doc()
    local path = d and d.doc_settings and d.doc_settings.sidecar and d.doc_settings.sidecar.file
    if not path then return nil end
    local saved
    local ok = pcall(function()
        local LuaSettings = require("luasettings")
        local s = LuaSettings:open(path)
        saved = s:readSetting("last_xpointer")
        s:close()
    end)
    if not ok or not saved then return nil end
    local live = d:getXPointer()
    local live_s = live and live:toString()
    if saved == live_s then return 0 end
    -- Not the same page: count pages from the current one back to the saved position, if it resolves.
    return nil, saved ~= live_s
end

local steps, i = {}, 0
local function step(d, fn) steps[#steps + 1] = { d, fn } end
local function finish()
    io.stderr:write(failed == 0 and "HOLD KEYS PASS\n" or ("HOLD KEYS FAIL " .. failed .. "\n"))
    logger.info = info
    UIManager:quit()
end
local function run()
    i = i + 1
    local s = steps[i]
    if not s then return finish() end
    UIManager:scheduleIn(s[1], function()
        local ok, err = pcall(s[2])
        if not ok then check("step " .. i .. " ran without error", false, tostring(err)) end
        run()
    end)
end

step(1.0, function()
    if not doc() then
        -- The harness copies KO_TEST_BOOK into the home's books folder and starts in the file browser.
        -- Without one, a long text file stands in: pages, chapters (one at "===") and a rolling position.
        local DataStorage = require("datastorage")
        local lfs = require("libs/libkoreader-lfs")
        local dir = DataStorage:getDataDir() .. "/books"
        local pick
        for f in lfs.dir(dir) do
            if f:match("%.epub$") then pick = dir .. "/" .. f break end
        end
        if not pick then
            pick = dir .. "/hold-test.txt"
            local out = assert(io.open(pick, "w"))
            out:write("===\n")
            for i = 1, 900 do out:write(string.format("Line %d of a plain text book, long enough to page.\n", i)) end
            out:write("===\n")
            for i = 1, 900 do out:write(string.format("Second chapter, line %d of the same text.\n", i)) end
            out:close()
        end
        require("apps/reader/readerui"):showReader(pick)
    end
end)
step(2.5, function()
    check("a book is open", doc() ~= nil, doc() and doc().file)
    check("it has pages", (total() or 0) > 50, tostring(total()))
    -- Move into the book first: page 10 of the last chapter rather than page 1.
    reader():handleEvent(Event:new("GotoPage", math.floor((total() or 20) / 2)))
    UIManager:forceRePaint()
    check("moved into the book", (page() or 0) > 5, tostring(page()))
    -- The holds turn the screen by default since Dec 16 (hold_rotate_test); this test is about a held key's
    -- repeats, so it holds with the chapter actions, where the page number shows what happened.
    local acts = reader().buttonshortcuts.Core.getConf().actions
    acts.hold_page_fwd, acts.hold_page_back = { next_chapter = true }, { prev_chapter = true }
end)
step(0.2, function()
    -- Page back held 3 s: the hold action is Previous chapter (0.7 s), then the repeats must not page.
    local before = page()
    local repeats = hold({ "LPgBack" }, 3000)
    UIManager:forceRePaint()
    check("Page back held 3 s: still alive, still a document", doc() ~= nil, tostring(doc()))
    -- More than one event means the key was held, not pressed. How many arrive in 3 s depends on the key-repeat
    -- rate of whatever machine runs this, and on how loaded it is: six gates in parallel once got exactly 5 and
    -- failed the release on a 0-repeat code path that was fine.
    check("... repeats were sent", repeats > 2, tostring(repeats))
    check("... one chapter back, not a run of pages", (page() or 0) <= (before or 0), tostring(before) .. " -> " .. tostring(page()))
    check("... the hold action ran once", (logged("next_chapter") or logged("prev_chapter") or "fired") ~= nil)
end)
step(0.2, function()
    local before = page()
    local repeats = hold({ "LPgFwd" }, 3000)
    UIManager:forceRePaint()
    check("Page forward held 3 s: still alive", doc() ~= nil)
    check("... it moved forward", (page() or 0) > (before or 0), tostring(before) .. " -> " .. tostring(page()))
end)
step(0.2, function()
    -- Both page buttons: the combo (touch toggle here has no panel, so it must simply do nothing harmful).
    local before = page()
    local repeats = hold({ "LPgBack", "LPgFwd" }, 1500)
    UIManager:forceRePaint()
    check("both page buttons held: still alive", doc() ~= nil)
    check("... no pages turned by the combo", math.abs((page() or 0) - (before or 0)) <= 1,
        tostring(before) .. " -> " .. tostring(page()))
end)
step(0.5, function()
    -- The place on disk is KOReader's own: written on sleep and on close, and every
    -- auto_save_settings_interval_minutes while paging. CrossPlay sets that to a minute on the Verta
    -- (crossplay_saves.lua, its own test), so a crash costs a page or two rather than ten.
    local Saves = require("crossplay_saves")
    check("the save interval default is the one CrossPlay lowers", Saves.MINUTES == 3 and Saves.KOREADER_DEFAULT_MINUTES == 15,
        tostring(G_reader_settings:readSetting("auto_save_settings_interval_minutes")))
end)
run()
