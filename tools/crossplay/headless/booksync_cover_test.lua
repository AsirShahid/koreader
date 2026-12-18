-- A book CrossPlay replaces in place (Sync Books) keeps a full-size cover in Bookshelf: the hero card and the shelf
-- get their cover back at the size they had, not the file browser's list-row thumbnail scaled up, and no book is
-- left without a cover. Four KOReader starts, driven by tools/crossplay/booksync/run_cover_e2e.sh:
--   COVER_PHASE=a  Bookshelf + Kinda home; history B then A (A is the hero card)
--   COVER_PHASE=b  Bookshelf caches both covers for the v1 files; their sizes are saved for phase c
--   COVER_PHASE=c  v2 swapped in as booksync does (.part, rename), CrossPlay:invalidateUpdatedBooks; within 60 s both
--                  covers are back at (near) their phase-b size, and stay so
--   COVER_PHASE=d  after a restart they are still full size
-- Dec 17 on the Verta: Immune's hero card blurry (101x131 cached for a 266x346 card) and The MVP Machine without a
-- cover until Refresh metadata.
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local FM = require("apps/filemanager/filemanager")
local phase = os.getenv("COVER_PHASE") or "a"
local shots = os.getenv("KO_SHOTS")
local books = { os.getenv("BOOK_B"), os.getenv("BOOK_A") }     -- A last: the hero card
local news = { os.getenv("NEW_B"), os.getenv("NEW_A") }
local state = shots .. "/cover_sizes.txt"
local failed = 0
local function check(name, ok, extra)
    if not ok then failed = failed + 1 end
    io.stderr:write(string.format("CHECK %-70s %s %s\n", name, ok and "PASS" or "FAIL", extra or ""))
end
local function clearNotices()
    for i = #UIManager._window_stack, 1, -1 do
        local e = UIManager._window_stack[i]
        if e and getmetatable(e.widget) == InfoMessage then UIManager:close(e.widget) end
    end
end
local function row(fp)
    local ok, info = pcall(function() return require("bookinfomanager"):getBookInfo(fp, false) end)
    return ok and info or nil
end
local function desc(fp)
    local r = row(fp)
    return string.format("%s: cover %sx%s fetched=%s", fp:match("([^/]+)%.epub$"), tostring(r and r.cover_w),
        tostring(r and r.cover_h), tostring(r and r.cover_fetched))
end
local function shot(name)
    clearNotices()
    UIManager:setDirty("all", "full")
    UIManager:forceRePaint()
    require("device").screen:shot(shots .. "/" .. name .. ".png")
end
local function finish()
    io.stderr:write(failed == 0 and ("BOOKSYNC COVERS " .. phase .. " PASS\n")
        or string.format("BOOKSYNC COVERS %s FAIL %d\n", phase, failed))
    UIManager:quit()
end
local function guarded(fn)
    return function()
        local ok, err = pcall(fn)
        if not ok then check("phase " .. phase .. " ran without error", false, tostring(err)); finish() end
    end
end
-- Polls cond every second until it holds or timeout_s passes, then calls done(held).
local function waitFor(cond, timeout_s, done)
    local t0 = os.time()
    local function poll()
        local ok, v = pcall(cond)
        if ok and v then return done(true) end
        if os.time() - t0 >= timeout_s then return done(false) end
        UIManager:scheduleIn(1, guarded(poll))
    end
    poll()
end
local function before()
    local t = {}
    local f = io.open(state)
    if f then
        for name, h in f:read("*a"):gmatch("([^\t\n]+)\t(%d+)") do t[name] = tonumber(h) end
        f:close()
    end
    return t
end
local function fullSize(fp, want)
    local r = row(fp)
    return r and r.cover_fetched == "Y" and r.has_cover == "Y" and tonumber(r.cover_h)
        and want and tonumber(r.cover_h) >= 0.8 * want
end

if phase == "a" then
    UIManager:scheduleIn(2, guarded(function()
        clearNotices()
        require("crossplay_home").set("bookshelf_kinda", FM.instance.crossplay:pluginsDir())
        for _, fp in ipairs(books) do require("readhistory"):addItem(fp) end
        G_reader_settings:flush()
        check("home is Bookshelf + Kinda, both books in history", G_reader_settings:readSetting("start_with") ~= nil)
        finish()
    end))
elseif phase == "b" then
    UIManager:scheduleIn(3, guarded(function()
        -- The hero card's cover is the larger one; the shelf's is at least a slot. Both well over a list row.
        waitFor(function()
            local a, b = row(books[2]), row(books[1])
            return a and b and tonumber(a.cover_h) and tonumber(a.cover_h) > 200 and tonumber(b.cover_h)
                and tonumber(b.cover_h) > 200
        end, 60, function(held)
            check("v1: Bookshelf cached both covers at shelf/hero size", held, desc(books[2]) .. "; " .. desc(books[1]))
            local f = io.open(state, "w")
            for _, fp in ipairs(books) do f:write(fp, "\t", tostring(row(fp) and row(fp).cover_h or 0), "\n") end
            f:close()
            shot("1-v1")
            finish()
        end)
    end))
elseif phase == "c" then
    UIManager:scheduleIn(10, guarded(function()
        local was = before()
        local replaced = {}
        for i, fp in ipairs(books) do
            local src = io.open(news[i], "rb")
            local data = src:read("*a")
            src:close()
            local out = io.open(fp .. ".part", "wb")
            out:write(data)
            out:close()
            assert(os.rename(fp .. ".part", fp))
            replaced[#replaced + 1] = fp
        end
        FM.instance.crossplay:invalidateUpdatedBooks(replaced, 0)
        waitFor(function()
            return fullSize(books[1], was[books[1]]) and fullSize(books[2], was[books[2]])
        end, 60, function(held)
            check("v2: within 60 s both covers are back at full size (not a list-row thumbnail)", held,
                desc(books[2]) .. "; " .. desc(books[1]))
            check("v2: the hero book's new title is read", (row(books[2]) or {}).title == "Cover Test Hero v2",
                tostring((row(books[2]) or {}).title))
            -- And they stay: nothing later replaces them with a smaller one.
            UIManager:scheduleIn(15, guarded(function()
                check("v2: still full size 15 s later",
                    fullSize(books[1], was[books[1]]) and fullSize(books[2], was[books[2]]),
                    desc(books[2]) .. "; " .. desc(books[1]))
                shot("2-v2-after-swap")
                finish()
            end))
        end)
    end))
else
    UIManager:scheduleIn(3, guarded(function()
        local was = before()
        waitFor(function()
            return fullSize(books[1], was[books[1]]) and fullSize(books[2], was[books[2]])
        end, 40, function(held)
            check("after a restart both covers are full size", held, desc(books[2]) .. "; " .. desc(books[1]))
            shot("3-after-restart")
            finish()
        end)
    end))
end
