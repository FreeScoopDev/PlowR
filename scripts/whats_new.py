#!/usr/bin/env python3
"""Makes docs/whats-new.html, the site's What's new page, from
scripts/whats_new.json: one entry per version that reached the App Store,
newest first, each with its own anchor (#v1-10). How to add a release is at
the top of the JSON. Never edit the page.

  python3 scripts/whats_new.py           # writes docs/whats-new.html
  python3 scripts/whats_new.py --check   # exits 1 if the page is out of date

An entry with "status": "held" (a version in review) stays in the JSON and
off the page, so its notes can be written ahead and published by changing
one word when the version goes live.

The header and footer come from help_guide.py, so the two generated pages
can't drift apart. Standard library only."""

import html, json, sys
from datetime import date
from pathlib import Path

sys.dont_write_bytecode = True  # no __pycache__ beside the scripts
sys.path.insert(0, str(Path(__file__).resolve().parent))
from help_guide import APP_STORE, FOOTER, HEADER  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "scripts/whats_new.json"
PAGE = ROOT / "docs/whats-new.html"
DESCRIPTION = "What's new in PlowR: every version on the App Store, newest first."

CSS = """\
        /* The frame, tokens and type are in assets/site.css and assets/home.css, shared with the rest of the site. */
        nav.versions { display: flex; flex-wrap: wrap; gap: .5rem; margin: 1rem 0 0; }
        nav.versions a { padding: .35rem .85rem; border: 1px solid var(--line); border-radius: 999px; background: var(--card); color: var(--text); font-size: .9rem; font-weight: 650; text-decoration: none; }
        nav.versions a:hover { border-color: var(--link); }
        .page [id] { scroll-margin-top: 1.25rem; }
        .release { margin-top: 1.5rem; }
        .plowr-home .page .release h2 { margin: 0; font-size: clamp(1.3rem, 2.5vw, 1.6rem); }
        .plowr-home .page .release h2 a { color: inherit; text-decoration: none; }
        .plowr-home .page .release h2 a:hover { text-decoration: underline; }
        .plowr-home .page .release p.when { margin: .1rem 0 .5rem; color: var(--muted); font-size: .92rem; }
        .plowr-home .page .release p.headline { margin: 0 0 .25rem; font-weight: 650; }
        .release ul { margin: .4rem 0 0; }"""


def attr(text):
    return html.escape(text, quote=True)


def text(value):
    return html.escape(value, quote=False)


def anchor(version):
    return "v" + version.replace(".", "-")


def version_key(version):
    return tuple(int(p) for p in version.split("."))


def long_date(iso):
    d = date.fromisoformat(iso)
    return f"{d.strftime('%B')} {d.day}, {d.year}"


def validate(data):
    """Stops on an entry the page couldn't show as promised."""
    releases = data["releases"]
    seen = set()
    for r in releases:
        v = r.get("version", "")
        where = f"whats_new.json, version {v!r}"
        if not v or not all(p.isdigit() for p in v.split(".")):
            sys.exit(f"{where}: version must look like 1.10 or 2.0.1")
        if v in seen:
            sys.exit(f"{where}: listed twice")
        seen.add(v)
        if r.get("status") not in ("live", "held"):
            sys.exit(f"{where}: status must be \"live\" or \"held\"")
        if r["status"] == "live":
            try:
                date.fromisoformat(r.get("date") or "")
            except ValueError:
                sys.exit(f"{where}: a live release needs a date as YYYY-MM-DD")
        if not r.get("headline", "").strip():
            sys.exit(f"{where}: needs a headline")
        bullets = r.get("bullets", [])
        if not 2 <= len(bullets) <= 6 or not all(isinstance(b, str) and b.strip() for b in bullets):
            sys.exit(f"{where}: needs 2 to 6 bullets")
    keys = [version_key(r["version"]) for r in releases]
    if keys != sorted(keys, reverse=True):
        sys.exit("whats_new.json: releases must be newest first")


def render(source_bytes):
    data = json.loads(source_bytes)
    validate(data)
    live = [r for r in data["releases"] if r["status"] == "live"]
    lines = [
        "<!DOCTYPE html>",
        '<html lang="en">',
        "<!-- Made by scripts/whats_new.py from scripts/whats_new.json. Don't edit this page:",
        "     edit the JSON, then run python3 scripts/whats_new.py. -->",
        "<head>",
        '    <meta charset="UTF-8">',
        '    <meta name="viewport" content="width=device-width, initial-scale=1.0">',
        f'    <meta name="description" content="{attr(DESCRIPTION)}">',
        "    <title>What's new | PlowR</title>",
        '    <meta name="apple-itunes-app" content="app-id=6796051098">',
        '    <link rel="canonical" href="https://getplowr.app/whats-new.html">',
        '    <link rel="icon" href="assets/favicon-64.png" type="image/png">',
        '    <link rel="apple-touch-icon" href="assets/apple-touch-icon.png">',
        '    <meta property="og:type" content="website">',
        '    <meta property="og:site_name" content="PlowR">',
        '    <meta property="og:url" content="https://getplowr.app/whats-new.html">',
        "    <meta property=\"og:title\" content=\"What's new | PlowR\">",
        f'    <meta property="og:description" content="{attr(DESCRIPTION)}">',
        '    <meta property="og:image" content="https://getplowr.app/assets/share-card.png">',
        '    <meta property="og:image:width" content="1200">',
        '    <meta property="og:image:height" content="630">',
        '    <meta property="og:image:alt" content="The PlowR app icon: a P with a mountain and a winding road.">',
        '    <meta name="twitter:card" content="summary_large_image">',
        '    <link rel="stylesheet" href="assets/site.css">',
        '    <link rel="stylesheet" href="assets/home.css">',
        "    <style>",
        CSS,
        "    </style>",
        "</head>",
        '<body class="plowr-home">',
        HEADER,
        "",
        '<main id="main" tabindex="-1" class="home-shell page">',
        "<h1>What's new</h1>",
        f'<p class="lede">Every version of PlowR on the App Store, newest first. Updates are free: get the latest from the <a href="{APP_STORE}">App Store</a>.</p>',
        '<p>For how each feature works, see the <a href="help.html">help guide</a>.</p>',
    ]
    if live:
        lines.append('<nav class="versions" aria-label="Versions">')
        for r in live:
            lines.append(f'    <a href="#{anchor(r["version"])}">{text(r["version"])}</a>')
        lines.append("</nav>")
    for r in live:
        a = anchor(r["version"])
        lines += [
            "",
            f'<article class="box release" id="{a}" aria-labelledby="{a}-title">',
            f'    <h2 id="{a}-title"><a href="#{a}">PlowR {text(r["version"])}</a></h2>',
            f'    <p class="when"><time datetime="{r["date"]}">{long_date(r["date"])}</time></p>',
            f'    <p class="headline">{text(r["headline"])}</p>',
            "    <ul>",
        ]
        lines += [f"        <li>{text(b)}</li>" for b in r["bullets"]]
        lines += ["    </ul>", "</article>"]
    lines += [
        "</main>",
        "",
        FOOTER,
        "</body>",
        "</html>",
        "",
    ]
    return "\n".join(lines)


def main():
    page = render(SOURCE.read_bytes())
    if "--check" in sys.argv[1:]:
        if not PAGE.exists() or PAGE.read_text(encoding="utf-8") != page:
            print("docs/whats-new.html isn't what scripts/whats_new.json makes. "
                  "Edit the JSON, not the page, then run: python3 scripts/whats_new.py")
            return 1
        print("docs/whats-new.html matches scripts/whats_new.json.")
        return 0
    PAGE.write_text(page, encoding="utf-8")
    print(f"Wrote {PAGE.relative_to(ROOT)}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
