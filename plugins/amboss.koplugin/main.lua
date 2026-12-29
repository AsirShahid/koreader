--[[--
AMBOSS Reader plugin for KOReader (CrossPlay Verta).

Provides:
  * Bookshelf SOURCE_API v1 shelf source ("amboss") + one-time tab/filter/start-menu setup.
  * Cross-article `amboss://article/<eid>?title=...` link scheme & open/request dialog in ReaderLink.
  * "Send to Anki" button in ReaderHighlight's text-selection popup (works offline, syncs on Wi-Fi).
  * Automatic read-only sidecar return queueing on book close + rate-limited library Wi-Fi flush.
  * Interactive AMBOSS app & Tools menu (request article, confirm Anki proposals, drop tentative match,
    update StarDict medical dictionary, toggle High-Yield view, inspect status).
  * Dispatcher actions for every key function so hardware buttons or gestures can trigger them.

@module koplugin.amboss
]]

local ConfirmBox = require("ui/widget/confirmbox")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local ReaderUI = require("apps/reader/readerui")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiUtil = require("ffi/util")
local logger = require("logger")
local socket = require("socket")
local util = require("util")
local _ = require("gettext")
local T = ffiUtil.template
local Screen = require("device").screen

local Store = require("amboss_store")
local BS = require("amboss_bookshelf")

local WIFI_SYNC_COOLDOWN_S = 120

local Amboss = WidgetContainer:extend{
    name = "amboss",
    is_doc_only = false,
}

local function urldecode(s)
    return (tostring(s or ""):gsub("%+", " "):gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end))
end

local function parseAmbossUrl(url)
    if type(url) ~= "string" then return nil end
    local eid, query = url:match("^amboss://article/([^%?#]+)%??(.*)$")
    if not eid then return nil end
    local title = nil
    for k, v in tostring(query or ""):gmatch("([^&=]+)=([^&=]*)") do
        if k == "title" then title = urldecode(v) end
    end
    return eid, title
end

-- Each article is a separate EPUB. Share only the reading controls the user
-- changes, never an article's place, annotations, medical CSS or image settings.
local layoutKey = "amboss_article_layout_v1"
local typeKeys = {
    "font_size", "font_base_weight", "line_spacing", "h_page_margins",
    "t_page_margin", "b_page_margin", "sync_t_b_page_margins", "render_dpi",
    "word_spacing", "word_expansion", "font_kerning", "font_hinting", "font_gamma",
}
local alignmentKeys = {
    "text_align_most_left", "text_align_all_left", "text_align_most_justify", "text_align_all_justify",
}

local function articleLayout(ui)
    local config = ui.config.configurable
    local layout = { font_face = ui.font.font_face, hyphenation = ui.typography.hyphenation, alignment = {} }
    for _, key in ipairs(typeKeys) do layout["copt_" .. key] = config[key] end
    local tweaks = ui.styletweak.doc_tweaks or {}
    for _, id in ipairs(alignmentKeys) do layout.alignment[id] = tweaks[id] end
    return util.tableDeepCopy(layout)
end

local function restoreLayout(ds, layout)
    for _, key in ipairs(typeKeys) do
        local name = "copt_" .. key
        if layout[name] ~= nil then ds:saveSetting(name, util.tableDeepCopy(layout[name])) end
    end
    if layout.font_face then ds:saveSetting("font_face", layout.font_face) end
    if layout.hyphenation ~= nil then ds:saveSetting("hyphenation", layout.hyphenation) end
    if layout.alignment then
        local tweaks = util.tableDeepCopy(ds:readSetting("style_tweaks") or {})
        for _, id in ipairs(alignmentKeys) do tweaks[id] = layout.alignment[id] end
        ds:saveSetting("style_tweaks", tweaks)
    end
end

function Amboss:onSaveSettings()
    if not self.article_layout_start then return end
    local now = articleLayout(self.ui)
    local shared = G_reader_settings:readSetting(layoutKey) or {}
    for key, value in pairs(now) do
        if not util.tableEquals(value, self.article_layout_start[key]) then
            shared[key] = util.tableDeepCopy(value)
            G_reader_settings:saveSetting(layoutKey, shared)
        end
    end
    self.article_layout_start = now
end

function Amboss:init()
    pcall(Store.applyOneTimeDefaults)
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end

    local ui = self.ui
    if ui and ui.document and ui.rolling and ui.config and ui.font and ui.styletweak and ui.typography
            and Store.isAmbossPath(ui.document.file) then
        require("study_reader").install(ui)
        self.article_layout = true
        local layout = G_reader_settings:readSetting(layoutKey)
        if type(layout) == "table" then
            -- DocSettingTweak replaces new articles' settings during DocSettingsLoad.
            -- Apply afterwards, before ReaderConfig and the first layout pass. This
            -- hook belongs to this reader instance only, and runs just once.
            local read = ui.config.onReadSettings
            ui.config.onReadSettings = function(config, ds, ...)
                config.onReadSettings = read
                restoreLayout(ds, layout)
                return read(config, ds, ...)
            end
        end
    end
    -- Reader hooks (guarded because plugins also load in FileManager / Bookshelf)
    if self.ui and self.ui.link then
        self:installLinkHook()
    end
    if self.ui and self.ui.highlight then
        self:installHighlightHook()
    end

    -- Library / Bookshelf hooks
    BS.bulkDownloadHandler = function(ids_map, label)
        self:runBulkDownload({ filter_ids_map = ids_map, title = label })
    end
    if self.ui and not self.ui.document then
        if not BS.register(self.ui) then
            UIManager:nextTick(function() BS.register(self.ui) end)
        end
        if NetworkMgr:isOnline() then
            self:scheduleBackgroundSync(false)
        end
    end
end

function Amboss:onDispatcherRegisterActions()
    Dispatcher:registerAction("amboss_open_app", {
        category = "none", event = "AmbossOpenApp", title = _("AMBOSS: open study app"), general = true,
    })
    Dispatcher:registerAction("amboss_download_all", {
        category = "none", event = "AmbossDownloadAll", title = _("AMBOSS: download all missing articles"), general = true,
    })
    Dispatcher:registerAction("amboss_request_article", {
        category = "none", event = "AmbossRequestArticle", title = _("AMBOSS: request article by title"), general = true,
    })
    Dispatcher:registerAction("amboss_update_dict", {
        category = "none", event = "AmbossUpdateDictionary", title = _("AMBOSS: update medical dictionary"), general = true,
    })
    Dispatcher:registerAction("amboss_sync_now", {
        category = "none", event = "AmbossSyncNow", title = _("AMBOSS: sync plan & highlights"), general = true,
    })
    Dispatcher:registerAction("amboss_toggle_high_yield", {
        category = "none", event = "ToggleStyleTweak", arg = "High_yield_only.css",
        title = _("AMBOSS: toggle High-yield only"), reader = true,
    })
    Dispatcher:registerAction("amboss_toggle_cloze_top", {
        category = "none", event = "ToggleStyleTweak", arg = "Cloze_top_level.css",
        title = _("AMBOSS: toggle Cloze view (top level)"), reader = true,
    })
    Dispatcher:registerAction("amboss_toggle_cloze_all", {
        category = "none", event = "ToggleStyleTweak", arg = "Cloze_all_levels.css",
        title = _("AMBOSS: toggle Cloze view (all levels)"), reader = true,
    })
    Dispatcher:registerAction("amboss_toggle_recall_stops", {
        category = "none", event = "ToggleStyleTweak", arg = "Hide_recall_stops.css",
        title = _("AMBOSS: toggle Recall stops"), reader = true,
    })
end

local function parseQueryParams(qstr)
    local out = {}
    for k, v in tostring(qstr or ""):gmatch("([^&=]+)=([^&=]*)") do
        out[urldecode(k)] = urldecode(v)
    end
    return out
end

function Amboss:onReaderReady()
    if not (self.ui and self.ui.document and Store.isAmbossPath(self.ui.document.file)) then
        return
    end
    if self.article_layout then self.article_layout_start = articleLayout(self.ui) end
    if self.ui.doc_settings and self.ui.doc_settings:readSetting("copt_nightmode_images") ~= 0 then
        self.ui.doc_settings:saveSetting("copt_nightmode_images", 0)
    end
    -- directory_defaults.lua only runs when document.is_new is true; also enforce non-inverted medical
    -- images/radiographs in memory via KOReader's own ReaderTypeset handler (never touching .sdr directly).
    if self.ui.rolling and self.ui.document.configurable
            and self.ui.document.configurable.nightmode_images == 1 then
        self.ui:handleEvent(Event:new("ToggleNightmodeImages", false))
    end
end

local function showGlossaryTargetPopup(ui, target_id, flag_qid)
    if not (ui and ui.document and type(target_id) == "string" and target_id ~= "") then
        return false
    end
    local doc = ui.document
    local resolved_xp = nil
    for frag = 0, 40 do
        -- CREngine formats internal anchor XPointers with a space after the fragment prefix: "#_doc_fragment_N_ id"
        for _, cand in ipairs({
            string.format("#_doc_fragment_%d_ %s", frag, target_id),
            string.format("#_doc_fragment_%d_%s", frag, target_id),
        }) do
            if doc:isXPointerInDocument(cand) then
                resolved_xp = cand
                break
            end
        end
        if resolved_xp then break end
    end
    if not resolved_xp then return false end
    local html = doc:getHTMLFromXPointer(resolved_xp, 0x1001, true)
    if not html or html == "" then return false end
    local follow_cb = nil
    if type(flag_qid) == "string" and flag_qid ~= "" then
        html = html .. "<p><small><i>Swipe left on this popup to flag a bad question.</i></small></p>"
        follow_cb = function()
            local file = ui.document and ui.document.file
            local info = file and Store.inspectLocalBook(file) or nil
            local bid = (file and Store.resolveBookId(file, info)) or ""
            Store.queueAction("flag_question", { book_id = bid, question_id = flag_qid, reason = "m1_popup_swipe_flag" })
            UIManager:show(Notification:new{ text = T(_("Flagged question %1."), tostring(flag_qid)) })
            return true
        end
    end
    local FootnoteWidget = require("ui/widget/footnotewidget")
    local popup = FootnoteWidget:new{
        html = html,
        dialog = ui,
        doc_font_name = ui.font and ui.font.font_face or nil,
        doc_font_size = Screen:scaleBySize(doc.configurable and doc.configurable.font_size or 20),
        doc_margins = doc:getPageMargins(),
        follow_callback = follow_cb,
    }
    UIManager:show(popup)
    return true
end

-- ReaderLink hook: amboss://article/<eid>, commit-before-reveal M1 & M2, back, flag, audio --

function Amboss:installLinkHook()
    self.ui.link:registerScheme("amboss")

    -- 1. Wrap onGotoLink to intercept 1-tap anchor-encoded commits (#commit-<qid>-<choice>-<sure|unsure>
    --    and #commitfig-<qid>-<choice>-<sure|unsure>) with zero extra dialog taps, while still letting
    --    stock FootnoteWidget popup / overlay jump execute immediately.
    if not self.ui.link._amboss_wrapped_goto then
        self.ui.link._amboss_wrapped_goto = true
        local orig_onGotoLink = self.ui.link.onGotoLink
        local plugin_ui = self.ui
        self.ui.link.onGotoLink = function(link_self, link, neglect_current_location, allow_footnote_popup)
            local xp = type(link) == "table" and tostring(link.xpointer or link.uri or link.id or "") or ""
            local qid, choice, conf = xp:match("commit%-([^%-%s]+)%-([^%-%s]+)%-(%a+)")
            local mech = "M1_1tap_anchor"
            if not (qid and (conf == "sure" or conf == "unsure")) then
                qid, choice, conf = xp:match("commitfig%-([^%-%s]+)%-([^%-%s]+)%-(%a+)")
                mech = "M1_1tap_figure"
            end
            if qid and choice and (conf == "sure" or conf == "unsure") then
                local file = plugin_ui and plugin_ui.document and plugin_ui.document.file
                if file then
                    Store.queueCommittedAnswer(file, {
                        question_id = qid,
                        choice = choice,
                        confidence = conf,
                        mechanism = mech,
                    })
                end
                if mech == "M1_1tap_anchor" then
                    local target_id = string.format("commit-%s-%s-%s", qid, choice, conf)
                    if showGlossaryTargetPopup(plugin_ui, target_id, qid) then
                        return true
                    end
                end
            end
            -- study_reader marks this link while its related-article popup is up.
            link_self._study_link = type(link) == "table" and link or nil
            return orig_onGotoLink(link_self, link, neglect_current_location, allow_footnote_popup)
        end
    end

    -- 2. Wrap onGoToExternalLink to handle 2-tap confirm-commit dialog (M2), flag-question, back, and audio
    if not self.ui.link._amboss_wrapped_ext then
        self.ui.link._amboss_wrapped_ext = true
        local orig_onGoToExternalLink = self.ui.link.onGoToExternalLink
        local plugin_ui = self.ui
        self.ui.link.onGoToExternalLink = function(link_self, link_url)
            if type(link_url) == "string" then
                local eid, label = parseAmbossUrl(link_url)
                if require("study_reader").preview(plugin_ui, link_url, eid, label) then return true end
                if link_url == "amboss://back" then
                    link_self:onGoBackLink(true)
                    return true
                end
                local q_confirm = link_url:match("^amboss://confirm%-commit%?(.*)$")
                if q_confirm then
                    local params = parseQueryParams(q_confirm)
                    local qid = params.q or "unknown"
                    local choice = params.choice or "?"
                    local target = params.target or ""
                    local ButtonDialog = require("ui/widget/buttondialog")
                    local dlg
                    local function commitAndReveal(conf)
                        if dlg then UIManager:close(dlg) end
                        local file = plugin_ui and plugin_ui.document and plugin_ui.document.file
                        if file then
                            Store.queueCommittedAnswer(file, {
                                question_id = qid,
                                choice = choice,
                                confidence = conf,
                                mechanism = "M2_2tap_dialog",
                            })
                        end
                        if target ~= "" then
                            showGlossaryTargetPopup(plugin_ui, target, qid)
                        end
                    end
                    dlg = ButtonDialog:new{
                        title = T(_("Commit answer '%1' before reveal"), tostring(choice)),
                        buttons = {
                            { { text = T(_("Commit %1 (Sure) & Reveal"), tostring(choice)), callback = function() commitAndReveal("sure") end } },
                            { { text = T(_("Commit %1 (Unsure) & Reveal"), tostring(choice)), callback = function() commitAndReveal("unsure") end } },
                            { {
                                text = _("Flag bad question"),
                                callback = function()
                                    if dlg then UIManager:close(dlg) end
                                    local file = plugin_ui and plugin_ui.document and plugin_ui.document.file
                                    local info = file and Store.inspectLocalBook(file) or nil
                                    local bid = (file and Store.resolveBookId(file, info)) or ""
                                    Store.queueAction("flag_question", { book_id = bid, question_id = qid })
                                    UIManager:show(Notification:new{ text = T(_("Flagged question %1."), tostring(qid)) })
                                end,
                            } },
                            { { text = _("Cancel"), callback = function() if dlg then UIManager:close(dlg) end end } },
                        },
                    }
                    link_self._amboss_commit_dialog = dlg
                    UIManager:show(dlg)
                    return true
                end
                local q_flag = link_url:match("^amboss://flag%-question%?(.*)$")
                if q_flag then
                    local params = parseQueryParams(q_flag)
                    local qid = params.q or "unknown"
                    local file = plugin_ui and plugin_ui.document and plugin_ui.document.file
                    local info = file and Store.inspectLocalBook(file) or nil
                    local bid = (file and Store.resolveBookId(file, info)) or ""
                    Store.queueAction("flag_question", { book_id = bid, question_id = qid, reason = params.reason or "reader_flag" })
                    UIManager:show(Notification:new{ text = T(_("Flagged question %1."), tostring(qid)) })
                    return true
                end
                local audio_rel = link_url:match("^amboss://audio/(.+)$")
                if audio_rel then
                    local full_audio = Store.booksDir() .. "/" .. urldecode(audio_rel):gsub("^/+", "")
                    local lfs = require("libs/libkoreader-lfs")
                    if lfs.attributes(full_audio, "mode") ~= "file" then
                        UIManager:show(InfoMessage:new{
                            text = T(_("Audio set not on device yet:\n%1\n\nRun Sync Books first."), full_audio),
                        })
                        return true
                    end
                    if plugin_ui and plugin_ui.audiobook and plugin_ui.audiobook._playAudioFile then
                        plugin_ui.audiobook:_playAudioFile(full_audio)
                    else
                        UIManager:show(InfoMessage:new{
                            text = T(_("Audiobook plugin unavailable; file is at:\n%1"), full_audio),
                        })
                    end
                    return true
                end
            end
            return orig_onGoToExternalLink(link_self, link_url)
        end
    end

    self.ui.link:addToExternalLinkDialog("05_amboss_article", function(this, link_url)
        local eid, title = parseAmbossUrl(link_url)
        local local_path, plan_art = Store.findLocalArticleByEid(eid or "")
        local label = local_path and _("Open offline AMBOSS article") or _("Request article for next sync")
        return {
            text = label,
            show_in_dialog_func = function()
                if not eid then return false end
                local disp = title or (plan_art and plan_art.title) or eid
                if local_path then
                    return true, T(_("AMBOSS article on device:\n%1"), disp)
                end
                return true, T(_("AMBOSS article not yet on device:\n%1"), disp)
            end,
            callback = function()
                if this.external_link_dialog then
                    UIManager:close(this.external_link_dialog)
                end
                if local_path then
                    -- ReaderUI:showReader broadcasts ShowingReader to close the current ReaderUI
                    -- synchronously in the same tick (so UIManager._window_stack never drops to 0).
                    -- Clear ReaderUI.md5_checksum first so a never-opened target computes its own partialMD5.
                    UIManager:nextTick(function()
                        local DocSettings = require("docsettings")
                        local ds = DocSettings:open(local_path)
                        if ds and ds:readSetting("copt_nightmode_images") ~= 0 then
                            ds:saveSetting("copt_nightmode_images", 0)
                            ds:flush()
                        end
                        ReaderUI.md5_checksum = nil
                        ReaderUI:showReader(local_path)
                    end)
                else
                    Store.queueAction("request_article", { eid = eid, query = title or eid })
                    UIManager:show(Notification:new{
                        text = T(_("Requested '%1' for next sync."), tostring(title or eid)),
                    })
                end
            end,
        }
    end)
end

-- ReaderHighlight hook: "Send to Anki" ---------------------------------------

function Amboss:installHighlightHook()
    self.ui.highlight:addToHighlightDialog("07_amboss_send_to_anki", function(this)
        return {
            text = _("Send to Anki"),
            enabled = this.selected_text ~= nil and this.selected_text.text ~= nil,
            show_in_highlight_dialog_func = function()
                local f = self.ui and self.ui.document and self.ui.document.file
                return Store.isAmbossPath(f)
            end,
            callback = function()
                local sel = this.selected_text or {}
                local raw_txt = util.cleanupSelectedText(sel.text or "")
                local file = self.ui and self.ui.document and self.ui.document.file
                local page = self.ui and self.ui:getCurrentPage() or nil
                local chapter = ""
                if self.ui and self.ui.toc and page then
                    pcall(function() chapter = self.ui.toc:getTocTitleByPage(page) or "" end)
                end
                Store.queueSendToAnki(file, {
                    text = raw_txt,
                    pos0 = sel.pos0,
                    pos1 = sel.pos1,
                    page = page,
                    chapter = chapter,
                })
                this:onClose()
                UIManager:show(Notification:new{
                    text = _("Queued for Anki (syncs on Wi-Fi; nothing unsuspended without confirmation)."),
                })
            end,
        }
    end)
end

-- Book close & Wi-Fi return sync ---------------------------------------------

function Amboss:onCloseDocument()
    local file = self.ui and self.ui.document and self.ui.document.file
    if not Store.isAmbossPath(file) then return end

    -- The reader's own save comes after this event (ReaderUI:onClose leaves it to the window's close when the
    -- reader is its own dialog, which it is), so the book's settings still hold the place and the highlights of
    -- the last save: 0% for an article read in one sitting. Have it save now, then read. The fallback is the
    -- plain flush this had until Dec 26, which wrote only what was already there.
    local saved = type(self.ui.saveSettings) == "function" and pcall(self.ui.saveSettings, self.ui)
    if not saved and self.ui.doc_settings and self.ui.doc_settings.flush then
        pcall(self.ui.doc_settings.flush, self.ui.doc_settings)
    end
    Store.queueClosedBook(file)

    -- The AMBOSS list the article was opened from made its rows before the book was opened, and Bookshelf does
    -- not fetch a source's list again when a book closes: an article finished from Before you go stayed at the
    -- figure the list last had ("it showed at 70% for a bit", Asir, Dec 26). Say the source has news, a tick
    -- later, when the book's settings are on the card. Not when this book closes because another one opens: the
    -- shelf is under that book then, and drawing it again would refresh the page being read.
    if not self.ui.tearing_down then
        UIManager:nextTick(function() BS.notifyChanged() end)
    end

    -- Respect optional "show_as_current_book = false" preference if user toggled it off
    local cfg = Store.settings()
    if cfg.show_as_current_book == false then
        local ReadHistory = require("readhistory")
        for _i, item in ipairs(ReadHistory.hist or {}) do
            if item.file and not Store.isAmbossPath(item.file) then
                G_reader_settings:saveSetting("lastfile", item.file)
                break
            end
        end
    end
end

function Amboss:onNetworkConnected()
    if self.ui and self.ui.document then return end
    self:scheduleBackgroundSync(false)
end

function Amboss:scheduleBackgroundSync(force)
    if self.ui and self.ui.document then return end
    -- CrossPlay's Sync everything was tapped: it syncs AMBOSS itself, once (crossplay_syncall.lua).
    local okS, SyncAll = pcall(require, "crossplay_syncall")
    if not force and okS and type(SyncAll) == "table" and SyncAll.busy and SyncAll.busy() then return end
    if not force then
        local cp = G_reader_settings:readSetting("crossplay")
        if type(cp) == "table" and cp.on_wifi == "off" then return end
    end
    local now = socket.gettime()
    if not force and Amboss.last_sync_at and (now - Amboss.last_sync_at) < WIFI_SYNC_COOLDOWN_S then
        return
    end
    local creds = Store.getCredentials(self.ui)
    if not creds or not NetworkMgr:isOnline() then return end
    Amboss.last_sync_at = now
    Trapper:wrap(function()
        local completed, res = Trapper:dismissableRunInSubprocess(function()
            return Store.syncWithServer(creds)
        end, true)
        if completed and res and res.ok then
            BS.notifyChanged(self.ui)
        end
    end)
end

-- Interactive Menu & Shelf App -----------------------------------------------

function Amboss:onAmbossOpenApp()
    self:showAppMenu()
    return true
end

function Amboss:onAmbossRequestArticle()
    self:promptRequestArticle()
    return true
end

function Amboss:onAmbossUpdateDictionary()
    self:runUpdateDictionary()
    return true
end

function Amboss:onAmbossSyncNow()
    self:runInteractiveSync()
    return true
end

function Amboss:promptRequestArticle()
    local dlg
    dlg = InputDialog:new{
        title = _("Request an AMBOSS article"),
        input_hint = _("Article title or topic (e.g. Kawasaki disease)"),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function() UIManager:close(dlg) end,
                },
                {
                    text = _("Request"),
                    is_enter_default = true,
                    callback = function()
                        local q = util.trim(dlg:getInputText() or "")
                        UIManager:close(dlg)
                        if q ~= "" then
                            Store.queueAction("request_article", { query = q })
                            self:scheduleBackgroundSync(true)
                            UIManager:show(InfoMessage:new{
                                text = T(_("Requested '%1'. It will be captured and delivered on the next sync."), q),
                                timeout = 3,
                            })
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

local function runOnlineInteractive(fn, label)
    local ok, NativeWifi = pcall(require, "crossplay_nativewifi")
    if ok and NativeWifi and NativeWifi.runManual then
        return NativeWifi.runManual(fn, label)
    end
    return NetworkMgr:runWhenOnline(fn)
end

function Amboss:runInteractiveSync(after)
    local creds, err = Store.getCredentials(self.ui)
    if not creds then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    runOnlineInteractive(function()
        Trapper:wrap(function()
            local res
            if os.getenv("AMBOSS_HEADLESS_DIRECT") == "1" then
                res = Store.syncWithServer(creds)
            else
                local _, sub_res = Trapper:dismissableRunInSubprocess(function()
                    return Store.syncWithServer(creds)
                end, false)
                res = sub_res
            end
            BS.notifyChanged(self.ui)
            if after then after(res) end
            if res and res.ok then
                local msg = T(_("AMBOSS sync complete.\nUploaded %1 book return(s) and %2 action(s)."),
                    tonumber(res.sent_returns) or 0, tonumber(res.sent_actions) or 0)
                local removed, kept = tonumber(res.removed_withdrawn) or 0, tonumber(res.kept_withdrawn) or 0
                if removed > 0 then
                    msg = msg .. "\n" .. T(_.ngettext("Removed %1 withdrawn copy.", "Removed %1 withdrawn copies.", removed), removed)
                end
                if kept > 0 then
                    msg = msg .. "\n" .. T(_.ngettext("Kept %1 withdrawn copy (opened here, or not the same file).", "Kept %1 withdrawn copies (opened here, or not the same file).", kept), kept)
                end
                -- Something went up but the plan did not come: say so and stay on screen (it used to read as a
                -- finished sync, and the shelf of the day before was taken for the server's).
                local plan_missing = not res.plan_updated
                if plan_missing then
                    local at = tonumber(res.plan_shown_at)
                    msg = msg .. "\n\n" .. T(_("The lecture plan did not come (%1)."), tostring(res.err or _("no answer")))
                        .. " " .. ((at and at > 0)
                            and T(_("The shelf still shows the plan of %1."), os.date("%b ", at) .. tostring(tonumber(os.date("%d", at))))
                            or _("The shelf has no plan yet."))
                end
                UIManager:show(InfoMessage:new{
                    text = msg,
                    timeout = (not plan_missing) and 3 or nil,
                })
            else
                UIManager:show(InfoMessage:new{
                    text = T(_("AMBOSS sync failed:\n%1"), tostring(res and res.err or "unknown error")),
                })
            end
        end)
    end)
end

function Amboss:runUpdateDictionary()
    local creds, err = Store.getCredentials(self.ui)
    if not creds then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    runOnlineInteractive(function()
        Trapper:wrap(function()
            local res = Store.updateDictionary(creds)
            if res and res.ok then
                UIManager:show(InfoMessage:new{
                    text = T(_("Updated AMBOSS Medical Terms dictionary (%1 terms, %2 lookup forms)."),
                        tostring(res.term_count or "?"), tostring(res.synonym_count or "?")),
                })
            else
                UIManager:show(InfoMessage:new{
                    text = T(_("Dictionary update failed:\n%1"), tostring(res and res.err or "unknown error")),
                })
            end
        end)
    end)
end

function Amboss:showAnkiProposalsMenu()
    local plan = Store.loadPlan()
    local props = plan.pending_anki_proposals or {}
    local items = {}
    for _i, p in ipairs(props) do
        local label
        if p.action == "unsuspend" then
            label = string.format("Unsuspend %d card(s) · %s", tonumber(p.card_count) or 0, tostring(p.article_title or p.proposal_id))
        else
            label = string.format("Add 1 drafted card · %s", tostring(p.article_title or p.proposal_id))
        end
        items[#items + 1] = {
            text = label,
            callback = function()
                UIManager:show(ConfirmBox:new{
                    text = string.format("%s\n\nSelection: %s\n\nConfirm applying this verified Anki action on your sync server?",
                        label, tostring(p.selection_preview or "")),
                    ok_text = _("Confirm"),
                    cancel_text = _("Decline"),
                    ok_callback = function()
                        Store.queueAction("anki_decision", { proposal_id = p.proposal_id, decision = "confirm" })
                        self:scheduleBackgroundSync(true)
                    end,
                    cancel_callback = function()
                        Store.queueAction("anki_decision", { proposal_id = p.proposal_id, decision = "decline" })
                        self:scheduleBackgroundSync(true)
                    end,
                })
            end,
        }
    end
    if #items == 0 then
        items[#items + 1] = { text = _("No pending Anki proposals waiting for approval"), select_enabled = false }
    end
    UIManager:show(Menu:new{
        title = _("AMBOSS · Pending Anki Proposals"),
        item_table = items,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
    })
end

function Amboss:showTentativeMatchesMenu()
    local plan = Store.loadPlan()
    local items = {}
    for _i, sess in ipairs(plan.this_week or {}) do
        for _j, m in ipairs(sess.matches or {}) do
            if m.tentative then
                local lbl = string.format("%s · %s -> %s", tostring(sess.date or ""):sub(6), tostring(sess.title or ""), tostring(m.title or m.eid))
                items[#items + 1] = {
                    text = lbl,
                    callback = function()
                        UIManager:show(ConfirmBox:new{
                            text = T(_("Drop tentative match '%1' from '%2'?"), tostring(m.title), tostring(sess.title)),
                            ok_text = _("Drop"),
                            ok_callback = function()
                                Store.queueAction("drop_match", { lecture_id = sess.lecture_id, eid = m.eid })
                                BS.notifyChanged(self.ui)
                            end,
                        })
                    end,
                }
            end
        end
    end
    if #items == 0 then
        items[#items + 1] = { text = _("No tentative matches this week"), select_enabled = false }
    end
    UIManager:show(Menu:new{
        title = _("AMBOSS · Tentative Matches"),
        item_table = items,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
    })
end

function Amboss:showStatusDialog()
    local plan = Store.loadPlan()
    local rq = Store.loadReturnQueue()
    local aq = Store.loadActionQueue()
    local due = BS.nextDueSummary()
    local q_books = 0
    for _k in pairs(rq.books or {}) do q_books = q_books + 1 end
    local q_clips = #(rq.anki_clips or {})
    local q_acts = #(aq.actions or {})
    local art_n = 0
    for _k in pairs(plan.articles or {}) do art_n = art_n + 1 end
    UIManager:show(InfoMessage:new{
        text = string.format(
            "AMBOSS Reader Status\n\nNext due: %d/%d read (%s)\nThis week lectures: %d\nDelivered articles: %d\nReview books: %d\nPending Anki proposals: %d\nQueued offline returns: %d book(s), %d Anki clip(s), %d action(s)",
            due.read or 0, due.total or 0, tostring(due.lecture or ""),
            #(plan.this_week or {}),
            art_n,
            #(plan.review_books or {}),
            #(plan.pending_anki_proposals or {}),
            q_books, q_clips, q_acts
        ),
    })
end

function Amboss:thisWeekFilterIdsMap()
    local plan = Store.loadPlan()
    local ids = {}
    for _i, sess in ipairs(plan.this_week or {}) do
        for _j, m in ipairs(sess.matches or {}) do
            if m.delivered ~= false and m.book_id then
                ids[m.book_id] = true
            end
        end
    end
    return ids
end

function Amboss:onAmbossDownloadAll()
    self:runBulkDownload({ title = _("AMBOSS Bulk Download") })
    return true
end

--- The message when a bulk download found nothing to fetch. "All 0 are already offline" read as a lie when
-- the scope held planned articles the server has not built yet (delivered == false), so those are named.
local function bulkNothingText(have_n, pending_n)
    if pending_n > 0 and have_n == 0 then
        return T(_("Nothing to download yet: %1 planned article(s) here are still waiting for the server to prepare them."), pending_n), 5
    elseif pending_n > 0 then
        return T(_("All %1 AMBOSS article(s) here are already offline; %2 more are still waiting for the server to prepare them."), have_n, pending_n), 5
    elseif have_n > 0 then
        return T(_("All %1 AMBOSS articles are already downloaded offline."), have_n), 3
    end
    return _("Nothing to download here."), 3
end

function Amboss:runBulkDownload(opts)
    opts = opts or {}
    local creds, cerr = Store.getCredentials(self.ui)
    if not creds then
        UIManager:show(InfoMessage:new{ text = cerr })
        return
    end
    local function doBulk()
        Trapper:wrap(function()
            local ok_m, MeterUI = pcall(require, "crossplay_meterui")
            local ok_bs, BookSync = pcall(require, "crossplay_booksync")
            local humanSize = (ok_bs and BookSync and BookSync.humanSize) or function(n)
                return string.format("%.1f MB", (tonumber(n) or 0) / 1048576)
            end
            local use_meter = ok_m and MeterUI and MeterUI.run and os.getenv("AMBOSS_HEADLESS_DIRECT") ~= "1"
            if not use_meter then
                local res = Store.downloadMissingBooks(creds, { filter_ids_map = opts.filter_ids_map })
                BS.notifyChanged()
                if res.total == 0 then
                    local text, secs = bulkNothingText(res.already_have or 0,
                        #Store.listPendingPlannedItems(opts.filter_ids_map))
                    UIManager:show(InfoMessage:new{ text = text, timeout = secs })
                elseif res.failed == 0 then
                    UIManager:show(InfoMessage:new{
                        text = T(_("Downloaded %1 article(s) offline (%2)."), res.downloaded, humanSize(res.bytes)),
                        timeout = 3,
                    })
                else
                    UIManager:show(InfoMessage:new{
                        text = T(_("Downloaded %1 of %2 (%3 failed: %4)."), res.downloaded, res.total, res.failed, tostring(res.last_error or "?")),
                    })
                end
                return
            end

            local completed, _c, prep = MeterUI.run(function()
                Store.syncWithServer(creds)
                local missing, have_n, merr = Store.listMissingFromManifest(creds, opts.filter_ids_map)
                return { missing = missing, have_n = have_n, err = merr }
            end, {
                title = opts.title or _("AMBOSS Bulk Download"),
                detail = _("Checking for missing articles..."),
            })
            if not completed or not prep then
                Trapper:reset()
                return
            end
            local missing = prep.missing or {}
            if #missing == 0 then
                Trapper:reset()
                BS.notifyChanged()
                local text, secs = bulkNothingText(prep.have_n or 0,
                    #Store.listPendingPlannedItems(opts.filter_ids_map))
                UIManager:show(InfoMessage:new{ text = text, timeout = secs })
                return
            end

            local left = 0
            for _i, it in ipairs(missing) do left = left + (tonumber(it.bytes) or 0) end
            local dialog = MeterUI.dialog{
                title = opts.title or _("AMBOSS Bulk Download"),
                buttons = { { id = "skip", text = _("Skip") }, { id = "stop", text = _("Stop") } },
            }
            local got, skipped_n, failed_n, got_bytes = 0, 0, 0, 0
            local last_err
            for i, item in ipairs(missing) do
                local detail = T(_("Article %1 of %2: %3"), i, #missing, tostring(item.title or item.relpath))
                if #missing > 1 and left > 0 then
                    detail = detail .. "\n" .. T(_("%1 remaining"), humanSize(left))
                end
                local done, choice, res = MeterUI.run(function()
                    local p, e = Store.downloadBook(creds, item.book_id, item.relpath, item.bytes)
                    return { path = p, err = e }
                end, {
                    dialog = dialog,
                    keep = true,
                    detail = detail,
                    total = (tonumber(item.bytes) or 0) > 0 and tonumber(item.bytes) or nil,
                })
                left = math.max(0, left - (tonumber(item.bytes) or 0))
                if choice == "skip" then
                    os.remove(Store.booksDir() .. "/" .. tostring(item.relpath) .. ".part")
                    skipped_n = skipped_n + 1
                elseif not done or choice == "stop" then
                    os.remove(Store.booksDir() .. "/" .. tostring(item.relpath) .. ".part")
                    break
                elseif res and res.path then
                    got = got + 1
                    got_bytes = got_bytes + (tonumber(item.bytes) or 0)
                else
                    failed_n = failed_n + 1
                    last_err = res and res.err or "download failed"
                end
            end
            MeterUI.close(dialog)
            Trapper:reset()
            BS.notifyChanged()
            if failed_n == 0 then
                UIManager:show(InfoMessage:new{
                    text = T(_("Downloaded %1 article(s) offline (%2)."), got, humanSize(got_bytes)),
                    timeout = 4,
                })
            else
                UIManager:show(InfoMessage:new{
                    text = T(_("Downloaded %1 of %2 (%3 failed: %4)."), got, #missing, failed_n, tostring(last_err or "?")),
                })
            end
        end)
    end
    if os.getenv("AMBOSS_HEADLESS_DIRECT") == "1" then
        doBulk()
    else
        runOnlineInteractive(doBulk, "AMBOSS bulk download")
    end
end

function Amboss:buildMenuTable()
    return {
        {
            text_func = function()
                local n = #Store.listMissingPlannedItems(nil)
                if n > 0 then
                    return T(_("Download all missing articles (%1)"), n)
                end
                return _("Download all missing articles (all offline)")
            end,
            callback = function()
                self:runBulkDownload({ title = _("AMBOSS Bulk Download") })
            end,
        },
        {
            text_func = function()
                local n = #Store.listMissingPlannedItems(self:thisWeekFilterIdsMap())
                if n > 0 then
                    return T(_("Download this week's missing articles (%1)"), n)
                end
                return _("Download this week's articles (all offline)")
            end,
            callback = function()
                self:runBulkDownload({
                    filter_ids_map = self:thisWeekFilterIdsMap(),
                    title = _("This Week's AMBOSS Articles"),
                })
            end,
            separator = true,
        },
        {
            text_func = function()
                local d = BS.nextDueSummary()
                return string.format("Next lecture: %d/%d read (%s)", d.read or 0, d.total or 0, tostring(d.lecture or ""))
            end,
            callback = function() self:showStatusDialog() end,
            separator = true,
        },
        {
            text = _("Request an article by title"),
            callback = function() self:promptRequestArticle() end,
        },
        {
            text_func = function()
                local n = #(Store.loadPlan().pending_anki_proposals or {})
                return string.format("Pending Anki proposals (%d)", n)
            end,
            callback = function() self:showAnkiProposalsMenu() end,
        },
        {
            text = _("Review / drop tentative lecture matches"),
            callback = function() self:showTentativeMatchesMenu() end,
        },
        {
            text = _("Update StarDict medical dictionary"),
            callback = function() self:runUpdateDictionary() end,
        },
        {
            text = _("Sync plan, requests & highlights now"),
            callback = function() self:runInteractiveSync() end,
            separator = true,
        },
        {
            text = _("Show last-read article as Current Book on home screen"),
            checked_func = function() return Store.settings().show_as_current_book ~= false end,
            callback = function()
                local s = Store.settings()
                s.show_as_current_book = not (s.show_as_current_book ~= false)
                Store.saveSettings(s)
            end,
        },
        {
            text = _("Stack table cells in articles (no cut lines)"),
            help_text = _("A table in an article is laid out as blocks: the label, then each column under it, with a rule above every row. KOReader cuts a line in half where a table row taller than the page splits across two pages; blocks never are. Takes effect the next time an article is opened. Off: tables as published."),
            checked_func = function() return Store.settings().stack_tables ~= false end,
            callback = function()
                local s = Store.settings()
                s.stack_tables = not (s.stack_tables ~= false)
                Store.saveSettings(s)
                -- An article that is open now gets the change at once.
                local ReaderUI = package.loaded["apps/reader/readerui"]
                local ui = ReaderUI and ReaderUI.instance
                if ui and ui.styletweak and type(ui.styletweak.updateCssText) == "function" then
                    pcall(ui.styletweak.updateCssText, ui.styletweak, true)
                end
            end,
        },
        {
            text = _("Pipeline & offline queue status"),
            callback = function() self:showStatusDialog() end,
        },
    }
end

function Amboss:showAppMenu()
    UIManager:show(Menu:new{
        title = _("AMBOSS Study Companion"),
        item_table = self:buildMenuTable(),
        is_borderless = true,
        is_popout = false,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
    })
end

function Amboss:addToMainMenu(menu_items)
    menu_items.amboss_menu = {
        text = _("AMBOSS"),
        sorting_hint = "tools",
        sub_item_table = self:buildMenuTable(),
    }
end

return Amboss
