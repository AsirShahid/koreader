# Button shortcuts plugin

Menu: Tools > Button shortcuts. Triggers: Hold Home, Hold Menu, Hold Page back, Hold Page forward, Both page buttons.
Each opens the standard action chooser. Defaults: Both page buttons = Full screen refresh, Hold Page forward = Next
chapter, Hold Page back = Previous chapter (start of this chapter when inside one). Hold Home and Hold Menu are
unassigned. A hold is intercepted only where one of its actions can run, so in the library (where Next chapter
cannot) the page buttons stay instant. Also: Hold time (0.5 to 1.5 s, default 0.7), Undo first page turn on combo,
Home and page buttons navigate, Key tester.

Settings: G_reader_settings["buttonshortcuts"] = { hold_time, undo_first_turn, nav_keys, defaults_rev, actions = {
hold_home, hold_menu, hold_page_back, hold_page_fwd, combo } }. defaults_rev 2 (CrossPlay 0.3.8) added the chapter
holds and navigation: settings saved before it get them once, and a hold already assigned is kept.
See the header of main.lua for how key events are intercepted.

## Home and page buttons navigate (on by default)

For readers whose only keys are Home, the page buttons and power (the Verta):

| Where | Home | Page forward | Page back |
| --- | --- | --- | --- |
| In a book | close it, go to the home screen (stock) | next page; hold: next chapter | previous page; hold: chapter start / previous chapter |
| Menu, dialog, contents, Kinda toolbar or Settings on top | its own Home if it has one (Games and apps: back to the library); otherwise Back: up one menu level or close it, the book stays open | that window's own paging | same |
| Kinda Home | stays | open the book being read | open the Library |
| Library (file browser) | the home screen: Kinda Home (Kinda's hook on KOReader's Home) or Bookshelf's top shelf | next page | previous page |
| Bookshelf | its top shelf (Bookshelf's own "go to home screen") | left to Bookshelf (pages) | left to Bookshelf |

Both page buttons together: full refresh everywhere. On Home the page buttons act on release, so the combo still works.
PocketBook firmware takes Home itself until its single press is set to None (Settings > Personalize > Key mapping).
Turned sideways, the button that is physically **higher** turns forward and the lower one back, whichever way you
turn it (in portrait the right-hand one turns forward). With the start menu (hamburger) open, the page buttons walk
its pages instead of the pager arrows at the bottom of the panel: an open folder pages its own flyout. The menu opens
on its last page, so the lower button is the one that pages back through it first. Log lines: `ButtonShortcuts NAV ...`
(including `NAV start menu: page forward|back`), and the first page press after a rotation: `ButtonShortcuts ROTATION ...`.
Test: `tools/crossplay/nav/run_e2e.sh`, `tools/crossplay/headless/page_rotation_test.lua` for the button geometry at
each rotation, and `tools/crossplay/headless/start_menu_keys_test.lua` for the menu paging.

## Power button sleeps (PocketBook Verta)

On the Verta (PB635, firmware 6.12) the power button reaches KOReader as the Menu key, so a short press opened KOReader's
menu instead of sleeping (a double press slept, a hold brought up PocketBook's power-off screen). "Power button sleeps"
(on by default on the PB635, off elsewhere) turns a short press (under 1.5 s) into `Device:suspend()`. Holds are left
to the firmware. A press within 3 s of asking for sleep (monotonic time, which stops while asleep) or 1.5 s after a
Resume is ignored, so the wake press cannot send the reader straight back to sleep. Log lines: `ButtonShortcuts POWER ...`.
The key tester also writes each key to the log as `ButtonShortcuts KEY <name> <press|repeat|release> [ms]`.
Test: `tools/crossplay/headless/power_sleep_test.lua`.

## The Sleep action (PocketBook Verta)

Any trigger (a hold, both page buttons, a gesture, a profile) can run Sleep from KOReader's action chooser (General or
Device). On a PocketBook KOReader's own Sleep action is not a sleep: it ends in `UIManager:suspend()`, whose PocketBook
handler only runs `powerd:beforeSuspend()` (blocks input, broadcasts Suspend) while the screen stays on. On the Verta this
plugin takes the Sleep action (`RequestSuspend`, in its `UIManager.sendEvent` wrapper, so it works with a dialog open too)
and runs the power button's path: `Device:suspend()`, the firmware lock, with the same wake-press guard and the Wi-Fi menu
guard told it is a real sleep. It is also offered where KOReader hides it because `canSuspend` is no. Log lines:
`ButtonShortcuts SLEEP action: sleep`. Hold Menu does nothing while "Power button sleeps" is on (that key is the power
button), so bind Sleep to Hold Home, Hold Page back/forward or Both page buttons.
Test: `tools/crossplay/headless/sleep_action_test.lua`.

## Sleep trace (log)

Every sleep this plugin asks for (power button or the Sleep action) writes one line when KOReader comes back:
`ButtonShortcuts SLEEP trace: <what> asked; locked after <s> s; resumed <s> s later (<n> s on the wall clock, CPU asleep
about <n> s): slept` or `BOUNCED, the CPU never slept`, then the events that reached KOReader meanwhile (keys, gestures,
rotations, with their time). The monotonic clock stops while the CPU sleeps and the wall clock does not, so the difference
says whether it really slept; under 3 s counts as a bounce. `the firmware did not lock within 15 s` means the lock request
was not taken. Test: `tools/crossplay/headless/sleep_trace_test.lua`.
