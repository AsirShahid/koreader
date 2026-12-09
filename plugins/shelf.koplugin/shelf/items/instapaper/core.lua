--[[--
Instapaper: the queue as it sits on the card, the merge that decides what a sync changed, and the
pager that turns a reading position into a page number (and back).

Port of CrossPlay's InstapaperIndex.cpp (host-tests/instapaper/test_index.cpp). Pure Lua: no KOReader
modules, so it runs under plain LuaJIT.

Article fields: id (Instapaper's bookmark_id), hash (Instapaper's change key), sha (the bridge's text
hash), title, domain, saved_at, words, minutes, progress (0..1, top of the viewport over the length),
progress_at, renderable, progress_dirty (position moved here, not sent yet), archive_pending (ARCHIVE
pressed here, not confirmed yet).
]]

local Core = {}

Core.MAGIC = "instapaper"
Core.VERSION = 1
Core.MAX_ARTICLES = 120   -- what the reader holds; keeps the bridge's delete_ids trustworthy
Core.TOKEN_LIMIT = 32     -- hash and sha: alphanumerics only, at most 32 (the bridge's own rule)

local FLAG_RENDERABLE = 1
local FLAG_PROGRESS_DIRTY = 2
local FLAG_ARCHIVE_PENDING = 4

-- Text helpers ---------------------------------------------------------------

--- Alphanumerics only, at most TOKEN_LIMIT of them (hash and sha, written and read back).
function Core.sanitizeToken(text)
    local out = tostring(text or ""):gsub("[^%w]", "")
    -- %w is locale dependent in theory; keep it to ASCII to match the bridge.
    out = out:gsub("[\128-\255]", "")
    return out:sub(1, Core.TOKEN_LIMIT)
end

--- Strips what would break a tab-separated row and collapses whitespace.
function Core.sanitizeField(text)
    local s = tostring(text or ""):gsub("[\t\r\n ]+", " ")
    s = s:gsub("^ ", ""):gsub(" $", "")
    return s
end

function Core.articleFileName(id)
    return string.format("a%d.txt", id)
end

local function clampProgress(v)
    v = tonumber(v) or 0
    if not (v > 0) then return 0 end
    return v > 1 and 1 or v
end
Core.clampProgress = clampProgress

local function toUint(s)
    local n = tonumber(s)
    if not n or n < 0 then return 0 end
    return math.floor(n)
end

-- Index ----------------------------------------------------------------------

--- Header line then one row per article. The title is last: the only free-form column.
function Core.serializeIndex(articles)
    local out = { Core.MAGIC .. "\t" .. Core.VERSION }
    for _i, a in ipairs(articles) do
        if a.id and a.id ~= 0 then
            local flags = 0
            if a.renderable ~= false then flags = flags + FLAG_RENDERABLE end
            if a.progress_dirty then flags = flags + FLAG_PROGRESS_DIRTY end
            if a.archive_pending then flags = flags + FLAG_ARCHIVE_PENDING end
            out[#out + 1] = table.concat({
                string.format("%d", a.id),
                Core.sanitizeToken(a.hash),
                Core.sanitizeToken(a.sha),
                string.format("%d", a.saved_at or 0),
                string.format("%d", a.words or 0),
                string.format("%d", a.minutes or 0),
                string.format("%.4f", clampProgress(a.progress)),
                string.format("%d", a.progress_at or 0),
                string.format("%d", flags),
                Core.sanitizeField(a.domain),
                Core.sanitizeField(a.title),
            }, "\t")
        end
    end
    return table.concat(out, "\n") .. "\n"
end

local function splitTabs(row, n)
    local fields = {}
    local pos = 1
    for _i = 1, n - 1 do
        local tab = row:find("\t", pos, true)
        if not tab then
            fields[#fields + 1] = row:sub(pos)
            pos = #row + 2
        else
            fields[#fields + 1] = row:sub(pos, tab - 1)
            pos = tab + 1
        end
    end
    fields[#fields + 1] = pos <= #row + 1 and row:sub(pos) or ""
    return fields
end

--- Returns the articles, or nil when the text is not this format at all. One damaged row is
-- skipped rather than failing the file.
function Core.parseIndex(text)
    local first = text:find("\n", 1, true)
    if not first then return nil end
    local header = text:sub(1, first - 1)
    if header:sub(1, #Core.MAGIC) ~= Core.MAGIC then return nil end
    local version = tonumber(splitTabs(header, 2)[2]) or 0
    if version < 1 or version > Core.VERSION then return nil end
    local out = {}
    for row in text:sub(first + 1):gmatch("[^\n]+") do
        local f = splitTabs(row, 11)
        local id = math.floor(tonumber(f[1]) or 0)
        if id ~= 0 then
            local flags = toUint(f[9])
            out[#out + 1] = {
                id = id,
                hash = Core.sanitizeToken(f[2]),
                sha = Core.sanitizeToken(f[3]),
                saved_at = toUint(f[4]),
                words = toUint(f[5]),
                minutes = toUint(f[6]),
                progress = clampProgress(f[7]),
                progress_at = toUint(f[8]),
                renderable = flags % 2 >= 1,
                progress_dirty = flags % 4 >= 2,
                archive_pending = flags % 8 >= 4,
                domain = f[10] or "",
                title = f[11] or "",
            }
        end
    end
    return out
end

--- Newest saved first (Instapaper's own unread order).
function Core.sortForQueue(articles)
    -- table.sort is not stable, so break every tie.
    local index = {}
    for i, a in ipairs(articles) do index[a] = i end
    table.sort(articles, function(a, b)
        if a.saved_at ~= b.saved_at then return a.saved_at > b.saved_at end
        if a.id ~= b.id then return a.id > b.id end
        return index[a] < index[b]
    end)
end

--- Rows the queue draws: everything except what is waiting to be archived.
function Core.visible(articles)
    local out = {}
    for _i, a in ipairs(articles) do
        if not a.archive_pending then out[#out + 1] = a end
    end
    return out
end

local function holds(list, id)
    for _i, v in ipairs(list or {}) do
        if v == id then return true end
    end
    return false
end
Core.holds = holds

local function find(list, id)
    for _i, a in ipairs(list) do
        if a.id == id then return a end
    end
    return nil
end
Core.find = find

local function copy(a)
    local c = {}
    for k, v in pairs(a) do c[k] = v end
    return c
end

--- What this reader may claim to hold (rows whose text is on the card).
function Core.composeHave(localList, has_text)
    local out = {}
    for _i, a in ipairs(localList) do
        if holds(has_text, a.id) then out[#out + 1] = a end
    end
    return out
end

--[[--
Folds one sync summary into the local queue (in place). `incoming` is the changed metadata,
`deleted` what Instapaper no longer has unread, `archived` the intents the bridge confirmed,
`has_text` the ids whose text file is on the card now. Returns { download = {ids}, drop = {ids} }.
Progress is resolved by timestamp: the newer stamp wins.
]]
function Core.mergeSummary(localList, incoming, deleted, archived, has_text)
    local plan = { download = {}, drop = {} }

    -- Only what this sync actually claimed had its progress sent.
    for _i, a in ipairs(localList) do
        if holds(has_text, a.id) then a.progress_dirty = false end
    end

    for _i, inc in ipairs(incoming) do
        local existing, at
        for i, a in ipairs(localList) do
            if a.id == inc.id then existing, at = a, i break end
        end
        if not existing then
            local n = copy(inc)
            n.progress_dirty = false
            localList[#localList + 1] = n
            plan.download[#plan.download + 1] = inc.id
        else
            local prev_sha = existing.sha
            local local_progress, local_at = existing.progress, existing.progress_at
            local was_pending = existing.archive_pending
            local n = copy(inc)
            n.progress_dirty = false
            n.archive_pending = was_pending
            if (local_at or 0) > (n.progress_at or 0) then
                n.progress = local_progress
                n.progress_at = local_at
            end
            localList[at] = n
            if n.sha ~= prev_sha then plan.download[#plan.download + 1] = n.id end
        end
    end

    -- A row the index knows and the card does not must be fetched however untouched it looks.
    for _i, a in ipairs(localList) do
        if not holds(has_text, a.id) and not holds(plan.download, a.id) then
            plan.download[#plan.download + 1] = a.id
        end
    end

    local kept = {}
    for _i, a in ipairs(localList) do
        if holds(deleted, a.id) or holds(archived, a.id) then
            plan.drop[#plan.drop + 1] = a.id
        else
            kept[#kept + 1] = a
        end
    end
    for i = #localList, 1, -1 do localList[i] = nil end
    for i, a in ipairs(kept) do localList[i] = a end

    Core.sortForQueue(localList)
    if #localList > Core.MAX_ARTICLES then
        for i = Core.MAX_ARTICLES + 1, #localList do plan.drop[#plan.drop + 1] = localList[i].id end
        for i = #localList, Core.MAX_ARTICLES + 1, -1 do localList[i] = nil end
    end
    -- Do not fetch what is about to lose its file.
    local download = {}
    for _i, id in ipairs(plan.download) do
        if not holds(plan.drop, id) then download[#download + 1] = id end
    end
    plan.download = download
    return plan
end

-- The pager ------------------------------------------------------------------

function Core.maxTopLine(visible_lines, line_count)
    return line_count > visible_lines and line_count - visible_lines or 0
end

function Core.turnedTopLine(top, visible_lines, line_count, delta)
    if visible_lines == 0 then return top end
    local ceiling = Core.maxTopLine(visible_lines, line_count)
    if delta > 0 then
        return top + visible_lines > ceiling and ceiling or top + visible_lines
    end
    return top > visible_lines and top - visible_lines or 0
end

function Core.topLineFor(progress, visible_lines, line_count)
    if not (progress > 0) or line_count == 0 or visible_lines == 0 then return 0 end
    local ceiling = Core.maxTopLine(visible_lines, line_count)
    local clamped = progress > 1 and 1 or progress
    local wanted = math.floor(clamped * line_count)
    return wanted > ceiling and ceiling or wanted
end

function Core.progressFor(top, visible_lines, line_count)
    if line_count == 0 then return 0 end
    if top + visible_lines >= line_count then return 1 end
    return top / line_count
end

--- Page label numbers: derived from where the viewport IS (the last page is clamped).
function Core.pagesFor(top, visible_lines, line_count)
    if visible_lines == 0 or line_count == 0 then return 1, 1 end
    local count = math.floor((line_count + visible_lines - 1) / visible_lines)
    if count == 0 then count = 1 end
    local page
    if top + visible_lines >= line_count then page = count else page = math.floor(top / visible_lines) + 1 end
    if page > count then page = count end
    if page == 0 then page = 1 end
    return page, count
end

-- Row text -------------------------------------------------------------------

function Core.rowTitle(a)
    if a.title ~= "" then return a.title end
    return a.domain ~= "" and a.domain or "Untitled"
end

function Core.rowSubtitle(a)
    return string.format("%d min%s%s", a.minutes or 0, (a.domain or "") ~= "" and ", " or "", a.domain or "")
end

--- "DONE", "37%" or "" (as the queue shows it).
function Core.rowValue(a)
    if a.progress >= 0.995 then return "DONE" end
    if a.progress > 0.01 then return string.format("%d%%", math.floor(a.progress * 100 + 0.5)) end
    return ""
end

-- Text wrapping --------------------------------------------------------------

local function utf8chars(s)
    local out = {}
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do out[#out + 1] = ch end
    return out
end

--[[--
Wraps text to `width` using `measure(str)` (pixel width). Paragraphs are separated by newlines (a blank
line stays a blank line). Returns an array of lines. Words wider than a line are broken between characters.
]]
function Core.wrap(text, width, measure)
    local lines = {}
    local cache = {}
    local function w(s)
        local v = cache[s]
        if not v then v = measure(s); cache[s] = v end
        return v
    end
    local space = w(" ")
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n"):gsub("\t", " ")
    for para in (text .. "\n"):gmatch("(.-)\n") do
        if para:match("^%s*$") then
            lines[#lines + 1] = ""
        else
            local cur, curw = {}, 0
            local function flush()
                lines[#lines + 1] = table.concat(cur, " ")
                cur, curw = {}, 0
            end
            for word in para:gmatch("%S+") do
                local ww = w(word)
                if ww > width then
                    -- Too long for any line: finish this one and break the word by characters.
                    if #cur > 0 then flush() end
                    local piece, piecew = "", 0
                    for _j, ch in ipairs(utf8chars(word)) do
                        local cw = w(ch)
                        if piecew + cw > width and piece ~= "" then
                            lines[#lines + 1] = piece
                            piece, piecew = "", 0
                        end
                        piece = piece .. ch
                        piecew = piecew + cw
                    end
                    cur, curw = { piece }, piecew
                elseif #cur == 0 then
                    cur, curw = { word }, ww
                elseif curw + space + ww <= width then
                    cur[#cur + 1] = word
                    curw = curw + space + ww
                else
                    flush()
                    cur, curw = { word }, ww
                end
            end
            if #cur > 0 then flush() end
        end
    end
    -- Drop trailing blank lines.
    while #lines > 0 and lines[#lines] == "" do lines[#lines] = nil end
    return lines
end

-- Verdict text ---------------------------------------------------------------

--[[--
The sentence a finished sync ends on. `r` = { archived = n (confirmed), positions = n (sent up),
downloaded = n, withheld = n, failed = n, download_failures = n }. Returns title, body.
]]
function Core.verdict(r)
    local body = ""
    local function add(s) body = body == "" and s or (body .. " " .. s) end
    if (r.archived or 0) > 0 or (r.positions or 0) > 0 then
        local s = "Sent up:"
        if r.archived > 0 then s = s .. string.format(" %d archived%s", r.archived, r.positions > 0 and "," or ".") end
        if r.positions > 0 then
            s = s .. string.format(" %d reading position%s.", r.positions, r.positions == 1 and "" or "s")
        end
        add(s)
    end
    add(string.format("%d new or updated.", r.downloaded or 0))
    if (r.withheld or 0) > 0 then add(string.format("%d more next sync.", r.withheld)) end
    if (r.failed or 0) > 0 then add(string.format("%d Instapaper could not prepare.", r.failed)) end
    if (r.download_failures or 0) > 0 then add(string.format("%d did not arrive; sync again.", r.download_failures)) end
    local clean = (r.failed or 0) == 0 and (r.download_failures or 0) == 0
    return clean and "Synced" or "Synced, mostly", body
end

return Core
