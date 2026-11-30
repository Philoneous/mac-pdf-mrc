#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# CI: App starten und je Reiter ein Bildschirmfoto aufnehmen (shots/*.png).
set -euo pipefail
APP="${MRC_APP:-$HOME/Applications/PDF MRC.app}"
mkdir -p shots

shot() {
  defaults write io.github.philoneous.mac-pdf-mrc tab "$1"
  open --stdout "shots/app-$1.log" --stderr "shots/app-$1.log" "$APP"
  sleep 10
  if ! pgrep -f "PDF MRC.app/Contents/MacOS/pdf-mrc" >/dev/null; then
    echo "App läuft nicht (Reiter $1)"
    cat "shots/app-$1.log" || true
    ls -t ~/Library/Logs/DiagnosticReports 2>/dev/null | head -3
    exit 1
  fi
  screencapture -x "shots/$1.png"
  pkill -f "PDF MRC.app/Contents/MacOS/pdf-mrc" || true
  sleep 3
}

shot umwandeln
# Kontextmenü mit mehreren Einträgen: einer ausgeschaltet, einer sendet an Paperless (übrige Einstellungen bleiben)
/usr/bin/python3 - <<'EOF'
import json, pathlib
path = pathlib.Path.home() / "Library/Application Support/mac-pdf-mrc/settings.json"
settings = json.loads(path.read_text()) if path.exists() else {}
settings.pop("quickAction", None)
settings["entries"] = [
    {"id": "A1C0E4F2-0000-4000-8000-000000000001", "name": "Compress PDF (MRC)", "action": "compress", "enabled": True},
    {"id": "6F0E2B8C-1D3A-4C5B-9E7F-000000000201", "name": "Small for email", "action": "compress", "enabled": True},
    {"id": "6F0E2B8C-1D3A-4C5B-9E7F-000000000202", "name": "Compress and Send to Paperless",
     "action": "compressAndSend", "enabled": False}]
path.parent.mkdir(parents=True, exist_ok=True)
path.write_text(json.dumps(settings))
EOF
shot kontextmenue
shot paperless
shot verlauf
shot einstellungen
shot info
