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
    if citation then
        title = _("Reference")
        text = citation[1] .. "\n\n" .. citation[3]
        if citation[2] ~= citation[1] then text = text .. "\n\n" .. citation[2] end
    end
    local viewer
    local actions = {{text=_("Close"),callback=function() viewer:onClose() end}}
    if path and path ~= ui.document.file then
        actions[#actions+1] = {text=_("Open article"), callback=function()
            viewer:onClose()
            UIManager:nextTick(function() ReaderUI.md5_checksum=nil; ReaderUI:showReader(path) end)
        end}
    elseif not path and art and art.delivered and art.relpath then
        actions[#actions+1] = {text=_("Download & open"), callback=function()
            viewer:onClose()
            require("amboss_bookshelf").Spec.open(art, {open=function(dest)
                ReaderUI.md5_checksum=nil; ReaderUI:showReader(dest)
            end})
        end}
    elseif not path and not rad and not citation then
        actions[#actions+1] = {text=_("Request on sync"),callback=function()
            Store.queueAction("request_article", {eid=eid,query=title}); viewer:onClose()
        end}
    end
    viewer = TextViewer:new{ name="study_preview", title=title, title_multilines=true,
        text=text or _("No offline excerpt for this article. Sync the reader to refresh available previews."),
        height=math.floor(Screen:getHeight()/2), width=Screen:getWidth()-4,
        buttons_table={actions}, add_default_buttons=false }
    viewer[1].align="bottom"
    UIManager:show(viewer)
    return true
end
return Study
