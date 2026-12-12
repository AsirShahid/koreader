local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

return {
    id = "amboss",
    folder = "apps",
    title = _("AMBOSS"),
    summary = _("Upcoming lecture readings, article requests, Anki proposals, and StarDict updates."),
    open = function(shelf)
        if shelf and shelf.closeFolders then shelf:closeFolders() end
        UIManager:broadcastEvent(Event:new("AmbossOpenApp"))
    end,
}
