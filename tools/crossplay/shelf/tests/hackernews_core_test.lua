-- Pure-logic tests for Hacker News. Ports CrossPlay's host-tests/hackernews (test_hackernews, test_rows,
-- test_saved) onto the Lua core, using the same verbatim live fixtures.
--   tools/crossplay/shelf/run_core_test.sh tools/crossplay/shelf/tests/hackernews_core_test.lua
package.cpath = "./common/?.so;" .. package.cpath
local Core = require("shelf/items/hackernews/core")
local Library = require("shelf/items/hackernews/library")
local F = require("hackernews_fixtures")
local T = require("testlib")

local function eq(got, want, name) T.eq(got, want, name) end

-- Comment tree scanning -----------------------------------------------------------------------------

local function scan(json, chunk, limits)
    local s = Core.CommentScanner(limits)
    local i = 1
    while i <= #json do
        if not s:feed(json:sub(i, i + chunk - 1)) then break end
        i = i + chunk
    end
    return s.comments, s
end

do
    -- The trap, minimised: Algolia sends "children" before "text" at every level.
    local json = [[{"author":"story","children":[{"author":"alice","children":[{"author":"bob","children":[],"text":"bob replies"}],"text":"alice speaks"}],"text":"the story"}]]
    local comments = scan(json, 4096)
    eq(#comments, 2, "ordering: two comments, root story excluded")
    eq(comments[1].author, "alice", "ordering: parent comes first")
    eq(comments[1].depth, 0, "ordering: parent depth 0")
    eq(comments[1].paragraphs[1], "alice speaks", "ordering: parent text filled in later")
    eq(comments[2].author, "bob", "ordering: reply second")
    eq(comments[2].depth, 1, "ordering: reply depth 1")
    eq(comments[2].paragraphs[1], "bob replies", "ordering: reply text")
end

do
    local comments, s = scan(F.kCommentTree, 4096)
    eq(s:totalSeen(), 56, "tree: 56 commenters seen")
    eq(#comments, 56, "tree: 56 comments kept")
    local found_edited, bad, deepest = false, 0, 0
    for _i, c in ipairs(comments) do
        if c.author == "" then bad = bad + 1 end
        if c.depth < 0 or c.depth > Core.MAX_COMMENT_DEPTH then bad = bad + 1 end
        if c.depth > deepest then deepest = c.depth end
        for _j, p in ipairs(c.paragraphs) do
            for _k, leak in ipairs({ "<p>", "<a href", "<pre>", "&#", "&quot;", "\\u", '\\"' }) do
                if p:find(leak, 1, true) then bad = bad + 1 end
            end
        end
        if c.paragraphs[1] and c.paragraphs[1]:sub(1, 8) == "<edited>" then found_edited = true end
    end
    eq(bad, 0, "tree: authors present, depth bounded, no markup or escapes leak")
    T.ok(found_edited, "tree: '&lt;edited&gt;' survives as typed (tags stripped before entities)")
    T.ok(deepest >= 2, "tree: the thread genuinely nests (deepest " .. deepest .. ")")
    local ok = true
    for i = 2, #comments do
        if comments[i].depth > comments[i - 1].depth + 1 then ok = false end
    end
    T.ok(ok, "tree: a reply is always below the comment it answers")
    -- \u2019 in the JSON becomes a real apostrophe; no folding in this port
    local sir
    for _i, c in ipairs(comments) do if c.author == "SirHumphrey" then sir = c end end
    T.ok(sir and sir.paragraphs[1]:find("it\226\128\153s really", 1, true) ~= nil, "tree: \\u2019 decodes to a real curly apostrophe")
end

do
    local whole = scan(F.kCommentTree, #F.kCommentTree + 1)
    local by_byte = scan(F.kCommentTree, 1)
    local odd = scan(F.kCommentTree, 7)
    eq(#by_byte, #whole, "chunks: byte-by-byte count matches")
    eq(#odd, #whole, "chunks: 7-byte count matches")
    local same = true
    for i = 1, #whole do
        if whole[i].author ~= by_byte[i].author or whole[i].depth ~= by_byte[i].depth
            or table.concat(whole[i].paragraphs, "\1") ~= table.concat(by_byte[i].paragraphs, "\1")
            or table.concat(whole[i].paragraphs, "\1") ~= table.concat(odd[i].paragraphs, "\1") then
            same = false
        end
    end
    T.ok(same, "chunks: every chunk size produces identical comments")
    -- a \u escape split at every possible byte
    local split = [[{"author":"s","children":[{"author":"a","children":[],"text":"caf\u00e9 time"}],"text":"x"}]]
    local all_ok = true
    for at = 1, #split - 1 do
        local s = Core.CommentScanner()
        s:feed(split:sub(1, at))
        s:feed(split:sub(at + 1))
        if #s.comments ~= 1 or s.comments[1].paragraphs[1] ~= "caf\195\169 time" then all_ok = false end
    end
    T.ok(all_ok, "chunks: \\u escape survives a split at every byte")
end

do
    local comments, s = scan(F.kCommentTree, 512, { maxComments = 10 })
    eq(#comments, 10, "budget: keeps 10")
    T.ok(s:truncated(), "budget: reports truncation")
    eq(s:totalSeen(), 56, "budget: counting continues past the budget")
    T.ok(comments[1].author ~= "" and #comments[1].paragraphs > 0, "budget: first kept comment has text")
    local all, s2 = scan(F.kCommentTree, 512)
    T.ok(not s2:truncated() and #all == 56, "budget: untruncated when nothing exceeds it")
end

do
    local json = [[{"author":"story","children":[{"author":"alice","options":[{"kind":"noise"},{"kind":"more noise"}],"children":[{"author":"bob","options":[],"children":[],"text":"reply"}],"text":"top"}],"text":"the story"}]]
    local comments, s = scan(json, 4096)
    eq(#comments, 2, "nesting: only children arrays make comments")
    eq(s:totalSeen(), 2, "nesting: seen 2")
    eq(comments[1].depth, 0, "nesting: options arrays do not indent")
    eq(comments[2].depth, 1, "nesting: reply depth 1")
end

do
    local json = [[{"author":"story","children":[{"author":"a","children":[],"text":"]] .. string.rep("x", 4000) ..
        [["},{"author":"b","children":[],"text":"short one"}],"text":"s"}]]
    local comments = scan(json, 256, { maxCommentBytes = 100 })
    eq(#comments, 2, "huge comment: both kept")
    eq(#comments[1].paragraphs[1], 100, "huge comment: clipped to 100 bytes")
    eq(comments[2].author, "b", "huge comment: the next one is untouched")
    eq(comments[2].paragraphs[1], "short one", "huge comment: scan did not desynchronise")
end

do
    local deep = [[{"children":[]] .. string.rep([[{"children":[]], 80)
    local s = Core.CommentScanner()
    T.ok(s:feed(deep) == false, "malformed: nesting past the stack stops the scan")
    local cut = [[{"author":"s","children":[{"author":"a","children":[],"text":"hello"},{"author":"b","chi]]
    local partial = scan(cut, 64)
    T.ok(#partial >= 1 and partial[1].author == "a", "malformed: cut mid-string keeps what was complete")
    eq(#scan("", 16), 0, "malformed: empty")
    eq(#scan("{}", 16), 0, "malformed: {}")
    eq(#scan([[{"children":[]}]], 16), 0, "malformed: no comments")
end

-- Readability gate ----------------------------------------------------------------------------------

eq(Core.proseChars(F.kPdfExtract), 0, "gate: PDF scores 0")
T.ok(not Core.readsAsProse(F.kPdfExtract), "gate: PDF is not prose")
eq(Core.proseChars(F.kTwitterExtract), 0, "gate: Twitter error page scores 0")
T.ok(not Core.readsAsProse(F.kTwitterExtract), "gate: Twitter is not prose")
eq(Core.proseChars(F.kBlogExtract), 1082, "gate: smallest real blog scores exactly 1082")
T.ok(Core.readsAsProse(F.kBlogExtract), "gate: blog is prose")
eq(Core.proseChars(F.kArxivExtract), 1308, "gate: arXiv abstract scores exactly 1308")
T.ok(Core.readsAsProse(F.kArxivExtract), "gate: arXiv is prose")
T.ok(Core.proseChars(F.kBlogExtract) > Core.READABLE_THRESHOLD * 3 / 2, "gate: smallest success clears the bar widely")

do
    local farm = string.rep("* [Some project with a reasonably long name](https://example.com/x)\n", 60)
    T.ok(not Core.readsAsProse(farm), "gate shape: a link farm is not prose")
    T.ok(not Core.readsAsProse(string.rep("## A section title that is quite long indeed and keeps going\n\n", 40)), "gate shape: headings are not prose")
    T.ok(not Core.readsAsProse(string.rep("| a fairly wide cell | another one | and a third to pad the row |\n", 40)), "gate shape: a table is not prose")
    local para = string.rep("x", 220)
    T.ok(not Core.readsAsProse(para), "gate shape: one paragraph is not enough")
    T.ok(Core.readsAsProse(para .. "\n\n" .. para .. "\n\n" .. para), "gate shape: three are")
    T.ok(not Core.readsAsProse(string.rep("A caption under a picture.\n\n", 100)), "gate shape: short captions never add up")
    local cited = string.rep("As [the original paper](https://example.com/paper-one) explains at length, ", 20)
    T.ok(Core.readsAsProse(cited), "gate shape: a paragraph of citations is still a paragraph")
    T.ok(#cited > 3 * Core.proseChars(cited) / 2, "gate shape: scored on words, not bytes")
end

T.ok(not Core.urlCanBeArticle("https://users.wpi.edu/~z/Docs/BradburyStories(1).pdf"), "url: pdf")
T.ok(not Core.urlCanBeArticle("https://twitter.com/gwern/status/2084739205071343837"), "url: twitter")
T.ok(not Core.urlCanBeArticle("https://x.com/someone/status/12345"), "url: x.com")
T.ok(not Core.urlCanBeArticle("https://www.youtube.com/watch?v=abc"), "url: youtube")
T.ok(not Core.urlCanBeArticle("https://example.com/diagram.PNG"), "url: png, any case")
T.ok(not Core.urlCanBeArticle(""), "url: empty")
T.ok(Core.urlCanBeArticle("https://blog.hartwork.org/posts/libexpat-city-of-munich/"), "url: blog")
T.ok(Core.urlCanBeArticle("https://arxiv.org/abs/2602.16763"), "url: arxiv")
T.ok(Core.urlCanBeArticle("https://queue.acm.org/detail.cfm?id=3807963"), "url: acm queue")
T.ok(Core.urlCanBeArticle("https://example.com/article?from=x.pdf"), "url: .pdf in the query does not count")
T.ok(not Core.urlCanBeArticle("https://example.com/paper.pdf?download=1"), "url: query cannot hide a pdf")
eq(Core.domainOf("https://www.example.com:8080/a/b?x=1"), "example.com", "domainOf strips www, port and path")
eq(Core.domainOf(""), "", "domainOf empty")

-- Entities and HN html ------------------------------------------------------------------------------

local function dec(s) return Core.decodeEntities(s) end
eq(dec("It&#x27;s"), "It's", "entity: &#x27;")
eq(dec("&quot;quoted&quot;"), '"quoted"', "entity: &quot;")
eq(dec("https:&#x2F;&#x2F;example.com"), "https://example.com", "entity: &#x2F;")
eq(dec("&gt; quoting you"), "> quoting you", "entity: &gt;")
eq(dec("a &lt; b"), "a < b", "entity: &lt;")
eq(dec("&#65;&#66;"), "AB", "entity: decimal")
eq(dec("&amp;"), "&", "entity: &amp;")
eq(dec("caf&#233;"), "caf\195\169", "entity: latin-1 letter as UTF-8")
-- Real punctuation is kept (the C++ folds these to ASCII for the X4's font; KOReader's fonts draw them).
eq(dec("&#x2014;"), "\226\128\148", "entity: em dash stays an em dash (no fold)")
eq(dec("&#8217;"), "\226\128\153", "entity: curly apostrophe stays")
eq(dec("&#x201C;quoted&#x201D;"), "\226\128\156quoted\226\128\157", "entity: curly quotes stay")
eq(dec("Bj&#246;rn"), "Bj\195\182rn", "entity: accented letters")
eq(dec("&amp;lt;"), "&lt;", "entity: one pass only")
eq(dec("Tom & Jerry"), "Tom & Jerry", "entity: bare ampersand")
eq(dec("&notanentity;"), "&notanentity;", "entity: unknown is left as written")
eq(dec("a & b; c"), "a & b; c", "entity: ampersand far from its semicolon")
eq(dec("100 &"), "100 &", "entity: trailing ampersand")

do
    local p = Core.paragraphsFromHnHtml("Use &lt;p&gt; to break a paragraph.")
    eq(#p, 1, "html: talking about tags is one paragraph")
    eq(p[1], "Use <p> to break a paragraph.", "html: tags stripped before entities decoded")
    local verse = Core.paragraphsFromHnHtml(F.kComment1)
    T.ok(#verse >= 3, "html: real comment splits at <p>")
    eq(verse[1], "Thank you for the quote.  Here is the verse in full\226\128\166", "html: first paragraph, real ellipsis")
    local clean = true
    for _i, para in ipairs(verse) do
        if para:find("<", 1, true) or para:find("&#", 1, true) then clean = false end
    end
    T.ok(clean, "html: no tags or numeric entities remain")
    local linked = Core.paragraphsFromHnHtml(F.kComment2)
    T.ok(#linked > 0, "html: linked comment parses")
    local nohref = true
    for _i, para in ipairs(linked) do
        if para:find("href", 1, true) or para:find("<", 1, true) then nohref = false end
    end
    T.ok(nohref, "html: href never reaches the screen")
    eq(#Core.paragraphsFromHnHtml(""), 0, "html: empty")
    eq(#Core.paragraphsFromHnHtml("<p><p><p>"), 0, "html: tag-only")
    local maths = Core.paragraphsFromHnHtml("if a < b then")
    eq(#maths, 1, "html: unclosed angle bracket is a character")
    eq(maths[1], "if a < b then", "html: unclosed angle bracket text")
end

-- Extractor -------------------------------------------------------------------------------------------

do
    local blog = Core.splitExtractorResponse(F.kBlogExtract)
    T.ok(blog.title:find("libexpat", 1, true) ~= nil, "split: title found")
    T.ok(not blog.body:find("URL Source:", 1, true) and not blog.body:find("Markdown Content:", 1, true), "split: header not in body")
    eq(Core.proseChars(Core.splitExtractorResponse(F.kPdfExtract).body), 0, "split: a PDF's body stays empty")
    local curly = Core.splitExtractorResponse("Title: The \226\128\156best\226\128\157 way \226\128\148 revisited\nMarkdown Content:\nbody")
    eq(curly.title, "The \226\128\156best\226\128\157 way \226\128\148 revisited", "split: title keeps its punctuation")
    local plain = Core.splitExtractorResponse("just some text")
    eq(plain.body, "just some text", "split: no marker keeps everything")
    eq(plain.title, "", "split: no marker, no title")
end

do
    local function one(md, want, name)
        local p = Core.paragraphsFromMarkdown(md)
        eq(#p, 1, name .. " (one paragraph)")
        eq(p[1], want, name)
    end
    one("See [the paper](https://example.com/x) for more.", "See the paper for more.", "markdown: links keep labels")
    one("Before ![a diagram](https://example.com/d.png) after.", "Before  after.", "markdown: images go")
    one("## A heading", "A heading", "markdown: heading")
    one("> quoted line", "quoted line", "markdown: quote")
    one("This is **bold** and *italic* and `code`.", "This is bold and italic and code.", "markdown: emphasis")
    one("* first\n* second", "- first - second", "markdown: bullets keep their shape")
    one("He said \226\128\156it\226\128\153s fine\226\128\157 \226\128\148 and left\226\128\166",
        "He said \226\128\156it\226\128\153s fine\226\128\157 \226\128\148 and left\226\128\166", "markdown: typography is kept")
    one("Written by Bj\195\182rn in a caf\195\169.", "Written by Bj\195\182rn in a caf\195\169.", "markdown: accents")
    local wrapped = Core.paragraphsFromMarkdown("one\nline\n\ntwo")
    eq(#wrapped, 2, "markdown: blank line separates")
    eq(wrapped[1], "one line", "markdown: soft wrap becomes a space")
    eq(wrapped[2], "two", "markdown: second paragraph")
    local paragraphs = Core.paragraphsFromMarkdown(Core.splitExtractorResponse(F.kBlogExtract).body)
    T.ok(#paragraphs > 3, "markdown: real article flattens to paragraphs")
    local clean = true
    for _i, para in ipairs(paragraphs) do
        if para:find("](", 1, true) or para:find("https://", 1, true) then clean = false end
    end
    T.ok(clean, "markdown: no Markdown punctuation or URLs left")
end

-- Documents -------------------------------------------------------------------------------------------

do
    local comments = scan([[{"author":"s","children":[{"author":"alice","children":[{"author":"bob","children":[],"text":"hi<p>there"}],"text":"hello"}],"text":"x"}]], 4096)
    local doc = Core.threadDocument("A story", comments, {})
    eq(doc, "A story\n\nALICE\n\nhello\n\n> BOB\n\nhi\n\nthere\n\n", "thread document: gutter and shouted author")
    eq(Core.threadDocument("A story", {}, { has_url = true }), "No comments on this one yet.\n", "thread document: empty with link")
    eq(Core.threadDocument("A story", {}, {}), "No comments yet.\n", "thread document: empty text post")
    local t = Core.threadDocument("A story", comments, { truncated = true, total = 9 })
    T.ok(t:find("Showing the first 2 of 9 comments.", 1, true) ~= nil, "thread document: truncation note")
    eq(Core.articleDocument("T", { "a", "b" }), "T\n\na\n\nb\n\n", "article document")
    eq(Core.displayText("T", "T\n\na\n\n"), "a\n\n", "displayText drops the repeated title line")
    eq(Core.displayText("T", "No comments yet.\n"), "No comments yet.\n", "displayText leaves other text alone")
    eq(Core.displayText("T", "T\n\n"), "T\n\n", "displayText never empties a document")
    -- An Ask HN post is its own text: the story's text is kept (the C++ drops it).
    local ask = Core.CommentScanner()
    ask:feed([[{"author":"op","children":[{"author":"bob","children":[],"text":"an answer"}],"text":"I know the question may sound dumb<p>but really","title":"Ask HN: x"}]])
    eq(#ask.root_paragraphs, 2, "ask: the story's own text is kept, in paragraphs")
    eq(#ask.comments, 1, "ask: the root story is still not a comment")
    local adoc = Core.threadDocument("Ask HN: x", ask.comments, { root_paragraphs = ask.root_paragraphs })
    eq(adoc, "Ask HN: x\n\nI know the question may sound dumb\n\nbut really\n\nBOB\n\nan answer\n\n", "ask: document shows the story text before the comments")
    eq(Core.threadDocument("Ask HN: x", {}, { root_paragraphs = { "p" } }), "Ask HN: x\n\np\n\nNo comments yet.\n", "ask: text post with no comments")
    local deep = Core.CommentScanner()
    local json = '{"children":[' .. string.rep('{"author":"u","children":[', 8) .. string.rep("]}", 8) .. "]}"
    deep:feed(json)
    local d = 0
    for _i, c in ipairs(deep.comments) do if c.depth > d then d = c.depth end end
    eq(d, Core.MAX_COMMENT_DEPTH, "depth is capped, replies are kept")
end

-- Stories from the real Algolia response ------------------------------------------------------------

do
    local rapidjson = require("rapidjson")
    local data = rapidjson.decode(require("hackernews_front_fixture"))
    local stories = Core.storiesFromHits(data.hits)
    eq(#stories, 5, "front page: 5 stories from the fixture")
    local s = stories[1]
    T.ok(s.id > 0 and s.title ~= "" and s.points >= 0 and s.commentCount >= 0 and s.created > 1e9, "front page: fields parsed")
    local sx = Core.storiesFromHits({ { title = "", objectID = "1" }, { title = "Ask HN: hi", objectID = "42", points = 3, num_comments = 1, created_at_i = 100 } })
    eq(#sx, 1, "front page: untitled hits skipped")
    T.ok(sx[1].url == "" and sx[1].mayBeReadable, "front page: a story with no link is readable (its own text)")
    eq(#Core.storiesFromHits(data.hits, 2), 2, "front page: max respected")
    eq(Core.ageText(1000, 1000 + 30), "just now", "age: just now")
    eq(Core.ageText(1000, 1000 + 600), "10 min ago", "age: minutes")
    eq(Core.ageText(1000, 1000 + 3 * 3600), "3 h ago", "age: hours")
    eq(Core.ageText(1000, 1000 + 3 * 86400), "3 d ago", "age: days")
    eq(Core.storyMeta({ points = 1, commentCount = 2, created = 1000, url = "https://www.example.com/x" }, 1000 + 7200),
        "1 point, 2 comments, 2 h ago, example.com", "story meta line")
end

-- Rows ----------------------------------------------------------------------------------------------

do
    local stories = { { title = "Front story 0", commentCount = 10, points = 1, created = 0, url = "" },
        { title = "Front story 1", commentCount = 11, points = 1, created = 0, url = "" },
        { title = "Front story 2", commentCount = 12, points = 1, created = 0, url = "" } }
    local saved = { { title = "Saved article 0", url = "https://a.com/1", savedAt = 0 },
        { title = "Saved article 1", url = "https://a.com/2", savedAt = 0 } }
    local rows = Core.newRows()
    T.ok(Core.rowsStale(rows, Core.FRONT), "rows: stale before the first build")
    Core.buildRows(rows, Core.FRONT, stories, saved)
    T.ok(not Core.rowsStale(rows, Core.FRONT), "rows: fresh after building for the view")
    T.ok(Core.rowsStale(rows, Core.SAVED), "rows: stale for the other view")
    eq(#rows.titles, 3, "rows: front has the stories")
    eq(rows.titles[3], "Front story 2", "rows: title order")
    eq(rows.values[1], "10", "rows: the comment count")
    Core.buildRows(rows, Core.SAVED, stories, saved)
    eq(#rows.titles, 2, "rows: saved has the shelf")
    eq(rows.titles[1], "Saved article 0", "rows: saved titles")
    eq(#rows.values, #rows.titles, "rows: values in lockstep")
    eq(rows.values[1], "", "rows: saved has no second column")
    Core.buildRows(rows, Core.FRONT, stories, saved)
    Core.invalidateRows(rows)
    T.ok(Core.rowsStale(rows, Core.FRONT), "rows: invalidate forces a rebuild")
    Core.buildRows(rows, Core.FRONT, {}, saved)
    eq(#rows.titles, 0, "rows: a front page that returned nothing is sourced and empty")
    T.ok(not Core.rowsStale(rows, Core.FRONT), "rows: ...and not stale (no fetch loop)")

    local cold, failed, shelf = Core.emptyState(Core.FRONT, false), Core.emptyState(Core.FRONT, true), Core.emptyState(Core.SAVED, false)
    T.ok(cold.headline ~= failed.headline and cold.message ~= failed.message, "empty: cold and failed differ")
    T.ok(shelf.headline ~= cold.headline and shelf.headline ~= failed.headline, "empty: shelf differs")
    eq(failed.headline, Core.UNREACHABLE_HEADLINE, "empty: failed uses the shared headline")
    eq(failed.message, Core.UNREACHABLE_MESSAGE, "empty: failed uses the shared message")
    T.ok(Core.UNREACHABLE_MESSAGE:find("Saved", 1, true) ~= nil, "empty: the unreachable message names the saved shelf")
    T.ok(cold.action_label and failed.action_label, "empty: front page offers a control")
    T.ok(shelf.action_label == nil, "empty: the saved shelf offers none")
    eq(Core.emptyState(Core.SAVED, true).headline, "Nothing saved yet", "empty: saved shelf is never an error")
end

-- Saved index ---------------------------------------------------------------------------------------

do
    eq(Core.savedIdFor("a"), "e40c292c", "fnv1a: known vector for 'a'")
    eq(Core.savedIdFor(""), "811c9dc5", "fnv1a: empty string is the offset basis")
    eq(Core.savedIdFor("foobar"), "bf9cf968", "fnv1a: known vector for 'foobar'")
    eq(Core.savedIdFor("https://example.com/a"), Core.savedIdFor("https://example.com/a"), "id: stable")
    T.ok(Core.savedIdFor("https://example.com/a") ~= Core.savedIdFor("https://example.com/b"), "id: differs")
    T.ok(Core.savedIdFor("https://example.com/ab") ~= Core.savedIdFor("https://example.com/ba"), "id: order matters")
    T.ok(Core.savedIdFor("https://example.com/xy/z") ~= Core.savedIdFor("https://example.com/zy/x"), "id: order matters 2")
    local id = Core.savedIdFor("https://example.com/a")
    T.ok(#id == 8 and id:find("^%x+$") ~= nil, "id: 8 lowercase hex digits")

    local articles = { { id = "aaaa0001", title = "A Story About Things", url = "https://example.com/one", savedAt = 111 },
        { id = "aaaa0002", title = "Another One", url = "https://example.com/two", savedAt = 222 } }
    local parsed = Core.parseSavedIndex(Core.serializeSavedIndex(articles))
    eq(#parsed, 2, "index: round trip count")
    eq(parsed[1].title, "A Story About Things", "index: title")
    eq(parsed[1].url, "https://example.com/one", "index: url")
    eq(parsed[1].savedAt, 111, "index: savedAt")
    eq(parsed[2].title, "Another One", "index: second title")
    eq(#Core.parseSavedIndex(Core.serializeSavedIndex({})), 0, "index: empty library")
    eq(#Core.parseSavedIndex("hnsaved 1\n"), 0, "index: header only")
    eq(#Core.parseSavedIndex("hnsaved 1"), 0, "index: header without newline")
    T.ok(Core.parseSavedIndex("") == nil, "index: empty text is not this format")
    T.ok(Core.parseSavedIndex('{"json": true}') == nil, "index: json is not this format")
    T.ok(Core.parseSavedIndex("some other file entirely\n") == nil, "index: foreign file")
    T.ok(Core.parseSavedIndex("hnsaved 99\nabc\t1\tTitle\thttps://example.com\n") == nil, "index: a newer version is left alone")
    T.ok(Core.parseSavedIndex("hnsaved 0\n") == nil and Core.parseSavedIndex("hnsaved x\n") == nil, "index: bad versions")

    local damaged = "hnsaved 2\n" ..
        "aaaa0001\t1\tKeep Me\thttps://example.com/1\n" ..
        "\tzzz\n" ..
        "broken row with no tabs\n" ..
        "aaaa0002\t2\tAlso Keep Me\thttps://example.com/2\n" ..
        "aaaa0003\t3\n"
    local survivors = Core.parseSavedIndex(damaged)
    T.ok(#survivors == 2 and survivors[1].title == "Keep Me" and survivors[2].title == "Also Keep Me", "index: damaged lines skipped, library kept")

    local nasty = Core.parseSavedIndex(Core.serializeSavedIndex({ { id = "bbbb0001", savedAt = 5,
        title = "Tabbed\tTitle\nWith   Newlines", url = "https://example.com/x" } }))
    eq(nasty[1].title, "Tabbed Title With Newlines", "index: title flattened, cannot swallow the url")
    eq(nasty[1].url, "https://example.com/x", "index: url intact")
    eq(Core.sanitizeField("  padded  "), "padded", "sanitize: pad")
    eq(Core.sanitizeField("a\t\tb"), "a b", "sanitize: tabs")
    eq(Core.sanitizeField("\t\n "), "", "sanitize: all blank")

    -- Mario's real version-1 library had four columns, not six.
    local v1 = "hnsaved 1\n" ..
        "11111111\t1785957276\tCloudflare OS: an open platform\thttps://example.com/a\n" ..
        "22222222\t1785960335\tChanges at Google DeepMind\thttps://example.com/c\n"
    local four = Core.parseSavedIndex(v1)
    eq(#four, 2, "v1 four-column rows parse")
    eq(four[1].title, "Cloudflare OS: an open platform", "v1 four-column title")
    eq(four[2].url, "https://example.com/c", "v1 four-column url")
    local v1six = Core.parseSavedIndex("hnsaved 1\n33333333\t1\t77\t1\tSix column title\thttps://example.com/six\n")
    eq(v1six[1].title, "Six column title", "v1 six-column rows skip the legacy fields")
    eq(v1six[1].url, "https://example.com/six", "v1 six-column url")

    eq(Core.savedThreadUrl(45123001), "https://news.ycombinator.com/item?id=45123001", "thread url")
    T.ok(Core.savedIdFor(Core.savedThreadUrl(45123001)) ~= Core.savedIdFor("https://example.com/a"), "thread key differs from the article's")
    eq(Core.savedThreadTitle("Playa Phone"), "Comments: Playa Phone", "thread title")
    T.ok(Core.isThreadTitle("Comments: x") and not Core.isThreadTitle("Comment x"), "isThreadTitle")
    T.ok(Core.serializeSavedIndex({}):sub(1, 10) == "hnsaved 2\n", "index: written as version 2")
end

-- Library on disk -----------------------------------------------------------------------------------

do
    local lfs = require("libs/libkoreader-lfs")
    local root = os.tmpname()
    os.remove(root)
    local dir = root .. "/hn"
    local lib = Library.new(dir)
    lib:load()
    T.ok(lib:empty(), "library: nothing saved yet is not an error")
    T.ok(lib:save("https://example.com/one", "One", "Body one", 1000), "library: save")
    T.ok(lib:save("https://example.com/two", "Two", "Body two", 2000), "library: save second")
    T.ok(lib:contains("https://example.com/one"), "library: contains")
    T.ok(lib:save("https://example.com/one", "One (retitled)", "Body one v2", 1500), "library: saving again updates one entry")
    eq(#lib.articles, 2, "library: no duplicate")
    local lib2 = Library.new(dir)
    lib2:load()
    eq(#lib2.articles, 2, "library: reloads from the index")
    eq(lib2.articles[1].title, "One (retitled)", "library: updated title persisted")
    eq(lib2:readArticle(lib2.articles[1]), "Body one v2", "library: article text")
    T.ok(not lib2:save("", "x", "y"), "library: an empty url is refused")
    T.ok(lib2:remove("https://example.com/one"), "library: remove")
    T.ok(not lib2:contains("https://example.com/one"), "library: removed")
    T.ok(lfs.attributes(dir .. "/" .. Core.savedIdFor("https://example.com/one") .. ".txt") == nil, "library: file removed after the row")
    T.ok(not lib2:remove("https://example.com/one"), "library: removing twice is false")
    -- A foreign index is left alone.
    local foreign = root .. "/foreign"
    lfs.mkdir(foreign)
    local f = io.open(foreign .. "/saved.tsv", "wb")
    f:write("hnsaved 99\nx\t1\tT\thttps://x\n")
    f:close()
    local lib3 = Library.new(foreign)
    lib3:load()
    lib3:save("https://example.com/new", "New", "text")
    local kept = io.open(foreign .. "/saved.tsv", "rb"):read("*a")
    T.ok(kept:find("hnsaved 99", 1, true) == 1, "library: a newer-version index is not overwritten")

    -- Cache
    local cache = Library.Cache.new(root .. "/cache", { limit = 3 })
    for i = 1, 5 do
        cache:put("thread-" .. i, { title = "Title " .. i, text = "line a\nline b " .. i }, 1000 + i)
        lfs.touch(cache:path("thread-" .. i), 1000 + i, 1000 + i)
    end
    eq(select(1, cache:stats()), 3, "cache: pruned to the limit")
    T.ok(cache:get("thread-1") == nil and cache:get("thread-2") == nil, "cache: oldest entries dropped")
    local e = cache:get("thread-5")
    T.ok(e and e.title == "Title 5" and e.text == "line a\nline b 5" and e.saved == 1005, "cache: round trip keeps title, multi-line text and time")
    cache:put("weird/key: 1", { title = "t", text = "x" })
    T.ok(cache:has("weird/key: 1"), "cache: odd keys become safe file names")
    cache:clear()
    eq(select(1, cache:stats()), 0, "cache: clear")
    os.execute("rm -rf '" .. root .. "'")
end

-- The mirror on crossplay.asir.dev ------------------------------------------------------------------
do
    eq(Core.mirrorArticleUrl(50826306), "https://crossplay.asir.dev/hn/articles/50826306.md", "mirror: article url")
    eq(Core.mirrorThreadUrl(7), "https://crossplay.asir.dev/hn/threads/7.json", "mirror: thread url")
    eq(Core.MIRROR_FOR[Core.FRONT_PAGE_URL], "https://crossplay.asir.dev/hn/front.json", "mirror: the front page is mirrored")
    eq(Core.MIRROR_FOR[Core.LISTS[2].url], nil, "mirror: the other lists are not")
    -- What the front page is read from now is still its own URL; the mirror is looked up by it.
    eq(Core.LISTS[1].url, Core.FRONT_PAGE_URL, "mirror: the list keeps its origin url")
end

T.done()
