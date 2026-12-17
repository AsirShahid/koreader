local _ = require("gettext")
return {
    title = _("Reading Stats"),
    folder = "apps",
    summary = _("One screen for your reading: today, the week, your streak, each book, a calendar and all time."),
    screen = "shelf/items/readingstats/screen",
    -- One screen at a time, on the tab asked for (shelf main.lua openReadingStats).
    open = function(shelf) shelf:openReadingStats() end,
}
