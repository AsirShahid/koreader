--[[--
Tables in AMBOSS and Rads articles: laid out as blocks, so no line is ever cut at a page break (item 181).

Asir, Dec 28: "Text cutoff mid line" (photo of the Glucocorticoids article: the top line of the page cut in half, the bottom
one too, and a blank column down the left with a rule). Cause, reproduced headless on the real article at a large font
(29) in landscape with partial rendering off, as on the Verta: the article is a table of rows (a label cell, and a
cell with a list), and a row taller than the page is split by KOReader's rendering engine at a pixel, not at a line. A line
of the cell is cut at the foot of one page and its lower half starts the next; the label cell, whose few lines ended on the
first page, is blank on the next, so the rule between the columns runs down an empty column. A comparison table
(three columns, narrow cells: taller rows still) is cut the same way, and a rule that stacks only two-cell rows breaks its
columns and cuts it as well. What does not help (tried, same page count and the same cut lines): the four block
rendering modes, and page-break-inside: avoid (a row taller than a page has to split). What does: rows and cells as plain
blocks, where the engine breaks between lines. Cost: a table's columns are no longer side by side, so a cell is
read under the one before it (the label, bold, then each column), and every row gets a rule above it.

Where: a book in the AMBOSS folder (the Radiology lessons live under it). KOReader builds a book's style sheet in
ReaderStyleTweak:getCssText(), which ReaderTypeset hands to the engine each time the document is laid out; this appends
the rules there. A book whose style tweaks are switched off keeps none (KOReader gives nil then). The switch is a row in
the AMBOSS app's menu (amboss.koplugin, "Stack table cells in articles"), stack_tables in its settings, on unless false.
]]

local logger = require("logger")

local ArticleTables = {}

ArticleTables.CSS = [[
table, thead, tbody, tfoot, tr { display: block !important; width: auto !important; border: 0 !important; margin: 0 !important; padding: 0 !important; }
tr { border-top: 1px solid #777 !important; margin-top: 0.7em !important; padding-top: 0.35em !important; }
td, th { display: block !important; width: auto !important; border: 0 !important; padding: 0 0.1em !important; }
td:first-child, th { font-weight: bold; page-break-after: avoid; }
]]

--- True when `ui`'s book is an article that gets the rules: in the AMBOSS folder, and the switch not off.
function ArticleTables.wanted(ui)
    local file = ui and ui.document and ui.document.file
    local Dictionary = require("crossplay_dict")
    if not Dictionary.isAmbossBook(file) then return false end
    local ok, Store = pcall(require, "amboss_store")
    if ok and type(Store) == "table" and type(Store.settings) == "function" then
        local okp, s = pcall(Store.settings)
        if okp and type(s) == "table" and s.stack_tables == false then return false end
    end
    return true
end

--- Puts the rules into ReaderStyleTweak:getCssText() for the books that want them. Once per start.
function ArticleTables.install()
    local ok, RST = pcall(require, "apps/reader/modules/readerstyletweak")
    if not (ok and type(RST) == "table" and type(RST.getCssText) == "function") then return false end
    if RST._crossplay_article_tables then return false end
    local original = RST.getCssText
    RST._crossplay_article_tables = true
    RST.getCssText = function(self)
        local base = original(self)
        if base == nil then return base end -- style tweaks are off for this book: his choice
        local okw, wanted = pcall(ArticleTables.wanted, self.ui)
        if not (okw and wanted) then return base end
        if not self._crossplay_tables_logged then
            self._crossplay_tables_logged = true
            logger.info("CrossPlay TABLES stacked in this article (no line cut at a page break): "
                .. tostring(self.ui and self.ui.document and self.ui.document.file))
        end
        if base == "" then return ArticleTables.CSS end
        return base .. "\n" .. ArticleTables.CSS
    end
    return true
end

return ArticleTables
