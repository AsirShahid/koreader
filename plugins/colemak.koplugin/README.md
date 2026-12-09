# Colemak keyboard plugin

Adds "Colemak (English)" to KOReader's on-screen keyboard layouts. No upstream files are edited.

Letter rows: `q w f p g j l u y ;` / `a r s t d h n e i o` / `z x c v b k m`.
Comma sits next to the period key on the bottom row. Shift, Sym, globe, arrows and popups work as on the English keyboard.
The Sym layers keep the English positions on purpose.

Choose it: Settings (gear) > Device > Keyboard > Keyboard layouts, tick "Colemak (English) (co)".
Long-press an entry there to make it the default (shown with a star).

## Settings to preset it as the default layout

In `settings.reader.lua` (G_reader_settings):

    ["keyboard_layout"] = "colemak",          -- the layout used right now
    ["keyboard_layout_default"] = "colemak",  -- the default (star)
    ["keyboard_layouts"] = { "colemak", "en" },  -- layouts on the globe key (max 4)

The id is `colemak`. `keyboard_layout` is what is used while "Remember last layout" is on (default).
If the plugin is disabled, KOReader falls back to the English layout.
