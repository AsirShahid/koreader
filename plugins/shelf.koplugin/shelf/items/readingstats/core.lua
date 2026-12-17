--[[--
Reading Stats: the figures. Port of CrossPlay's ReadingStatsCore (calendar, Tally, titles, words), fed by
KOReader's statistics database instead of CrossPlay's own session log. Pure Lua, no KOReader requires.

A "day" is a count of days since 1970-01-01 in local time (proleptic Gregorian). The database layer (db.lua)
turns KOReader's page_stat_data rows into per-day seconds and into the books whose last page was reached;
this module adds them up exactly as the C++ did: minutes a day, this week (Sunday through today), the daily
streak, the fortnight chart and the books finished this year.
]]

local Core = {}

Core.SECONDS_PER_DAY = 86400
Core.CHART_DAYS = 14
Core.COUNTED_SECONDS = 60     -- a day counts toward the streak once it holds a whole minute
Core.STREAK_WINDOW = 1000     -- how far back the streak can see; past it the screen says 999+
Core.MAX_BOOKS = 400
Core.TITLE_CAPACITY = 128     -- bytes of UTF-8 a title keeps

-- Calendar (Howard Hinnant's civil-from-days; no tables and no os.date) ---------------------------

local floor = math.floor

function Core.daysFromCivil(year, month, day)
    if month <= 2 then year = year - 1 end
    local era = floor(year / 400)
    local yoe = year - era * 400
    local mp = month + (month > 2 and -3 or 9)
    local doy = floor((153 * mp + 2) / 5) + day - 1
    local doe = yoe * 365 + floor(yoe / 4) - floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

function Core.civilFromDays(days)
    days = days + 719468
    local era = floor(days / 146097)
    local doe = days - era * 146097
    local yoe = floor((doe - floor(doe / 1460) + floor(doe / 36524) - floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + floor(yoe / 4) - floor(yoe / 100))
    local mp = floor((5 * doy + 2) / 153)
    local day = doy - floor((153 * mp + 2) / 5) + 1
    local month = mp < 10 and mp + 3 or mp - 9
    local year = yoe + era * 400 + (month <= 2 and 1 or 0)
    return year, month, day
end

--- 0 = Sunday ... 6 = Saturday (the fork's calendars run Sunday first).
function Core.weekday(days)
    return (days + 4) % 7
end

function Core.yearOf(days)
    local y = Core.civilFromDays(days)
    return y
end

--- "2026-11-18" -> day number, or nil.
function Core.parseDay(s)
    if type(s) ~= "string" then return nil end
    local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then return nil end
    return Core.daysFromCivil(tonumber(y), tonumber(m), tonumber(d))
end

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local WEEKDAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
local LETTERS = { "S", "M", "T", "W", "T", "F", "S" }

--- "12 Mar"
function Core.formatDay(day)
    local _y, m, d = Core.civilFromDays(day)
    return string.format("%d %s", d, MONTHS[m])
end

function Core.dayOfMonth(day)
    local _y, _m, d = Core.civilFromDays(day)
    return d
end

function Core.weekdayLetter(day) return LETTERS[Core.weekday(day) + 1] end
function Core.weekdayName(day) return WEEKDAYS[Core.weekday(day) + 1] end

-- Tally ------------------------------------------------------------------------------------------

local Tally = {}
Tally.__index = Tally
Core.Tally = Tally

--- `today` is a day number.
function Core.newTally(today)
    return setmetatable({ today = today, seconds = {}, sessions = 0, books_ = {}, by_book = {}, settled = false }, Tally)
end

--- Adds reading time to a day. Days in the future or older than the window are ignored.
function Tally:addDay(day, secs)
    local ago = self.today - day
    if ago < 0 or ago >= Core.STREAK_WINDOW then return end
    secs = math.min(math.max(secs, 0), Core.SECONDS_PER_DAY)
    self.sessions = self.sessions + 1
    self.seconds[ago] = math.min((self.seconds[ago] or 0) + secs, Core.SECONDS_PER_DAY)
end

--- Adds a finished book (the first time it was finished in `day`). Only this calendar year counts; a book
--- finished twice this year shows its first date. `article`: it is an article, not a book (Core.isArticle).
function Tally:addFinished(day, book, title, article)
    if day > self.today or Core.yearOf(day) ~= Core.yearOf(self.today) then return end
    local have = self.by_book[book]
    if have then
        if day < have.day then
            have.day = day
            have.title = title
        end
        return
    end
    if #self.books_ >= Core.MAX_BOOKS then return end
    local b = { day = day, book = book, title = title, article = article and true or false }
    self.by_book[book] = b
    self.books_[#self.books_ + 1] = b
end

--- Orders the books newest first (ties keep the order they were added in).
function Tally:settle()
    for i, b in ipairs(self.books_) do b.order = i end
    table.sort(self.books_, function(a, b)
        if a.day ~= b.day then return a.day > b.day end
        return a.order < b.order
    end)
    self.settled = true
end

function Tally:year() return Core.yearOf(self.today) end
function Tally:books() return self.books_ end

--- How many of them are books and how many are articles.
function Tally:finishedCounts()
    local books, articles = 0, 0
    for _i, b in ipairs(self.books_) do
        if b.article then articles = articles + 1 else books = books + 1 end
    end
    return books, articles
end

--- Seconds read on `day`; 0 outside the window.
function Tally:secondsOn(day)
    local ago = self.today - day
    if ago < 0 or ago >= Core.STREAK_WINDOW then return 0 end
    return self.seconds[ago] or 0
end

function Tally:counted(day) return self:secondsOn(day) >= Core.COUNTED_SECONDS end

--- Sunday through today.
function Tally:weekSeconds()
    local total = 0
    for day = self.today - Core.weekday(self.today), self.today do total = total + self:secondsOn(day) end
    return total
end

--- Consecutive counted days ending today, or yesterday while today has not been read yet.
function Tally:streak()
    local day = self:counted(self.today) and self.today or (self.today - 1)
    local run = 0
    while run < Core.STREAK_WINDOW - 1 and self:counted(day) do
        run = run + 1
        day = day - 1
    end
    return run
end

function Tally:streakAtCap() return self:streak() >= Core.STREAK_WINDOW - 1 end

--- Anything at all in the chart's fortnight.
function Tally:anyInChart()
    for i = 0, Core.CHART_DAYS - 1 do
        if (self.seconds[i] or 0) > 0 then return true end
    end
    return false
end

function Tally:anySession() return self.sessions > 0 end

--- The chart's cells, oldest first (13 days ago ... today).
function Tally:chart()
    local cells = {}
    local week_start = self.today - Core.weekday(self.today)
    for i = 1, Core.CHART_DAYS do
        local day = self.today - (Core.CHART_DAYS - i)
        cells[i] = {
            day = day,
            seconds = self:secondsOn(day),
            letter = Core.weekdayLetter(day),
            date = Core.dayOfMonth(day),
            today = day == self.today,
            this_week = day >= week_start and day <= self.today,
        }
    end
    return cells
end

--- Time spent over the chart's fortnight, split into last week and this week.
function Tally:totals()
    local week_start = self.today - Core.weekday(self.today)
    local all = 0
    for i = 0, Core.CHART_DAYS - 1 do all = all + (self.seconds[i] or 0) end
    return { fortnight = all, week = self:weekSeconds(), before = all - self:weekSeconds(), week_start = week_start }
end

-- Words ------------------------------------------------------------------------------------------

--- "3 hr 20 min", "45 min", "2 hr".
function Core.durationText(seconds)
    local minutes = floor(seconds / 60)
    if minutes < 60 then return string.format("%d min", minutes) end
    if minutes % 60 == 0 then return string.format("%d hr", minutes / 60) end
    return string.format("%d hr %d min", floor(minutes / 60), minutes % 60)
end

--- A bar's number: minutes up to three digits, whole hours past that so it never runs wider than its column.
function Core.barLabel(seconds)
    local minutes = floor(seconds / 60)
    if minutes < 1000 then return tostring(minutes) end
    return string.format("%dh", floor(minutes / 60))
end

function Core.streakText(streak, at_cap)
    if streak <= 0 then return "No streak" end
    if at_cap then return string.format("%d+ day streak", streak) end
    return string.format("%d day streak", streak)
end

--- Axis for the chart: a rounded top (in minutes) and its tick values, always including 0.
--- `peak_seconds` is the tallest bar. At least 60 min tall so a few minutes do not fill the chart.
function Core.axis(peak_seconds)
    local peak_min = math.max(floor(peak_seconds / 60 + 0.9999), 1)
    local steps = { 5, 10, 15, 20, 30, 60, 120, 180, 240, 360, 480, 720, 960, 1440 }
    local step = steps[#steps]
    for _i, s in ipairs(steps) do
        if peak_min <= s * 3 then step = s break end
    end
    local top = math.ceil(peak_min / step) * step
    local ticks = {}
    for v = 0, top, step do ticks[#ticks + 1] = v end
    return { top = top, step = step, ticks = ticks }
end

-- Titles (somebody else's text) ---------------------------------------------------------------------

local function isControl(cp)
    return cp < 0x20 or cp == 0x7F or (cp >= 0x80 and cp <= 0x9F) or cp == 0x2028 or cp == 0x2029
end

local function isInvisible(cp)
    return cp == 0x00AD or cp == 0xFEFF or (cp >= 0x200B and cp <= 0x200F) or (cp >= 0x202A and cp <= 0x202E)
        or (cp >= 0x2060 and cp <= 0x2064) or (cp >= 0x2066 and cp <= 0x2069)
end

-- Strict UTF-8: returns the codepoint and the next index, or nil and index + 1 for a bad byte.
local function nextCodepoint(s, i)
    local lead = s:byte(i)
    if lead < 0x80 then return lead, i + 1 end
    local extra, cp, minimum
    if lead >= 0xC0 and lead < 0xE0 then extra, cp, minimum = 1, lead % 0x20, 0x80
    elseif lead >= 0xE0 and lead < 0xF0 then extra, cp, minimum = 2, lead % 0x10, 0x800
    elseif lead >= 0xF0 and lead < 0xF8 then extra, cp, minimum = 3, lead % 0x08, 0x10000
    else return nil, i + 1 end
    if i + extra > #s then return nil, i + 1 end
    for k = 1, extra do
        local c = s:byte(i + k)
        if c < 0x80 or c >= 0xC0 then return nil, i + 1 end
        cp = cp * 64 + (c % 0x40)
    end
    if cp < minimum or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then return nil, i + 1 end
    return cp, i + extra + 1
end

local function cleaned(raw)
    local out = {}
    local i = 1
    while i <= #raw do
        local at = i
        local cp
        cp, i = nextCodepoint(raw, i)
        if cp and not isInvisible(cp) then
            if isControl(cp) then out[#out + 1] = " " else out[#out + 1] = raw:sub(at, i - 1) end
        end
    end
    local s = table.concat(out)
    s = s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    return s
end

-- The longest prefix of the valid UTF-8 string `s` that is at most n bytes and ends on a character boundary.
local function cutAt(s, n)
    while n > 0 do
        local nb = s:byte(n + 1)
        if nb and nb >= 0x80 and nb < 0xC0 then n = n - 1 else break end
    end
    return s:sub(1, n)
end

local function dropLastChar(s)
    local n = #s
    while n > 0 and s:byte(n) >= 0x80 and s:byte(n) < 0xC0 do n = n - 1 end
    return s:sub(1, math.max(n - 1, 0))
end

--- A book's title as it may be stored and drawn: invalid UTF-8, control and invisible characters out,
--- whitespace collapsed and trimmed; empty falls back to `fallback` (default "Untitled"); more than 128 bytes
--- is cut at a word (or at a character) and ends in "...".
--- Whether a title in the statistics is an article and not a book, from its author as the statistics hold it.
--- An AMBOSS article names AMBOSS as its author, and a post saved by News (HOOPS, RSS) names nobody, which the
--- statistics write as "N/A"; a book names who wrote it. Reading an article to its last page is not finishing a
--- book (Asir, Dec 17, of "6 books finished": "I'd say they were mostly articles"). An article that does name
--- its writer is taken for a book: the statistics hold nothing else to tell them apart by (page counts change
--- with the font).
function Core.isArticle(authors)
    local a = type(authors) == "string" and cleaned(authors):lower() or ""
    return a == "" or a == "n/a" or a == "amboss"
end

--- "2 books finished", "5 articles finished", "1 book, 5 articles finished"; nil when both are 0. `short`: where
--- there is no room for both, the books alone when there are any ("1 book finished").
function Core.finishedText(books, articles, short)
    local b = books == 1 and "1 book" or string.format("%d books", books)
    local a = articles == 1 and "1 article" or string.format("%d articles", articles)
    if books > 0 and articles > 0 and not short then return b .. ", " .. a .. " finished" end
    if books > 0 then return b .. " finished" end
    if articles > 0 then return a .. " finished" end
    return nil
end

function Core.cleanTitle(raw, fallback)
    local s = cleaned(raw and tostring(raw) or "")
    if s == "" then s = cleaned(fallback and tostring(fallback) or "") end
    if s == "" then s = "Untitled" end
    if #s > Core.TITLE_CAPACITY then
        local room = Core.TITLE_CAPACITY - 3
        local cut = cutAt(s, room)
        -- at a word when there is one in the second half and the cut falls inside a word
        local sp = cut:find(" [^ ]*$")
        if sp and sp > room / 2 and s:sub(#cut + 1, #cut + 1) ~= " " then cut = cut:sub(1, sp - 1) end
        s = cut:gsub(" +$", "") .. "..."
    end
    return s
end

--- Title lines for a box: tries `sizes` (an array of font sizes, largest first) and picks the first where
--- the title wraps into at most `max_lines[i]` lines. `measure(size, text)` returns the width of one line.
--- Returns lines, size_index; the last size truncates with "..." if it still does not fit.
function Core.fitTitle(title, width, sizes, max_lines, measure, breaker)
    local lines
    for i, size in ipairs(sizes) do
        lines = breaker(title, width, function(s) return measure(size, s) end)
        if #lines <= max_lines[i] then return lines, i end
    end
    local n = #sizes
    local nm = max_lines[n]
    local limited = {}
    for i = 1, nm do limited[i] = lines[i] end
    local last = limited[nm]
    -- room for the periods
    while #last > 0 and measure(sizes[n], last .. "...") > width do last = dropLastChar(last) end
    limited[nm] = last:gsub(" +$", "") .. "..."
    return limited, n
end

--- Words/character breaking shared with the screens: greedy lines by measured width; a word wider than a
--- line is split at a character boundary.
local UTF8_CHAR = "[%z\1-\127\194-\244][\128-\191]*"
function Core.breakWords(text, maxw, measure)
    local lines = {}
    local cur = ""
    for word in text:gmatch("[^ \t]+") do
        local cand = cur == "" and word or (cur .. " " .. word)
        if measure(cand) <= maxw then
            cur = cand
        else
            if cur ~= "" then lines[#lines + 1] = cur cur = "" end
            if measure(word) <= maxw then
                cur = word
            else
                local piece = ""
                for ch in word:gmatch(UTF8_CHAR) do
                    if piece ~= "" and measure(piece .. ch) > maxw then
                        lines[#lines + 1] = piece
                        piece = ""
                    end
                    piece = piece .. ch
                end
                cur = piece
            end
        end
    end
    if cur ~= "" then lines[#lines + 1] = cur end
    return lines
end

-- The one screen: periods, records, months and a book's pace ------------------------------------------
--
-- `days` is every day with reading, all time: { [day number] = { secs = n, pages = n } }. The Tally above
-- still feeds the headline week, the streak and the fortnight chart; these add what KOReader's own five
-- screens and Kinda's showed (periods, a month at a time, a single book) so one screen can hold them all.

local MONTH_NAMES = { "January", "February", "March", "April", "May", "June", "July", "August", "September",
    "October", "November", "December" }

function Core.monthName(month) return MONTH_NAMES[month] end

--- "Wed 16 Dec 2026"
function Core.formatLongDay(day)
    local y, m, d = Core.civilFromDays(day)
    return string.format("%s %d %s %d", Core.weekdayName(day), d, MONTHS[m], y)
end

--- "16 Dec", or "16 Dec 2025" when the day is not in `this_year`.
function Core.formatDayYear(day, this_year)
    local y, m, d = Core.civilFromDays(day)
    if y == this_year then return string.format("%d %s", d, MONTHS[m]) end
    return string.format("%d %s %d", d, MONTHS[m], y)
end

--- Seconds, pages and counted days (a whole minute or more) from `from` through `to`, both included; nil for
--- an open end.
function Core.sumDays(days, from, to)
    local secs, pages, n = 0, 0, 0
    for day, v in pairs(days or {}) do
        if (not from or day >= from) and (not to or day <= to) then
            secs = secs + (v.secs or 0)
            pages = pages + (v.pages or 0)
            if (v.secs or 0) >= Core.COUNTED_SECONDS then n = n + 1 end
        end
    end
    return secs, pages, n
end

--- The first day of the month `day` is in.
function Core.monthStart(day)
    local y, m = Core.civilFromDays(day)
    return Core.daysFromCivil(y, m, 1)
end

--- Year and month `delta` months away.
function Core.monthShift(year, month, delta)
    local n = year * 12 + (month - 1) + delta
    return floor(n / 12), n % 12 + 1
end

--- The rows of the Totals table, in the order they are shown: today, yesterday, this week (Sunday through
--- today), last week, this month, last month, this year, all time. Each { key, secs, pages, days }.
function Core.periods(days, today)
    local week = today - Core.weekday(today)
    local month = Core.monthStart(today)
    local last_month = Core.monthStart(month - 1)
    local year = Core.daysFromCivil(Core.yearOf(today), 1, 1)
    local spans = {
        { "today", today, today }, { "yesterday", today - 1, today - 1 },
        { "week", week, today }, { "last_week", week - 7, week - 1 },
        { "month", month, today }, { "last_month", last_month, month - 1 },
        { "year", year, today }, { "all", nil, today },
    }
    local out = {}
    for i, s in ipairs(spans) do
        local secs, pages, n = Core.sumDays(days, s[2], s[3])
        out[i] = { key = s[1], from = s[2], to = s[3], secs = secs, pages = pages, days = n }
        out[s[1]] = out[i]
    end
    return out
end

--- All-time records: the best day, the longest run of counted days (the later one on a tie), how many days
--- were read on, the first of them, and the average on a day with reading.
function Core.records(days, today)
    local list = {}
    for day, v in pairs(days or {}) do
        if day <= today and (v.secs or 0) > 0 then list[#list + 1] = day end
    end
    table.sort(list)
    -- first_day: the first day that counts (a whole minute), so it agrees with the calendar and the streak.
    local r = { days_read = 0, total_secs = 0, total_pages = 0, first_day = nil, first_any = list[1] }
    local run, run_from = 0, nil
    local prev
    for _i, day in ipairs(list) do
        local v = days[day]
        r.total_secs = r.total_secs + v.secs
        r.total_pages = r.total_pages + (v.pages or 0)
        if not r.best or v.secs >= r.best.secs then r.best = { day = day, secs = v.secs } end
        if v.secs >= Core.COUNTED_SECONDS then
            r.days_read = r.days_read + 1
            r.first_day = r.first_day or day
            if prev and day == prev + 1 then run = run + 1 else run, run_from = 1, day end
            prev = day
            if not r.longest or run >= r.longest.len then r.longest = { len = run, from = run_from, to = day } end
        end
    end
    r.first_day = r.first_day or r.first_any
    r.avg_read_day = r.days_read > 0 and floor(r.total_secs / r.days_read) or 0
    return r
end

--- A month as the calendar draws it, Sunday first: { year, month, first, last, weeks = { { day or false x 7 } } }.
function Core.monthGrid(year, month)
    local first = Core.daysFromCivil(year, month, 1)
    local ny, nm = Core.monthShift(year, month, 1)
    local last = Core.daysFromCivil(ny, nm, 1) - 1
    local lead = Core.weekday(first)
    local weeks = {}
    local day = first - lead
    while day <= last do
        local row = {}
        for c = 1, 7 do
            row[c] = (day >= first and day <= last) and day or false
            day = day + 1
        end
        weeks[#weeks + 1] = row
    end
    return { year = year, month = month, first = first, last = last, weeks = weeks }
end

--- How dark a calendar day is drawn: 0 nothing, 1 under 15 minutes, 2 under 30, 3 under an hour, 4 an hour or more.
function Core.heat(secs)
    if not secs or secs < Core.COUNTED_SECONDS then return 0 end
    if secs < 15 * 60 then return 1 end
    if secs < 30 * 60 then return 2 end
    if secs < 60 * 60 then return 3 end
    return 4
end

--- "45m", "1h 5m", "2h": a duration for a calendar cell or a table column.
function Core.shortDuration(seconds)
    local minutes = floor((seconds or 0) / 60)
    if minutes < 60 then return string.format("%dm", minutes) end
    if minutes % 60 == 0 then return string.format("%dh", minutes / 60) end
    return string.format("%dh %dm", floor(minutes / 60), minutes % 60)
end

--- "8:05 PM" or "20:05" from minutes after midnight.
function Core.clockText(minutes, twelve_hour)
    local h, m = floor(minutes / 60) % 24, minutes % 60
    if not twelve_hour then return string.format("%d:%02d", h, m) end
    local suffix = h < 12 and "AM" or "PM"
    local h12 = h % 12
    if h12 == 0 then h12 = 12 end
    return string.format("%d:%02d %s", h12, m, suffix)
end

--- The label under an hour of the day in the "when you read" chart: "6 AM" or "06".
function Core.hourLabel(hour, twelve_hour)
    if not twelve_hour then return string.format("%02d", hour) end
    local h12 = hour % 12
    if h12 == 0 then h12 = 12 end
    return string.format("%d %s", h12, hour < 12 and "AM" or "PM")
end

--- Where a book stands. `book` = { secs, read_pages, covered (the share of the book its read pages make up,
--- 0..1), progress (0..1, the place last read) }. Returns { progress, per_page (seconds, or nil), per_hour
--- (pages, or nil), left (seconds, or nil when nothing says) }. The time left is the book's own pace over what
--- is left of it: seconds per share of the book read, times the share still ahead.
function Core.bookPace(book)
    local secs = book.secs or 0
    local progress = math.min(math.max(book.progress or 0, 0), 1)
    local out = { progress = progress }
    local pages = book.read_pages or 0
    if pages > 0 and secs > 0 then
        out.per_page = secs / pages
        out.per_hour = pages * 3600 / secs
    end
    local covered = book.covered or 0
    if secs >= Core.COUNTED_SECONDS and covered > 0 then
        if progress >= 1 then
            out.left = 0
        else
            out.left = floor(secs / math.min(covered, 1) * (1 - progress) + 0.5)
        end
    end
    return out
end

--- Days until a book is done at `daily` seconds of reading a day (the last two weeks' average), or nil.
function Core.daysToFinish(left_secs, daily_secs)
    if not left_secs or left_secs <= 0 or not daily_secs or daily_secs < 60 then return nil end
    return math.max(1, math.ceil(left_secs / daily_secs))
end

--- A chart of the fortnight ending `today` from a days map (a book's page draws that book's days with it).
function Core.chartCells(days, today)
    local cells = {}
    local week_start = today - Core.weekday(today)
    for i = 1, Core.CHART_DAYS do
        local day = today - (Core.CHART_DAYS - i)
        local v = days and days[day]
        cells[i] = {
            day = day,
            seconds = v and v.secs or 0,
            letter = Core.weekdayLetter(day),
            date = Core.dayOfMonth(day),
            today = day == today,
            this_week = day >= week_start and day <= today,
        }
    end
    return cells
end

--- The pages the page buttons walk through, in order: Overview, Calendar, every page of Books, Totals.
function Core.sequence(book_pages)
    local seq = { { tab = "overview" }, { tab = "calendar" } }
    for p = 1, math.max(1, book_pages or 1) do seq[#seq + 1] = { tab = "books", page = p } end
    seq[#seq + 1] = { tab = "totals" }
    return seq
end

--- The page `delta` steps from (tab, page) in that walk; it wraps at both ends.
function Core.stepSequence(seq, tab, page, delta)
    local at = 1
    for i, s in ipairs(seq) do
        if s.tab == tab and (s.page or 1) == (page or 1) then at = i break end
        if s.tab == tab then at = i end
    end
    local to = (at - 1 + delta) % #seq + 1
    return seq[to].tab, seq[to].page or 1
end

return Core