# SPDX-License-Identifier: AGPL-3.0-or-later
"""Schreibt den Sparkle-Update-Feed (appcast.xml) für ein Release.

    python3 build/appcast.py --version 1.0.0 --build 42 --url https://…/PDF-MRC.dmg \\
        --signature 'sparkle:edSignature="…" length="…"' --notes-file notes.md --out dist/appcast.xml \
        [--delta 41 https://…/PDF-MRC-0.9.0-to-1.0.0.delta 'sparkle:edSignature="…" length="…"' …]

Der Feed enthält nur die neueste Version; er liegt als Release-Datei unter …/releases/latest/download/appcast.xml.
--delta: Delta-Update von der App mit dieser Build-Nummer (CFBundleVersion); Sparkle lädt es statt des DMG, wenn die
installierte App genau diese Version ist, und lädt sonst (oder wenn das Delta scheitert) das DMG.
"""

import argparse
import html
import re
from datetime import datetime, timezone
from email.utils import format_datetime


def signed(signature: str) -> dict[str, str]:
    """Ausgabe von sign_update: sparkle:edSignature="…" length="…"."""
    attributes = dict(re.findall(r'([\w:]+)="([^"]*)"', signature))
    if "sparkle:edSignature" not in attributes or "length" not in attributes:
        raise SystemExit(f"Signatur unvollständig: {signature!r}")
    return attributes


def main() -> None:
    parser = argparse.ArgumentParser()
    for name in ("version", "build", "url", "signature", "notes-file", "out"):
        parser.add_argument(f"--{name}", required=True)
    parser.add_argument("--minimum-system", default="13.0.0")
    parser.add_argument("--delta", nargs=3, action="append", default=[], metavar=("FROM_BUILD", "URL", "SIGNATURE"))
    args = parser.parse_args()

    attributes = signed(args.signature)
    deltas = ""
    if args.delta:
        enclosures = "".join(
            f"""
        <enclosure url="{html.escape(url)}" sparkle:deltaFrom="{html.escape(build)}" type="application/octet-stream"
                   sparkle:edSignature="{signed(signature)['sparkle:edSignature']}" length="{signed(signature)['length']}"/>"""
            for build, url, signature in args.delta)
        deltas = f"""
      <sparkle:deltas>{enclosures}
      </sparkle:deltas>"""

    lines = [line.strip() for line in open(args.notes_file, encoding="utf-8") if line.strip()]
    items = "".join(f"<li>{html.escape(line.lstrip('-* ').strip())}</li>" for line in lines)
    notes = f"<ul>{items}</ul>" if items else ""

    feed = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>PDF MRC</title>
    <item>
      <title>{html.escape(args.version)}</title>
      <pubDate>{format_datetime(datetime.now(timezone.utc))}</pubDate>
      <sparkle:version>{html.escape(args.build)}</sparkle:version>
      <sparkle:shortVersionString>{html.escape(args.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{html.escape(args.minimum_system)}</sparkle:minimumSystemVersion>
      <description><![CDATA[{notes}]]></description>
      <enclosure url="{html.escape(args.url)}" type="application/octet-stream"
                 sparkle:edSignature="{attributes['sparkle:edSignature']}" length="{attributes['length']}"/>{deltas}
    </item>
  </channel>
</rss>
"""
    with open(args.out, "w", encoding="utf-8") as f:
        f.write(feed)


if __name__ == "__main__":
    main()
