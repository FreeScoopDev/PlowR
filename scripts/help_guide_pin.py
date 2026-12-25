#!/usr/bin/env python3
"""Moves the website's Help to a new release: copies PlowR/Help/HelpGuide.json
to scripts/help_guide_published.json with its version, ready for
scripts/help_guide.py to make docs/help.html from.

  python3 scripts/help_guide_pin.py 2.2.0          # then scripts/help_guide.py
  python3 scripts/help_guide_pin.py 2.2.0 --crew   # crew sharing is in this release

The website says what the App Store's version does, so help for crew sharing
stays out of the copy while no release has it: topics marked "needsCrew" or
"audience": "crew" are left out, a section left empty goes with them, and an
answer's "withCrew" form is dropped. With --crew they all go in, each
"withCrew" form in place of the answer it stands beside. Either way the copy
carries none of these marks, which help_guide.py doesn't read; HelpGuideTests
fails a copy that does.
Standard library only."""

import json, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "PlowR/Help/HelpGuide.json"
PUBLISHED = ROOT / "scripts/help_guide_published.json"


def published(guide, version, crew):
    """The guide as the website shows it for this version."""
    sections = []
    for section in guide["sections"]:
        topics = []
        for topic in section["topics"]:
            topic = dict(topic)
            for_crew = topic.pop("audience", "business") == "crew"
            needs_crew = topic.pop("needsCrew", False)
            with_crew = topic.pop("withCrew", {})
            if (for_crew or needs_crew) and not crew:
                continue
            if crew:
                topic.update(with_crew)
            topics.append(topic)
        if topics:
            sections.append({**section, "topics": topics})
    rest = {k: v for k, v in guide.items() if k not in ("version", "sections")}
    return {"version": version, **rest, "sections": sections}


def main():
    args = [a for a in sys.argv[1:] if a != "--crew"]
    if len(args) != 1 or not re.fullmatch(r"\d+\.\d+\.\d+", args[0]):
        sys.exit("Usage: python3 scripts/help_guide_pin.py <x.y.z> [--crew]")
    guide = json.loads(SOURCE.read_text(encoding="utf-8"))
    copy = published(guide, args[0], "--crew" in sys.argv[1:])
    PUBLISHED.write_text(json.dumps(copy, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Wrote {PUBLISHED.relative_to(ROOT)} for {args[0]}. Now run: python3 scripts/help_guide.py")


if __name__ == "__main__":
    main()
