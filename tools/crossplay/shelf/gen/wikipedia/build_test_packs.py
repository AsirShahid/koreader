#!/usr/bin/env python3
"""Builds the small test packs for the Wikipedia tests with tools_local/wikipedia (python3 + the zstd command line).

    python3 build_test_packs.py <out dir>

Lays them out like the pack host (https://packs.ma-r-s.com/wikipedia/):
    <out>/languages.json
    <out>/en/   two tiers (essentials, all), several shards, two title indexes. The 35 articles of the builder's own
                test rows (infobox grids, tables, accents) plus hand-made ones that link to each other, to a missing
                article ("Atlantis" is not in the pack) and to articles that are only in the second tier, and one long
                article (over 24 KB, so every section starts a fresh page).
    <out>/de/   one tier, a copy of the first tier with the German manifest fields (lang, name, facts)
About 700 KB in all, built in a few seconds.
"""
import json
import os
import shutil
import subprocess
import sys

OUT = os.path.abspath(sys.argv[1])
CP = os.environ.get("CROSSPLAY_SRC", os.path.expanduser("~/projects/crosspoint-reader"))
TOOLS = os.path.join(CP, "tools_local", "wikipedia")
sys.path.insert(0, TOOLS)
import pack_format as pf  # noqa: E402

shutil.rmtree(OUT, ignore_errors=True)
os.makedirs(OUT)
base = os.path.join(OUT, "_base")
r = subprocess.run(
    [sys.executable, os.path.join(TOOLS, "build_pack.py"), "--rows", os.path.join(TOOLS, "tests/fixtures/rows.jsonl.gz"),
     "--out", base, "--no-vital", "--snapshot", "2026-05-13"], capture_output=True, text=True)
open(os.path.join(OUT, "build.log"), "w").write(r.stdout + r.stderr)
if r.returncode:
    sys.exit("build_pack.py failed, see build.log")

real = []
p = pf.Pack(base)
for _loc, art in p.iter_articles():
    real.append((art.title, list(art.headings), art.xhtml))
p.close()
real_titles = [t for t, _h, _x in real]


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def link(t, text=None):
    return '<a href="%s">%s</a>' % (esc(t), esc(text or t))


def doc(title, parts):
    return ("<html><body><h1>%s</h1>%s</body></html>" % (esc(title), "".join(parts))).encode("utf-8")


essential_real = real[:14]
later_real = real[14:]

hub = ("Test hub", ["Quick facts", "Where to go", "History"], doc("Test hub", [
    "<p><b>Test hub</b> is the page the tests start from. It links to %s, to %s and to %s.</p>"
    % (link("Second page"), link("Long essay"), link(essential_real[0][0])),
    '<h2 id="s1">Quick facts</h2><table><tr><th>Kind</th><td>Test article</td></tr><tr><th>Links</th><td>%s, %s</td></tr>'
    '<tr><th>Tier</th><td>essentials</td></tr></table>' % (link("Second page"), link("Atlantis")),
    '<h2 id="s2">Where to go</h2><ul><li>%s: only in the second tier.</li><li>%s: not in this pack at all.</li>'
    '<li>%s: the long one.</li></ul>' % (link(later_real[0][0]), link("Atlantis"), link("Long essay")),
    '<h2 id="s3">History</h2><p>%s</p><h3>A subsection</h3><p>Text under a third-level heading, with <i>italics</i> and <b>bold</b>.</p>'
    % " ".join("Sentence %d of the history, long enough to wrap around the page more than once." % i for i in range(1, 8)),
]))
second = ("Second page", ["Back"], doc("Second page", [
    "<p><b>Second page</b> links back to the %s, and on to %s.</p>" % (link("Test hub"), link("Zürich")),
    '<h2 id="s1">Back</h2><p>Go back with the Back button, or follow %s again.</p>' % link("Test hub"),
]))
zurich = ("Zürich", [], doc("Zürich", ["<p><b>Zürich</b> is here to prove that the fold finds accents: type zur.</p>"]))
long_parts = ["<p><b>Long essay</b> is long on purpose: eight sections of prose, so that sections start on fresh pages and "
              "the contents list has something to show. It links to the %s.</p>" % link("Test hub")]
heads = []
for s in range(1, 9):
    name = "Section %d" % s
    heads.append(name)
    long_parts.append('<h2 id="s%d">%s</h2>' % (s, name))
    for k in range(1, 7):
        long_parts.append("<p>Paragraph %d of section %d. %s</p>" % (k, s, (
            "The afternoon light moved slowly across the kitchen table while somebody in the next room read the "
            "newspaper aloud to nobody at all, and the long essay went on about it for a good while. ") * 3))
long_essay = ("Long essay", heads, doc("Long essay", long_parts))
assert len(long_essay[2]) > 24 * 1024, len(long_essay[2])

handmade = [hub, second, long_essay, zurich]
essentials = handmade + essential_real
rest = later_real
articles = essentials + rest

w = pf.PackWriter(os.path.join(OUT, "en"), pack="en", snapshot="2026-05-13",
                  tiers=(("essentials", len(essentials)), ("all", len(articles))), block_target=16384, shard_bytes=60000)
w.train([pf.encode_article(t, h, x) for t, h, x in articles])
for t, h, x in articles:
    w.add_article(t, h, x)
w.add_redirect("Hub", "Test hub")
w.add_redirect("Essay", "Long essay")
w.add_redirect("Zurich", "Zürich")
m = w.finish()

# German: a copy of the first tier with German manifest fields.
src, dst = os.path.join(OUT, "en"), os.path.join(OUT, "de")
shutil.copytree(src, dst)
dm = json.load(open(os.path.join(dst, "manifest.json")))
t0_shards = dm["tiers"][0]["shards"]
dm.update({"pack": "de", "lang": "de", "name": "Deutsch", "facts": "Kurzinfo", "snapshot": "2026-10-10"})
dm["titles"] = dm["titles"][:1]
dm["tiers"] = dm["tiers"][:1]
for s in dm["shards"][t0_shards:]:
    os.remove(os.path.join(dst, s["file"]))
dm["shards"] = dm["shards"][:t0_shards]
os.remove(os.path.join(dst, "titles.1.idx"))
dm["articles"] = dm["tiers"][0]["articles"]
json.dump(dm, open(os.path.join(dst, "manifest.json"), "w"), indent=1)
json.dump([{"code": "en", "name": "English", "dir": ""}, {"code": "de", "name": "Deutsch", "dir": "de"}],
          open(os.path.join(OUT, "languages.json"), "w"))
shutil.rmtree(base)
print("test packs in", OUT, "(%d articles, %d shards, tiers %s)" % (m["articles"], len(m["shards"]), [(t["name"], t["shards"]) for t in m["tiers"]]))
