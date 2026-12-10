--[[--
Hacker News core: turning what Algolia and the text extractor return into something the screen can draw.
Port of CrossPlay's HackerNewsCore, HackerNewsRows and HackerNewsSaved. Pure Lua: no KOReader requires.

Two sources feed this, and they speak different dialects:
  * Hacker News itself, through the Algolia API. Story and comment bodies are small HTML fragments
    (p, i, a, pre, code and a handful of entities): a decoder, not a renderer.
  * The linked article, through r.jina.ai, which answers in Markdown. Here the job is to decide whether
    what came back is prose at all (the readability gate), and only then flatten it.

Differences from the C++, all because KOReader's fonts are not the X4's:
  * No typography folding. The X4 reading font has no curly quotes or dashes, so the C++ folds them to
    ASCII. KOReader's fonts draw them, so text keeps its real punctuation.
]]

local bit = require("bit")

local Core = {}

Core.EXTRACTOR_PREFIX = "https://r.jina.ai/"
Core.MAX_ARTICLE_BYTES = 96 * 1024
Core.PROSE_BLOCK_MIN = 200
Core.READABLE_THRESHOLD = 600
Core.MAX_COMMENT_DEPTH = 5
Core.MAX_STORIES = 30

Core.FRONT_PAGE_URL = "https://hn.algolia.com/api/v1/search?tags=front_page&hitsPerPage=30"
Core.ITEM_URL_PREFIX = "https://hn.algolia.com/api/v1/items/"

-- The project's mirror on crossplay.asir.dev (the server's hn-mirror/mirror_hn.py, every 20
-- minutes). Its files are the two origins' own answers byte for byte, so the parsers here do
-- not know which they were handed. The firmware reads from it because the origins send 16 KB
-- TLS records its radio cannot buffer and because it asked the extractor for one article at a
-- time; on this device it is one small request and no extractor wait. Whatever the mirror
-- lacks (a story it could not extract, a list that is not the front page) falls to the origin.
Core.MIRROR_BASE = "https://crossplay.asir.dev/hn"
Core.MIRROR_FRONT_URL = Core.MIRROR_BASE .. "/front.json"
-- Keyed by the origin URL the list is fetched from: only the front page is mirrored.
Core.MIRROR_FOR = { [Core.FRONT_PAGE_URL] = Core.MIRROR_FRONT_URL }

function Core.mirrorArticleUrl(id) return string.format("%s/articles/%d.md", Core.MIRROR_BASE, id) end
function Core.mirrorThreadUrl(id) return string.format("%s/threads/%d.json", Core.MIRROR_BASE, id) end

--- The lists the screen offers. The C++ has the front page only; the others are the same endpoint with
-- another tag. ("Best" is not offered: Algolia cannot reproduce news.ycombinator.com/best.)
Core.LISTS = {
    { id = "front", name = "Front page", url = Core.FRONT_PAGE_URL },
    { id = "new", name = "New", url = "https://hn.algolia.com/api/v1/search_by_date?tags=story&hitsPerPage=30" },
    { id = "ask", name = "Ask HN", url = "https://hn.algolia.com/api/v1/search_by_date?tags=ask_hn&hitsPerPage=30" },
    { id = "show", name = "Show HN", url = "https://hn.algolia.com/api/v1/search_by_date?tags=show_hn&hitsPerPage=30" },
}

function Core.listById(id)
    for _i, l in ipairs(Core.LISTS) do
        if l.id == id then return l end
    end
    return Core.LISTS[1]
end

-- Text helpers -----------------------------------------------------------------------------------

local function trimmed(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end
Core.trim = trimmed

local function isBlank(s)
    return not s:find("%S")
end

local function endsWithFold(text, suffix)
    if #text < #suffix then return false end
    return text:sub(#text - #suffix + 1):lower() == suffix:lower()
end

local function containsFold(haystack, needle)
    return haystack:lower():find(needle:lower(), 1, true) ~= nil
end

local function utf8char(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(0xC0 + bit.rshift(cp, 6), 0x80 + bit.band(cp, 0x3F))
    elseif cp < 0x10000 then
        return string.char(0xE0 + bit.rshift(cp, 12), 0x80 + bit.band(bit.rshift(cp, 6), 0x3F), 0x80 + bit.band(cp, 0x3F))
    end
    return string.char(0xF0 + bit.rshift(cp, 18), 0x80 + bit.band(bit.rshift(cp, 12), 0x3F),
        0x80 + bit.band(bit.rshift(cp, 6), 0x3F), 0x80 + bit.band(cp, 0x3F))
end
Core.utf8char = utf8char

-- The URL gate ------------------------------------------------------------------------------------

local function urlPath(url)
    local s = url:find("://", 1, true)
    if s then url = url:sub(s + 3) end
    local cut = url:find("[?#]")
    if cut then url = url:sub(1, cut - 1) end
    return url
end

local SUFFIXES = { ".pdf", ".zip", ".tar", ".gz", ".mp3", ".mp4", ".png", ".jpg", ".jpeg", ".gif", ".svg", ".webp" }
local HOSTS = { "twitter.com", "x.com/", "youtube.com", "youtu.be", "reddit.com", "instagram.com", "tiktok.com",
    "news.ycombinator.com" }

--- The free half of the readability gate: URLs that cannot be an article however they are fetched.
function Core.urlCanBeArticle(url)
    if not url or url == "" then return false end
    local path = urlPath(url)
    for _i, suffix in ipairs(SUFFIXES) do
        if endsWithFold(path, suffix) then return false end
    end
    for _i, host in ipairs(HOSTS) do
        if containsFold(path, host) then return false end
    end
    return true
end

--- Host name of a URL, without "www.", for the story row ("example.com").
function Core.domainOf(url)
    if not url or url == "" then return "" end
    local host = url:match("^%a[%w+.-]*://([^/?#]+)") or ""
    host = host:gsub("^[^@]*@", ""):gsub(":%d+$", ""):gsub("^www%.", "")
    return host
end

-- The readability gate ----------------------------------------------------------------------------

-- Markdown link targets removed, labels kept; images dropped entirely.
local function delinked(md)
    local out, n = {}, 0
    local i, len = 1, #md
    while i <= len do
        local c = md:sub(i, i)
        local image = c == "!" and md:sub(i + 1, i + 1) == "["
        if c == "[" or image then
            local open = image and i + 1 or i
            local close = md:find("]", open, true)
            if close and md:sub(close + 1, close + 1) == "(" then
                local target = md:find(")", close + 2, true)
                if target then
                    if not image then
                        n = n + 1
                        out[n] = md:sub(open + 1, close - 1)
                    end
                    i = target + 1
                    goto continue
                end
            end
        end
        n = n + 1
        out[n] = c
        i = i + 1
        ::continue::
    end
    return table.concat(out)
end

-- Blocks separated by one or more blank lines, each trimmed, empties dropped.
local function blocks(text)
    local out = {}
    local current = {}
    local function flush()
        local block = trimmed(table.concat(current, "\n"))
        if block ~= "" then out[#out + 1] = block end
        current = {}
    end
    local pos = 1
    local len = #text
    while pos <= len + 1 do
        local nl = text:find("\n", pos, true)
        local line = text:sub(pos, (nl or len + 1) - 1)
        if isBlank(line) then
            flush()
        else
            current[#current + 1] = line
        end
        if not nl then break end
        pos = nl + 1
    end
    flush()
    return out
end

local function readsAsParagraph(block)
    if #block < Core.PROSE_BLOCK_MIN then return false end
    local first = block:sub(1, 1)
    return first ~= "*" and first ~= "-" and first ~= "|" and first ~= "#"
end

--- Sum of the lengths of Markdown blocks that read as paragraphs.
function Core.proseChars(markdown)
    local total = 0
    for _i, block in ipairs(blocks(delinked(markdown))) do
        if readsAsParagraph(block) then total = total + #block end
    end
    return total
end

function Core.readsAsProse(markdown)
    return Core.proseChars(markdown) >= Core.READABLE_THRESHOLD
end

-- Hacker News's own text --------------------------------------------------------------------------

--- Decode the entity forms HN emits: the named ones it uses plus &#NN; and &#xNN;. One pass only.
function Core.decodeEntities(text)
    local out, n = {}, 0
    local i, len = 1, #text
    while i <= len do
        local c = text:sub(i, i)
        if c ~= "&" then
            -- copy the run up to the next ampersand in one go
            local nxt = text:find("&", i, true) or (len + 1)
            n = n + 1
            out[n] = text:sub(i, nxt - 1)
            i = nxt
        else
            local semi = text:find(";", i + 1, true)
            local done = false
            if semi and semi - i <= 10 then
                local body = text:sub(i + 1, semi - 1)
                local rep
                if body:sub(1, 1) == "#" then
                    local hex = body:sub(2, 2) == "x" or body:sub(2, 2) == "X"
                    local digits = body:sub(hex and 3 or 2)
                    local pattern = hex and "^%x+$" or "^%d+$"
                    if digits:find(pattern) then
                        local value = tonumber(digits, hex and 16 or 10)
                        if value and value ~= 0 and value <= 0x10FFFF then rep = utf8char(value) end
                    end
                elseif body == "amp" then rep = "&"
                elseif body == "lt" then rep = "<"
                elseif body == "gt" then rep = ">"
                elseif body == "quot" then rep = '"'
                elseif body == "apos" then rep = "'"
                elseif body == "nbsp" then rep = " "
                end
                if rep then
                    n = n + 1
                    out[n] = rep
                    i = semi + 1
                    done = true
                end
            end
            if not done then
                n = n + 1
                out[n] = "&"
                i = i + 1
            end
        end
    end
    return table.concat(out)
end

--- An HN comment or text post as paragraphs of plain text. Tags are stripped before entities are
-- decoded, never the other way round (a comment about HTML contains &lt;script&gt;).
function Core.paragraphsFromHnHtml(html)
    local out = {}
    local current = {}
    local function flush()
        local paragraph = trimmed(Core.decodeEntities(table.concat(current)))
        if paragraph ~= "" then out[#out + 1] = paragraph end
        current = {}
    end
    local i, len = 1, #html
    while i <= len do
        local lt = html:find("<", i, true)
        if not lt then
            current[#current + 1] = html:sub(i)
            break
        end
        if lt > i then current[#current + 1] = html:sub(i, lt - 1) end
        local close = html:find(">", lt + 1, true)
        if not close then
            -- An unclosed angle bracket is a character somebody typed.
            current[#current + 1] = "<"
            i = lt + 1
        else
            local name = html:sub(lt + 1, close - 1):match("^(%S*)") or ""
            name = name:lower()
            -- HN separates paragraphs with an opening <p> and never closes it.
            if name == "p" or name == "/p" or name == "br" or name == "br/" then flush() end
            i = close + 1
        end
    end
    flush()
    return out
end

-- The extractor's answer --------------------------------------------------------------------------

--- Splits the extractor's header block (Title:, URL Source:, ... "Markdown Content:") from the body.
-- @treturn table { title = string, body = string }
function Core.splitExtractorResponse(response)
    local marker = response:find("Markdown Content:", 1, true)
    local header, body
    if marker then
        header = response:sub(1, marker - 1)
        body = response:sub(marker + #"Markdown Content:")
    else
        header = response
        body = response
    end
    local title = ""
    for line in (header .. "\n"):gmatch("(.-)\n") do
        if line:sub(1, 6) == "Title:" then
            title = trimmed(line:sub(7))
            break
        end
    end
    return { title = title, body = body }
end

--- Markdown as paragraphs of plain text: link labels survive and their targets do not, images go,
-- heading, emphasis, quote and rule syntax is removed.
function Core.paragraphsFromMarkdown(markdown)
    local out = {}
    for _i, block in ipairs(blocks(delinked(markdown))) do
        local flat, fn = {}, 0
        local at_line_start = true
        local i, len = 1, #block
        while i <= len do
            local c = block:sub(i, i)
            if at_line_start then
                local j = i
                while j <= len and (block:sub(j, j) == " " or block:sub(j, j) == "\t") do j = j + 1 end
                local k = j
                while k <= len and block:sub(k, k) == "#" do k = k + 1 end
                if k > j and k <= len and block:sub(k, k) == " " then
                    i = k + 1
                    goto continue
                end
                local jc = block:sub(j, j)
                if jc == ">" then
                    i = j + 1
                    while i <= len and block:sub(i, i) == " " do i = i + 1 end
                    goto continue
                end
                if (jc == "*" or jc == "-" or jc == "+") and j + 1 <= len and block:sub(j + 1, j + 1) == " " then
                    fn = fn + 1
                    flat[fn] = "- "
                    i = j + 2
                    at_line_start = false
                    goto continue
                end
                at_line_start = false
            end
            if c == "`" then
                while i <= len and block:sub(i, i) == "`" do i = i + 1 end
                goto continue
            end
            if c == "*" or c == "_" then
                while i <= len and block:sub(i, i) == c do i = i + 1 end
                goto continue
            end
            if c == "\n" then
                -- A block is one paragraph, so its internal wrapping becomes spaces.
                if fn > 0 and flat[fn]:sub(-1) ~= " " then
                    fn = fn + 1
                    flat[fn] = " "
                end
                at_line_start = true
                i = i + 1
                goto continue
            end
            fn = fn + 1
            flat[fn] = c
            i = i + 1
            ::continue::
        end
        local paragraph = trimmed(table.concat(flat))
        if paragraph ~= "" then out[#out + 1] = paragraph end
    end
    return out
end

-- Reading a comment tree as it arrives ------------------------------------------------------------

local OBJECT, ARRAY, CHILDREN = 1, 2, 3
local MAX_NESTING = 48

--[[--
Incremental scanner for Algolia's items/<id> response. Feed it chunks as they arrive; it never builds
the whole document. Algolia serialises keys alphabetically, so `children` comes BEFORE `text`: a comment
therefore claims its slot in the output the moment its object opens, and its fields fill in later, which
gives depth-first thread order.

    local scanner = Core.CommentScanner({ maxComments = 250 })
    scanner:feed(chunk)         -- false if the document is malformed
    scanner.comments            -- { { author, paragraphs, depth }, ... }
    scanner:totalSeen(), scanner:truncated()
]]
local CommentScanner = {}
CommentScanner.__index = CommentScanner

function Core.CommentScanner(limits)
    limits = limits or {}
    local self = setmetatable({}, CommentScanner)
    self.limits = {
        maxTextBytes = limits.maxTextBytes or 48 * 1024,
        maxComments = limits.maxComments or 250,
        maxCommentBytes = limits.maxCommentBytes or 8 * 1024,
    }
    self.comments = {}
    self.root_paragraphs = {}
    self.stack = {}
    self.depth = 0
    self.child_depth = 0
    self.in_string = false
    self.escaped = false
    self.is_key = false
    self.want_value = false
    self.buf = {}
    self.key = ""
    self.unicode = 0
    self.unicode_pending = 0
    self.kept = 0
    self.seen = 0
    self.was_truncated = false
    self.failed = false
    return self
end

function CommentScanner:totalSeen() return self.seen end
function CommentScanner:truncated() return self.was_truncated end

function CommentScanner:enclosingObject()
    for i = self.depth, 1, -1 do
        if self.stack[i].kind == OBJECT then return self.stack[i] end
    end
    return nil
end

function CommentScanner:push(kind)
    if self.depth >= MAX_NESTING then
        self.failed = true
        return false
    end
    local frame = { kind = kind, slot = -1 }
    -- The outermost object is the story itself. (The C++ drops its own text; an Ask HN post IS its text,
    -- so this port keeps it in `root_paragraphs`.)
    if kind == OBJECT and self.depth == 0 then frame.root = true end
    if kind == CHILDREN then self.child_depth = self.child_depth + 1 end
    -- An object opened directly inside a children array is a comment: it claims its place now.
    if kind == OBJECT and self.depth > 0 and self.stack[self.depth].kind == CHILDREN then
        self.seen = self.seen + 1
        local room = #self.comments < self.limits.maxComments and self.kept < self.limits.maxTextBytes
        if room then
            local d = self.child_depth - 1
            if d > Core.MAX_COMMENT_DEPTH then d = Core.MAX_COMMENT_DEPTH end
            self.comments[#self.comments + 1] = { depth = d, author = "", paragraphs = {} }
            frame.slot = #self.comments
        else
            self.was_truncated = true
        end
    end
    self.depth = self.depth + 1
    self.stack[self.depth] = frame
    return true
end

function CommentScanner:pop()
    if self.depth == 0 then
        self.failed = true
        return
    end
    local frame = self.stack[self.depth]
    self.stack[self.depth] = nil
    self.depth = self.depth - 1
    if frame.kind == CHILDREN and self.child_depth > 0 then self.child_depth = self.child_depth - 1 end
end

-- A completed string value, assigned to whatever key preceded it.
function CommentScanner:onValue(value)
    local owner = self:enclosingObject()
    if owner and owner.root and self.key == "text" then
        if #value > self.limits.maxCommentBytes then value = value:sub(1, self.limits.maxCommentBytes) end
        self.root_paragraphs = Core.paragraphsFromHnHtml(value)
        return
    end
    if not owner or owner.slot < 0 then return end
    local comment = self.comments[owner.slot]
    if self.key == "author" then
        comment.author = value
    elseif self.key == "text" then
        if #value > self.limits.maxCommentBytes then value = value:sub(1, self.limits.maxCommentBytes) end
        comment.paragraphs = Core.paragraphsFromHnHtml(value)
        self.kept = self.kept + #value
        if self.kept >= self.limits.maxTextBytes then self.was_truncated = true end
    end
end

local ESCAPES = { n = "\n", t = "\t", r = "", b = "", f = "" }

function CommentScanner:feed(data)
    if self.failed then return false end
    local buf = self.buf
    local byte = string.byte
    for i = 1, #data do
        local c = byte(data, i)
        if self.in_string then
            if self.escaped then
                self.escaped = false
                local ch = string.char(c)
                if ch == "u" then
                    self.unicode_pending = 4
                    self.unicode = 0
                else
                    local rep = ESCAPES[ch]
                    buf[#buf + 1] = rep or ch
                end
            elseif self.unicode_pending > 0 then
                local digit = 0
                if c >= 48 and c <= 57 then digit = c - 48
                elseif c >= 97 and c <= 102 then digit = c - 97 + 10
                elseif c >= 65 and c <= 70 then digit = c - 65 + 10 end
                self.unicode = self.unicode * 16 + digit
                self.unicode_pending = self.unicode_pending - 1
                if self.unicode_pending == 0 then
                    -- Surrogate halves are dropped rather than paired, as in the C++.
                    if self.unicode < 0xD800 or self.unicode > 0xDFFF then buf[#buf + 1] = utf8char(self.unicode) end
                end
            elseif c == 92 then -- backslash
                self.escaped = true
            elseif c == 34 then -- closing quote
                self.in_string = false
                local value = table.concat(buf)
                if self.is_key then
                    self.key = value
                else
                    self:onValue(value)
                    self.key = ""
                end
                for k = #buf, 1, -1 do buf[k] = nil end
            else
                buf[#buf + 1] = string.char(c)
            end
        else
            if c == 34 then
                self.in_string = true
                for k = #buf, 1, -1 do buf[k] = nil end
                -- A string is a key unless a colon has just promised a value.
                self.is_key = not self.want_value
                self.want_value = false
            elseif c == 58 then -- :
                self.want_value = true
            elseif c == 44 then -- ,
                self.want_value = false
                self.key = ""
            elseif c == 123 then -- {
                if not self:push(OBJECT) then return false end
                self.want_value = false
                self.key = ""
            elseif c == 91 then -- [
                if not self:push(self.key == "children" and CHILDREN or ARRAY) then return false end
                self.want_value = false
                self.key = ""
            elseif c == 125 or c == 93 then -- } ]
                self:pop()
                if self.failed then return false end
                self.want_value = false
                self.key = ""
            end
        end
    end
    return true
end

-- Building documents ------------------------------------------------------------------------------

--- The flat document the reader pages through for a thread. Depth is a '>' gutter on the author line;
-- authors are upper-cased (one face, so case is the only signal left).
-- @tparam string story_title
-- @tparam table comments
-- @tparam table opts { total = comments seen, truncated = bool, has_url = bool }
function Core.threadDocument(story_title, comments, opts)
    opts = opts or {}
    if #comments == 0 then
        if opts.root_paragraphs and #opts.root_paragraphs > 0 then
            return story_title .. "\n\n" .. table.concat(opts.root_paragraphs, "\n\n") .. "\n\nNo comments yet.\n"
        end
        return opts.has_url and "No comments on this one yet.\n" or "No comments yet.\n"
    end
    local parts = { story_title, "\n\n" }
    for _i, paragraph in ipairs(opts.root_paragraphs or {}) do
        parts[#parts + 1] = paragraph
        parts[#parts + 1] = "\n\n"
    end
    for _i, comment in ipairs(comments) do
        if comment.depth > 0 then
            parts[#parts + 1] = string.rep(">", comment.depth) .. " "
        end
        parts[#parts + 1] = comment.author:upper()
        parts[#parts + 1] = "\n\n"
        for _j, paragraph in ipairs(comment.paragraphs) do
            parts[#parts + 1] = paragraph
            parts[#parts + 1] = "\n\n"
        end
    end
    if opts.truncated then
        parts[#parts + 1] = string.format("\nShowing the first %d of %d comments.\n", #comments, opts.total or #comments)
    end
    return table.concat(parts)
end

--- The text the reader draws: the stored document without its first line when that line is just the title
-- (the reader shows the title in its own header). The stored and saved text is untouched.
function Core.displayText(title, text)
    local head = title .. "\n\n"
    if title ~= "" and text:sub(1, #head) == head and #text > #head then return text:sub(#head + 1) end
    return text
end

--- The flat document for an article: its title, a blank line, then paragraphs separated by blank lines.
function Core.articleDocument(title, paragraphs)
    local parts = { title, "\n\n" }
    for _i, p in ipairs(paragraphs) do
        parts[#parts + 1] = p
        parts[#parts + 1] = "\n\n"
    end
    return table.concat(parts)
end

-- Stories -----------------------------------------------------------------------------------------

--- Stories from the `hits` array of an Algolia search response (already decoded). Skips untitled hits.
function Core.storiesFromHits(hits, max)
    local stories = {}
    max = max or Core.MAX_STORIES
    for _i, hit in ipairs(hits or {}) do
        if #stories >= max then break end
        local title = type(hit.title) == "string" and hit.title or ""
        if title ~= "" then
            local url = type(hit.url) == "string" and hit.url or ""
            stories[#stories + 1] = {
                id = tonumber(hit.objectID) or 0,
                title = title,
                url = url,
                author = type(hit.author) == "string" and hit.author or "",
                points = tonumber(hit.points) or 0,
                commentCount = tonumber(hit.num_comments) or 0,
                created = tonumber(hit.created_at_i) or 0,
                -- A story with no link is its own text, which is always readable here.
                mayBeReadable = url == "" or Core.urlCanBeArticle(url),
            }
        end
    end
    return stories
end

--- "5 min ago", "3 h ago", "2 d ago" from a unix time. now defaults to os.time().
function Core.ageText(created, now)
    if not created or created <= 0 then return "" end
    local secs = (now or os.time()) - created
    if secs < 0 then secs = 0 end
    if secs < 90 then return "just now" end
    local mins = math.floor(secs / 60 + 0.5)
    if mins < 60 then return mins .. " min ago" end
    local hours = math.floor(secs / 3600 + 0.5)
    if hours < 48 then return hours .. " h ago" end
    local days = math.floor(secs / 86400 + 0.5)
    if days < 60 then return days .. " d ago" end
    return math.floor(days / 30) .. " mo ago"
end

--- "412 points, 138 comments, 3 h ago, example.com"
function Core.storyMeta(story, now)
    local parts = {}
    parts[#parts + 1] = story.points .. (story.points == 1 and " point" or " points")
    parts[#parts + 1] = story.commentCount .. (story.commentCount == 1 and " comment" or " comments")
    local age = Core.ageText(story.created, now)
    if age ~= "" then parts[#parts + 1] = age end
    local domain = Core.domainOf(story.url)
    if domain ~= "" then parts[#parts + 1] = domain end
    return table.concat(parts, ", ")
end

-- Rows (HackerNewsRows) ---------------------------------------------------------------------------

Core.FRONT, Core.SAVED = "front", "saved"

--- Rows carry the view they were built FOR, so one shelf's titles can never sit over the other's indices.
function Core.newRows()
    return { titles = {}, values = {}, metas = {}, builtFor = Core.FRONT, sourced = false }
end

function Core.rowsStale(rows, view)
    return not rows.sourced or rows.builtFor ~= view
end

function Core.invalidateRows(rows)
    rows.sourced = false
end

--- Fills `rows` from whichever shelf `view` names (Core.FRONT or Core.SAVED).
function Core.buildRows(rows, view, stories, saved, now)
    rows.titles, rows.values, rows.metas = {}, {}, {}
    if view == Core.SAVED then
        for _i, article in ipairs(saved or {}) do
            rows.titles[#rows.titles + 1] = article.title
            rows.values[#rows.values + 1] = ""
            rows.metas[#rows.metas + 1] = Core.savedMeta(article, now)
        end
    else
        for _i, story in ipairs(stories or {}) do
            rows.titles[#rows.titles + 1] = story.title
            rows.values[#rows.values + 1] = tostring(story.commentCount)
            rows.metas[#rows.metas + 1] = Core.storyMeta(story, now)
        end
    end
    rows.builtFor = view
    rows.sourced = true
end

function Core.savedMeta(article, now)
    local age = Core.ageText(article.savedAt, now)
    local domain = Core.domainOf(article.url)
    if domain:find("ycombinator", 1, true) then return age ~= "" and ("Comments, saved " .. age) or "Comments" end
    if age == "" then return domain end
    return (domain ~= "" and (domain .. ", ") or "") .. "saved " .. age
end

Core.UNREACHABLE_HEADLINE = "No luck"
Core.UNREACHABLE_MESSAGE = "Could not reach Hacker News. Saved articles still work."

--- What a list with no rows says, and whether it offers a way to fill itself (action_label).
function Core.emptyState(view, front_failed)
    if view == Core.SAVED then
        return { headline = "Nothing saved yet", message = "Tap Save while you read." }
    end
    if front_failed then
        return { headline = Core.UNREACHABLE_HEADLINE, message = Core.UNREACHABLE_MESSAGE, action_label = "Try again" }
    end
    return { headline = "Not loaded yet", message = "The front page needs a connection. Saved articles do not.",
        action_label = "Load" }
end

-- Saved index (HackerNewsSaved) -------------------------------------------------------------------

Core.SAVED_MAGIC = "hnsaved"
Core.SAVED_VERSION = 2

--- 32-bit FNV-1a of the URL in lowercase hex: the article's id and filename.
function Core.savedIdFor(url)
    local hash = 2166136261
    for i = 1, #url do
        hash = bit.bxor(hash, url:byte(i))
        if hash < 0 then hash = hash + 4294967296 end
        -- hash * 16777619 (= 2^24 + 403) mod 2^32 without losing precision
        hash = (bit.lshift(hash, 24) % 4294967296 + hash * 403) % 4294967296
    end
    return string.format("%08x", hash)
end

--- A thread is saved under its own key: HN's item page, so it never replaces the article.
function Core.savedThreadUrl(story_id)
    return string.format("https://news.ycombinator.com/item?id=%d", story_id)
end

function Core.savedThreadTitle(story_title)
    return "Comments: " .. story_title
end

--- Flattens whitespace and strips tabs and newlines. Used on titles and URLs alike (never alters other chars).
function Core.sanitizeField(text)
    local out = text:gsub("[\t\n\r ]+", " ")
    return trimmed(out)
end

function Core.serializeSavedIndex(articles)
    local out = { string.format("%s %d\n", Core.SAVED_MAGIC, Core.SAVED_VERSION) }
    for _i, a in ipairs(articles) do
        out[#out + 1] = string.format("%s\t%d\t%s\t%s\n", a.id, a.savedAt or 0, Core.sanitizeField(a.title),
            Core.sanitizeField(a.url))
    end
    return table.concat(out)
end

local function splitTabs(row)
    local fields = {}
    local pos = 1
    while true do
        local tab = row:find("\t", pos, true)
        if not tab then
            fields[#fields + 1] = row:sub(pos)
            break
        end
        fields[#fields + 1] = row:sub(pos, tab - 1)
        pos = tab + 1
    end
    return fields
end

--- Parses an index. Returns the list, or nil when the text is not this format at all (or from a newer
-- version, which is left alone). A damaged line is skipped, not fatal.
function Core.parseSavedIndex(text)
    if text:sub(1, #Core.SAVED_MAGIC) ~= Core.SAVED_MAGIC then return nil end
    local nl = text:find("\n", 1, true)
    local header = text:sub(1, (nl or #text + 1) - 1)
    local version = tonumber(header:sub(#Core.SAVED_MAGIC + 1):match("^%s*(%-?%d+)"))
    if not version or version < 1 or version > Core.SAVED_VERSION then return nil end
    local out = {}
    if not nl then return out end
    local pos = nl + 1
    while pos <= #text do
        local e = text:find("\n", pos, true)
        local row = text:sub(pos, (e or #text + 1) - 1):gsub("\r$", "")
        pos = (e or #text) + 1
        if row ~= "" then
            local f = splitTabs(row)
            local idx = 1
            local article = { id = f[idx] or "" }
            idx = idx + 1
            article.savedAt = tonumber(f[idx] or "") or 0
            idx = idx + 1
            -- Version 1 sometimes carried two legacy columns (six in all) and sometimes did not (four).
            -- Count the row rather than trusting the header.
            if version == 1 and #f >= 6 then idx = idx + 2 end
            article.title = f[idx] or ""
            article.url = f[idx + 1] or ""
            if article.id ~= "" and article.title ~= "" then out[#out + 1] = article end
        end
    end
    return out
end

-- Reader helpers ----------------------------------------------------------------------------------

--- Whether a saved title is a saved thread (its title starts "Comments: ").
function Core.isThreadTitle(title)
    return title:sub(1, 10) == "Comments: "
end

return Core
