#!/usr/bin/env python3
"""Publish an ISO test run on the website (test-results.html).

Usage: ./publish-results.py ISO_RESULTS_DIR [SITE_DIR]

ISO_RESULTS_DIR is an iso-results-* directory written by iso-test.sh; its
installed-results link points at the run.sh results of the installed
system. SITE_DIR defaults to ../gooseberryos.github.io.

Writes:
  SITE_DIR/test-results.html                  the page (header and footer
                                              taken from index.html)
  SITE_DIR/assets/test-results/latest/*.webp  screenshots of this run
                                              (the previous ones removed)
  SITE_DIR/assets/test-results/history.json   one summary line per run

Local paths and the test password are removed from the published text.
"""
import datetime
import html
import json
import os
import re
import shutil
import sys

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
SITE_URL = "https://gooseberryos.github.io"
REPO_URL = "https://github.com/gooseberryos/gooseberry-tests"
SHOT_W = 960
HISTORY_MAX = 30

# screenshots of the installed system that are worth showing: the numbered
# steps and a few named ones; test frames (recordings, crops) are left out
INSTALLED_NAMED = ["overview", "activities", "super-a", "dash-workarea",
                   "dash-web-search", "dock-running"]

CAPTION_WORDS = {"cal": "installer", "iso": "ISO", "wifi": "Wi-Fi",
                 "dash": "dash", "ui": "UI", "dpi": "DPI", "gtk": "GTK"}


def clean(text):
    """Text safe to publish: no local paths, no test password."""
    text = re.sub(r"/(?:var/tmp|tmp|home)/\S*?([^/\s)]+)(?=[\s)]|$)", r"\1", text)
    for secret in filter(None, [os.environ.get("USER_PASS"), "TourBerry26"]):
        text = text.replace(secret, "•••")
    return text


def read_report(path):
    """(header lines, [(ok, name, detail)])"""
    header, checks = [], []
    if not os.path.isfile(path):
        return header, checks
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")
            m = re.match(r"^(PASS|FAIL)  (.*?)(?:  \((.*?)\)?)?$", line)
            if m:
                checks.append((m.group(1) == "PASS", clean(m.group(2)),
                               clean((m.group(3) or "").strip())))
            elif line and not checks and not line.startswith(("Passed:", "Results:")):
                header.append(clean(line))
    return header, checks


def caption(name):
    base = re.sub(r"^\d+[a-z]?\d*-", "", name)
    words = [CAPTION_WORDS.get(w, w) for w in base.split("-")]
    text = " ".join(words)
    return text[:1].upper() + text[1:]


def shot_list(iso_dir, inst_dir):
    out = []
    for f in sorted(os.listdir(iso_dir)):
        if re.match(r"^\d\d.*\.png$", f):
            out.append(("Live system and installer", os.path.join(iso_dir, f)))
    if inst_dir and os.path.isdir(inst_dir):
        files = sorted(os.listdir(inst_dir))
        for f in files:
            stem = f[:-4]
            if not f.endswith(".png") or f.endswith("-status.png"):
                continue
            if re.match(r"^\d\d", f) or stem in INSTALLED_NAMED:
                out.append(("Installed system", os.path.join(inst_dir, f)))
    return out


def convert(src, dst):
    im = Image.open(src).convert("RGB")
    if im.width > SHOT_W:
        im = im.resize((SHOT_W, round(im.height * SHOT_W / im.width)), Image.LANCZOS)
    im.save(dst, "WEBP", quality=72, method=6)
    return im.size


def site_chrome(site):
    """header and footer of index.html, with in-page links made absolute"""
    with open(os.path.join(site, "index.html"), encoding="utf-8") as f:
        idx = f.read()
    header = re.search(r"  <header class=\"site-header\">.*?</header>\n", idx, re.S).group(0)
    footer = re.search(r"  <footer class=\"site-footer\">.*?</footer>\n", idx, re.S).group(0)
    header = header.replace('href="#', 'href="/#')
    header = header.replace('<a href="/test-results.html">',
                            '<a href="/test-results.html" aria-current="page">')
    return header, footer


def checks_html(checks):
    rows = []
    for ok, name, detail in checks:
        cls, label = ("pass", "Pass") if ok else ("fail", "Fail")
        d = f' <span class="detail">{html.escape(detail)}</span>' if detail else ""
        rows.append(f'          <li class="{cls}"><span class="badge">{label}</span>'
                    f'<span>{html.escape(name)}{d}</span></li>')
    return "\n".join(rows)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    iso_dir = os.path.abspath(sys.argv[1])
    site = os.path.abspath(sys.argv[2] if len(sys.argv) > 2
                           else os.path.join(HERE, "..", "gooseberryos.github.io"))
    run_id = os.path.basename(iso_dir).replace("iso-results-", "")
    inst_link = os.path.join(iso_dir, "installed-results")
    inst_dir = os.path.realpath(inst_link) if os.path.exists(inst_link) else None

    iso_head, iso_checks = read_report(os.path.join(iso_dir, "report.txt"))
    # the installed checks come from their own report (iso-test.sh copies
    # only the failures into its report)
    iso_checks = [c for c in iso_checks if not c[1].startswith("installed system:")]
    inst_head, inst_checks = ([], [])
    if inst_dir:
        inst_head, inst_checks = read_report(os.path.join(inst_dir, "report.txt"))

    iso_name = next((re.sub(r"^ISO: ", "", l) for l in iso_head if l.startswith("ISO:")), "")
    iso_vm = next((l[4:] for l in iso_head if l.startswith("VM:")), "")
    inst_vm = next((l[4:] for l in inst_head if l.startswith("VM:")), "")
    version = (re.search(r"gooseberry-os-([\w.~+-]+?)-amd64", iso_name) or [None, ""])[1]
    when = datetime.datetime.strptime(run_id, "%Y%m%d-%H%M%S").astimezone()

    stages = [("Live system and installer", iso_checks, iso_vm),
              ("Installed system", inst_checks, inst_vm)]
    passed = sum(ok for _, cs, _ in stages for ok, _, _ in cs)
    failed = sum(not ok for _, cs, _ in stages for ok, _, _ in cs)

    # screenshots
    out_dir = os.path.join(site, "assets", "test-results", "latest")
    shutil.rmtree(out_dir, ignore_errors=True)
    os.makedirs(out_dir)
    figs = {}
    for stage, src in shot_list(iso_dir, inst_dir):
        name = os.path.basename(src)[:-4]
        prefix = "live-" if stage.startswith("Live") else "installed-"
        dst_name = prefix + name + ".webp"
        try:
            w, h = convert(src, os.path.join(out_dir, dst_name))
        except OSError:
            continue
        figs.setdefault(stage, []).append((dst_name, w, h, caption(name)))

    # history
    hist_path = os.path.join(site, "assets", "test-results", "history.json")
    try:
        with open(hist_path, encoding="utf-8") as f:
            history = json.load(f)
    except (OSError, ValueError):
        history = []
    history = [r for r in history if r.get("id") != run_id]
    history.append({
        "id": run_id, "date": when.strftime("%Y-%m-%d %H:%M"), "version": version,
        "live_passed": sum(ok for ok, _, _ in iso_checks),
        "live_failed": sum(not ok for ok, _, _ in iso_checks),
        "installed_passed": sum(ok for ok, _, _ in inst_checks),
        "installed_failed": sum(not ok for ok, _, _ in inst_checks),
    })
    history.sort(key=lambda r: r["id"])
    history = history[-HISTORY_MAX:]
    with open(hist_path, "w", encoding="utf-8") as f:
        json.dump(history, f, indent=1)
        f.write("\n")

    header, footer = site_chrome(site)
    date_text = f"{when.day} {when.strftime('%B %Y')}, {when.strftime('%H:%M')}"
    total = passed + failed
    state = "pass" if failed == 0 else "fail"
    verdict = ("All checks passed" if failed == 0
               else f"{failed} of {total} checks failed")

    stage_cards = []
    for title, cs, vm in stages:
        p = sum(ok for ok, _, _ in cs)
        fl = len(cs) - p
        st = "pass" if fl == 0 and cs else "fail"
        vm_t = f'<p class="fine">VM: {html.escape(vm)}</p>' if vm else ""
        stage_cards.append(
            f'          <div class="card stage {st}">\n'
            f'            <h3>{html.escape(title)}</h3>\n'
            f'            <p class="big"><strong>{p}</strong> passed · '
            f'<strong>{fl}</strong> failed</p>\n'
            f'            {vm_t}\n'
            f'          </div>')

    fails = [(t, c) for t, cs, _ in stages for c in cs if not c[0]]
    fail_html = ""
    if fails:
        items = "\n".join(
            f'          <li class="fail"><span class="badge">Fail</span><span>'
            f'{html.escape(t)}: {html.escape(n)}'
            + (f' <span class="detail">{html.escape(d)}</span>' if d else "")
            + "</span></li>" for t, (_, n, d) in fails)
        fail_html = (
            '        <h2 id="failures">Open failures</h2>\n'
            '        <p class="section-lead">These checks failed in the latest run. '
            'They are being worked on; the next build is tested again.</p>\n'
            f'        <ul class="results">\n{items}\n        </ul>\n')

    hist_rows = []
    for r in reversed(history):
        lp, lf = r["live_passed"], r["live_failed"]
        ip, inf = r["installed_passed"], r["installed_failed"]
        st = "pass" if lf + inf == 0 else "fail"
        hist_rows.append(
            f'            <tr class="{st}"><td>{html.escape(r["date"])}</td>'
            f'<td>{html.escape(r.get("version") or "")}</td>'
            f'<td>{lp} / {lf}</td><td>{ip} / {inf}</td>'
            f'<td><span class="badge">{"Pass" if st == "pass" else "Fail"}</span></td></tr>')

    gal = []
    for stage in ("Live system and installer", "Installed system"):
        if not figs.get(stage):
            continue
        gal.append(f'        <h3 class="shots-title">{stage}</h3>\n'
                   f'        <div class="shots">')
        for dst, w, h, cap in figs[stage]:
            src = f"/assets/test-results/latest/{dst}"
            gal.append(
                f'          <figure><a href="{src}"><img src="{src}" width="{w}" height="{h}" '
                f'loading="lazy" decoding="async" alt="Test screenshot: {html.escape(cap)}"></a>'
                f'<figcaption>{html.escape(cap)}</figcaption></figure>')
        gal.append("        </div>")

    details = []
    for title, cs, _ in stages:
        details.append(
            f'        <details class="all-checks">\n'
            f'          <summary>{html.escape(title)}: all {len(cs)} checks</summary>\n'
            f'          <ul class="results">\n{checks_html(cs)}\n          </ul>\n'
            f'        </details>')

    desc = (f"Automated test results of Gooseberry OS {version}: {passed} of {total} checks "
            f"passed on the live system, the installer and the installed system.")
    page = f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Test results — Gooseberry OS</title>
  <meta name="description" content="{html.escape(desc)}">
  <link rel="canonical" href="{SITE_URL}/test-results.html">
  <meta name="theme-color" content="#0f1316" media="(prefers-color-scheme: dark)">
  <meta name="theme-color" content="#f7f9f6" media="(prefers-color-scheme: light)">
  <meta name="color-scheme" content="dark light">
  <meta property="og:type" content="website">
  <meta property="og:site_name" content="Gooseberry OS">
  <meta property="og:title" content="Test results — Gooseberry OS">
  <meta property="og:description" content="{html.escape(desc)}">
  <meta property="og:url" content="{SITE_URL}/test-results.html">
  <meta property="og:image" content="{SITE_URL}/assets/img/social.png">
  <meta name="twitter:card" content="summary_large_image">
  <link rel="icon" href="/favicon.ico" sizes="48x48">
  <link rel="icon" href="/assets/img/favicon.svg" type="image/svg+xml">
  <link rel="apple-touch-icon" href="/assets/img/apple-touch-icon.png">
  <link rel="manifest" href="/site.webmanifest">
  <link rel="preload" href="/assets/fonts/Cantarell-VF.otf" as="font" type="font/otf" crossorigin>
  <link rel="stylesheet" href="/assets/css/site.css">
  <script>
    (function () {{
      try {{
        var t = localStorage.getItem('theme');
        if (t === 'light' || t === 'dark') document.documentElement.dataset.theme = t;
      }} catch (e) {{}}
    }})();
  </script>
</head>
<body>
  <a class="skip" href="#main">Skip to content</a>

{header}
  <main id="main">
    <section class="section results-page">
      <div class="wrap">
        <h1>Test results</h1>
        <p class="section-lead">Every Gooseberry OS image is tested automatically in a
        virtual machine (KVM): the boot menu, the live session, a full install with the
        installer, then the installed system from its first boot to logout. This page
        shows the latest run, so you can follow the progress.</p>

        <div class="verdict {state}">
          <p class="verdict-main">{verdict}</p>
          <p class="fine">{html.escape(date_text)} {html.escape(when.strftime("%Z"))} · {html.escape(iso_name or "ISO image")}</p>
        </div>

        <div class="cards stages">
{chr(10).join(stage_cards)}
        </div>

{fail_html}
        <h2 id="history">Recent runs</h2>
        <div class="table-wrap">
          <table class="history">
            <thead><tr><th scope="col">Date</th><th scope="col">Version</th>
            <th scope="col">Live and installer (passed / failed)</th>
            <th scope="col">Installed system (passed / failed)</th><th scope="col">Result</th></tr></thead>
            <tbody>
{chr(10).join(hist_rows)}
            </tbody>
          </table>
        </div>

        <h2 id="screenshots">Screenshots from this run</h2>
        <p class="section-lead">Taken by the tests, unedited.</p>
{chr(10).join(gal)}

        <h2 id="checks">Every check</h2>
{chr(10).join(details)}

        <p class="gallery-note">The test scripts are in
        <a href="{REPO_URL}">gooseberry-tests</a>. Gooseberry OS is an early hobby
        project: a failing check here is work in progress, not a release.</p>
      </div>
    </section>
  </main>

{footer}
  <script src="/assets/js/site.js" defer></script>
</body>
</html>
"""
    with open(os.path.join(site, "test-results.html"), "w", encoding="utf-8") as f:
        f.write(page)
    n_shots = sum(len(v) for v in figs.values())
    print(f"test-results.html: {passed} passed, {failed} failed, {n_shots} screenshots")


if __name__ == "__main__":
    main()
