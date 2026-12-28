-- The study reader leaves opened EPUBs, annotations and reading positions in place.
local Store = require("amboss_store")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local TextViewer = require("ui/widget/textviewer")
local ReaderUI = require("apps/reader/readerui")
local _ = require("gettext")
local Study = {}
local cover = [[
h1#front-title, h1#top, body > div > h1:not([id]) {
    font-family: sans-serif !important; font-weight: bold !important;
    text-align: left !important; font-size: 1.84em !important;
    line-height: 1.15 !important; hyphens: none !important;
    border-top: 0.13em solid black !important; border-bottom: 0.03em solid black !important;
    padding: 0.65em 0 1.05em 0 !important; margin: 0.5em 0 0 0 !important;
    page-break-after: always !important; page-break-inside: avoid !important;
}
h1#front-title, body > div > h1:not([id]) { margin-top: 3em !important; }
body > p.k:first-child { margin-top: 4em !important; font-size: 0.96em !important; }
]]
local lesson = [[
p.check { page-break-inside: avoid !important; }
p.check + h2.page { page-break-before: auto !important; page-break-after: avoid !important; }
]]
local function termKey(s)
    return (s:lower():gsub("^%s+", ""):gsub("[%s,.:;!?]+$", ""):gsub("%s+", " "))
end
function Study.install(ui)
    local rads = Store.isRadRel(Store.relPath(ui.document.file))
    local style = ui.styletweak
    local css = style.getCssText
    if css then
        style.getCssText = function(self)
            return (css(self) or "") .. "\n" .. cover .. (rads and lesson or "")
        end
    end
    local rd = ui.dictionary
    if not rads or not (rd and rd.startSdcv) then return end
    local orig = rd.startSdcv
    local terms
    local function lookup(word)
        if type(word) ~= "string" then return end
        terms = terms or Store.studyData().terms
        local key = termKey(word)
        return terms and (terms[key] or terms[key:gsub("s$", "")])
    end
    -- A fresh reader with no StarDict packages skips startSdcv entirely.
    local show = rd.showDict
    rd.showDict = function(self, word, results, ...)
        if results and results[1] and results[1].no_result and not results.lookup_cancelled then
            local text = lookup(word)
            if text then results = {{dict=_("Radiology"), word=word, definition=text}} end
        end
        return show(self, word, results, ...)
    end
    rd.startSdcv = function(self, word, ...)
        local text = lookup(word)
        local matches = orig(self,word,...)
        if not text or (matches and matches.lookup_cancelled) then return matches end
        local first = {dict=_("Radiology"), word=word, definition=text}
        if not matches or not matches[1] or matches[1].no_result or matches[1].dict == "" then return {first} end
        table.insert(matches, 1, first)
        return matches
    end
end

-- A related article opens in KOReader's own footnote popup (FootnoteWidget), as a footnote does in any book:
-- the book's font, a rule above, a third of the screen at most and scrolling past that, a tap outside to close and
-- a swipe left to open (Asir, Dec 28: "I meant the thing that for example happens with opening a footnote when I
-- am reading Immune"). MuPDF reads this CSS: no angle brackets in comments.
local POPUP_CSS = [[
p { margin: 0 0 0.45em 0; }
p.t { font-weight: bold; text-align: left; margin: 0 0 0.1em 0; }
p.k { font-size: 0.8em; font-style: italic; text-align: left; margin: 0 0 0.5em 0; }
]]

local function esc(s)
    return (tostring(s):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

-- A dictionary entry or a mention elsewhere in the library leads with a line saying so; it goes under the title.
local function kindOf(text)
    local first, rest = text:match("^(.-)\n%s*\n(.*)$")
    if first then
        if first:find("^Dictionary entry · ") then return _("Dictionary entry"), rest end
        if first:find("^In your library · ") then return first, rest end
    end
    return nil, text
end

--- The popup's XHTML: the title, a line with what this is and what a swipe does, then one paragraph per block.
function Study.popupHtml(title, text, kind, hint)
    local out = { '<p class="t">' .. esc(title) .. "</p>" }
    local note = {}
    if kind then note[#note + 1] = kind end
    if hint then note[#note + 1] = hint end
    if #note > 0 then out[#out + 1] = '<p class="k">' .. esc(table.concat(note, " · ")) .. "</p>" end
    for para in (tostring(text or "") .. "\n\n"):gmatch("(.-)\n%s*\n") do
        para = para:match("^%s*(.-)%s*$")
        if para ~= "" then
            local body = esc(para):gsub("\n", "<br/>")
            out[#out + 1] = "<p>" .. body .. "</p>"
        end
    end
    return "<div>" .. table.concat(out) .. "</div>"
end

-- Page-image documents (no FootnoteWidget there): the earlier bottom sheet, with the same action as a button.
local function sheet(title, text, follow, button)
    local viewer
    local actions = {{text=_("Close"), callback=function() viewer:onClose() end}}
    if follow then
        actions[2] = {text=button, callback=function() viewer:onClose(); follow() end}
    end
    viewer = TextViewer:new{ name="study_preview", title=title, title_multilines=true, text=text,
        height=math.floor(Screen:getHeight()/2), width=Screen:getWidth()-4,
        buttons_table={actions}, add_default_buttons=false }
    viewer[1].align="bottom"
    UIManager:show(viewer)
    return true
end

function Study.preview(ui, url, eid, label)
    if not (ui.document and Store.isAmbossPath(ui.document.file)) then return false end
    local study = Store.studyData()
    local citation = (study.external or {})[url]
    local rad = url:match("^https://radiology%.asir%.dev/")
    if not citation and not eid and not rad and not url:match("^https://next%.amboss%.com/us/article/") then return false end
    if rad and url:find("/img/",1,true) then return false end
    if citation then
        eid = "reference"
    elseif rad then
        eid = (study.links or {})[url] or (study.links or {})[url:gsub("#v%d+$", "")]
        local num = url:match("/#l(%d%d)$")
        if num then eid = "RADP"..num end
    elseif not eid then
        eid = url:match("/article/([%w_-]+)")
    end
    if not eid or eid == "" then return false end
    local path, art = Store.findLocalArticleByEid(eid)
    local title = (art and art.title) or label or _("Related article")
    local text = (study.previews or {})[eid] or (study.defs or {})[eid]
    text = text or (study.context or {})[eid]
    local kind
    if citation then
        title = _("Reference")
        text = citation[1] .. "\n\n" .. citation[3]
        if citation[2] ~= citation[1] then text = text .. "\n\n" .. citation[2] end
    elseif text then
        kind, text = kindOf(text)
    end
    text = text or _("No offline excerpt for this article. Sync the reader to refresh available previews.")
    local follow, hint, button
    if path and path ~= ui.document.file then
        hint, button = _("Swipe left to open the article"), _("Open article")
        follow = function()
            UIManager:nextTick(function() ReaderUI.md5_checksum=nil; ReaderUI:showReader(path) end)
        end
    elseif not path and art and art.delivered and art.relpath then
        hint, button = _("Swipe left to download and open it"), _("Download & open")
        follow = function()
            require("amboss_bookshelf").Spec.open(art, {open=function(dest)
                ReaderUI.md5_checksum=nil; ReaderUI:showReader(dest)
            end})
        end
    elseif not path and not rad and not citation then
        hint, button = _("Swipe left to ask for it at the next sync"), _("Request on sync")
        follow = function()
            Store.queueAction("request_article", {eid=eid, query=title})
            require("ui/widget/notification"):notify(_("Asked for at the next sync"))
        end
    end
    local doc = ui.document
    if not (ui.rolling and doc.getPageMargins) then return sheet(title, text, follow, button) end
    -- The tapped link stays marked while its popup is up, as a footnote's does (main.lua keeps the link).
    local link = ui.link and ui.link._study_link
    if ui.link then ui.link._study_link = nil end
    local from = type(link) == "table" and (link.xpointer == url or link.uri == url) and link.from_xpointer or nil
    local function unmark()
        if from then
            from = nil
            doc:highlightXPointer()
            UIManager:setDirty(ui.dialog, "ui")
        end
    end
    if from then
        doc:highlightXPointer()
        doc:highlightXPointer(from)
        UIManager:setDirty(ui.dialog, "ui")
    end
    local FootnoteWidget = require("ui/widget/footnotewidget")
    local popup
    popup = FootnoteWidget:new{
        name = "study_preview",
        html = Study.popupHtml(title, text, kind, hint),
        css = POPUP_CSS,
        doc_font_name = ui.font and ui.font.font_face,
        doc_font_size = Screen:scaleBySize(doc.configurable.font_size),
        doc_margins = doc:getPageMargins(),
        close_callback = function() unmark() end,
        follow_callback = follow and function()
            UIManager:close(popup)
            unmark()
            follow()
            return true
        end,
        -- A tap on another link opens that one, as with footnotes; anywhere else only closes.
        on_tap_close_callback = function(arg, ges)
            unmark()
            if ui.link and ui.link.onTap then ui.link:onTap(arg, ges) end
        end,
        dialog = ui.dialog,
    }
    UIManager:show(popup)
    return true
end
return Study
