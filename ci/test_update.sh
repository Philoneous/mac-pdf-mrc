#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# =============================================================================
#  CI: echtes Sparkle-Update der installierten App, wie im Alltag nach einem Auftrag aus dem Kontextmenü.
#  Eine Kopie der App mit höherer Build-Nummer wird als DMG über einen lokalen, gedrosselten Feed angeboten (eigener
#  Test-Schlüssel). Der Auftrag ist fertig, bevor der Download durch ist: Die App muss mit dem Beenden warten, bis das
#  Update geladen ist, und es dann beim Beenden installieren (früher brach der Download ab).
#
#  Umgebung: MRC_APP (installierte App). Braucht build/.sparkle-*/bin/sign_update aus dem Bauschritt.
# =============================================================================
set -Eeuo pipefail
trap 'echo "[FEHLER] ${BASH_SOURCE[0]##*/} Zeile $LINENO: $BASH_COMMAND (Exit $?)" >&2' ERR
cd "$(dirname "$0")/.."

APP="${MRC_APP:?}"
ID="io.github.philoneous.mac-pdf-mrc"
PORT=8765
SIGN="$(ls -d build/.sparkle-*/bin/sign_update | tail -1)"
W="$(mktemp -d)"
mkdir -p "$W/src" "$W/srv"
plist() { /usr/libexec/PlistBuddy -c "$1" "$2"; }
START="$(date '+%Y-%m-%d %H:%M:%S')"
sparkle_log() {
  echo "--- Sparkle-Log seit $START"
  log show --start "$START" --info --style compact \
    --predicate 'process == "pdf-mrc" OR process == "Autoupdate" OR subsystem BEGINSWITH "org.sparkle-project"' \
    | grep -viE 'gestalt|CarbonCore|TextInput|HIToolbox|AppKit:Window|CoreAnalytics|RunningBoard|LaunchServices' \
    | cut -c 1-200 | tail -25
  mkdir -p shots && screencapture -x shots/update-fehler.png || true
  echo "--- Einstellungen: $(defaults read "$ID" 2>/dev/null | grep -E '^ *"?SU' | tr -s ' ' | tr '\n' ' ')"
  echo "--- Feed im Info.plist: $(plist 'Print :SUFeedURL' "$APP/Contents/Info.plist")"
  echo "--- Prozesse: $(pgrep -fl 'PDF MRC' | tr '\n' ' ')"
}

# Test-Schlüssel und lokalen Feed (nur für diesen Test) in die installierte App eintragen
# (Sparkle 2 liest den Feed aus dem Info.plist, nicht aus den Benutzereinstellungen)
SPARKLE_PRIVATE_KEY="$(head -c 32 /dev/urandom | base64)"
export SPARKLE_PRIVATE_KEY
public="$(python3 build/ed25519_public.py)"
plist "Set :SUPublicEDKey $public" "$APP/Contents/Info.plist"
plist "Set :SUFeedURL http://127.0.0.1:$PORT/appcast.xml" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
old_build="$(plist 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"

# „Neue“ Version: Kopie mit höherer Build-Nummer, als signiertes DMG mit Feed
ditto "$APP" "$W/src/PDF MRC.app"
plist "Set :CFBundleVersion 999999" "$W/src/PDF MRC.app/Contents/Info.plist"
plist "Set :CFBundleShortVersionString 99.0.0" "$W/src/PDF MRC.app/Contents/Info.plist"
codesign --force --sign - "$W/src/PDF MRC.app"
/bin/bash build/make_dmg.sh "$W/src" "$W/srv/update.dmg"
signature="$(printf '%s' "$SPARKLE_PRIVATE_KEY" | "$SIGN" --ed-key-file - "$W/srv/update.dmg")"
echo "- Testupdate" > "$W/notes.md"
python3 build/appcast.py --version 99.0.0 --build 999999 --url "http://127.0.0.1:$PORT/update.dmg" \
  --signature "$signature" --notes-file "$W/notes.md" --out "$W/srv/appcast.xml"
# Server mit dem Python der App-Kopie (das System-Python blockiert macOS hier per Netzwerk-Abfrage), gedrosselt auf
# etwa 3 MB/s: der Download dauert länger als der Auftrag
PY="$W/src/PDF MRC.app/Contents/Resources/python/bin/python3"
cat > "$W/serve.py" <<'EOF'
import http.server, sys, time
class Slow(http.server.SimpleHTTPRequestHandler):
    def copyfile(self, source, outputfile):
        while chunk := source.read(256 * 1024):
            outputfile.write(chunk)
            time.sleep(0.08)
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Slow).serve_forever()
EOF
(cd "$W/srv" && exec "$PY" "$W/serve.py" "$PORT") >"$W/server.log" 2>&1 &
server=$!
trap 'kill $server 2>/dev/null || true' EXIT

# Letzte Prüfung liegt lange zurück → die App prüft sofort
defaults write "$ID" SUEnableAutomaticChecks -bool true
defaults write "$ID" SUAutomaticallyUpdate -bool true
defaults write "$ID" SULastCheckTime -date "2020-01-01 00:00:00 +0000"
defaults write "$ID" tab umwandeln  # nicht im Paperless-Reiter starten (Schlüsselbund-Abfrage nach Neusignieren)
# Server braucht beim ersten Start (Python-Import) einige Sekunden
for _ in $(seq 1 30); do curl -fsS -o /dev/null "http://127.0.0.1:$PORT/appcast.xml" 2>/dev/null && break; sleep 1; done
curl -fsS -o /dev/null "http://127.0.0.1:$PORT/appcast.xml" || { echo "Testserver nicht erreichbar"; cat "$W/server.log"; exit 1; }
# Kleiner Auftrag aus dem Kontextmenü (digitale PDF, bleibt unverändert): startet die App im Hintergrund
"$PY" -c 'import pymupdf, sys; d = pymupdf.open(); d.new_page().insert_text((72, 72), "Test"); d.save(sys.argv[1])' \
  "$W/auftrag.pdf"
"$APP/Contents/MacOS/pdf-mrc" --auftrag compress "$W/auftrag.pdf"

for _ in $(seq 1 60); do grep -q "GET /update.dmg" "$W/server.log" && break; sleep 2; done
if ! grep -q "GET /update.dmg" "$W/server.log"; then
  echo "Update nicht geladen. Server:"; cat "$W/server.log"; sparkle_log; exit 1
fi
echo "ok: Update im Hintergrund geladen"

# Ohne Zutun: Auftrag fertig, Download läuft weiter, die App beendet sich danach und Sparkle installiert
for _ in $(seq 1 120); do
  [[ "$(plist 'Print :CFBundleVersion' "$APP/Contents/Info.plist")" == 999999 ]] && break
  sleep 2
done
new_build="$(plist 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
app_log="$(log show --start "$START" --style compact --predicate 'process == "pdf-mrc" AND eventMessage BEGINSWITH "PDFMRC"' \
  | grep -E 'finish|idle|update|waiting' | cut -c 1-160)"
echo "$app_log"
if [[ "$new_build" != 999999 ]]; then
  echo "Update nicht installiert (Build $new_build)"; sparkle_log; exit 1
fi
grep -q "waiting for update download" <<<"$app_log" || { echo "App hat nicht auf den Download gewartet"; exit 1; }
grep -q "update ready 99.0.0" <<<"$app_log" || { echo "Update-bereit-Meldung fehlt"; exit 1; }
codesign --verify --deep --strict "$APP"
echo "ok: App wartet auf den Download, Update von Build $old_build auf 999999 installiert, Signatur gültig"

