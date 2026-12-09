#!/usr/bin/env python3
"""Write index.html in a results directory: the check list (PASS/FAIL)
and every screenshot, in the order they were taken.

Visual regression: each screenshot is compared with refs/NAME.png (a
small copy kept in git). Shots that changed by more than REF_TOLERANCE
(mean difference in percent, default 4) are marked and listed first.
UPDATE_REFS=1 replaces the references with this run's shots.

Usage: gallery.py RESULTS_DIR
"""
import html
import os
import sys

out = sys.argv[1]
REFS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "refs")
TOL = float(os.environ.get("REF_TOLERANCE", "4"))
REF_SIZE = (320, 200)


def ref_diff(path, name):
    """Percent difference with the reference, None without one (or PIL)."""
    try:
        from PIL import Image, ImageChops, ImageStat
    except ImportError:
        return None
    ref = os.path.join(REFS, name)
    small = Image.open(path).convert("RGB").resize(REF_SIZE, Image.BILINEAR)
    if os.environ.get("UPDATE_REFS") == "1":
        os.makedirs(REFS, exist_ok=True)
        small.save(ref, optimize=True)
        return 0.0
    if not os.path.exists(ref):
        return None
    old = Image.open(ref).convert("RGB")
    if old.size != small.size:
        return 100.0
    st = ImageStat.Stat(ImageChops.difference(old, small))
    return sum(st.mean) / 3 / 255 * 100
report = os.path.join(out, "report.txt")
lines = open(report, encoding="utf-8", errors="replace").read().splitlines() \
    if os.path.exists(report) else []

shots = [f for f in os.listdir(out) if f.endswith(".png")]
shots.sort(key=lambda f: os.path.getmtime(os.path.join(out, f)))

# moving parts (clock, the Wi-Fi signal, boot frames) are not compared
SKIP = ("00", "wifi-switch-missed")
diffs = {f: (None if f.startswith(SKIP) else ref_diff(os.path.join(out, f), f)) for f in shots}
changed = [f for f in shots if diffs[f] is not None and diffs[f] > TOL]

passed = sum(l.startswith("PASS") for l in lines)
failed = [l for l in lines if l.startswith("FAIL")]


def caption(name):
    base = name[:-4]
    head, _, rest = base.partition("-")
    if rest and head[:2].isdigit():
        base = rest
    return base.replace("-", " ")


def row(l):
    cls = "pass" if l.startswith("PASS") else "fail" if l.startswith("FAIL") else "info"
    return '<li class="%s">%s</li>' % (cls, html.escape(l))


title = os.path.basename(out.rstrip("/"))
parts = [
    "<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\">",
    "<title>Test run %s</title>" % html.escape(title),
    "<style>",
    "body{font:15px/1.4 system-ui,sans-serif;margin:24px;background:#f4f5f2;color:#1d211c}",
    "h1{font-size:22px;margin:0 0 4px}.sum{margin:0 0 20px;font-weight:600}",
    ".ok{color:#2e7d32}.bad{color:#c62828}.chg{outline:3px solid #e66100}",
    ".diff{font-size:12px;color:#666}.diff.hi{color:#e66100;font-weight:700}",
    "ul{list-style:none;padding:0;margin:0 0 28px;columns:2;column-gap:32px}",
    "li{padding:1px 0;break-inside:avoid;font-family:ui-monospace,monospace;font-size:13px}",
    "li.pass{color:#2e7d32}li.fail{color:#c62828;font-weight:700}li.info{color:#666}",
    ".grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(420px,1fr));gap:20px}",
    "figure{margin:0;background:#fff;border-radius:10px;padding:10px;box-shadow:0 1px 3px #0002}",
    "figure img{width:100%;display:block;border-radius:6px}",
    "figcaption{margin-top:6px;font-size:14px}",
    "</style></head><body>",
    "<h1>Test run %s</h1>" % html.escape(title),
    '<p class="sum"><span class="ok">%d passed</span> &middot; '
    '<span class="%s">%d failed</span> &middot; %d screenshots &middot; '
    '<span class="%s">%d changed from the references</span></p>'
    % (passed, "bad" if failed else "ok", len(failed), len(shots),
       "bad" if changed else "ok", len(changed)),
]
if failed:
    parts.append("<h2>Failed</h2><ul>%s</ul>" % "".join(row(l) for l in failed))
parts.append('<h2>Screenshots</h2><div class="grid">')
for f in changed + [s for s in shots if s not in changed]:
    d = diffs[f]
    note = "" if d is None else '<span class="diff%s"> &middot; %.1f%% from the reference</span>' % (
        " hi" if f in changed else "", d)
    parts.append('<figure class="%s"><a href="%s"><img src="%s" loading="lazy" alt=""></a>'
                 '<figcaption>%s%s</figcaption></figure>'
                 % ("chg" if f in changed else "", html.escape(f), html.escape(f),
                    html.escape(caption(f)), note))
parts.append("</div>")
parts.append("<h2>All checks</h2><ul>%s</ul>" % "".join(
    row(l) for l in lines if l.startswith(("PASS", "FAIL"))))
parts.append("</body></html>")

with open(os.path.join(out, "index.html"), "w", encoding="utf-8") as fh:
    fh.write("\n".join(parts))
print(os.path.join(out, "index.html"))
