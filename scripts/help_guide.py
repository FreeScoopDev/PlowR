#!/usr/bin/env python3
"""PlowR's help copy lives in PlowR/Help/HelpGuide.json, which the app
bundles (Settings > Help, the Help items on screens, and the tips). The
website's page, docs/help.html, describes the version on the App Store, not
main, so this script makes it from a copy of the JSON as that version
shipped: scripts/help_guide_published.json, whose "version" key says which.
Edit the JSON (the copy only to fix what the live version's page says),
never the page, then run this.

  python3 scripts/help_guide.py           # writes docs/help.html
  python3 scripts/help_guide.py --check   # exits 1 if the page is out of date

The release PR moves the pin: copy PlowR/Help/HelpGuide.json over the
published copy, set its "version" to the new one, and run this.
HelpGuideTests fails until the pinned version is the newest release in
CHANGELOG.md, so the page can't be left behind.

The page records the version, the SHA-256 of the published JSON, of this
script and of itself (with that field blank), and a unit test
(HelpGuideTests) recomputes the hashes, so the required test check fails a
PR that edits one without remaking the page.

Markup in the JSON, the same in the app: **UI label**, [text](https://...),
and [PRO] for the Pro badge; links are https: or mailto:. HelpGuideTests
fails any other markup, which the app and this script would show differently.
Standard library only."""

import hashlib, html, json, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "scripts/help_guide_published.json"
PAGE = ROOT / "docs/help.html"
PAGE_HASH = "plowr-help-page"
SOURCE_HASH = "plowr-help-source"
SCRIPT_HASH = "plowr-help-script"
VERSION = "plowr-help-version"

CSS = """\
        /* The frame, tokens and type are in assets/site.css and assets/home.css, shared with the rest of the site. */
        .plowr-home .page h1 + .lede { margin-bottom: 1.4rem; }
        .plowr-home nav.toc { gap: .5rem; }
        nav.toc a { padding: .35rem .85rem; border: 1px solid var(--line); border-radius: 999px; background: var(--card); color: var(--text); font-size: .9rem; font-weight: 650; text-decoration: none; }
        nav.toc a:hover { border-color: var(--link); }
        .page section { margin-top: 2.5rem; }
        .plowr-home .page section > h2 { margin: 0 0 .25rem; }
        .plowr-home .page section > p.intro { margin-top: 0; color: var(--muted); }
        .page [id] { scroll-margin-top: 1.25rem; }
        .card { margin-top: 1rem; padding: clamp(1rem, 2.5vw, 1.4rem); border: 1px solid var(--line); border-radius: .85rem; background: var(--card); }
        .plowr-home .page .card h3 { margin: 0 0 .25rem; }
        .plowr-home .page .card p.lead { margin: 0 0 .25rem; color: var(--muted); }
        .shots { display: grid; grid-template-columns: repeat(auto-fit, minmax(140px, 1fr)); gap: .75rem; margin: .9rem 0 1rem; }
        img.shot { display: block; width: 100%; height: auto; border: 1px solid var(--line); border-radius: 1.1rem; object-fit: cover; }
        .page ol.steps { margin: 0; padding-left: 0; list-style: none; counter-reset: step; }
        .page ol.steps li { position: relative; margin: 0; padding: 0 0 .6rem 2.4rem; counter-increment: step; }
        ol.steps li::before { content: counter(step); position: absolute; left: 0; top: 1px; display: flex; align-items: center; justify-content: center; width: 1.65rem; height: 1.65rem; border-radius: 50%; background: var(--link); color: var(--card); font-size: .8rem; font-weight: 750; }
        .ui { font-weight: 650; }
        .note { margin-top: .5rem; padding: .65rem .9rem; border-radius: .6rem; background: var(--bg); color: var(--muted); font-size: .92rem; }
        .tips { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); gap: .75rem; margin-top: .75rem; }
        .tip { padding: .9rem 1rem; border: 1px solid var(--line); border-radius: .85rem; background: var(--card); }
        .tip strong { display: block; }
        .tip span { color: var(--muted); font-size: .92rem; }
        details { margin-top: .6rem; padding: .75rem 1rem; border: 1px solid var(--line); border-radius: .85rem; background: var(--card); }
        details summary { cursor: pointer; font-weight: 650; }
        .plowr-home .page details p { margin: .5rem 0 0; }
        .release ul { margin: .5rem 0 0; padding-left: 1.25rem; }"""

APP_STORE = "https://apps.apple.com/app/id6796051098"

# The site's header and footer, as on every other page (see docs/index.html).
HEADER = """\
<a class="skip-link" href="#main">Skip to content</a>
<header class="site-header">
    <div class="home-shell header-inner">
        <a class="wordmark" href="./"><img src="assets/apple-touch-icon.png" alt="" width="36" height="36">PlowR</a>
        <nav aria-label="Main navigation">
            <a href="help.html">Help</a>
            <a href="support.html">Support</a>
            <a href="APP">Download</a>
        </nav>
    </div>
</header>""".replace("APP", APP_STORE)

FOOTER = """\
<footer class="site-footer">
    <div class="home-shell footer-inner">
        <nav aria-label="Footer navigation">
            <a href="help.html">Help</a>
            <span aria-hidden="true">·</span>
            <a href="support.html">Support</a>
            <span aria-hidden="true">·</span>
            <a href="privacy-policy.html">Privacy</a>
            <span aria-hidden="true">·</span>
            <a href="terms-of-service.html">Terms</a>
            <span aria-hidden="true">·</span>
            <a href="APP">App Store</a>
        </nav>
        <p>© 2026 Scoops Dev LLC <span aria-hidden="true">·</span> <a href="https://scoopsdevstudios.com">More from Scoops Dev</a></p>
    </div>
</footer>""".replace("APP", APP_STORE)

# The app opens help.html#<topic id>. A FAQ answer sits in a closed <details>,
# which a link to its id scrolls to but leaves shut, so this opens it. It reads
# only the address's #part and sends nothing anywhere.
OPEN_FAQ = """\
<script>
    function openLinkedAnswer() {
        var id = decodeURIComponent(location.hash.slice(1));
        var item = id && document.getElementById(id);
        if (item && item.tagName === "DETAILS") item.open = true;
    }
    openLinkedAnswer();
    window.addEventListener("hashchange", openLinkedAnswer);
</script>"""

PRO = '<span class="pro">PRO</span>'


def inline(text):
    """The JSON's markup as HTML: escape first, then the three marks."""
    out = html.escape(text, quote=False)
    out = re.sub(r"\*\*(.+?)\*\*", r'<span class="ui">\1</span>', out)
    out = re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)", lambda m: f'<a href="{m.group(2)}">{m.group(1)}</a>', out)
    out = out.replace("[PRO]", PRO)
    return out


def attr(text):
    return html.escape(text, quote=True)


def title(topic):
    badge = f" {PRO}" if topic.get("pro") else ""
    return inline(topic["title"]) + badge


def card(topic, lines):
    lines.append(f'    <div class="card" id="{topic["id"]}">')
    lines.append(f"        <h3>{title(topic)}</h3>")
    if "lead" in topic:
        lines.append(f'        <p class="lead">{inline(topic["lead"])}</p>')
    if topic.get("shots"):
        lines.append('        <div class="shots">')
        for shot in topic["shots"]:  # iPhone shots shrunk to 1300 tall (docs/help/SCREENSHOTS.md) are 598 x 1300; the size stops the page jumping as they load
            lines.append(f'            <img class="shot" src="help/{attr(shot["file"])}" alt="{attr(shot["alt"])}" width="598" height="1300" loading="lazy">')
        lines.append("        </div>")
    if topic.get("steps"):
        lines.append('        <ol class="steps">')
        for step in topic["steps"]:
            lines.append(f"            <li>{inline(step)}</li>")
        lines.append("        </ol>")
    if "note" in topic:
        lines.append(f'        <div class="note">{inline(topic["note"])}</div>')
    lines.append("    </div>")


def section(sec, lines):
    lines.append("")
    lines.append(f'<section id="{sec["id"]}">')
    lines.append(f"    <h2>{inline(sec['title'])}</h2>")
    if "intro" in sec:
        lines.append(f'    <p class="intro">{inline(sec["intro"])}</p>')
    style = sec["style"]
    if style == "cards":
        for topic in sec["topics"]:
            lines.append("")
            card(topic, lines)
    elif style == "tips":
        lines.append('    <div class="tips">')
        for t in sec["topics"]:
            emoji = t["emoji"] + " " if "emoji" in t else ""
            lines.append(f'        <div class="tip" id="{t["id"]}"><strong>{emoji}{title(t)}</strong><span>{inline(t["summary"])}</span></div>')
        lines.append("    </div>")
    elif style == "faq":
        for t in sec["topics"]:
            lines.append(f'    <details id="{t["id"]}">')
            lines.append(f"        <summary>{title(t)}</summary>")
            lines.append(f"        <p>{inline(t['summary'])}</p>")
            lines.append("    </details>")
    elif style == "release":
        for t in sec["topics"]:
            lines.append(f'    <div class="card release" id="{t["id"]}">')
            lines.append(f"        <h3>{title(t)}</h3>")
            lines.append("        <ul>")
            for b in t.get("bullets", []):
                lines.append(f"            <li>{inline(b)}</li>")
            lines.append("        </ul>")
            lines.append("    </div>")
    else:
        sys.exit(f"Unknown section style {style!r} in {sec['id']}")
    if "outro" in sec:
        lines.append(f"    <p>{inline(sec['outro'])}</p>")
    lines.append("</section>")


def render(source_bytes):
    guide = json.loads(source_bytes)
    version = guide["version"]
    lines = [
        "<!DOCTYPE html>",
        '<html lang="en">',
        f"<!-- Made by scripts/help_guide.py from scripts/help_guide_published.json, the help as PlowR {version} shipped.",
        "     Don't edit this page: edit the JSON, then run python3 scripts/help_guide.py. -->",
        "<head>",
        '    <meta charset="UTF-8">',
        '    <meta name="viewport" content="width=device-width, initial-scale=1.0">',
        f'    <meta name="description" content="{attr(guide["description"])}">',
        f'    <meta name="{VERSION}" content="{attr(version)}">',
        f'    <meta name="{SOURCE_HASH}" content="{hashlib.sha256(source_bytes).hexdigest()}">',
        f'    <meta name="{SCRIPT_HASH}" content="{hashlib.sha256(Path(__file__).read_bytes()).hexdigest()}">',
        f'    <meta name="{PAGE_HASH}" content="">',
        "    <title>Help | PlowR</title>",
        '    <meta name="apple-itunes-app" content="app-id=6796051098">',
        '    <link rel="canonical" href="https://getplowr.app/help.html">',
        '    <link rel="icon" href="assets/favicon-64.png" type="image/png">',
        '    <link rel="apple-touch-icon" href="assets/apple-touch-icon.png">',
        '    <meta property="og:type" content="website">',
        '    <meta property="og:site_name" content="PlowR">',
        '    <meta property="og:url" content="https://getplowr.app/help.html">',
        '    <meta property="og:title" content="Help | PlowR">',
        f'    <meta property="og:description" content="{attr(guide["description"])}">',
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
        f"<h1>{inline(guide['title'])}</h1>",
        f'<p class="lede">{inline(guide["lede"])}</p>',
        "",
        '<nav class="toc">',
    ]
    for sec in guide["sections"]:
        lines.append(f'    <a href="#{sec["id"]}">{inline(sec["nav"])}</a>')
    lines.append("</nav>")
    for sec in guide["sections"]:
        section(sec, lines)
    lines += [
        "</main>",
        "",
        FOOTER,
        OPEN_FAQ,
        "</body>",
        "</html>",
        "",
    ]
    page = "\n".join(lines)
    # The page's own hash, taken with its field blank; the test does the same.
    blank = f'<meta name="{PAGE_HASH}" content="">'
    digest = hashlib.sha256(page.encode("utf-8")).hexdigest()
    return page.replace(blank, f'<meta name="{PAGE_HASH}" content="{digest}">', 1)


def main():
    page = render(SOURCE.read_bytes())
    if "--check" in sys.argv[1:]:
        if not PAGE.exists() or PAGE.read_text(encoding="utf-8") != page:
            print("docs/help.html isn't what scripts/help_guide_published.json makes. "
                  "Edit the JSON, not the page, then run: python3 scripts/help_guide.py")
            return 1
        print("docs/help.html matches scripts/help_guide_published.json.")
        return 0
    PAGE.write_text(page, encoding="utf-8")
    print(f"Wrote {PAGE.relative_to(ROOT)}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
