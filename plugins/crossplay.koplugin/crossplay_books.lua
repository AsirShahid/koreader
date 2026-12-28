--[[--
Books only in "recently read", and Before you go's X after a book is finished.

1. Recently read lists books. A HOOPS or RSS post (an xkcd comic, a Hacker News front page) is an EPUB that
   News downloader writes under its download folder, and KOReader treats opening it like opening a book: it
   goes to the top of KOReader's reading history, becomes "lastfile", and so becomes the big "current book"
   on Kinda's Home, the first row of its Reading history, the cover on the sleep screen and the first row of
   Bookshelf's recent shelf (Asir, Dec 12: "I don't like xkcd showing up in my recently read. It should be
   just books. No hoops articles or whatever either").

   A post is any file inside the News downloader folder (`isArticle`). Two things keep posts out of the
   history, with the history file as the one place every home screen reads from:
     * `cleanHistory` runs once at load (before any home screen is built): it drops posts already in the
       history and, when "lastfile" was a post, points it back at the newest real book.
     * `articleClosed` runs when a document closes (CloseDocument): a post just read leaves the history
       again, so while it is open it is "lastfile" as usual (HOOPS and RSS use that to return to their list)
       and afterwards it never was.
   Nothing else is touched: the post's own sidecar (what marks it opened), HOOPS and RSS's read marks and
   News downloader's files stay.

2. Kinda's "Before you go" page (the end-of-book page with stars, a review box, Mark as finished and Up
   next): its X closed the page and left the reader on the book's last page, also after Mark as finished.
   Now, when the book is marked finished, the X (and the Back key, and Home) closes the book and goes to the
   home screen, as Kinda's own "‹ Home" does. A book not marked finished still comes back to its last page,
   so an accidental turn past the end costs nothing, and "Read now" under Up next still opens that book.

3. The page buttons at the end of a book or an AMBOSS article (Asir, Dec 26: "If I finish a book/article and
   press the next page button it should mark at finished. If I press page back it should undo that. If it's
   marked as finished and I press page next then it should close the book"). Until then the end took a press, a
   tap on Mark as finished and a tap on the X, and the page buttons did nothing on the page.
     * The forward button on the last page brings up Before you go, as before, and now marks the book finished
       with that same press. A tap or a swipe past the end brings the page up unmarked, as it did.
     * On the page, forward marks the book finished when it is not, and closes the book when it is (what the X
       does on a finished book: the home screen).
     * Back undoes a mark made while the page is up, by a button or by a tap, and the book gets the status it
       had (reading, or on hold). Otherwise back closes the page and the reader is on the last page again; a
       book that was finished before stays finished.
   The buttons act when they are let go (buttonshortcuts Core.onKey, like its other windows), so both together
   are still the full refresh. News posts have no Before you go page and are as they were.

Plain functions, no widgets of its own; tested in tools/crossplay/books/.
]]

local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local Hooks = require("crossplay_hooks")

local Books = {}

--- The folders News downloader keeps its posts in, each with a trailing slash: its default
-- (<data dir>/news), the folder chosen in its settings (news_settings.lua: custom_dl_dir) and the folder the
-- running plugin says it uses (`ui.newsdownloader.download_dir`, when ui is given).
function Books.articleDirs(ui)
    local dirs, seen = {}, {}
    local function add(dir)
        if type(dir) ~= "string" or dir == "" then return end
        local variants = { dir }
        local real = ffiutil.realpath(dir)
        if real then variants[#variants + 1] = real end
        for _i, d in ipairs(variants) do
            d = d:gsub("/+$", "") .. "/"
            if not seen[d] then
                seen[d] = true
                dirs[#dirs + 1] = d
            end
        end
    end
    add(DataStorage:getFullDataDir() .. "/news")
    add(DataStorage:getDataDir() .. "/news")
    local path = DataStorage:getSettingsDir() .. "/news_settings.lua"
    if lfs.attributes(path, "mode") == "file" then
        local ok, conf = pcall(dofile, path)
        if ok and type(conf) == "table" then add(conf.custom_dl_dir) end
    end
    local nd = ui and ui.newsdownloader
    if nd and type(nd.download_dir) == "string" then add(nd.download_dir) end
    return dirs
end

local function inside(file, dirs)
    if type(file) ~= "string" then return false end
    for _i, d in ipairs(dirs) do
        if file:sub(1, #d) == d then return true end
    end
    return false
end

--- True for a HOOPS / RSS post (a file in News downloader's folder), false for a book.
function Books.isArticle(file, ui)
    return inside(file, Books.articleDirs(ui))
end

--- Takes the posts out of KOReader's reading history and points "lastfile" at a real book.
-- @treturn int how many entries were dropped
function Books.cleanHistory(ui)
    local ReadHistory = require("readhistory")
    local dirs = Books.articleDirs(ui)
    local removed, names = 0, {}
    for i = #(ReadHistory.hist or {}), 1, -1 do
        local item = ReadHistory.hist[i]
        if inside(item.file, dirs) then
            names[#names + 1] = item.file:match("([^/]+)$") or item.file
            ReadHistory:removeItem(item, i, true) -- no flush yet
            removed = removed + 1
        end
    end
    local last = G_reader_settings:readSetting("lastfile")
    if removed > 0 then
        ReadHistory:_flush() -- also sets lastfile to the newest existing entry
    elseif inside(last, dirs) then
        ReadHistory:ensureLastFile()
    end
    if removed > 0 then
        logger.info(string.format("CrossPlay BOOKS history: dropped %d news post(s) (%s%s); lastfile %s", removed,
            table.concat(names, ", ", 1, math.min(#names, 3)), #names > 3 and ", ..." or "",
            tostring(G_reader_settings:readSetting("lastfile"))))
    end
    return removed
end

--- A document was closed: a post leaves the history again. Returns true when it was a post.
function Books.articleClosed(file, ui)
    if not Books.isArticle(file, ui) then return false end
    local ReadHistory = require("readhistory")
    local removed
    for _i, f in ipairs({ ffiutil.realpath(file) or file, file }) do
        local index = ReadHistory:getIndexByFile(f)
        if index then
            ReadHistory:removeItem(ReadHistory.hist[index], index) -- flushes, and lastfile moves back
            removed = true
            break
        end
    end
    if not removed and Books.isArticle(G_reader_settings:readSetting("lastfile"), ui) then
        ReadHistory:ensureLastFile()
    end
    -- What the home screen's current-book card follows: "lastfile", and the order it is taken from. Logged because
    -- on Dec 14 the card showed the MLB book instead of the one being read, and only this order can say why.
    local top = {}
    for _i, item in ipairs(ReadHistory.hist or {}) do
        top[#top + 1] = item.file:match("([^/]+)$") or item.file
        if #top == 3 then break end
    end
    logger.info(string.format("CrossPlay BOOKS post closed, not kept in history: %s; lastfile %s; history %s",
        file:match("([^/]+)$") or file, tostring(G_reader_settings:readSetting("lastfile")),
        #top > 0 and table.concat(top, " | ") or "empty"))
    return true
end

--- Bookshelf 6.9.0 leaves the current-book panel empty after opening a PNG in the
-- file browser. Let Bookshelf pick first, then look past images for the newest
-- readable book. Never rewrite KOReader's lastfile, history or document settings.
function Books.installBookshelfFallback()
    if G_reader_settings:readSetting("start_with") ~= "bookshelf" then
        Hooks.note("bookshelf.image_fallback", "n/a", "Bookshelf is not the home screen")
        return
    end
    local repo = Hooks.target("bookshelf.image_fallback")
    if not repo then return end
    if repo.crossplay_image_fallback then Hooks.confirm("bookshelf.image_fallback") return end
    local registry = require("document/documentregistry")
    local DocSettings = require("docsettings")
    local history = require("readhistory")
    local current = repo.currentFilepath
    local function isHeroCandidate(fp)
        if type(fp) ~= "string" or not repo.isBookFile(fp) then return false end
        if lfs.attributes(fp, "mode") ~= "file" then return false end
        if fp:lower():find("quickstart", 1, true) then return false end
        if DocSettings:hasSidecarFile(fp) then
            local ds = DocSettings:open(fp)
            local summary = ds and ds:readSetting("summary")
            if type(summary) == "table" and summary.status == "complete" then
                return false
            end
        end
        return true
    end
    repo.currentFilepath = function(...)
        local file = current(...)
        if file and isHeroCandidate(file) then return file end
        for _, item in ipairs(history.hist) do
            if item.select_enabled and isHeroCandidate(item.file) then
                return item.file
            end
        end
        if file and lfs.attributes(file, "mode") == "file" then return file end
        local last = G_reader_settings:readSetting("lastfile")
        if type(last) == "string" and registry:isImageFile(last) then
            for _, item in ipairs(history.hist) do
                if item.select_enabled and repo.isBookFile(item.file) and lfs.attributes(item.file, "mode") == "file" then
                    return item.file
                end
            end
        end
        return nil
    end
    repo.crossplay_image_fallback = true
    Hooks.confirm("bookshelf.image_fallback")
end

-- Before you go ----------------------------------------------------------------------------------------

local function topPage()
    local stack = UIManager._window_stack or {}
    for i = #stack, 1, -1 do
        local w = stack[i] and stack[i].widget
        if w and w.name == "kinda_before_you_go" then return w end
    end
end

--- Gives one just-shown "Before you go" page its new X. `page` is Kinda's widget, `ui` the reader.
function Books.finishedGoesHome(page, ui)
    if not page or page.crossplay_home then return false end
    page.crossplay_home = true
    local read_next, close = page.read_next, page.close
    if type(read_next) ~= "function" or type(close) ~= "function" then return false end
    -- "Read now" closes the page too, and opens the next book itself: that one must not go home.
    page.read_next = function(self, ...)
        self.crossplay_opening_next = true
        return read_next(self, ...)
    end
    page.close = function(self, ...)
        local finished = false
        pcall(function() finished = self:summary().status == "complete" end)
        close(self, ...)
        if finished and not self.crossplay_stay and not self.crossplay_opening_next and not self.crossplay_went_home
                and ui and ui.document and type(ui.onHome) == "function" then
            self.crossplay_went_home = true
            logger.info("CrossPlay BOOKS Before you go closed on a finished book: home screen")
            -- Close both windows in this paint cycle. Deferring Home exposes the last
            -- page for a full e-ink refresh between Before you go and the shelf.
            ui:onHome()
        end
    end
    return true
end

-- The page buttons at the end of a book -----------------------------------------------------------------

--- The status of the book a Before you go page is for: "complete", "reading", "abandoned" (on hold) or nil.
local function statusOf(page)
    local ok, s = pcall(page.summary, page)
    return ok and type(s) == "table" and s.status or nil
end

--- True while a short press of a page-forward button is being dealt with (crossplay_input.lua: Input.current):
-- the press itself, or its release when ButtonShortcuts held the press back to see whether it becomes a hold and
-- then replayed it. A repeat of a button held down is not a press.
function Books.byPageButton()
    local oki, Input = pcall(require, "crossplay_input")
    local ev = oki and type(Input) == "table" and Input.current or nil
    if type(ev) ~= "table" or (ev.handler ~= "onKeyPress" and ev.handler ~= "onKeyRelease") then return false end
    local key = ev.args and ev.args[1]
    local name = type(key) == "table" and key.key or nil
    if type(name) ~= "string" then return false end
    local okd, Device = pcall(require, "device")
    local group = okd and Device.input and Device.input.group and Device.input.group.PgFwd
    for _i, n in ipairs(type(group) == "table" and group or {}) do
        if n == name then return true end
    end
    return false
end

--- Marks the page's book finished the way a tap on "Mark as finished" does. False when it already was.
local function markFinished(page, why)
    if statusOf(page) == "complete" then return false end
    page:toggle_finished()
    if statusOf(page) ~= "complete" then return false end
    logger.info("CrossPlay BOOKS end of the book: marked as finished (" .. why .. ")")
    return true
end

--- Takes back a mark made while the page is up: the book has the status it had when the page came up.
local function unmark(page)
    local before = page.crossplay_before
    page:toggle_finished() -- Kinda's own: complete -> reading
    if before and before ~= "complete" and statusOf(page) ~= before then
        local s = page:summary()
        s.status = before -- it was on hold
        local okb, BookList = pcall(require, "ui/widget/booklist")
        if okb and BookList.setBookInfoCacheProperty then pcall(BookList.setBookInfoCacheProperty, page.file, "status", before) end
        if type(page.changed) == "function" then pcall(page.changed, page) end
    end
    logger.info("CrossPlay BOOKS end of the book: no longer marked as finished (page back): " .. tostring(statusOf(page)))
    return true
end

--- Gives one just-shown "Before you go" page its page buttons (the header, 3). `by_button`: the page came up
-- because a page button turned past the last page, so that press marks the book finished.
-- ButtonShortcuts calls `page:crossplay_page_key("fwd" | "back")` when a page button is let go over the page.
function Books.endButtons(page, by_button)
    if not page or page.crossplay_page_key then return false end
    for _i, need in ipairs({ "summary", "toggle_finished", "close" }) do
        if type(page[need]) ~= "function" then return false end
    end
    page.crossplay_before = statusOf(page)
    page.crossplay_page_key = function(self, dir)
        local finished = statusOf(self) == "complete"
        if dir == "fwd" then
            if finished then
                logger.info("CrossPlay BOOKS end of the book: page forward on a finished book, closing it")
                self:close()
            else
                markFinished(self, "page forward on Before you go")
            end
        elseif finished and self.crossplay_before ~= "complete" then
            unmark(self)
        else
            logger.info("CrossPlay BOOKS end of the book: page back, on the last page again"
                .. (finished and " (the book was finished before and stays so)" or ""))
            self.crossplay_stay = true
            self:close()
        end
        return true
    end
    if by_button then markFinished(page, "the page button that turned past the last page") end
    return true
end

--- Wraps Kinda's `show` once, so every Before you go page gets `finishedGoesHome`. False when Kinda is not
-- the active home screen (its module is not loadable) or has changed beyond this hook (crossplay_hooks.lua:
-- kinda.before_you_go).
function Books.installBeforeYouGo()
    local BYG = Hooks.target("kinda.before_you_go")
    if not BYG then return false end
    if BYG.crossplay_wrapped then Hooks.confirm("kinda.before_you_go") return true end
    BYG.crossplay_wrapped = true
    local show = BYG.show
    BYG.crossplay_orig_show = show -- the tests' way back to Kinda's own, for a run without this hook
    BYG.show = function(ui, ...)
        if ui and ui.document and Books.isArticle(ui.document.file) then
            return false
        end
        local shown = show(ui, ...)
        if shown then
            local okp, err = pcall(function()
                local page = topPage()
                Books.finishedGoesHome(page, ui)
                Books.endButtons(page, Books.byPageButton())
            end)
            if not okp then logger.warn("CrossPlay BOOKS Before you go hook failed:", err) end
        end
        return shown
    end
    Hooks.confirm("kinda.before_you_go")
    return true
end

return Books
