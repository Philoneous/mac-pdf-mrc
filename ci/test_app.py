# SPDX-License-Identifier: AGPL-3.0-or-later
"""CI-Test der installierten App im Kontextmenü-Modus (so, wie die Finder-Schnellaktion sie aufruft).

Aufruf mit dem Python von paperless-mrc (hat pymupdf, numpy, Pillow):
    "$(uv tool dir)/paperless-mrc/bin/python" ci/test_app.py <Arbeitsordner>
"""

import ctypes
import hashlib
import io
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
import pymupdf
from PIL import Image

HOME = Path.home()
APP = Path(os.environ.get("MRC_APP", HOME / "Applications/PDF MRC.app"))  # DMG-Test: /Applications
BIN = APP / "Contents/MacOS/pdf-mrc"
SETTINGS = HOME / "Library/Application Support/mac-pdf-mrc/settings.json"
HISTORY = HOME / "Library/Application Support/mac-pdf-mrc/history.json"
WORKFLOW = HOME / "Library/Services/Compress PDF (MRC).workflow"
RESOURCES = APP / "Contents/Resources"
SHOTS = Path(__file__).resolve().parent.parent / "shots"  # Bildschirmfotos (Artefakt, Branch ci-screenshots)
COMPRESS_ID = "A1C0E4F2-0000-4000-8000-000000000001"  # feste Kennungen der bis 1.3 festen Einträge
COMPRESS_AND_SEND_ID = "A1C0E4F2-0000-4000-8000-000000000002"
LETTER = ["Stadtwerke Musterstadt GmbH", "Jahresabrechnung 2025 fuer Wasser und Waerme",
          "Sehr geehrte Damen und Herren,", "der Betrag von 1.284,50 EUR wird zum 1. Dezember faellig."]
PAPER = np.array([248, 246, 240], np.float32)


def scan_image(rng, lines=LETTER) -> Image.Image:
    """Seite mit farbigem Logo und Text, gerendert mit 200 dpi, auf getöntem, verrauschtem Papier."""
    doc = pymupdf.open()
    page = doc.new_page(width=595, height=842)
    page.draw_circle((100, 90), 30, color=None, fill=(0, 0.4, 0.7))
    for i, line in enumerate(lines):
        page.insert_text((72, 200 + i * 26), line, fontsize=14)
    pix = page.get_pixmap(dpi=200)
    a = np.frombuffer(pix.samples, np.uint8).reshape(pix.height, pix.width, 3).astype(np.float32)
    a = a * PAPER / 255 + rng.normal(0, 3, a.shape[:2])[..., None]
    return Image.fromarray(np.clip(a, 0, 255).astype(np.uint8))


def blank_image(rng) -> Image.Image:
    a = np.ones((2339, 1654, 3), np.float32) * PAPER + rng.normal(0, 3, (2339, 1654, 1))
    return Image.fromarray(np.clip(a, 0, 255).astype(np.uint8))


def write_scan(path: Path, images) -> Path:
    doc = pymupdf.open()
    for img in images:
        page = doc.new_page(width=595.28, height=841.89)
        buf = io.BytesIO()
        img.save(buf, "JPEG", quality=92, dpi=(200, 200))
        page.insert_image(page.rect, stream=buf.getvalue())
    doc.save(path)
    return path


def write_striped(path: Path, img: Image.Image, strips: int = 4) -> Path:
    """Scan, den ein Druckertreiber in waagerechte Streifen zerlegt hat (wird nicht als Scan erkannt)."""
    doc = pymupdf.open()
    page = doc.new_page(width=595.28, height=841.89)
    step = img.height // strips
    for k in range(strips):
        part = img.crop((0, k * step, img.width, img.height if k == strips - 1 else (k + 1) * step))
        buf = io.BytesIO()
        part.save(buf, "JPEG", quality=92, dpi=(200, 200))
        y0, y1 = page.rect.height * k * step / img.height, page.rect.height * (k * step + part.height) / img.height
        page.insert_image(pymupdf.Rect(0, y0, page.rect.width, y1), stream=buf.getvalue())
    doc.save(path)
    return path


def profile(**changes) -> dict:
    p = {"languages": "deu+eng", "rotate": True, "deskew": True, "removeBlank": True,
         "blankInkPercent": 0.005, "bgDownsample": 2, "bgRate": 200.0, "fitA4": True,
         "output": "copy", "suffix": " (komprimiert)"}
    p.update(changes)
    return p


def run_app(*files: Path, quick: dict) -> str:
    SETTINGS.parent.mkdir(parents=True, exist_ok=True)
    SETTINGS.write_text(json.dumps({"manual": profile(), "quickAction": quick}))
    res = subprocess.run([str(BIN), "--kontextmenue", *map(str, files)], capture_output=True, text=True,
                         timeout=900)
    print(res.stdout, res.stderr, sep="\n")
    assert res.returncode == 0, res.returncode
    return res.stdout


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> None:
    tmp = Path(sys.argv[1])
    tmp.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(1)

    # Standardeintrag ist eingerichtet und ruft die App mit seiner Kennung auf
    assert workflow_command(WORKFLOW) == f'"{BIN}" --eintrag {COMPRESS_ID} "$@"', workflow_command(WORKFLOW)
    assert workflow_info(WORKFLOW)["NSServices"][0]["NSMenuItem"]["default"] == "Compress PDF (MRC)"
    assert workflow_info(WORKFLOW)["PDFMRCEntry"] == COMPRESS_ID
    # macOS führt neue Schnellaktionen sonst im Finder als ausgeschaltet
    assert finder_modes("Compress PDF (MRC)") == FINDER_ON, finder_modes("Compress PDF (MRC)")
    print("ok: Schnellaktion eingerichtet")

    # Update von ≤ 1.3: feste Schnellaktionen (auch mit altem deutschem Dateinamen) werden zu eigenen Einträgen mit
    # dem bisherigen Kontextmenü-Profil; Name und Zustand bleiben
    services = WORKFLOW.parent
    shutil.rmtree(WORKFLOW)
    shutil.copytree(RESOURCES / "Compress PDF (MRC).workflow", services / "PDF komprimieren (MRC).workflow")
    shutil.copytree(RESOURCES / "Compress and Send to Paperless.workflow",
                    services / "Compress and Send to Paperless.workflow")
    old = profile(maxDpi=200)
    SETTINGS.parent.mkdir(parents=True, exist_ok=True)
    SETTINGS.write_text(json.dumps({"manual": profile(), "quickAction": old}))
    subprocess.run([str(BIN), "--schnellaktionen-einrichten"], check=True, timeout=60)
    names = sorted(p.name for p in services.iterdir())
    assert not (services / "PDF komprimieren (MRC).workflow").exists(), names
    assert workflow_info(WORKFLOW)["PDFMRCEntry"] == COMPRESS_ID, names
    both = services / "Compress and Send to Paperless.workflow"
    assert workflow_command(both) == f'"{BIN}" --eintrag {COMPRESS_AND_SEND_ID} "$@"', workflow_command(both)
    stored = json.loads(SETTINGS.read_text())
    assert "quickAction" not in stored and [e["action"] for e in stored["entries"]] == ["compress", "compressAndSend"]
    assert all(e["profile"]["maxDpi"] == 200 and e["enabled"] for e in stored["entries"]), stored["entries"]
    print("ok: feste Schnellaktionen übernommen")

    # Eigene Einträge: Name = Menütitel („/“ und „:“ im Dateinamen ersetzt), ausgeschaltete ohne Schnellaktion,
    # nicht mehr vorhandene Einträge verlieren ihre Schnellaktion
    small, off = "6F0E2B8C-1D3A-4C5B-9E7F-000000000101", "6F0E2B8C-1D3A-4C5B-9E7F-000000000102"
    SETTINGS.write_text(json.dumps({"manual": profile(), "entries": [
        {"id": small, "name": "Klein: für Mail", "action": "compress", "enabled": True,
         "profile": profile(maxDpi=150, suffix=" (klein)")},
        {"id": off, "name": "Aus", "action": "compress", "enabled": False, "profile": profile()}]}))
    subprocess.run([str(BIN), "--schnellaktionen-einrichten"], check=True, timeout=60)
    names = sorted(p.name for p in services.iterdir())
    custom = services / "Klein- für Mail.workflow"
    assert workflow_command(custom) == f'"{BIN}" --eintrag {small} "$@"', names
    assert workflow_info(custom)["NSServices"][0]["NSMenuItem"]["default"] == "Klein: für Mail"
    assert not (services / "Aus.workflow").exists() and not WORKFLOW.exists() and not both.exists(), names
    print("ok: eigene Einträge eingerichtet")

    # Deutsche Systemsprache: der Standardeintrag einer neuen Installation heißt deutsch
    SETTINGS.unlink()
    subprocess.run(["defaults", "write", "io.github.philoneous.mac-pdf-mrc", "AppleLanguages", "-array", "de"], check=True)
    try:
        subprocess.run([str(BIN), "--schnellaktionen-einrichten"], check=True, timeout=60)
        german = services / "PDF komprimieren (MRC).workflow"
        assert workflow_info(german)["NSServices"][0]["NSMenuItem"]["default"] == "PDF komprimieren (MRC)"
        assert not custom.exists(), sorted(p.name for p in services.iterdir())
    finally:
        subprocess.run(["defaults", "delete", "io.github.philoneous.mac-pdf-mrc", "AppleLanguages"], check=False)
        subprocess.run([str(BIN), "--schnellaktionen-einrichten"], check=True, timeout=60)
    assert WORKFLOW.exists() and not german.exists(), sorted(p.name for p in services.iterdir())
    print("ok: Standardeintrag deutsch")

    # Update von ≤ 1.3 ohne Einstellungsdatei: dort ausgeschaltete Schnellaktion bleibt aus, eingeschaltete bleibt an
    domain = "io.github.philoneous.mac-pdf-mrc"
    for fixed in (False, True):
        SETTINGS.unlink(missing_ok=True)
        shutil.rmtree(WORKFLOW, ignore_errors=True)
        if fixed:
            shutil.copytree(RESOURCES / "Compress PDF (MRC).workflow", WORKFLOW)
        subprocess.run(["defaults", "write", domain, "quickActionsSetUp", "-bool", "true"], check=True)
        subprocess.run(["defaults", "delete", domain, "contextEntriesSetUp"], check=False)
        subprocess.run([str(BIN), "--schnellaktionen-einrichten"], check=True, timeout=60)
        stored = json.loads(SETTINGS.read_text())
        assert [(e["id"], e["enabled"]) for e in stored["entries"]] == [(COMPRESS_ID, fixed)], stored
        assert WORKFLOW.exists() == fixed, sorted(p.name for p in services.iterdir())
        assert not fixed or workflow_info(WORKFLOW)["PDFMRCEntry"] == COMPRESS_ID
    print("ok: Update ohne Einstellungsdatei")

    # Umbenennen: alte Schnellaktion verschwindet. Gleicher Name: der bisherige Inhaber behält die Schnellaktion, der
    # andere Eintrag wird gemeldet. Leerer Name und fremde Schnellaktion gleichen Namens werden gemeldet, die fremde
    # bleibt unangetastet.
    a, b = "6F0E2B8C-1D3A-4C5B-9E7F-000000000110", "6F0E2B8C-1D3A-4C5B-9E7F-000000000111"

    def set_entries(*items) -> str:
        SETTINGS.write_text(json.dumps({"manual": profile(), "entries": [
            {"id": i, "name": n, "action": "compress", "enabled": True, "profile": profile()} for i, n in items]}))
        res = subprocess.run([str(BIN), "--schnellaktionen-einrichten"], capture_output=True, text=True, timeout=60)
        assert res.returncode == 0, res
        return res.stderr

    assert set_entries((a, "Alt"), (b, "Zweiter")) == ""
    assert workflow_info(services / "Alt.workflow")["PDFMRCEntry"] == a
    assert set_entries((a, "Neu"), (b, "Zweiter")) == ""
    assert not (services / "Alt.workflow").exists(), sorted(p.name for p in services.iterdir())
    assert workflow_info(services / "Neu.workflow")["PDFMRCEntry"] == a
    err = set_entries((b, "Neu"), (a, "Neu"))  # b steht oben, „Neu“ gehört aber schon a
    assert workflow_info(services / "Neu.workflow")["PDFMRCEntry"] == a, err
    assert "“Neu”: another entry has the same name." in err and not (services / "Zweiter.workflow").exists(), err
    foreign = services / "Fremd.workflow"
    shutil.copytree(RESOURCES / "Send to Paperless.workflow", foreign)
    err = set_entries((a, "Fremd"), (b, "  "))
    assert "“Fremd”: a Quick Action with this name already exists." in err, err
    assert "An entry without a name is not shown in the context menu." in err, err
    assert "PDFMRCEntry" not in workflow_info(foreign) and not (services / "Neu.workflow").exists()
    assert not [p.name for p in services.iterdir() if p.name.startswith("PDF MRC")], sorted(services.iterdir())
    shutil.rmtree(foreign)
    print("ok: umbenennen, gleicher und leerer Name, fremde Schnellaktion")

    # Im Finder eingeschaltet, Menütitel ohne Leerzeichen am Rand; eine in den Systemeinstellungen ausgeschaltete
    # Schnellaktion bleibt aus
    assert set_entries((a, " Mit Leerzeichen ")) == ""
    assert workflow_info(services / "Mit Leerzeichen.workflow")["NSServices"][0]["NSMenuItem"]["default"] == "Mit Leerzeichen"
    assert finder_modes("Mit Leerzeichen") == FINDER_ON, finder_modes("Mit Leerzeichen")
    off = {"ContextMenu": False, "FinderPreview": False, "ServicesMenu": True, "TouchBar": False}
    status = services_status()
    status["(null) - Im Finder aus - runWorkflowAsService"] = {"presentation_modes": off}
    subprocess.run(["defaults", "import", "pbs", "-"], check=True,
                   input=plistlib.dumps({**read_pbs(), "NSServicesStatus": status}))
    assert set_entries((a, "Im Finder aus")) == ""
    assert (services / "Im Finder aus.workflow").exists() and finder_modes("Im Finder aus") == off
    print("ok: im Finder eingeschaltet")

    # Kopie: Scan wird komprimiert, leere Seite entfernt, Original unverändert; digitale PDF ohne Ergebnis
    scan = write_scan(tmp / "Brief ä.pdf", [scan_image(rng), blank_image(rng)])
    digital = tmp / "digital.pdf"
    doc = pymupdf.open()
    doc.new_page().insert_text((72, 72), "Digitales Dokument")
    doc.save(digital)
    before = sha(scan)
    out = run_app(scan, digital, quick=profile())
    result = tmp / "Brief ä (komprimiert).pdf"
    assert result.exists(), out
    assert result.stat().st_size < scan.stat().st_size / 3, (result.stat().st_size, scan.stat().st_size)
    assert sha(scan) == before
    with pymupdf.open(result) as d:
        assert d.page_count == 1, d.page_count
        assert "Jahresabrechnung" in d[0].get_text(), d[0].get_text()
    assert not (tmp / "digital (komprimiert).pdf").exists()
    assert "no scanned pages – unchanged" in out, out
    print("ok: Kopie")

    # Vorhandenes Ergebnis wird nicht überschrieben
    assert "already exists – skipped" in run_app(scan, quick=profile())
    print("ok: übersprungen")

    # Original ersetzen, leere Seiten behalten (prüft, dass Einstellungen bei paperless-mrc ankommen)
    replace = write_scan(tmp / "ersetzen.pdf", [scan_image(rng), blank_image(rng)])
    size = replace.stat().st_size
    run_app(replace, quick=profile(output="replace", removeBlank=False))
    assert replace.stat().st_size < size / 3, (replace.stat().st_size, size)
    with pymupdf.open(replace) as d:
        assert d.page_count == 2, d.page_count
    assert not list(tmp.glob(".*mrc-neu")), "Zwischendatei übrig"
    try:
        assert any(p.name.startswith("ersetzen") for p in (HOME / ".Trash").iterdir()), "nicht im Papierkorb"
        print("ok: Original im Papierkorb")
    except PermissionError:
        print("Hinweis: Papierkorb nicht lesbar (Datenschutz), Prüfung übersprungen")
    print("ok: ersetzen")

    # Neue Einstellungen kommen an: gemischte PDF bleibt bei abgeschalteter Option ohne Ergebnis
    mixed = write_scan(tmp / "gemischt.pdf", [scan_image(rng)])
    with pymupdf.open(mixed) as d:
        d.new_page().insert_text((72, 72), "Digitaler Anhang")
        d.saveIncr()
    out = run_app(mixed, quick=profile(mixedPdfs=False))
    assert not (tmp / "gemischt (komprimiert).pdf").exists(), out
    assert "contains digital pages" in out, out
    run_app(mixed, quick=profile())  # alte Einstellungsdatei ohne neue Schlüssel: Standard = bearbeiten
    assert (tmp / "gemischt (komprimiert).pdf").exists()
    print("ok: neue Einstellungen")

    # Erzwingen (MRC_FORCE): in Streifen zerlegter Scan nur mit der Option komprimiert, Text danach durchsuchbar
    striped = write_striped(tmp / "streifen.pdf", scan_image(rng))
    out = run_app(striped, quick=profile())
    assert not (tmp / "streifen (komprimiert).pdf").exists(), out
    out = run_app(striped, quick=profile(force=True))
    result = tmp / "streifen (komprimiert).pdf"
    assert result.exists() and result.stat().st_size < striped.stat().st_size, out
    with pymupdf.open(result) as d:
        assert "Jahresabrechnung" in d[0].get_text(), d[0].get_text()
    print("ok: erzwingen")

    # XMP-Metadaten (Kopierer, viele Scanner): pikepdf bräuchte lxml, das die App nicht mitliefert (1.2.0–1.3.0 schlug
    # jede solche PDF fehl); paperless-mrc speichert ohne die Metadaten anzufassen
    with pymupdf.open(write_scan(tmp / "kopierer.pdf", [scan_image(rng)])) as d:
        d.set_xml_metadata('<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF '
                           'xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" '
                           'xmlns:pdf="http://ns.adobe.com/pdf/1.3/"><pdf:Producer>Adobe PSL 1.3e for Canon'
                           '</pdf:Producer><pdf:PDFVersion>1.4</pdf:PDFVersion></rdf:Description></rdf:RDF>'
                           '</x:xmpmeta>')
        d.save(tmp / "kopierer-xmp.pdf")
    out = run_app(tmp / "kopierer-xmp.pdf", quick=profile())
    assert (tmp / "kopierer-xmp (komprimiert).pdf").exists(), out
    print("ok: XMP-Metadaten")

    # Eigenständige App: fehlende OCR-Sprache wird gemeldet, lässt sich nachladen und funktioniert danach
    if (APP / "Contents/Resources/tessdata").is_dir():
        french = write_scan(tmp / "francais.pdf", [scan_image(rng)])
        out = run_app(french, quick=profile(languages="deu+eng+fra"))
        assert "Language(s) not installed: fra" in out, out
        assert not (tmp / "francais (komprimiert).pdf").exists()
        res = subprocess.run([str(BIN), "--sprachen-laden", "fra"], capture_output=True, text=True, timeout=300)
        print(res.stdout, res.stderr)
        assert res.returncode == 0 and "installed" in res.stdout, res
        assert (HOME / "Library/Application Support/mac-pdf-mrc/tessdata/fra.traineddata").stat().st_size > 100_000
        out = run_app(french, quick=profile(languages="deu+eng+fra"))
        assert (tmp / "francais (komprimiert).pdf").exists(), out
        print("ok: Sprache nachgeladen")

        # Lizenzhinweise vollständig, mit Quellarchiven aller Copyleft-Teile; ausgedünnte Teile fehlen wirklich
        licenses = APP / "Contents/Resources/Licenses"
        notices = (licenses / "THIRD-PARTY-NOTICES.txt").read_text().lower()
        for name in ("archive-pdf-tools", "archive-hocr-tools", "pymupdf", "mupdf", "pikepdf", "tesseract", "leptonica",
                     "openjpeg", "jbig2enc", "sparkle", "python (cpython", "freetype project", "independent jpeg group"):
            assert name in notices, name
        sources = {s["name"].lower() for s in json.loads((licenses / "sources.json").read_text())}
        assert {"archive-pdf-tools", "archive-hocr-tools", "paperless-mrc", "pikepdf", "mupdf", "pymupdf"} <= sources, sources
        site = next((APP / "Contents/Resources/python/lib").glob("python3.*/site-packages"))
        gone = [str(p) for p in [APP / "Contents/Helpers/pdftoppm", site / "scipy/odr", site / "lxml", site / "networkx"]
                + list(site.glob("scipy/.dylibs/libgfortran*")) if p.exists()]
        assert not gone, gone
        print(f"ok: Lizenzhinweise ({len(sources)} Quellarchive), Ausdünnung")

        # Zeitlimit: hängendes Tesseract → Abbruch mit Meldung, Original unverändert, kein Prozess bleibt hängen
        tesseract = APP / "Contents/Helpers/tesseract"
        saved = tesseract.with_name("tesseract.echt")
        tesseract.rename(saved)
        try:
            tesseract.write_text("#!/bin/sh\nsleep 3600\n")
            tesseract.chmod(0o755)
            hang = write_scan(tmp / "haengt.pdf", [scan_image(rng)])
            before_hash = sha(hang)
            SETTINGS.write_text(json.dumps({"manual": profile(), "quickAction": profile()}))
            start = time.time()
            res = subprocess.run([str(BIN), "--kontextmenue", str(hang)], capture_output=True, text=True,
                                 timeout=300, env={**os.environ, "PDFMRC_STALL_SECONDS": "20"})
            print(res.stdout, res.stderr)
            assert "No progress for 1 minutes" in res.stdout or "Minuten ohne Fortschritt" in res.stdout, res.stdout
            assert time.time() - start < 120, time.time() - start
            assert sha(hang) == before_hash and not (tmp / "haengt (komprimiert).pdf").exists()
            time.sleep(1)
            left = subprocess.run(["pgrep", "-f", "sleep 3600"], capture_output=True, text=True).stdout
            assert not left.strip(), f"hängender Prozess übrig: {left}"
        finally:
            tesseract.unlink(missing_ok=True)
            saved.rename(tesseract)
        print("ok: Zeitlimit bei hängender Umwandlung")

    # Scan mit vorhandener Textebene (Scanner-OCR): nutzt pdf-to-hocr aus dem App-Paket (Startskript mit
    # richtigem Python, nicht dem Build-Ordner)
    layered = write_scan(tmp / "mit textebene.pdf", [scan_image(rng)])
    doc = pymupdf.open(layered)
    y = 120
    for line in LETTER * 3:
        doc[0].insert_text((72, y), line, fontsize=11, render_mode=3)  # unsichtbar wie Scanner-OCR
        y += 18
    doc.saveIncr()
    doc.close()
    out = run_app(layered, quick=profile())
    assert "text layer kept" in out, out
    assert (tmp / "mit textebene (komprimiert).pdf").exists(), out
    print("ok: vorhandene Textebene")

    # Deutsche Oberfläche: Sprache nur für diese App auf Deutsch stellen
    subprocess.run(["defaults", "write", "io.github.philoneous.mac-pdf-mrc", "AppleLanguages", "-array", "de"], check=True)
    try:
        german = write_scan(tmp / "deutsch.pdf", [scan_image(rng), blank_image(rng)])
        out = run_app(german, quick=profile())
        assert "Seite(n), 1 leere Seite(n) entfernt, Text mit Tesseract erkannt" in out, out
    finally:
        subprocess.run(["defaults", "delete", "io.github.philoneous.mac-pdf-mrc", "AppleLanguages"], check=False)
    print("ok: deutsche Meldungen")

    # Verlauf: jede Umwandlung mit Ergebnis und Protokoll (inkl. Zeiten), höchstens 50 Einträge
    history = json.loads(HISTORY.read_text())
    assert 0 < len(history) <= 50, len(history)
    latest = history[0]
    assert latest["kind"] == "compress" and latest["status"] == "done", latest
    assert latest["source"].endswith("deutsch.pdf") and latest["sizeAfter"] < latest["sizeBefore"], latest
    assert "Zeit" in latest["log"] and latest["timings"][0]["step"] == "compress", latest
    print("ok: Verlauf")

    # Schnellaktion: Übergabe an die App im Hintergrund – Aufruf endet sofort, die App wandelt um, schreibt den
    # Verlauf und beendet sich danach selbst
    SETTINGS.write_text(json.dumps({"manual": profile(), "quickAction": profile()}))
    handed = write_scan(tmp / "uebergabe.pdf", [scan_image(rng)])
    start = time.time()
    res = subprocess.run([str(BIN), "--auftrag", "compress", str(handed)], capture_output=True, text=True, timeout=60)
    assert res.returncode == 0, res
    assert time.time() - start < 20, time.time() - start
    result = tmp / "uebergabe (komprimiert).pdf"
    deadline = time.time() + 300
    while not result.exists() and time.time() < deadline:
        time.sleep(2)
    assert result.exists(), sorted(p.name for p in tmp.iterdir())
    deadline = time.time() + 30
    while json.loads(HISTORY.read_text())[0]["source"] != str(handed) and time.time() < deadline:
        time.sleep(1)
    assert json.loads(HISTORY.read_text())[0]["source"] == str(handed)
    deadline = time.time() + 60  # 10 s im Fortschrittsfenster, dann Ende
    while app_running() and time.time() < deadline:
        time.sleep(2)
    if app_running():
        logs = subprocess.run(["log", "show", "--last", "10m", "--predicate", 'eventMessage CONTAINS "PDFMRC"'],
                              capture_output=True, text=True).stdout.splitlines()
        print("\n".join(line[32:150] for line in logs if "alive" not in line)[-1500:])
        print("main alive:", sum("alive" in line for line in logs))
        pid = subprocess.run(["pgrep", "-f", f"{BIN} --hintergrund"], capture_output=True, text=True).stdout.split()[0]
        sample = subprocess.run(["sample", pid, "1"], capture_output=True, text=True).stdout
        main_thread = sample.split("Thread_")[1] if "Thread_" in sample else sample
        frames = [l.strip()[:110] for l in main_thread.splitlines()[1:60] if l.strip()]
        print("\n".join(frames[:45]))
    assert not app_running(), "App läuft nach dem Auftrag weiter"
    print("ok: Übergabe an die App")

    # Eigener Eintrag über seine Schnellaktion: dessen Einstellungen (Zusatz „ (klein)“) gelten; ein gelöschter
    # Eintrag ergibt einen Fehler im Verlauf statt einer Umwandlung mit falschen Einstellungen
    entry_id = "6F0E2B8C-1D3A-4C5B-9E7F-000000000103"
    SETTINGS.write_text(json.dumps({"manual": profile(), "entries": [
        {"id": entry_id, "name": "Klein", "action": "compress", "enabled": True,
         "profile": profile(suffix=" (klein)")}]}))
    own = write_scan(tmp / "eintrag.pdf", [scan_image(rng)])
    res = subprocess.run([str(BIN), "--eintrag", entry_id, str(own)], capture_output=True, text=True, timeout=60)
    assert res.returncode == 0, res
    result = tmp / "eintrag (klein).pdf"
    deadline = time.time() + 300
    while not result.exists() and time.time() < deadline:
        time.sleep(2)
    assert result.exists(), sorted(p.name for p in tmp.iterdir())
    gone = "6F0E2B8C-1D3A-4C5B-9E7F-000000000199"
    res = subprocess.run([str(BIN), "--eintrag", gone, str(own)], capture_output=True, text=True, timeout=60)
    assert res.returncode == 0, res
    deadline = time.time() + 120
    latest = {}
    while time.time() < deadline:
        latest = json.loads(HISTORY.read_text())[0]
        if latest["status"] == "failed":
            break
        time.sleep(1)
    assert latest["status"] == "failed" and "no longer exists" in latest["message"], latest
    # Der Fehler bleibt im Fortschrittsfenster stehen, bis man ihn entfernt: die App läuft weiter
    time.sleep(25)
    assert app_running(), "App beendet, obwohl ein Fehler im Fortschrittsfenster steht"
    stop_app()
    print("ok: eigener Eintrag")

    # Ende zu Ende wie ein Klick im Finder: automator führt die erzeugte Schnellaktion aus (prüft den von der App
    # geänderten Workflow: Befehl, Info.plist)
    automator = shutil.which("automator")
    if automator:
        SETTINGS.write_text(json.dumps({"manual": profile(), "entries": [
            {"id": entry_id, "name": "Über Finder", "action": "compress", "enabled": True,
             "profile": profile(suffix=" (finder)")}]}))
        subprocess.run([str(BIN), "--schnellaktionen-einrichten"], check=True, timeout=60)
        finder = write_scan(tmp / "finder.pdf", [scan_image(rng)])
        res = subprocess.run([automator, "-i", str(finder), str(services / "Über Finder.workflow")],
                             capture_output=True, text=True, timeout=180)
        print(res.stdout, res.stderr)
        assert res.returncode == 0, res
        result = tmp / "finder (finder).pdf"
        deadline = time.time() + 300
        while not result.exists() and time.time() < deadline:
            time.sleep(2)
        assert result.exists(), sorted(p.name for p in tmp.iterdir())
        deadline = time.time() + 60
        while app_running() and time.time() < deadline:
            time.sleep(2)
        print("ok: Schnellaktion über automator")
    else:
        print("Hinweis: automator fehlt, Prüfung übersprungen")

    # Fortschrittsfenster (Standard: an) statt Mitteilungen: alle Dokumente eines Auftrags, fertige verschwinden nach
    # 10 s, ein Fehler bleibt stehen und hält die App am Laufen; Bildschirmfotos während und nach der Umwandlung
    stop_app()
    SETTINGS.write_text(json.dumps({"manual": profile(), "entries": [
        {"id": entry_id, "name": "Fenster", "action": "compress", "enabled": True,
         "profile": profile(suffix=" (fenster)")}]}))
    docs = [write_scan(tmp / f"fenster {i}.pdf", [scan_image(rng)] * 6) for i in (1, 2, 3)]
    since = time.strftime("%Y-%m-%d %H:%M:%S")
    res = subprocess.run([str(BIN), "--eintrag", entry_id, *map(str, docs)], capture_output=True, text=True, timeout=60)
    assert res.returncode == 0, res
    wait_for(lambda: logged(since, "panel shown"), 120, "Fortschrittsfenster erscheint nicht")
    time.sleep(3)  # erste Seiten fertig: Balken mit Prozent, dahinter wartende Dokumente
    screenshot("fortschrittsfenster-laufend")
    done = [tmp / f"fenster {i} (fenster).pdf" for i in (1, 2, 3)]
    wait_for(lambda: all(p.exists() for p in done), 600, "Umwandlungen nicht fertig")
    subprocess.run([str(BIN), "--eintrag", gone, str(docs[0])], check=True, timeout=60)
    wait_for(lambda: json.loads(HISTORY.read_text())[0]["status"] == "failed", 60, "Fehler fehlt im Verlauf")
    time.sleep(2)
    screenshot("fortschrittsfenster-fertig")
    wait_for(lambda: logged(since, "finished removed"), 30, "Fertige Dokumente verschwinden nicht")
    time.sleep(12)
    assert app_running(), "App beendet, obwohl ein Fehler im Fortschrittsfenster steht"
    log = app_log(since)
    print("\n".join(line[32:160] for line in log if "panel" in line)[-2500:])
    assert not [line for line in log if "PDFMRC notify" in line], [line for line in log if "notify" in line]
    print("ok: Fortschrittsfenster (Ablauf, Fehler bleibt, keine Mitteilungen)")

    # Maus: über dem Fenster steht die Zeit still, ✕ schließt es, danach beendet sich die App. Nur möglich, wenn dieser
    # Prozess Mausereignisse senden darf (Bedienungshilfen), sonst verwirft macOS sie stillschweigend.
    if mouse_access():
        x, y, w, h = panel_frame(since)
        top = screen_height() - (y + h)  # Mausereignisse zählen von oben, Fensterrahmen von unten
        mouse("move", x + w / 2, top + 20)
        try:
            wait_for(lambda: logged(since, "panel hover on"), 15, "Mauszeiger über dem Fenster nicht erkannt")
        except AssertionError:
            print("Fenster", (x, y, w, h), "Bildschirmhöhe", screen_height(), "Ziel", (x + w / 2, top + 20),
                  "Mauszeiger", cursor())
            subprocess.run(["screencapture", "-C", "-x", str(SHOTS / "fortschrittsfenster-maus.png")], check=False)
            raise
        removed = count_logged(since, "finished removed")
        again = docs[1]  # Ergebnis gibt es schon: sofort fertig („already exists“)
        subprocess.run([str(BIN), "--eintrag", entry_id, str(again)], check=True, timeout=60)
        wait_for(lambda: json.loads(HISTORY.read_text())[0]["source"] == str(again), 60, "Auftrag nicht fertig")
        time.sleep(15)
        assert count_logged(since, "finished removed") == removed, "Zeit lief weiter, obwohl die Maus über dem Fenster war"
        mouse("move", x - 300, top + h + 300)
        wait_for(lambda: count_logged(since, "finished removed") > removed, 30,
                 "Fertiges Dokument verschwindet nach dem Verlassen nicht")
        x, y, w, h = panel_frame(since)
        top = screen_height() - (y + h)
        mouse("click", x + w - 22, top + 22)
        wait_for(lambda: logged(since, "panel hidden"), 10, "✕ schließt das Fenster nicht")
        wait_for(lambda: not app_running(), 30, "App beendet sich nach dem Schließen des Fensters nicht")
        # Mauszeiger nicht dort stehen lassen: Das nächste Fenster erschiene unter ihm und hielte die Zeit an
        mouse("move", x - 300, screen_height() / 2)
        print("ok: Fortschrittsfenster mit der Maus (Zeit steht still, ✕ schließt)")
    else:
        print("Hinweis: keine Erlaubnis für Mausereignisse, Maus und ✕ im Fortschrittsfenster nicht geprüft")
        stop_app()

    # Fortschritt je Seite (paperless-mrc: MRC_PROGRESS); auf der Kommandozeile auf stderr
    pages = write_scan(tmp / "fortschritt.pdf", [scan_image(rng), scan_image(rng)])
    SETTINGS.write_text(json.dumps({"manual": profile(), "quickAction": profile()}))
    res = subprocess.run([str(BIN), "--kontextmenue", str(pages)], capture_output=True, text=True, timeout=900)
    steps = [line for line in res.stderr.splitlines() if line.startswith("fortschritt.pdf: ")]
    assert steps == ["fortschritt.pdf: 0 %", "fortschritt.pdf: 50 %", "fortschritt.pdf: 100 %"], res.stderr
    # Fortschrittszeilen gehören nicht ins Protokoll (Anzeige, Verlauf)
    assert res.stdout.strip() and "paperless-mrc-progress" not in res.stdout, res.stdout
    latest = json.loads(HISTORY.read_text())[0]
    assert latest["source"] == str(pages) and "paperless-mrc-progress" not in latest["log"], latest["log"]
    print("ok: Fortschritt")


FINDER_ON = {"ContextMenu": True, "FinderPreview": True, "ServicesMenu": True, "TouchBar": False}


def read_pbs() -> dict:
    """Dienste-Einstellungen von macOS (wie die Systemeinstellungen sie speichern)."""
    return plistlib.loads(subprocess.run(["defaults", "export", "pbs", "-"], capture_output=True, check=True).stdout)


def services_status() -> dict:
    return read_pbs().get("NSServicesStatus", {})


def finder_modes(title: str) -> dict | None:
    return services_status().get(f"(null) - {title} - runWorkflowAsService", {}).get("presentation_modes")


def workflow_command(workflow: Path) -> str:
    with open(workflow / "Contents/document.wflow", "rb") as f:
        return plistlib.load(f)["actions"][0]["action"]["ActionParameters"]["COMMAND_STRING"]


def workflow_info(workflow: Path) -> dict:
    with open(workflow / "Contents/Info.plist", "rb") as f:
        return plistlib.load(f)


def app_running() -> bool:
    return subprocess.run(["pgrep", "-f", f"{BIN} --hintergrund"], capture_output=True).returncode == 0


def stop_app() -> None:
    """Hintergrund-App beenden (z. B. wenn ein Fehler im Fortschrittsfenster sie am Laufen hält)."""
    subprocess.run(["pkill", "-f", f"{BIN} --hintergrund"], check=False)
    deadline = time.time() + 20
    while app_running() and time.time() < deadline:
        time.sleep(1)


def wait_for(check, seconds: float, message: str) -> None:
    deadline = time.time() + seconds
    while time.time() < deadline:
        if check():
            return
        time.sleep(1)
    raise AssertionError(message)


def app_log(since: str) -> list[str]:
    """Zeilen „PDFMRC …“ der App seit `since` (Ortszeit, YYYY-MM-DD HH:MM:SS)."""
    return subprocess.run(["log", "show", "--start", since, "--style", "compact", "--predicate",
                           'process == "pdf-mrc" AND eventMessage BEGINSWITH "PDFMRC"'],
                          capture_output=True, text=True).stdout.splitlines()


def logged(since: str, text: str) -> bool:
    return any(text in line for line in app_log(since))


def count_logged(since: str, text: str) -> int:
    return sum(text in line for line in app_log(since))


def screenshot(name: str) -> None:
    SHOTS.mkdir(exist_ok=True)
    subprocess.run(["screencapture", "-x", str(SHOTS / f"{name}.png")], check=False)


def panel_frame(since: str) -> tuple[float, float, float, float]:
    """Letzter Rahmen des Fortschrittsfensters (x, y, Breite, Höhe; y von unten)."""
    frames = [re.search(r"panel frame \{\{(-?[\d.]+), (-?[\d.]+)\}, \{([\d.]+), ([\d.]+)\}\}", line)
              for line in app_log(since)]
    found = [tuple(float(v) for v in m.groups()) for m in frames if m]
    assert found, "Rahmen des Fortschrittsfensters fehlt im Protokoll"
    return found[-1]


CG = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"


class _Point(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]


class _Rect(ctypes.Structure):
    _fields_ = [("origin", _Point), ("size", _Point)]


def mouse_access() -> bool:
    try:
        cg = ctypes.CDLL(CG)
        cg.CGPreflightPostEventAccess.restype = ctypes.c_bool
        return bool(cg.CGPreflightPostEventAccess())
    except (OSError, AttributeError):
        return False


def screen_height() -> float:
    cg = ctypes.CDLL(CG)
    cg.CGMainDisplayID.restype = ctypes.c_uint32
    cg.CGDisplayBounds.argtypes = [ctypes.c_uint32]
    cg.CGDisplayBounds.restype = _Rect
    return cg.CGDisplayBounds(cg.CGMainDisplayID()).size.y


def cursor() -> tuple[float, float]:
    """Position des Mauszeigers (von oben links)."""
    cg = ctypes.CDLL(CG)
    cg.CGEventCreate.restype = ctypes.c_void_p
    cg.CGEventCreate.argtypes = [ctypes.c_void_p]
    cg.CGEventGetLocation.restype = _Point
    cg.CGEventGetLocation.argtypes = [ctypes.c_void_p]
    event = cg.CGEventCreate(None)
    point = cg.CGEventGetLocation(event)
    return point.x, point.y


def mouse(kind: str, x: float, y: float) -> None:
    """Maus bewegen („move“) oder dort links klicken („click“); Punkte von oben links des Hauptbildschirms."""
    cg = ctypes.CDLL(CG)
    cg.CGEventCreateMouseEvent.restype = ctypes.c_void_p
    cg.CGEventCreateMouseEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint32, _Point, ctypes.c_uint32]
    cg.CGEventPost.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
    cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    cf.CFRelease.argtypes = [ctypes.c_void_p]
    # kCGEventMouseMoved, kCGEventLeftMouseDown, kCGEventLeftMouseUp; kCGHIDEventTap; kCGMouseButtonLeft
    for event_type in ([5] if kind == "move" else [5, 1, 2]):
        event = cg.CGEventCreateMouseEvent(None, event_type, _Point(x, y), 0)
        cg.CGEventPost(0, event)
        cf.CFRelease(event)
        time.sleep(0.2)


if __name__ == "__main__":
    main()
