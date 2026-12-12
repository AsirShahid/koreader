#!/usr/bin/env python3
"""Test fixture for HOOPS/RSS: a News downloader folder tree of real, openable EPUBs, the feed list with
comments, and each feed's XML (for News downloader's cache), shaped like the Verta's (Dec 11 photo).

    make_fixture.py OUT_DIR    -> OUT_DIR/news/<feed>/<yy-mm-dd_HH-MM_title>.epub, OUT_DIR/feed_config.lua,
                                  OUT_DIR/feeds.lua (url -> xml, for the cache)
"""
import os, re, sys, time, zipfile
from datetime import datetime, timedelta

OUT = sys.argv[1]
NOW = datetime.now().replace(second=0, microsecond=0)

# (url, comment, channel title, [(hours ago, post title)])
FEEDS = [
    ("https://hoops.example/ringer", "HOOPS: The Ringer", "NBA Archives - The Ringer", [
        (2, "The Knicks' Bench Problem Is Not What You Think"), (30, "Ranking Every Second Apron Team: Who Is Stuck?")]),
    ("https://hoops.example/atr", "HOOPS: Above The Rim", "Above the rim", [
        (5, "Why Jalen Brunson's Floater Keeps Getting Better"), (75, "Notes from a Tuesday Night in Oklahoma City"),
        (6, "The Long Read: How Twenty Years of Pick-and-Roll Coverage Changed What Teams Want From a Center, and Why the Answer Keeps Moving")]),
    ("https://hoops.example/lloyd", "HOOPS: Josh Lloyd: Locked On", "Basketball Monster: Josh Lloyd", [
        (8, "Waiver Wire: Week 8 Pickups You Need Right Now"), (52, "Trade Targets: Buy Low on These Five")]),
    ("https://hoops.example/poetry", "HOOPS: Basketball Poetry", "Basketball Poetry", [(14, "Ode to the Corner Three")]),
    ("https://hoops.example/kfs", "HOOPS: Knicks Film School", "Knicks Film School", [
        (3, "Film Study: How Mitchell Robinson Changes the Defense"), (99, "Mailbag: Is the Rotation Too Short?")]),
    ("https://hoops.example/podcast", "HOOPS: Josh Lloyd's BBM notes (private)",
     "Locked On Fantasy Basketball \u2013 Daily NBA Fantasy Basketball Podcast", [(20, "Episode 412: Streaming Centers")]),
    ("https://hoops.example/desk", "HOOPS: NBA desk (private)", "NBA desk", [(1, "Thursday Desk: Injuries, Lines and Late Scratches")]),
    ("https://rss.example/xkcd", "xkcd", "xkcd.com", [(10, "Orbital Mechanics"), (60, "Unit Conversion")]),
    ("https://rss.example/hn", "Hacker News front page (150+ points)", "Hacker News: Front Page", [
        (4, "Show HN: I Rebuilt My E-Reader's Launcher in Lua"), (12, "Why SQLite Is Still Fast Enough")]),
]


def safe(name):
    # util.getSafeFilename on vfat: these characters become "_".
    return re.sub(r'[\\/:*?"<>|]', "_", name)


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def epub(path, title):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" '
                   'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile '
                   'full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("OEBPS/content.opf", f'''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="id" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>{esc(title)}</dc:title>
    <dc:publisher>KOReader test</dc:publisher>
    <dc:identifier id="id">{esc(title)}</dc:identifier>
    <dc:language>en</dc:language>
  </metadata>
  <manifest><item id="c" href="content.html" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="c"/></spine>
</package>''')
        body = "".join(f"<p>Paragraph {i} of a test post about {esc(title)}.</p>" for i in range(1, 30))
        z.writestr("OEBPS/content.html", f'<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml">'
                   f'<head><title>{esc(title)}</title></head><body><h1>{esc(title)}</h1>{body}</body></html>')


os.makedirs(os.path.join(OUT, "news"), exist_ok=True)
cfg = ["return {"]
feeds_lua = ["return {"]
for url, comment, channel, posts in FEEDS:
    folder = os.path.join(OUT, "news", safe(channel))
    os.makedirs(folder, exist_ok=True)
    for hours, title in posts:
        t = NOW - timedelta(hours=hours)
        name = t.strftime("%y-%m-%d_%H-%M_") + safe(title) + ".epub"
        epub(os.path.join(folder, name), title)
    # The format CrossPlay setup writes on the Verta (crossplay_setup.lua serializeFeeds): the feed's name is a
    # Lua comment after the entry, gone once the file is loaded. A `comment = ...` field here hid that (Dec 11).
    cfg.append(f'  {{ "{url}", limit = 5, download_full_article = false, include_images = false }}, -- {comment}')
    xml = f'<?xml version="1.0"?><rss version="2.0"><channel><title>{esc(channel)}</title><item><title>x</title></item></channel></rss>'
    feeds_lua.append(f'  ["{url}"] = [==[{xml}]==],')
cfg.append("}")
feeds_lua.append("}")
open(os.path.join(OUT, "feed_config.lua"), "w").write("\n".join(cfg) + "\n")
open(os.path.join(OUT, "feeds.lua"), "w").write("\n".join(feeds_lua) + "\n")
print("fixture:", sum(len(p) for *_x, p in FEEDS), "posts in", len(FEEDS), "feeds")
