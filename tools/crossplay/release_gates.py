"""Release gate for CrossPlay: every logic suite, every e2e folder, every standalone headless test.

    python3 tools/crossplay/release_gates.py OUT_DIR      (4 at a time; about 6 minutes; one log per gate in OUT_DIR)
    ... OUT_DIR --only "e2e news" [--only ...]   just those;   ... OUT_DIR --list   the names

A gate passes on exit code 0, at least one check, no "CHECK ... FAIL" line and a verdict line; suites with a phase
that must fail (controlcentre) are judged by their own "... E2E PASS" line.

Every suite runs on the KOReader named in headless/core.txt, the Verta's (headless/core.sh; CROSSPLAY_CORE=<version>
for another). The first line printed and the gate "core pin" say which, and whether the Verta's own log agrees
(headless/core_check.sh): gates on a KOReader the Verta does not run are red.
"""
import os, re, subprocess as sp, concurrent.futures as cf, pathlib, sys, time

ROOT = pathlib.Path(__file__).resolve().parents[2]
# Absolute: suites hand paths under W to KOReader, which runs from its own folder (run.sh cd's there).
W = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "release-gates").resolve()
W.mkdir(parents=True, exist_ok=True)
T = ROOT / "tools/crossplay"
RUN = T / "headless/run.sh"
TP = pathlib.Path.home() / ".cache/crossplay-headless/thirdparty"


def jobs():
    out = [("core pin", [str(T / "headless/core_check.sh")], {})]
    for s in ["autostart", "battery", "booksync", "core", "devlog", "device", "dns", "history", "input", "light", "meter", "nettime", "news", "quietsync", "search", "swipes", "touchlog", "wifisaver", "x4stats"]:
        out.append(("logic " + s, [str(T / s / "run_test.sh")], {}))
    # The scripts the Kobo switch installs, under busybox sh and a fake Kobo tree.
    out.append(("logic autostart shell", [str(T / "autostart/run_shell_test.sh")], {}))
    out.append(("logic news feed parse", [str(T / "news/run_feed_parse.sh")], {}))
    out.append(("logic shelf core", ["sh", "-c", "for t in tools/crossplay/shelf/tests/*_core_test.lua; do "
                                     "tools/crossplay/shelf/run_core_test.sh \"$t\" || exit 1; done"], {}))
    for n in ["appcontrols", "ambosslist", "autostart", "ambosslistnum", "ambossprogress", "studyreader", "radsseries", "school", "shelfrepaint", "authorline", "bg", "bookmarks", "bookmenu", "books", "booksync", "controlcentre", "corner", "hybrid", "layout", "menus", "meter", "nativewifi",
              "kosyncplace", "listtap", "nav", "news", "quietsync", "reach", "rotation", "search", "shelfpark", "startmenupage", "statsmerge", "statsone", "statsopen", "swipes", "syncall", "touchtoggle", "wakeguard", "wifisaver",
              "x4stats"]:
        out.append(("e2e " + n, [str(T / n / "run_e2e.sh"), str(W / ("e2e-" + n))], {}))
    out.append(("e2e quietsync legacy", [str(T / "quietsync/run_e2e.sh"), str(W / "e2e-legacy")], {"QUIET_OLD": "1"}))
    out.append(("e2e quietsync kobo", [str(T / "quietsync/run_e2e.sh"), str(W / "e2e-quietsync-kobo")], {"QUIET_MODEL": "Kobo_monza"}))
    out.append(("e2e x4stats close", [str(T / "x4stats/run_close_e2e.sh"), str(W / "e2e-x4close")], {}))
    out.append(("e2e core", [str(T / "core/run_e2e.sh"), str(W / "e2e-core")], {}))
    # A book Sync Books replaces keeps a full-size cover in Bookshelf (pinned Kinda + Bookshelf; four KOReader starts).
    out.append(("e2e booksync covers", [str(T / "booksync/run_cover_e2e.sh"), str(W / "e2e-booksync-covers")], {}))
    # Every book of a series Sync replaces is back in its Bookshelf stack after a cut-short read, a restart mid-read,
    # and books an older version left unread (seven KOReader starts).
    out.append(("e2e booksync series", [str(T / "booksync/run_series_e2e.sh"), str(W / "e2e-booksync-series")], {}))
    out.append(("e2e core update", [str(T / "core/run_update_e2e.sh"), str(W / "e2e-core-update")], {}))
    # Sync & update with a release to install: the question first, a real restart, the summary after it.
    out.append(("e2e syncall update", [str(T / "syncall/run_update_e2e.sh"), str(W / "e2e-syncall-update")], {}))
    out.append(("e2e bg exit", [str(T / "bg/run_exit_e2e.sh"), str(W / "e2e-bg-exit")], {}))
    out.append(("e2e light toast", [str(T / "light/run_toast_e2e.sh"), str(W / "e2e-light-toast")], {}))
    for s in ["battery_test", "devhome_test", "devhome_state_test", "home_key_test", "library_corners_test",
              "light_notice_test", "lloyd_epub_test", "page_rotation_test", "power_sleep_test", "sleep_action_test",
              "sleep_trace_test", "start_menu_keys_test", "touch_test", "touch_log_test", "updater_flow_test", "updater_thirdparty_test", "updater_platform_test", "net_colour_ua_test",
              "verta_lock_test", "verta_lock_screen_test", "verta_lock_touch_test", "verta_lock_seethrough_test",
              "verta_lock_longsleep_test", "verta_lock_status_test", "dispatcher_quickmenu_test",
              "devhome_desktop_test", "nativeapp_test", "input_router_test", "hooks_health_test",
              "wallpapers_ship_test", "synced_place_render_test", "dict_scope_test", "dict_fetch_test", "units_hold_test", "hold_page_keys_test", "hold_rotate_test", "hold_place_test", "saves_test", "touch_switch_test", "amboss_pending_test", "amboss_withdrawn_test", "syncall_update_test", "word_hold_test", "swipe_back_test", "shelf_log_test", "names_test", "smoke"]:
        # hooks_health_test, swipe_back_test and shelf_log_test load the pinned Kinda and Bookshelf (thirdparty.sh unpacked them into TP above).
        extra = {"KO_EXTRA_PLUGINS": "%s %s" % (TP / "kinda.koplugin", TP / "bookshelf.koplugin")} if s in ("hooks_health_test", "swipe_back_test", "shelf_log_test") else {}
        out.append(("headless " + s, [str(RUN), str(T / "headless" / (s + ".lua")), str(W / s), "150"], extra))
    # Shelf UI: the folders (pinning, hiding) and the items that talk to the sleep screen or the lock.
    for s in ["shelf_layout_ui_test", "sign_ui_test", "pomodoro_ui_test", "traintracks_ui_test", "wallpapers_fill_ui_test",
              "wallpapers_ui_test", "readingstats_ui_test", "calculator_ui_test", "school_ui_test"]:
        out.append(("shelf " + s, [str(RUN), str(T / "shelf/tests" / (s + ".lua")), str(W / s), "240"], {}))
    out.append(("e2e kobotwin", [str(T / "kobotwin/run_e2e.sh"), str(W / "e2e-kobotwin")], {}))
    # The page buttons at the end of an article on the Libra: finished, then the shelf, whatever opened it.
    out.append(("e2e finish", [str(T / "kobotwin/run_finish.sh"), str(W / "e2e-finish")], {}))
    # A Kobo Libra Colour's screen: the supplied set changed over to colour (and left gray on a gray screen), colour
    # thumbnails; and the sleep screen over a page of a book, portrait and both landscapes, asleep and awake.
    libra = {"KO_SCREEN_W": "1264", "KO_SCREEN_H": "1680"}
    out.append(("shelf wallpapers_colour_ui_test", [str(RUN), str(T / "shelf/tests/wallpapers_colour_ui_test.lua"), str(W / "wallpapers_colour_ui_test"), "240"], libra))
    out.append(("headless wallpaper_sleep_test", [str(RUN), str(T / "headless/wallpaper_sleep_test.lua"), str(W / "wallpaper_sleep_test"), "260"], libra))
    # Colour in the games and apps: hues as bright as the grays, night mode, the colour refresh of what changed only,
    # and a gray screen left as it was.
    # A bright, white light for a picture over an AMBOSS or Rads article, and his own again after it.
    out.append(("headless picture_light_test", [str(RUN), str(T / "headless/picture_light_test.lua"), str(W / "picture_light_test"), "200"], libra))
    # The download box on a panel whose "fast" refresh cannot draw gray (the Libra), kept as such a panel shows it.
    out.append(("headless meter_panel_test", [str(RUN), str(T / "headless/meter_panel_test.lua"), str(W / "meter_panel_test"), "150"], libra))
    out.append(("shelf app_colour_ui_test", [str(RUN), str(T / "shelf/tests/app_colour_ui_test.lua"), str(W / "app_colour_ui_test"), "240"], libra))
    # Wikipedia: install over a local fake pack host (port 18118), the sizes between the essentials and everything
    # in portrait and turned, search, the held backspace, an article kept in place across a turn and a text size.
    # Uses the committed fixture packs.
    out.append(("shelf wikipedia_ui_test", [str(RUN), str(T / "shelf/tests/wikipedia_ui_test.lua"), str(W / "wikipedia_ui_test"), "300"], {}))
    # Wikipedia from a book: the highlight menu and the dictionary read the pack on the device, Wi-Fi or not.
    out.append(("shelf wikipedia_lookup_test", [str(RUN), str(T / "shelf/tests/wikipedia_lookup_test.lua"), str(W / "wikipedia_lookup_test"), "200"], {}))
    # Held page buttons: over a shelf app (also over Bookshelf and over a book), a button let go while the book is
    # laid out again after the turn (its release is lost), and a hold kept down for a second turn.
    out.append(("headless hold_rotate_cases_test", [str(RUN), str(T / "headless/hold_rotate_cases_test.lua"), str(W / "hold_rotate_cases"), "260"],
                {"KO_EXTRA_PLUGINS": str(TP / "bookshelf.koplugin")}))
    # A book first opened before the Dec 15 default keeps partial rendering on in its own settings, and a turn of the
    # screen then starts KOReader's background rendering and the seamless reload that moves the text (item 179). The
    # control run shows the fixture does that with the step switched off; the other run is the step as shipped.
    out.append(("headless partial_book_test control", [str(RUN), str(T / "headless/partial_book_test.lua"), str(W / "partial_book_control"), "240"],
                {"PARTIAL_PHASE": "control"}))
    out.append(("headless partial_book_test", [str(RUN), str(T / "headless/partial_book_test.lua"), str(W / "partial_book"), "240"], {}))
    # Kinda's toolbar counts pages as the status bar does: a hidden glossary after an article is not part of it (item 182).
    # The control run has the wrap taken off and must show the whole file's count; the other is as shipped.
    kinda_only = {"KO_EXTRA_PLUGINS": str(TP / "kinda.koplugin")}
    out.append(("headless toolbar_flow_test control", [str(RUN), str(T / "headless/toolbar_flow_test.lua"), str(W / "toolbar_flow_control"), "200"],
                dict(kinda_only, FLOW_PHASE="control")))
    out.append(("headless toolbar_flow_test", [str(RUN), str(T / "headless/toolbar_flow_test.lua"), str(W / "toolbar_flow"), "200"], kinda_only))
    # A table row taller than a page is split by the engine at a pixel, and a line is cut at the page break (item 181).
    # The control run has the switch off and must show cut lines; the other is the articles as shipped.
    out.append(("headless article_tables_test control", [str(RUN), str(T / "headless/article_tables_test.lua"), str(W / "article_tables_control"), "300"],
                {"TABLES_PHASE": "control"}))
    out.append(("headless article_tables_test", [str(RUN), str(T / "headless/article_tables_test.lua"), str(W / "article_tables"), "300"], {}))
    out.append(("headless shelf_tweaks_test", [str(RUN), str(T / "headless/shelf_tweaks_test.lua"), str(W / "shelf_tweaks"), "90"],
                {"KO_EXTRA_PLUGINS": str(TP / "bookshelf.koplugin")}))
    # Bookshelf's Reading streak card and Reading Stats count the same days (item 197).
    out.append(("headless streak_card_test", [str(RUN), str(T / "headless/streak_card_test.lua"), str(W / "streak_card"), "90"],
                {"KO_EXTRA_PLUGINS": str(TP / "bookshelf.koplugin")}))
    # HOOPS after a post lands back over what it was opened from (Bookshelf, the file browser's folder).
    out.append(("headless news_return_test", [str(RUN), str(T / "headless/news_return_test.lua"), str(W / "news_return"), "150"],
                {"KO_EXTRA_PLUGINS": str(TP / "bookshelf.koplugin")}))
    return out


def run(job):
    i, (label, cmd, extra) = job
    env = dict(os.environ, KO_DISPLAY=":" + str(300 + i), HYBRID_DISPLAY=str(400 + i), SHELFPARK_DISPLAY=str(450 + 2 * i),
               NAV_DISPLAY=str(520 + i), CC_DISPLAY=str(560 + i), REACH_DISPLAY=str(600 + i), BOOKS_DISPLAY=str(640 + i),
               SM_PAGE_DISPLAY=str(740 + i), LISTTAP_DISPLAY=str(860 + 2 * i), STATSONE_DISPLAY=str(1100 + 2 * i), STATSMERGE_DISPLAY=str(1400 + i), STATSOPEN_DISPLAY=str(1500 + 3 * i),
               BGEXIT_DISPLAY=":" + str(680 + i), AMBOSSLIST_DISPLAY=str(1900 + 2 * i), AMBOSSPROGRESS_DISPLAY=str(2200 + 2 * i), **extra)
    t0 = time.time()
    try:
        p = sp.run(cmd, capture_output=True, env=env, timeout=900, cwd=ROOT)
        text, rc = (p.stdout + p.stderr).decode(errors="replace"), p.returncode
    except sp.TimeoutExpired as e:
        text, rc = ((e.stdout or b"") + (e.stderr or b"")).decode(errors="replace") + "\nTIMEOUT", 124
    (W / (label.replace(" ", "_") + ".log")).write_text(text)
    fails = re.findall(r"^CHECK .* FAIL\b", text, re.M)
    # Suites with a phase that must fail (controlcentre's "orig" run) say so in their own verdict line.
    if re.search(r"^[A-Z0-9 _-]+ E2E PASS\s*$", text, re.M):
        fails = []
    m = re.search(r"(\d+) (?:checks|passed),? 0 failed", text)
    n = int(m[1]) if m else len(re.findall(r"^CHECK .*PASS", text, re.M))
    verdict = re.search(r"^[A-Z0-9 _-]+ PASS\s*$", text, re.M) or m
    ok = rc == 0 and n > 0 and not fails and bool(verdict)
    print("%-34s %4d %s  rc=%s %4.0fs" % (label, n, "pass" if ok else "FAIL", rc, time.time() - t0), flush=True)
    return label, n, ok


def main():
    todo = list(enumerate(jobs()))
    if "--list" in sys.argv:
        print("\n".join(label for _, (label, *_) in todo))
        return 0
    # --only LABEL (repeatable): just those gates, judged the same way. A runner that gives each gate a machine of
    # its own uses it.
    only = [sys.argv[k + 1] for k, a in enumerate(sys.argv[:-1]) if a == "--only"]
    unknown = set(only) - {label for _, (label, *_) in todo}
    if unknown:
        print("no such gate: " + ", ".join(sorted(unknown)))
        return 2
    if only:
        todo = [j for j in todo if j[1][0] in only]
    core = sp.run([str(T / "headless/core_check.sh")], capture_output=True, text=True).stdout.strip().splitlines()
    print("CORE " + " ".join((core[0] if core else "CHECK unknown").split()[1:]), flush=True)
    sp.run([str(T / "thirdparty.sh"), str(TP), str(TP / ".dl")], capture_output=True)
    with cf.ThreadPoolExecutor(4) as pool:
        results = list(pool.map(run, todo))
    bad = [l for l, n, ok in results if not ok]
    print("TOTAL %d checks across %d gates; %d passed; failed: %s" % (sum(n for _, n, ok in results if ok), len(results),
          sum(1 for *_, ok in results if ok), ", ".join(bad) or "none"))
    # A red gate must fail the release, not just be mentioned: this printed "failed: <gate>" and exited 0 on 0.4.3.
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
