#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# =============================================================================
#  CI: echte Sparkle-Updates der installierten App, wie im Alltag nach einem Auftrag aus dem Kontextmenü. Kopien der App
#  mit höherer Build-Nummer werden als DMG und Delta über einen lokalen, gedrosselten Feed angeboten (eigener
#  Test-Schlüssel):
#  1. Die installierte App ist die Vorversion: Sparkle lädt nur das Delta.
#  2. Die installierte App weicht ab: das Delta passt nicht, Sparkle lädt das DMG. Der Auftrag ist fertig, bevor der
#     Download durch ist; die App muss mit dem Beenden warten und das Update dann installieren.
#
#  Umgebung: MRC_APP (installierte App). Braucht build/.sparkle-*/bin/sign_update und BinaryDelta aus dem Bauschritt.
# =============================================================================
set -Eeuo pipefail
trap 'echo "[FEHLER] ${BASH_SOURCE[0]##*/} Zeile $LINENO: $BASH_COMMAND (Exit $?)" >&2' ERR
cd "$(dirname "$0")/.."

APP="${MRC_APP:?}"
ID="io.github.philoneous.mac-pdf-mrc"
PORT=8765
SIGN="$(ls -d build/.sparkle-*/bin/sign_update | tail -1)"
W="$(mktemp -d)"
mkdir -p "$W/srv"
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

DELTA_TOOL="$(ls -d build/.sparkle-*/bin/BinaryDelta | tail -1)"
sign() { printf '%s' "$SPARKLE_PRIVATE_KEY" | "$SIGN" --ed-key-file - "$1"; }
echo "- Testupdate" > "$W/notes.md"

# make_update BUILD VERSION NAME: Kopie der installierten App mit dieser Build-Nummer als DMG ($W/srv/NAME.dmg) und
# Delta vom jetzigen Stand der installierten App ($W/srv/NAME.delta); der Feed bietet beides an
make_update() {
  local build="$1" version="$2" name="$3" from
  from="$(plist 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
  mkdir -p "$W/$name"
  ditto "$APP" "$W/$name/PDF MRC.app"
  plist "Set :CFBundleVersion $build" "$W/$name/PDF MRC.app/Contents/Info.plist"
  plist "Set :CFBundleShortVersionString $version" "$W/$name/PDF MRC.app/Contents/Info.plist"
  codesign --force --sign - "$W/$name/PDF MRC.app"
  /bin/bash build/make_dmg.sh "$W/$name" "$W/srv/$name.dmg"
  "$DELTA_TOOL" create "$APP" "$W/$name/PDF MRC.app" "$W/srv/$name.delta"
  python3 build/appcast.py --version "$version" --build "$build" --url "http://127.0.0.1:$PORT/$name.dmg" \
    --signature "$(sign "$W/srv/$name.dmg")" --notes-file "$W/notes.md" --out "$W/srv/appcast.xml" \
    --delta "$from" "http://127.0.0.1:$PORT/$name.delta" "$(sign "$W/srv/$name.delta")"
}

# update_via_job BUILD: kleiner Auftrag aus dem Kontextmenü (digitale PDF, bleibt unverändert) startet die App im
# Hintergrund; sie sucht sofort (letzte Suche lange her), lädt das Update und installiert es beim Beenden – ohne Zutun
update_via_job() {
  defaults write "$ID" SULastCheckTime -date "2020-01-01 00:00:00 +0000"
  "$APP/Contents/MacOS/pdf-mrc" --auftrag compress "$W/auftrag.pdf"
  for _ in $(seq 1 120); do
    [[ "$(plist 'Print :CFBundleVersion' "$APP/Contents/Info.plist")" == "$1" ]] && return 0
    sleep 2
  done
  return 1
}

app_quit() {
  for _ in $(seq 1 30); do pgrep -f "PDF MRC.app/Contents/MacOS/pdf-mrc" >/dev/null || return 0; sleep 2; done
  echo "App läuft noch"; return 1
}

make_update 999999 99.0.0 update1

# Server mit dem Python der App-Kopie (das System-Python blockiert macOS hier per Netzwerk-Abfrage), gedrosselt auf
# etwa 3 MB/s: der Download des DMG dauert länger als der Auftrag
PY="$W/update1/PDF MRC.app/Contents/Resources/python/bin/python3"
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
"$PY" -c 'import pymupdf, sys; d = pymupdf.open(); d.new_page().insert_text((72, 72), "Test"); d.save(sys.argv[1])' \
  "$W/auftrag.pdf"

defaults write "$ID" SUEnableAutomaticChecks -bool true
defaults write "$ID" SUAutomaticallyUpdate -bool true
defaults write "$ID" tab umwandeln  # nicht im Paperless-Reiter starten (Schlüsselbund-Abfrage nach Neusignieren)
# Server braucht beim ersten Start (Python-Import) einige Sekunden
for _ in $(seq 1 30); do curl -fsS -o /dev/null "http://127.0.0.1:$PORT/appcast.xml" 2>/dev/null && break; sleep 1; done
curl -fsS -o /dev/null "http://127.0.0.1:$PORT/appcast.xml" || { echo "Testserver nicht erreichbar"; cat "$W/server.log"; exit 1; }

# 1. Delta: die installierte App ist genau die Vorversion → Sparkle lädt nur das Delta
if ! update_via_job 999999; then
  echo "Update nicht installiert"; cat "$W/server.log"; sparkle_log; exit 1
fi
requests="$(cat "$W/server.log")"
if ! grep -q "GET /update1.delta" <<<"$requests" || grep -q "GET /update1.dmg" <<<"$requests"; then
  echo "$requests"; echo "Nicht (nur) das Delta geladen"; sparkle_log; exit 1
fi
codesign --verify --deep --strict "$APP"
echo "ok: Delta-Update von Build $old_build auf 999999 ($(du -h "$W/srv/update1.delta" | cut -f1) statt" \
  "$(du -h "$W/srv/update1.dmg" | cut -f1)), Signatur gültig"
app_quit

# 2. Rückfall: die installierte App weicht von der Vorversion ab (Dateirechte gehen in Sparkles Prüfsumme ein) → das
# Delta passt nicht, Sparkle lädt das DMG; der Auftrag ist vorher fertig, die App wartet auf den Download
make_update 1000000 99.0.1 update2
chmod 600 "$APP/Contents/Resources/de.lproj/Localizable.strings"
mark="$(wc -l < "$W/server.log")"
START="$(date '+%Y-%m-%d %H:%M:%S')"
if ! update_via_job 1000000; then
  echo "Update nicht installiert"; cat "$W/server.log"; sparkle_log; exit 1
fi
requests="$(tail -n +"$((mark + 1))" "$W/server.log")"
app_log="$(log show --start "$START" --style compact --predicate 'process == "pdf-mrc" AND eventMessage BEGINSWITH "PDFMRC"' \
  | grep -E 'finish|idle|update|waiting' | cut -c 1-160)"
echo "$app_log"
if ! grep -q "GET /update2.delta" <<<"$requests" || ! grep -q "GET /update2.dmg" <<<"$requests"; then
  echo "$requests"; echo "Kein Rückfall vom Delta auf das DMG"; sparkle_log; exit 1
fi
grep -q "waiting for update download" <<<"$app_log" || { echo "App hat nicht auf den Download gewartet"; exit 1; }
grep -q "update ready 99.0.1" <<<"$app_log" || { echo "Update-bereit-Meldung fehlt"; exit 1; }
codesign --verify --deep --strict "$APP"
echo "ok: Delta passt nicht → DMG geladen; App wartet auf den Download, Update auf 1000000 installiert, Signatur gültig"

