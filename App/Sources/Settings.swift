// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

enum OutputMode: String, Codable {
    case copy     // "<Name><Zusatz>.pdf" neben dem Original
    case replace  // Original in den Papierkorb, Ergebnis an seine Stelle
}

/// Ein Satz Einstellungen. Standardwerte = Standardwerte von paperless-mrc.
struct Profile: Codable, Equatable {
    // Texterkennung
    var languages = "deu+eng"  // mitgeliefert; weitere in der App nachladbar
    var keepTextLayer = true
    var rotate = true
    var rotateThreshold = 12.0
    var rotateCheck = true  // unsichere Drehung per Texterkennung in beiden Lagen entscheiden
    var deskew = true
    var deskewMinAngle = 0.2
    var deskewMaxAngle = 5.0
    var deskewConfidence = 1.3
    // Seitenauswahl
    var mixedPdfs = true
    var skipPhotos = true
    var photoPaperPercent = 50.0
    var photoMinWords = 10
    var vectorPages = true
    var vectorMinItems = 1000
    var vectorDpi = 300
    var force = false  // jede Seite rendern und wie einen Scan behandeln (MRC_FORCE)
    // Leere Seiten
    var removeBlank = true
    var blankInkPercent = 0.005
    var blankInkContrast = 20  // Helligkeitsstufen, ab denen ein Pixel für die Leerseitenprüfung als Tinte zählt
    var blankPaperPercent = 90.0
    // Qualität und Größe
    var bgDownsample = 2
    var bgRate = 200.0
    var fitA4 = true  // unplausibel große Seiten verkleinern (Name historisch; Ziel: fitPageSize)
    var fitPageSize = "a4"  // a4, letter, legal
    var maxDpi = 0  // 0 = aus
    var sharpen = 150  // %, 0 = aus
    var sharpenRadius = 1.5
    var maskFactor = 0.5
    var jobs = 0  // gleichzeitig verarbeitete Seiten; 0 = automatisch (Anzahl Kerne)
    // Ausgabe
    var output = OutputMode.copy
    var suffix = L(" (compressed)")  // deutsch „ (komprimiert)“

    /// Zielformate für die Korrektur unplausibler Seitengrößen (wie PAGE_SIZES in paperless-mrc).
    static let pageSizes = ["a4", "letter", "legal"]

    init() {}

    /// Fehlende Schlüssel (Einstellungsdatei einer älteren Version) erhalten den Standardwert,
    /// statt alle gespeicherten Einstellungen zu verwerfen.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Profile()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            try c.decodeIfPresent(T.self, forKey: key) ?? fallback
        }
        languages = try value(.languages, d.languages)
        keepTextLayer = try value(.keepTextLayer, d.keepTextLayer)
        rotate = try value(.rotate, d.rotate)
        rotateThreshold = try value(.rotateThreshold, d.rotateThreshold)
        rotateCheck = try value(.rotateCheck, d.rotateCheck)
        deskew = try value(.deskew, d.deskew)
        deskewMinAngle = try value(.deskewMinAngle, d.deskewMinAngle)
        deskewMaxAngle = try value(.deskewMaxAngle, d.deskewMaxAngle)
        deskewConfidence = try value(.deskewConfidence, d.deskewConfidence)
        mixedPdfs = try value(.mixedPdfs, d.mixedPdfs)
        skipPhotos = try value(.skipPhotos, d.skipPhotos)
        photoPaperPercent = try value(.photoPaperPercent, d.photoPaperPercent)
        photoMinWords = try value(.photoMinWords, d.photoMinWords)
        vectorPages = try value(.vectorPages, d.vectorPages)
        vectorMinItems = try value(.vectorMinItems, d.vectorMinItems)
        vectorDpi = try value(.vectorDpi, d.vectorDpi)
        force = try value(.force, d.force)
        removeBlank = try value(.removeBlank, d.removeBlank)
        blankInkPercent = try value(.blankInkPercent, d.blankInkPercent)
        blankInkContrast = try value(.blankInkContrast, d.blankInkContrast)
        blankPaperPercent = try value(.blankPaperPercent, d.blankPaperPercent)
        bgDownsample = try value(.bgDownsample, d.bgDownsample)
        bgRate = try value(.bgRate, d.bgRate)
        fitA4 = try value(.fitA4, d.fitA4)
        fitPageSize = try value(.fitPageSize, d.fitPageSize)
        maxDpi = try value(.maxDpi, d.maxDpi)
        sharpen = try value(.sharpen, d.sharpen)
        sharpenRadius = try value(.sharpenRadius, d.sharpenRadius)
        maskFactor = try value(.maskFactor, d.maskFactor)
        jobs = try value(.jobs, d.jobs)
        output = try value(.output, d.output)
        suffix = try value(.suffix, d.suffix)
    }

    /// Werte auf die gültigen Bereiche begrenzt – dieselben wie RANGES in paperless-mrc (main.py) und in den Tooltips.
    func clamped() -> Profile {
        func c<T: Comparable>(_ value: T, _ lo: T, _ hi: T) -> T { min(max(value, lo), hi) }
        var p = self
        p.rotateThreshold = c(rotateThreshold, 0, 100)
        p.deskewMinAngle = c(deskewMinAngle, 0, 2)
        p.deskewMaxAngle = c(deskewMaxAngle, 0.5, 45)
        p.deskewConfidence = c(deskewConfidence, 1, 3)
        p.photoPaperPercent = c(photoPaperPercent, 0, 100)
        p.photoMinWords = c(photoMinWords, 0, 100)
        p.vectorMinItems = c(vectorMinItems, 1, 100_000)
        p.vectorDpi = c(vectorDpi, 150, 600)
        p.blankInkPercent = c(blankInkPercent, 0, 1)
        p.blankInkContrast = c(blankInkContrast, 10, 100)
        if !Profile.pageSizes.contains(fitPageSize) { p.fitPageSize = "a4" }
        p.blankPaperPercent = c(blankPaperPercent, 0, 100)
        p.bgDownsample = c(bgDownsample, 1, 4)
        p.bgRate = c(bgRate, 50, 800)
        p.maxDpi = maxDpi == 0 ? 0 : c(maxDpi, 150, 1200)
        p.sharpen = c(sharpen, 0, 300)
        p.sharpenRadius = c(sharpenRadius, 0.5, 5)
        p.maskFactor = c(maskFactor, 0.1, 1)
        p.jobs = c(jobs, 0, 16)
        return p
    }

    /// Umgebungsvariablen, über die paperless-mrc die Einstellungen liest.
    var environment: [String: String] {
        func flag(_ on: Bool) -> String { on ? "true" : "false" }
        var env = [
            "PAPERLESS_OCR_LANGUAGE": languages.trimmingCharacters(in: .whitespaces),
            "PAPERLESS_OCR_ROTATE_PAGES": flag(rotate),
            "PAPERLESS_OCR_ROTATE_PAGES_THRESHOLD": String(rotateThreshold),
            "PAPERLESS_OCR_DESKEW": flag(deskew),
            "MRC_KEEP_TEXT_LAYER": flag(keepTextLayer),
            "MRC_ROTATE_CHECK": flag(rotateCheck),
            "MRC_DESKEW_MIN_ANGLE": String(deskewMinAngle),
            "MRC_DESKEW_MAX_ANGLE": String(deskewMaxAngle),
            "MRC_DESKEW_MIN_CONFIDENCE": String(deskewConfidence),
            "MRC_MIXED_PDFS": flag(mixedPdfs),
            "MRC_SKIP_PHOTOS": flag(skipPhotos),
            "MRC_PHOTO_PAPER_PERCENT": String(photoPaperPercent),
            "MRC_PHOTO_MIN_WORDS": String(photoMinWords),
            "MRC_VECTOR_PAGES": flag(vectorPages),
            "MRC_VECTOR_MIN_ITEMS": String(vectorMinItems),
            "MRC_VECTOR_DPI": String(vectorDpi),
            "MRC_FORCE": flag(force),
            "MRC_REMOVE_BLANK_PAGES": flag(removeBlank),
            "MRC_BLANK_INK_PERCENT": String(blankInkPercent),
            "MRC_BLANK_INK_CONTRAST": String(blankInkContrast),
            "MRC_BLANK_PAPER_PERCENT": String(blankPaperPercent),
            "MRC_BG_DOWNSAMPLE": String(bgDownsample),
            "MRC_BG_COMPRESSION_RATE": String(bgRate),
            "MRC_FIT_A4": flag(fitA4),
            "MRC_FIT_PAGE_SIZE": fitPageSize,
            "MRC_MAX_DPI": String(maxDpi),
            "MRC_SHARPEN": String(sharpen),
            "MRC_SHARPEN_RADIUS": String(sharpenRadius),
            "MRC_MASK_FACTOR": String(maskFactor),
        ]
        if jobs > 0 {
            env["PAPERLESS_THREADS_PER_WORKER"] = String(jobs)
        }
        return env
    }
}

/// Eigener Eintrag im Finder-Kontextmenü (Schnellaktion): Name = Menütitel, Aktion und eigene Einstellungen.
struct ContextEntry: Codable, Equatable, Identifiable {
    enum Action: String, Codable, CaseIterable {
        case compress         // komprimieren (Ausgabe wie in den Einstellungen)
        case compressAndSend  // komprimieren und an Paperless senden (lokale Datei bleibt)

        var title: String {
            switch self {
            case .compress: return L("Compress")
            case .compressAndSend: return L("Compress and send to Paperless")
            }
        }

        var kind: JobKind { self == .compress ? .compress : .compressAndSend }
    }

    var id = UUID()
    var name: String
    var action = Action.compress
    var enabled = true
    var profile = Profile()

    init(id: UUID = UUID(), name: String, action: Action = .compress, enabled: Bool = true,
         profile: Profile = Profile()) {
        self.id = id
        self.name = name
        self.action = action
        self.enabled = enabled
        self.profile = profile
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "PDF MRC"
        action = try c.decodeIfPresent(Action.self, forKey: .action) ?? .compress
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        profile = try c.decodeIfPresent(Profile.self, forKey: .profile) ?? Profile()
    }

    /// Feste Kennungen für die bis 1.3 festen Einträge: Einstellungen und Schnellaktionen, die getrennt voneinander
    /// übernommen werden (App-Oberfläche, Start), meinen so denselben Eintrag.
    static let compressID = UUID(uuidString: "A1C0E4F2-0000-4000-8000-000000000001")!
    static let compressAndSendID = UUID(uuidString: "A1C0E4F2-0000-4000-8000-000000000002")!

    static var standard: ContextEntry { ContextEntry(id: compressID, name: L("Compress PDF (MRC)")) }
}

/// Manuelle Umwandlung, eigene Kontextmenü-Einträge, Paperless.
/// Gespeichert als JSON, damit auch der Aufruf aus dem Kontextmenü sie lesen kann.
struct AppSettings: Codable, Equatable {
    var manual = Profile()
    var entries = [ContextEntry.standard]
    var paperlessURL = ""  // API-Token liegt im Schlüsselbund (PaperlessToken)

    init() {}

    private enum LegacyKeys: String, CodingKey {
        case quickAction  // bis 1.3: ein Profil für „Compress PDF (MRC)“ und „Compress and Send to Paperless“
    }

    /// Fehlende Schlüssel (ältere Version) erhalten den Standardwert. Ohne „entries“ (bis 1.3) werden die festen
    /// Einträge übernommen: mit ihrem bisherigen Profil, eingeschaltet, wenn ihre Schnellaktion eingerichtet war.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        manual = try c.decodeIfPresent(Profile.self, forKey: .manual) ?? Profile()
        paperlessURL = try c.decodeIfPresent(String.self, forKey: .paperlessURL) ?? ""
        if let entries = try c.decodeIfPresent([ContextEntry].self, forKey: .entries) {
            self.entries = entries
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            let profile = try legacy.decodeIfPresent(Profile.self, forKey: .quickAction) ?? Profile()
            let firstRun = !UserDefaults.standard.bool(forKey: "quickActionsSetUp")
            let compressOn = firstRun || QuickAction.compress.isInstalledAnyName
                || ContextEntries.isInstalled(ContextEntry.compressID)
            entries = [ContextEntry(id: ContextEntry.compressID, name: L("Compress PDF (MRC)"),
                                    enabled: compressOn, profile: profile)]
            if QuickAction.compressAndSend.isInstalledAnyName {
                entries.append(ContextEntry(id: ContextEntry.compressAndSendID, name: L("Compress and Send to Paperless"),
                                            action: .compressAndSend, profile: profile))
            }
        }
    }

    /// Profil für Aufträge ohne Eintrag (Kommandozeile, Schnellaktionen bis 1.3): erster Eintrag mit dieser Aktion,
    /// sonst der erste Eintrag, sonst Standard.
    func profile(for kind: JobKind) -> Profile {
        (entries.first { $0.action.kind == kind } ?? entries.first)?.profile ?? Profile()
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/mac-pdf-mrc/settings.json")

    /// Ohne Einstellungsdatei nach Einrichtung durch eine Version bis 1.3: wie eine Datei ohne „entries“ lesen, damit
    /// eine dort ausgeschaltete Schnellaktion ausgeschaltet bleibt (die Standardwerte hätten sie eingeschaltet).
    private static var setUpBefore14: Bool {
        UserDefaults.standard.bool(forKey: "quickActionsSetUp") && !UserDefaults.standard.bool(forKey: "contextEntriesSetUp")
    }

    static func load() -> AppSettings {
        guard let data = (try? Data(contentsOf: url)) ?? (setUpBefore14 ? Data("{}".utf8) : nil),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return settings
    }

    /// Einstellungen bis 1.3 (ohne „entries“, auch ohne Datei): übernommene Einträge einmal speichern, bevor die festen
    /// Schnellaktionen entfernt werden.
    static func migrateFile() {
        if let data = try? Data(contentsOf: url) {
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["entries"] == nil
            else { return }
        } else if !setUpBefore14 {
            return
        }
        try? load().save()
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url, options: .atomic)
    }
}

final class SettingsStore: ObservableObject {
    @Published var settings = AppSettings.load() {
        didSet { try? settings.save() }
    }
}
