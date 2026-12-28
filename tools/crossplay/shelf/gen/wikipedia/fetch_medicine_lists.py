"""Medicine article lists from the English Wikipedia API (read-only, one request at a time, with a contact
User-Agent), for the medicine set of the Verta's Wikipedia pack.

  fetch_medicine_lists.py OUTDIR [only-set ...]

Writes OUTDIR/<set>.txt (one article title a line, underscores as spaces) for each project below, from the article
talk pages (namespace 1) that carry the project's banner. Two kinds of project category:
  SETS     one category holding every tagged talk page ("All WikiProject Medicine pages")
  QUALITY  the project's "<X> articles by quality" category: its members are the class categories
           ("FA-Class neuroscience articles", ...), each holding that class's talk pages, plus the project's
           "Unassessed <x> articles" when there is one
A set is only as good as the project's tagging: an untagged medical article is missed, and a page whose banner says
it is not an article (a redirect, a template, a list) is still listed here and simply has no block in the pack.
"""
import json
import os
import subprocess
import sys
import time

UA = "HermesResearch/1.0 (asirshahid1@gmail.com; personal offline reader pack sizing)"
API = "https://en.wikipedia.org/w/api.php"
SETS = {
    "medicine": "All WikiProject Medicine pages",
    "anatomy": "WikiProject Anatomy articles",
    "pharmacology": "WikiProject Pharmacology articles",
    "microbiology": "WikiProject Microbiology articles",
    "physiology": "WikiProject Physiology articles",
    "dentistry": "WikiProject Dentistry articles",
    "genetics": "WikiProject Genetics articles",
}
QUALITY = {
    "neuroscience": "Neuroscience",
    "neurology": "Neurology",
    "psychiatry": "Psychiatry",
    "radiology": "Radiology",
    "pathology": "Pathology",
    "toxicology": "Toxicology",
}


def get(params):
    # curl over IPv4: this host's IPv6 route to Wikimedia hangs, and urllib waits out its whole timeout on it.
    cmd = ["curl", "-4", "-s", "-m", "40", "-A", UA, "--get", API]
    for k, v in params.items():
        cmd += ["--data-urlencode", f"{k}={v}"]
    for attempt in range(5):
        r = subprocess.run(cmd, capture_output=True, text=True)
        try:
            d = json.loads(r.stdout)
            if "error" in d and d["error"].get("code") == "maxlag":
                time.sleep(5)
                continue
            return d
        except ValueError:
            print("  retry", attempt, r.returncode, r.stdout[:80], flush=True)
            time.sleep(3 * (attempt + 1))
    raise SystemExit("API failed: " + json.dumps(params))


def members(cat, ns, kind="page"):
    """Every member of Category:<cat> in namespace ns (a Talk page for ns 1; the category itself for subcats)."""
    out, cont, n = [], None, 0
    while True:
        p = {"action": "query", "list": "categorymembers", "cmtitle": "Category:" + cat, "cmlimit": "500",
             "cmprop": "title", "format": "json", "maxlag": "5"}
        if kind == "subcat":
            p["cmtype"] = "subcat"
        else:
            p["cmnamespace"] = ns
        if cont:
            p["cmcontinue"] = cont
        d = get(p)
        out += [m["title"] for m in d.get("query", {}).get("categorymembers", [])]
        n += 1
        cont = d.get("continue", {}).get("cmcontinue")
        if not cont:
            return out, n
        time.sleep(0.4)


def talk_titles(cat):
    got, n = members(cat, "1")
    return [t[5:] for t in got if t.startswith("Talk:")], n


def main(out, only):
    os.makedirs(out, exist_ok=True)
    jobs = [(k, [v]) for k, v in SETS.items()]
    for k, x in QUALITY.items():
        jobs.append((k, ["QUALITY", x]))
    for name, spec in jobs:
        if only and name not in only:
            continue
        titles, reqs = [], 0
        if spec[0] == "QUALITY":
            x = spec[1]
            subs, n = members(x + " articles by quality", "14", "subcat")
            reqs += n
            subs.append("Category:Unassessed " + x.lower() + " articles")
            for s in subs:
                got, n = talk_titles(s[len("Category:"):])
                titles += got
                reqs += n
                time.sleep(0.4)
        else:
            titles, reqs = talk_titles(spec[0])
        titles = sorted(set(titles))
        with open(os.path.join(out, name + ".txt"), "w", encoding="utf-8") as f:
            f.write("\n".join(titles) + "\n")
        print(f"{name}: {len(titles)} articles ({reqs} requests)", flush=True)


if __name__ == "__main__":
    main(sys.argv[1], set(sys.argv[2:]))
