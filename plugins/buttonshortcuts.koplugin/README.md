# Button shortcuts plugin

Menu: Tools > Button shortcuts. Triggers: Hold Home, Hold Menu, Hold Page back, Hold Page forward, Both page buttons, Press both page buttons twice (Hold both page buttons on other readers).
Each opens the standard action chooser. Defaults: Both page buttons = Full screen refresh, Hold Page forward = Rotate
right, Hold Page back = Rotate left, in a book, in the library and in the shelf's apps and games (defaults_rev 3;
before it, Next chapter and Previous chapter, which stay assignable). Hold Home and Hold Menu are unassigned. A hold
is intercepted only where one of its actions can run, so where it cannot the page buttons stay instant.

**A rotation hold belongs to the button.** Page forward and back are named as in portrait: forward is the
right-hand button. While a page hold turns the screen, the hold stays with that physical button in every
orientation, though its page-turn name changes when the screen turns (`Core.holdTrigger`): the right-hand button
always turns right (0, 1, 2, 3, 0) and the left-hand one always left, so holding one button again and again goes
round all four orientations and back. Page turns keep the upper-or-right-button rule below. Holds that do anything
else (chapter jumps) follow the page direction, like page turns.

On the Libra Colour (`holds_turn_by_place`) the direction goes by where the button lies when the turning starts: the
upper or right-hand one turns right, the lower or left-hand one left. While the turning goes on (`Core.TURN_RUN_S`, 8 s,
no page turned) both buttons keep their direction, so one button still goes round all four.
Test: `tools/crossplay/headless/hold_place_test.lua`.

**In a shelf app or game** (a `shelf_screen` on top: Wikipedia, xkcd, the games; `Core.turnableApp`) a page hold
that turns the screen works too: what lies under the app (the library, Bookshelf or the book) is turned the same
way, then the app lays itself out for the new size. Page presses there act on release, as in a book. Menus,
dialogs and other windows are left alone.

**An extra-long hold turns twice.** A button still down 1.5 s (`Core.SECOND_TURN_S`) after its hold turned the
screen turns it once more, the same way: a half turn in one hold, and no third. The wait runs from the first key
repeat that gets through after the turn, so a large book that takes a while to be laid out again does not turn
twice by itself (`Core.secondTurn`). Log line `ButtonShortcuts ROTATION <key> still held ... a second turn`.

**A hold that has run is over.** KOReader discards input while a book is laid out again after a turn, so a button
let go during the turn never sends its release. Its state used to stay behind as held for up to 15 s, and the next
press of a page button (often the same one, under the name the turn gave it) counted as both buttons: a full
refresh in place of the turn. A key whose hold has run is no longer the first key of a pair, and the next hold
that runs clears it. Test: `tools/crossplay/headless/hold_rotate_cases_test.lua`.

Also: Hold time (0.5 to 1.5 s, default 0.7), Undo first page turn on combo,
Home and page buttons navigate, Key tester. On the Verta, Press both page buttons twice = Toggle touch screen (see below).

Settings: G_reader_settings["buttonshortcuts"] = { hold_time, undo_first_turn, nav_keys, defaults_rev, actions = {
hold_home, hold_menu, hold_page_back, hold_page_fwd, combo, hold_combo } }. defaults_rev 2 (CrossPlay 0.3.8) added the chapter
holds and navigation: settings saved before it get them once, and a hold already assigned is kept.
See the header of main.lua for how key events are intercepted.

## Home and page buttons navigate (on by default)

For readers whose only keys are Home, the page buttons and power (the Verta):

| Where | Home | Page forward | Page back |
| --- | --- | --- | --- |
| In a book | close it, go to the home screen (stock) | next page; hold: rotate right (the right-hand button of portrait) | previous page; hold: rotate left (the left-hand button of portrait) |
| The end of a book (Kinda's Before you go page, with CrossPlay) | closes the page; the home screen when the book is finished | on the book's last page: the page comes up and the book is marked finished with that press. On the page: marks the book finished, or closes it when it is finished | undoes a mark made while the page is up; otherwise back to the book's last page |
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

## Toggle touch screen (PocketBook Verta)

**Do not hold both page buttons.** The [Verta manual, page 121](https://support.pocketbook-int.com/fw/635/u/6.12.1004/manual/User_Manual_Verta_EN.pdf#page=121)
reserves a simultaneous 1–2 second hold for force-closing the current application.

- Press the two page buttons together and release promptly. One pair refreshes the display at once, with no
  timer and no wait.
- Start the pair again within 1 second to toggle touch instead. Repeat to turn it back on. The Verta uses
  the saved `hold_combo` assignment for this double press, preserving custom actions and cleared assignments.
  A pair that was held a little too long still refreshes when released (only the firmware enforces the force-close).
- Ordinary page presses and single-button chapter holds are unchanged. With no second action, the first pair
  acts immediately. The button shortcut filters touch gestures inside KOReader, without turning the panel off.
  This choice persists across lock and wake, but resets on restart.
- **Never stranded.** The buttons are not affected. Touch is only turned off while some button trigger holds the action
  (otherwise the notice says to assign it first), the panel is turned on whenever KOReader exits or goes to the
  background (the firmware's own screens), and a start of KOReader always starts with touch on (the choice is kept in
  memory only, so a restart or crash recovers).
Test: `tools/crossplay/touchtoggle/run_e2e.sh`.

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
