local _ = require("gettext")
-- Study: Anki decks scheduled with FSRS. Port of CrossPlay's Study app (src/apps_local/study).
-- Left out on purpose: the Wi-Fi sync bridge (it signs in to AnkiWeb through a hosted service and pairs with a
-- phone; answers go back to Anki with CrossPlay's replay tool instead) and the X4's custom CJK font files.
return {
    title = _("Study"),
    folder = "apps",
    summary = _("Anki decks with FSRS reviews."),
    screen = "shelf/items/study/screen",
}
