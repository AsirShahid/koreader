--[[--
Instapaper screen. Port of CrossPlay's InstapaperActivity (queue, reader, notices, pairing, confirm,
disconnect) on top of the read-later bridge. See bridge.lua for the route and what it needs.

Screens: the queue (unread list, newest first, reading progress on each row), the reader (paged text,
progress is the top of the page over the article's length), a notice (verdict, error), pairing (code and
QR), "Is this you?" and "Disconnect?".

Back/close steps up one screen, like the CrossPlay Back button: reader, notice, pairing and
disconnect all return to the queue; Back on the queue leaves the app.
]]

local Bridge = require("shelf/items/instapaper/bridge")
local Core = require("shelf/items/instapaper/core")
local Draw = require("shelf/lib/draw")
local GameScreen = require("shelf/lib/screen")
local Library = require("shelf/items/instapaper/library")
local Store = require("shelf/lib/store")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local POLL_SECS = 1.5          -- between polls of a running sync or a pending pairing
local MISS_WINDOW_SECS = 45    -- no contact with the bridge for this long ends a sync
local CLOCK_FLOOR = 1700000000 -- a clock earlier than this was never set: do not stamp progress

local Instapaper = GameScreen:extend{
    item_id = "instapaper",
    title = _("Instapaper"),
    -- Test hooks: point the app at a local bridge and a scratch folder.
    bridge_base = nil,
    library_dir = nil,
    rules = _([[Your Instapaper unread list, on the device. Articles arrive as text, the reader remembers where you got to, and Archive puts one away everywhere. It works offline once articles are on the device.

Setting up, once: tap Sync. The reader shows a code and a square code. On a phone or computer, open read.ma-r-s.com/pair, sign in with your Instapaper account, then type the code (or scan the square). The reader asks "Is this you?" and shows the account name. Tap Yes only if the name is yours. The code lasts five minutes.

Reading: tap a row to open it. Tap the right side of the page, press the page buttons, or tap > to go forward; tap the left side or < to go back. Back leaves the article where you are, and the next Sync sends that position up so your phone picks up where you stopped.

Archive puts the article away. It leaves your unread list everywhere, like archiving in any Instapaper app. Put back appears next to Sync until the next sync carries the archive up.

Sync works both ways: it sends up how far you read and what you archived, and brings down new articles, changed titles, and anything archived or deleted elsewhere. The first sync on a large list prepares 25 articles; sync again for the rest. The reader keeps the newest 120 articles.

Account (menu): Disconnect signs this reader out and deletes the saved articles from the device. They stay in your Instapaper account.

This app cannot delete bookmarks, star them, or save new links.]]),
}

-- State ----------------------------------------------------------------------

function Instapaper:setup()
    self.lib = Library.new(self.library_dir)
    self.lib:load()
    self.state = self.lib:loadBridgeState()   -- { token, user, last_sync } or nil
    self.net = Bridge.new{ base = self.bridge_base }
    self.settings = Store.load(self.item_id) or {}
    self.text_px = self.settings.text_px or 40
    self.phase = "queue"
    self.top_index = 0
    self.undo_id = nil
    self.notice = nil
    self:updateTitle()
end

function Instapaper:save()
    if self.phase == "reading" then self:bankProgress() end
    Store.save(self.item_id, { text_px = self.text_px })
end

function Instapaper:now()
    local t = os.time()
    return t >= CLOCK_FLOOR and t or 0
end

function Instapaper:paired() return self.state ~= nil and self.state.token ~= nil end

function Instapaper:updateTitle()
    if self.phase == "reading" and self.open_article then
        self.title = Core.rowTitle(self.open_article)
    else
        self.title = _("Instapaper")
    end
    if self.phase == "queue" then
        local n = #Core.visible(self.lib.articles)
        local text
        if n == 0 then text = self:paired() and _("Nothing to read") or _("Not paired")
        else text = string.format(n == 1 and _("%d unread") or _("%d unread"), n) end
        if self.state and (self.state.last_sync or 0) > 0 then
            text = text .. "   " .. _("synced ") .. os.date("%H:%M", self.state.last_sync)
        end
        self.status = text
    elseif self.phase == "reading" then
        local page, count = Core.pagesFor(self.top_line or 0, self.visible_lines or 0, self.line_count or 0)
        self.status = string.format("%d / %d", page, count)
    elseif self.phase == "pairing" then self.status = _("Pairing")
    elseif self.phase == "confirm" then self.status = _("Pairing")
    elseif self.phase == "busy" then self.status = self.busy_msg or ""
    elseif self.phase == "disconnect" then self.status = _("Account")
    elseif self.phase == "notice" then self.status = ""
    end
end

--- Switches screen: updates the title and footer and repaints everything.
function Instapaper:setPhase(phase)
    self.phase = phase
    self:updateTitle()
    if self.title_bar then
        self:rebuild()
        self:refresh()
    end
end

-- Steps up one screen (the CrossPlay Back button).
function Instapaper:close()
    local phase = self.phase
    if phase == "reading" then
        self:closeArticle()
    elseif phase == "pairing" or phase == "confirm" then
        self:cancelPairing()
    elseif phase == "notice" or phase == "busy" or phase == "disconnect" then
        self:cancelStep()
        self:showQueue()
    else
        GameScreen.close(self)
    end
end

function Instapaper:showQueue()
    self:cancelStep()
    self.top_index = self.top_index or 0
    self:setPhase("queue")
end

function Instapaper:showNotice(headline, message, opts)
    self.notice = { headline = headline, message = message, unreadable = opts and opts.unreadable, article = opts and opts.article }
    self:setPhase("notice")
end

-- Scheduling the slow parts ------------------------------------------------------

function Instapaper:cancelStep()
    if self.step_timer then self:cancel(self.step_timer) end
    self.step_timer = nil
    if self.poll_timer then self:cancel(self.poll_timer) end
    self.poll_timer = nil
end

--- Shows a busy screen, then does `step` shortly after so the screen paints first.
function Instapaper:request(step, busy_msg, detail, delay)
    self:cancelStep()
    self.busy_msg = busy_msg
    self.busy_detail = detail or ""
    self:setPhase("busy")
    UIManager:forceRePaint()
    self.step_timer = self:later(delay or 0.05, function()
        self.step_timer = nil
        if self.phase ~= "busy" then return end
        local ok, err = pcall(step)
        if not ok then
            require("logger").err("instapaper step failed", err)
            self:showNotice(_("Something went wrong"), tostring(err))
        end
    end)
end

--- Runs a network step once the device is online.
function Instapaper:needNetwork(step, busy_msg)
    local NetworkMgr = require("ui/network/manager")
    NetworkMgr:runWhenOnline(function() self:request(step, busy_msg) end)
end

-- Pairing --------------------------------------------------------------------

function Instapaper:startPairing()
    self:needNetwork(function() self:doPairStart() end, _("Asking for a code"))
end

function Instapaper:doPairStart()
    local start, message = self.net:pairStart()
    if not start then
        self:showNotice(_("No luck"), message)
        return
    end
    self.pair = { code = start.code, poll_token = start.poll_token }
    self.qr = nil
    self:setPhase("pairing")
    self:schedulePairPoll()
end

function Instapaper:schedulePairPoll()
    if self.poll_timer then self:cancel(self.poll_timer) end
    self.poll_timer = self:later(POLL_SECS, function()
        self.poll_timer = nil
        if self.phase == "pairing" and self.pair then self:doPairPoll() end
    end)
end

function Instapaper:doPairPoll()
    local result, username, token, message = self.net:pairPoll(self.pair.poll_token)
    if result == 0 then
        self:schedulePairPoll()
        return
    end
    if result < 0 then
        self.pair = nil
        self:showNotice(_("That code is gone"), (message and message ~= "") and message or _("Ask for a fresh one."))
        return
    end
    -- Delivered. Nothing is stored until a button on THIS device is pressed.
    self.pair.pending_token = token
    self.pair.pending_user = username
    self:setPhase("confirm")
end

function Instapaper:confirmPairing()
    if not (self.pair and self.pair.pending_token) then return end
    self.state = { token = self.pair.pending_token, user = self.pair.pending_user or "", last_sync = 0 }
    self.lib:saveBridgeState(self.state)
    self.pair = nil
    self:showQueue()
    -- Pairing is done: go straight on to the first sync.
    self:needNetwork(function() self:doSyncStart() end, _("Syncing"))
end

--- Walking away from a pairing: the code stops being claimable; a declined registration is revoked.
function Instapaper:cancelPairing()
    self:cancelStep()
    local p = self.pair
    self.pair = nil
    if p then
        self.busy_msg = _("Cancelling")
        self.busy_detail = ""
        self.phase = "busy"
        self:updateTitle()
        self:rebuild()
        self:refresh()
        UIManager:forceRePaint()
        self.net:pairAbandon(p.poll_token, p.pending_token)
    end
    self:showQueue()
end

-- Syncing --------------------------------------------------------------------

function Instapaper:sync()
    if not self:paired() then
        self:startPairing()
    else
        self:needNetwork(function() self:doSyncStart() end, _("Syncing"))
    end
end

function Instapaper:dropPairing()
    self.state = nil
    self.lib:clearBridgeState()
end

function Instapaper:doSyncStart()
    self.miss_since = nil
    self.lib:load()
    local archive = {}
    for _i, a in ipairs(self.lib.articles) do
        if a.archive_pending then archive[#archive + 1] = a.id end
    end
    -- Only rows whose text is on the card: claiming one whose file is missing would deadlock its download.
    local have = {}
    for _i, a in ipairs(Core.composeHave(self.lib.articles, self.lib:presentIds())) do
        local c = {}
        for k, v in pairs(a) do c[k] = v end
        have[#have + 1] = c
    end
    -- A clock that was never set must not stamp reading positions.
    if self:now() == 0 then
        for _i, a in ipairs(have) do a.progress_at = 0 end
    end
    self.sent_positions = 0
    for _i, a in ipairs(have) do
        if a.progress_dirty and a.progress > 0 and a.progress_at > 0 then
            self.sent_positions = self.sent_positions + 1
        end
    end
    self.undo_id = nil
    local job, message = self.net:syncStart(self.state.token, have, archive)
    if not job then
        if self.net.unpaired then self:dropPairing() end
        self:showNotice(_("Not synced"), message)
        return
    end
    self.job = job
    self:request(function() self:doSyncPoll() end, _("Syncing"), "", POLL_SECS)
end

function Instapaper:doSyncPoll()
    local status, summary, message = self.net:syncStatus(self.state.token, self.job)
    if status == "done" then
        self.summary = summary
        self.lib:load()
        local plan = Core.mergeSummary(self.lib.articles, Bridge.deliveredArticles(summary), summary.delete_ids,
            summary.archived, self.lib:presentIds())
        for _i, id in ipairs(plan.drop) do self.lib:removeArticle(id) end
        -- Index first: a failed download leaves a row without text, which the next sync fetches again.
        self.lib:saveIndex()
        self.to_download = plan.download
        self.download_index = 0
        self.downloaded = 0
        self.download_failures = 0
        if #self.to_download == 0 then
            self:finishSync()
        else
            self:request(function() self:doDownload() end, _("Fetching articles"), "", 0.05)
        end
        return
    end
    if status == "running" or status == "queued" then
        self.miss_since = nil
        self:request(function() self:doSyncPoll() end, _("Syncing"), "", POLL_SECS)
        return
    end
    -- An empty verdict is a request that never reached the bridge: the job lives on, so keep asking for a while.
    if status == "" then
        self.miss_since = self.miss_since or os.time()
        if os.time() - self.miss_since < MISS_WINDOW_SECS then
            self:request(function() self:doSyncPoll() end, _("Syncing"), "", POLL_SECS)
            return
        end
    end
    if self.net.unpaired then self:dropPairing() end
    if not message or message == "" then
        message = status == "" and _("The reader lost contact with the service. Try syncing again.")
            or _("The service stopped answering. Try again.")
    end
    self:showNotice(_("Not synced"), message)
end

function Instapaper:doDownload()
    if self.download_index >= #self.to_download then
        self:finishSync()
        return
    end
    self.download_index = self.download_index + 1
    local id = self.to_download[self.download_index]
    local article = self.lib:find(id)
    if article then
        local bytes = Bridge.deliveredBytes(self.summary, id)
        local ok, message = self.net:downloadToPart(self.state.token, article, bytes, self.lib:partPathFor(id))
        if ok and self.lib:commitPart(id) then
            self.downloaded = self.downloaded + 1
        else
            self.lib:discardPart(id)
            self.download_failures = self.download_failures + 1
            require("logger").err("instapaper: article", id, "did not arrive:", message)
        end
    end
    self:request(function() self:doDownload() end, _("Fetching articles"),
        string.format(_("%d of %d"), self.download_index, #self.to_download), 0.05)
end

function Instapaper:finishSync()
    self.state.last_sync = os.time()
    self.lib:saveBridgeState(self.state)
    self.top_index = 0
    local s = self.summary or { archived = {}, failed = 0, withheld = 0 }
    local title, body = Core.verdict{
        archived = #s.archived, positions = self.sent_positions or 0, downloaded = self.downloaded or 0,
        withheld = s.withheld, failed = s.failed, download_failures = self.download_failures or 0,
    }
    self:showNotice(title == "Synced" and _("Synced") or _("Synced, mostly"), body)
end

-- Disconnecting --------------------------------------------------------------

function Instapaper:performDisconnect()
    self.busy_msg = _("Disconnecting")
    self.busy_detail = ""
    self.phase = "busy"
    self:updateTitle()
    self:rebuild()
    self:refresh()
    UIManager:forceRePaint()
    -- Best effort: tell the service to forget this reader (the token is erased locally either way).
    if self.state and self.state.token and self.net_online ~= false then
        pcall(function() self.net:pairAbandon("", self.state.token) end)
    end
    self.lib:wipeAccount()
    self.state = nil
    self.undo_id = nil
    self.top_index = 0
    self:showQueue()
end

-- Reading --------------------------------------------------------------------

function Instapaper:openArticle(id)
    local article = self.lib:find(id)
    if not article then return end
    local text = self.lib:readArticle(id)
    if not text or text == "" then
        self:showNotice(_("Not on the device"), _("This one did not finish downloading. Sync again to fetch it."))
        return
    end
    if not article.renderable and not self.force_open then
        self.pending_text = text
        self:showNotice(_("Not showable here"),
            _("This article is written in a script this reader may have no letters for."),
            { unreadable = true, article = article })
        return
    end
    self.force_open = nil
    self.document = text
    self.undo_id = nil
    self.open_article = article
    self.wrapped = nil
    self.top_line, self.line_count, self.visible_lines = 0, 0, 0
    self.placed = false
    self:setPhase("reading")
end

--- Banks the reading position in Instapaper's own terms. Only ever forward.
function Instapaper:bankProgress()
    local a = self.open_article
    if not a or (self.line_count or 0) <= 0 then return end
    local progress = Core.progressFor(self.top_line, self.visible_lines, self.line_count)
    if progress > a.progress then
        local stamp = self:now()
        a.progress = progress
        a.progress_at = stamp
        a.progress_dirty = stamp > 0
        self.lib:saveIndex()
    end
end

function Instapaper:closeArticle()
    self:bankProgress()
    self.open_article = nil
    self.document = nil
    self.wrapped = nil
    self:showQueue()
end

function Instapaper:archiveCurrent()
    local a = self.open_article
    if not a then return end
    local id = a.id
    self:closeArticle()
    local article = self.lib:find(id)
    if not article then return end
    article.archive_pending = true
    self.lib:saveIndex()
    self.undo_id = id
    self:updateTitle()
    self:rebuild()
    self:refresh()
end

function Instapaper:undoArchive()
    local id = self.undo_id
    self.undo_id = nil
    if not id then return end
    local a = self.lib:find(id)
    if a and a.archive_pending then
        a.archive_pending = false
        self.lib:saveIndex()
    end
    self:updateTitle()
    self:rebuild()
    self:refresh()
end

function Instapaper:turnPage(delta)
    if self.phase ~= "reading" or (self.visible_lines or 0) == 0 then return false end
    local top = Core.turnedTopLine(self.top_line, self.visible_lines, self.line_count, delta)
    if top == self.top_line then return false end
    self.top_line = top
    self:updateTitle()
    self.title_bar:setSubTitle(self.status, true)
    return true
end

-- Geometry and painting --------------------------------------------------------

function Instapaper:textOpts()
    return { size = Draw.px2size(self.text_px), face = "serif" }
end

--- Lays out the article for the current body width. Returns line height, visible lines.
function Instapaper:layoutReader(w, h)
    local side = Draw.S(16)
    local opts = self:textOpts()
    local _tw, th = Draw.textSize("Hg", opts)
    local line_h = math.floor(th * 1.12)
    local key = w .. ":" .. self.text_px .. ":" .. tostring(self.open_article and self.open_article.id)
    if not self.wrapped or self.wrapped.key ~= key then
        local cache_opts = { size = opts.size, face = opts.face }
        local lines = Core.wrap(self.document or "", w - 2 * side, function(s)
            local sw = Draw.textSize(s, cache_opts)
            return sw
        end)
        self.wrapped = { key = key, lines = lines }
    end
    local vis = math.max(1, math.floor((h - Draw.S(8)) / line_h))
    self.visible_lines = vis
    self.line_count = #self.wrapped.lines
    if not self.placed and self.line_count > 0 then
        self.placed = true
        local a = self.open_article
        self.top_line = Core.topLineFor(a and a.progress or 0, vis, self.line_count)
    end
    local max_top = Core.maxTopLine(vis, self.line_count)
    if self.top_line > max_top then self.top_line = max_top end
    return line_h, vis, side
end

local function centered(bb, text, cx, y, w, opts)
    return Draw.para(bb, text, cx - w / 2, y, w, { size = opts.size, bold = opts.bold, face = opts.face, align = "center", color = opts.color })
end

function Instapaper:paintBody(bb, x, y, w, h)
    local phase = self.phase
    if phase == "queue" then
        self:paintQueue(bb, x, y, w, h)
    elseif phase == "reading" then
        local line_h, vis, side = self:layoutReader(w, h)
        local opts = self:textOpts()
        local lines = self.wrapped.lines
        for i = 1, vis do
            local line = lines[self.top_line + i]
            if not line then break end
            if line ~= "" then Draw.text(bb, line, x + side, y + Draw.S(4) + (i - 1) * line_h, opts) end
        end
        -- Thin progress rule along the bottom edge.
        local p = Core.progressFor(self.top_line, vis, self.line_count)
        Draw.rect(bb, x, y + h - Draw.S(3), w, Draw.S(3), Draw.LIGHT)
        Draw.rect(bb, x, y + h - Draw.S(3), math.floor(w * p), Draw.S(3), Draw.BLACK)
        self:updateTitleOnly()
    elseif phase == "busy" then
        local cy = y + h * 0.35
        local hh = centered(bb, string.upper(self.busy_msg or ""), x + w / 2, cy, w - Draw.S(40), { size = Draw.px2size(64), bold = true })
        if (self.busy_detail or "") ~= "" then
            centered(bb, self.busy_detail, x + w / 2, cy + hh + Draw.S(12), w - Draw.S(40), { size = Draw.px2size(48) })
        end
    elseif phase == "notice" then
        local n = self.notice or { headline = "", message = "" }
        local cy = y + h * 0.25
        local hh = centered(bb, string.upper(n.headline), x + w / 2, cy, w - Draw.S(40), { size = Draw.px2size(64), bold = true })
        centered(bb, n.message, x + w / 2, cy + hh + Draw.S(24), w - Draw.S(60), { size = Draw.px2size(46), face = "serif" })
    elseif phase == "pairing" then
        self:paintPairing(bb, x, y, w, h)
    elseif phase == "confirm" then
        local cy = y + Draw.S(24)
        local hh = centered(bb, _("IS THIS YOU?"), x + w / 2, cy, w, { size = Draw.px2size(70), bold = true })
        cy = cy + hh + Draw.S(30)
        local ch = centered(bb, _("Instapaper account"), x + w / 2, cy, w - Draw.S(40), { size = Draw.px2size(40), color = Draw.DARK })
        cy = cy + ch + Draw.S(16)
        local nh = centered(bb, (self.pair and self.pair.pending_user) or "", x + w / 2, cy, w - Draw.S(60), { size = Draw.px2size(56), bold = true })
        cy = cy + nh + Draw.S(40)
        centered(bb, _("Pair this reader only if that is your account. Nothing is saved until you tap Yes. If you did not ask for this, tap Not me."),
            x + w / 2, cy, w - Draw.S(60), { size = Draw.px2size(44), face = "serif" })
    elseif phase == "disconnect" then
        self:paintDisconnect(bb, x, y, w, h)
    end
end

-- The title bar's page label follows the viewport; set from paint once the layout is known.
function Instapaper:updateTitleOnly()
    local page, count = Core.pagesFor(self.top_line, self.visible_lines, self.line_count)
    local label = string.format("%d / %d", page, count)
    if self.status ~= label then
        self.status = label
        if self.title_bar then self.title_bar:setSubTitle(label, true) end
        UIManager:setDirty(self, function() return "ui", self.title_bar.dimen end)
    end
end

function Instapaper:queueGeometry(w, h)
    local row_h = Draw.S(68)
    local rows = math.max(1, math.floor(h / row_h))
    return row_h, rows
end

function Instapaper:paintQueue(bb, x, y, w, h)
    local list = Core.visible(self.lib.articles)
    if #list == 0 then
        local cy = y + Draw.S(60)
        local hh
        if self:paired() then
            hh = centered(bb, _("NOTHING TO READ"), x + w / 2, cy, w - Draw.S(40), { size = Draw.px2size(70), bold = true })
            centered(bb, _("Save something to Instapaper, then tap Sync."), x + w / 2, cy + hh + Draw.S(24), w - Draw.S(60),
                { size = Draw.px2size(46), face = "serif", color = Draw.DARK })
        else
            hh = centered(bb, _("NOT PAIRED YET"), x + w / 2, cy, w - Draw.S(40), { size = Draw.px2size(70), bold = true })
            centered(bb, _("Tap Sync to pair this reader with your Instapaper account. You will sign in at read.ma-r-s.com on a phone or computer, then type the code shown here."),
                x + w / 2, cy + hh + Draw.S(24), w - Draw.S(60), { size = Draw.px2size(46), face = "serif", color = Draw.DARK })
        end
        return
    end
    local row_h, rows = self:queueGeometry(w, h)
    local max_top = math.max(0, #list - rows)
    if self.top_index > max_top then self.top_index = max_top end
    local pad = Draw.S(14)
    for i = 1, rows do
        local a = list[self.top_index + i]
        if not a then break end
        local ry = y + (i - 1) * row_h
        local value = Core.rowValue(a)
        local vw = 0
        if value ~= "" then
            vw = Draw.text(bb, value, x + w - pad, ry + row_h / 2, { size = Draw.px2size(40), bold = true, align = "right", valign = "middle" })
        end
        local avail = w - 2 * pad - vw - Draw.S(14)
        Draw.text(bb, Core.rowTitle(a), x + pad, ry + Draw.S(6), { size = Draw.px2size(46), maxw = avail, bold = a.progress < 0.995 })
        Draw.text(bb, Core.rowSubtitle(a), x + pad, ry + row_h - Draw.S(8), { size = Draw.px2size(34), maxw = avail, valign = "bottom", color = Draw.DARK })
        Draw.rect(bb, x + pad, ry + row_h - 1, w - 2 * pad, 1, Draw.GRAY)
    end
end

function Instapaper:paintPairing(bb, x, y, w, h)
    local p = self.pair
    if not p then return end
    local cy = y + Draw.S(10)
    local hh = centered(bb, _("PAIR THIS READER"), x + w / 2, cy, w, { size = Draw.px2size(64), bold = true })
    cy = cy + hh + Draw.S(12)
    local th = centered(bb, _("On a phone or computer, open read.ma-r-s.com/pair and sign in with your Instapaper account. Then type this code, or scan the square."),
        x + w / 2, cy, w - Draw.S(50), { size = Draw.px2size(40), face = "serif" })
    cy = cy + th + Draw.S(14)
    -- The code, big.
    local code = p.code
    local ch = select(2, Draw.text(bb, code, x + w / 2, cy, { size = Draw.px2size(110), face = "mono", bold = true, align = "center" }))
    cy = cy + ch + Draw.S(10)
    local remaining = y + h - cy - Draw.S(50)
    local side = math.min(remaining, w - Draw.S(80))
    if side > Draw.S(80) then
        if not self.qr or self.qr.side ~= side or self.qr.code ~= code then
            local QRWidget = require("ui/widget/qrwidget")
            self.qr = { side = side, code = code, widget = QRWidget:new{ text = self.net:pairUrl(code), width = side, height = side } }
        end
        local qx = x + math.floor((w - side) / 2)
        self.qr.widget:paintTo(bb, qx, cy)
        cy = cy + side
    end
    Draw.text(bb, _("The code lasts 5 minutes. Cancel stops pairing."), x + w / 2, y + h - Draw.S(8),
        { size = Draw.px2size(34), align = "center", valign = "bottom", color = Draw.DARK })
end

function Instapaper:disconnectGeometry(w, h)
    local bh = Draw.S(60)
    local pad = Draw.S(24)
    local keep = { x = pad, y = h - bh - pad, w = w - 2 * pad, h = bh }
    local small_w = math.floor(w * 0.42)
    -- Smaller and set well apart (above), so a stray tap lands on Keep it, not on Disconnect.
    local disc = { x = w - pad - small_w, y = keep.y - Draw.S(120) - bh, w = small_w, h = bh }
    return keep, disc
end

function Instapaper:paintDisconnect(bb, x, y, w, h)
    local cy = y + Draw.S(20)
    local hh = centered(bb, _("DISCONNECT?"), x + w / 2, cy, w, { size = Draw.px2size(70), bold = true })
    cy = cy + hh + Draw.S(24)
    if self.state and (self.state.user or "") ~= "" then
        local ch = centered(bb, _("Signed in as"), x + w / 2, cy, w - Draw.S(40), { size = Draw.px2size(40), color = Draw.DARK })
        cy = cy + ch + Draw.S(8)
        cy = cy + centered(bb, self.state.user, x + w / 2, cy, w - Draw.S(60), { size = Draw.px2size(52), bold = true }) + Draw.S(24)
    end
    local n = #self.lib.articles
    centered(bb, string.format(n == 1 and _("This signs the reader out of Instapaper and deletes the %d article saved on it. It stays in your Instapaper account. The next Sync starts pairing again.")
        or _("This signs the reader out of Instapaper and deletes the %d articles saved on it. They stay in your Instapaper account. The next Sync starts pairing again."), n),
        x + w / 2, cy, w - Draw.S(60), { size = Draw.px2size(42), face = "serif" })
    local keep, disc = self:disconnectGeometry(w, h)
    Draw.box(bb, x + keep.x, y + keep.y, keep.w, keep.h, { fill = Draw.BLACK, r = Draw.S(8) })
    Draw.text(bb, _("KEEP IT"), x + keep.x + keep.w / 2, y + keep.y + keep.h / 2,
        { size = Draw.px2size(46), bold = true, align = "center", valign = "middle", color = Draw.WHITE })
    Draw.box(bb, x + disc.x, y + disc.y, disc.w, disc.h, { fill = Draw.WHITE, border = Draw.S(2), r = Draw.S(8) })
    Draw.text(bb, _("DISCONNECT"), x + disc.x + disc.w / 2, y + disc.y + disc.h / 2,
        { size = Draw.px2size(38), align = "center", valign = "middle" })
end

-- Input ----------------------------------------------------------------------

local function inside(r, lx, ly) return lx >= r.x and lx < r.x + r.w and ly >= r.y and ly < r.y + r.h end

function Instapaper:onBodyTap(lx, ly, w, h)
    local phase = self.phase
    if phase == "queue" then
        local list = Core.visible(self.lib.articles)
        local row_h, rows = self:queueGeometry(w, h)
        local i = math.floor(ly / row_h) + 1
        if i >= 1 and i <= rows and list[self.top_index + i] then
            self:openArticle(list[self.top_index + i].id)
        end
        return false
    elseif phase == "reading" then
        if lx > w / 3 then return self:turnPage(1) else return self:turnPage(-1) end
    elseif phase == "disconnect" then
        local keep, disc = self:disconnectGeometry(w, h)
        if inside(keep, lx, ly) then self:showQueue()
        elseif inside(disc, lx, ly) then self:performDisconnect() end
        return false
    end
    return false
end

-- Body size, or a close guess before the first layout (the footer is built before the body exists).
function Instapaper:safeBodySize()
    if self.body_dimen then return self.body_dimen.w, self.body_dimen.h end
    local Screen = require("device").screen
    return Screen:getWidth(), Screen:getHeight() - Draw.S(110) - Draw.S(60)
end

function Instapaper:pageList(delta)
    local list = Core.visible(self.lib.articles)
    local w, h = self:safeBodySize()
    local _row_h, rows = self:queueGeometry(w, h)
    local max_top = math.max(0, #list - rows)
    local top = self.top_index + delta * rows
    if top < 0 then top = 0 end
    if top > max_top then top = max_top end
    if top == self.top_index then return false end
    self.top_index = top
    return true
end

function Instapaper:onBodySwipe(direction)
    if self.phase == "queue" then
        if direction == "north" then return self:pageList(1) end
        if direction == "south" then return self:pageList(-1) end
    elseif self.phase == "reading" then
        if direction == "west" then return self:turnPage(1) end
        if direction == "east" then return self:turnPage(-1) end
    end
    return false
end

function Instapaper:onKeyNext()
    if self.phase == "reading" then return self:turnPage(1) end
    if self.phase == "queue" then return self:pageList(1) end
    return false
end

function Instapaper:onKeyPrev()
    if self.phase == "reading" then return self:turnPage(-1) end
    if self.phase == "queue" then return self:pageList(-1) end
    return false
end

function Instapaper:getButtons()
    local phase = self.phase
    local function btn(text, fn) return { text = text, callback = fn } end
    if phase == "queue" then
        local row = { btn(_("Sync"), function() self:sync() end) }
        if self.undo_id then row[#row + 1] = btn(_("Put back"), function() self:undoArchive() end) end
        if self:paired() then row[#row + 1] = btn(_("Account"), function() self:setPhase("disconnect") end) end
        local list = Core.visible(self.lib.articles)
        local w, h = self:safeBodySize()
        local _row_h, rows = self:queueGeometry(w, h)
        if #list > rows then
            row[#row + 1] = btn("<", function() if self:pageList(-1) then self:refreshBody() end end)
            row[#row + 1] = btn(">", function() if self:pageList(1) then self:refreshBody() end end)
        end
        return row
    elseif phase == "reading" then
        return {
            btn(_("Archive"), function() self:archiveCurrent() end),
            btn("<", function() if self:turnPage(-1) then self:refreshBody() end end),
            btn(">", function() if self:turnPage(1) then self:refreshBody() end end),
        }
    elseif phase == "busy" then
        return { btn(_("Back"), function() self:close() end) }
    elseif phase == "notice" then
        local row = { btn(_("Back to the list"), function() self:showQueue() end) }
        if self.notice and self.notice.unreadable then
            row[#row + 1] = btn(_("Open anyway"), function()
                local a = self.notice.article
                self.force_open = true
                if a then self:openArticle(a.id) end
            end)
        end
        return row
    elseif phase == "pairing" then
        return { btn(_("Cancel"), function() self:close() end) }
    elseif phase == "confirm" then
        return {
            btn(_("Yes, pair it"), function() self:confirmPairing() end),
            btn(_("Not me"), function() self:close() end),
        }
    end
    return nil
end

function Instapaper:getMenuItems()
    local items = {}
    items[#items + 1] = { text = _("Sync now"), callback = function() self:sync() end }
    if self:paired() then
        items[#items + 1] = { text = _("Account and disconnect"), callback = function() self:setPhase("disconnect") end }
    end
    items[#items + 1] = { text = _("Text size: larger"), callback = function() self:changeTextSize(4) end }
    items[#items + 1] = { text = _("Text size: smaller"), callback = function() self:changeTextSize(-4) end }
    return items
end

function Instapaper:changeTextSize(delta)
    self.text_px = math.max(28, math.min(64, self.text_px + delta))
    self.wrapped = nil
    self:refreshBody()
end

return Instapaper
