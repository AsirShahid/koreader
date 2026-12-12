# Button shortcuts plugin

Menu: Tools > Button shortcuts. Triggers: Hold Home, Hold Menu, Hold Page back, Hold Page forward, Both page buttons.
Each opens the standard action chooser. Default: Both page buttons = Full screen refresh. Everything else is unassigned,
so stock behavior is unchanged until you assign something. Also: Hold time (0.5 to 1.5 s, default 0.7), Undo first page turn on combo, Key tester.

Settings: G_reader_settings["buttonshortcuts"] = { hold_time, undo_first_turn, actions = { hold_home, hold_menu, hold_page_back, hold_page_fwd, combo } }.
See the header of main.lua for how key events are intercepted.

## Power button sleeps (PocketBook Verta)

On the Verta (PB635, firmware 6.12) the power button reaches KOReader as the Menu key, so a short press opened KOReader's
menu instead of sleeping (a double press slept, a hold brought up PocketBook's power-off screen). "Power button sleeps"
(on by default on the PB635, off elsewhere) turns a short press (under 1.5 s) into `Device:suspend()`. Holds are left
to the firmware. A press within 3 s of asking for sleep (monotonic time, which stops while asleep) or 1.5 s after a
Resume is ignored, so the wake press cannot send the reader straight back to sleep. Log lines: `ButtonShortcuts POWER ...`.
The key tester also writes each key to the log as `ButtonShortcuts KEY <name> <press|repeat|release> [ms]`.
Test: `tools/crossplay/headless/power_sleep_test.lua`.
