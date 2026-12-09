# Button shortcuts plugin

Menu: Tools > Button shortcuts. Triggers: Hold Home, Hold Menu, Hold Page back, Hold Page forward, Both page buttons.
Each opens the standard action chooser. Default: Both page buttons = Full screen refresh. Everything else is unassigned,
so stock behavior is unchanged until you assign something. Also: Hold time (0.5 to 1.5 s, default 0.7), Undo first page turn on combo, Key tester.

Settings: G_reader_settings["buttonshortcuts"] = { hold_time, undo_first_turn, actions = { hold_home, hold_menu, hold_page_back, hold_page_fwd, combo } }.
See the header of main.lua for how key events are intercepted.
