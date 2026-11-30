// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

/// Kennzahlen aus der maschinenlesbaren Ergebniszeile von paperless-mrc.
struct MRCResult {
    var compressed = false
    var sizeBefore: Int?
    var sizeAfter: Int?
    var pages: Int?

    init(_ json: [String: Any]?) {
        guard let json else { return }
        func n(_ key: String) -> Int? { (json[key] as? NSNumber)?.intValue }
        compressed = json["status"] as? String == "compressed"
        sizeBefore = n("size_before")
        sizeAfter = n("size_after")
        pages = n("pages")
    }
}

struct Conversion {
    let message: String  // Ergebniszeile von paperless-mrc
    let log: String      // alle Meldungen von paperless-mrc
    let output: URL?     // nil: keine Datei erzeugt (nicht verkleinerbar, Fehler, übersprungen)
    var result = MRCResult(nil)
}

enum ConversionError: LocalizedError {
    case emptySuffix
    case toolMissing(String)
    case stalled(Int)

    var errorDescription: String? {
        switch self {
        case .emptySuffix:
            return L("The file name suffix must not be empty.")
        case .toolMissing(let path):
            return L("paperless-mrc not found (%@). Please reinstall the app.", path)
        case .stalled(let minutes):
            return L("No progress for %lld minutes – conversion stopped, file unchanged.", minutes)
        }
    }
}

/// Ruft paperless-mrc auf einer Kopie der PDF auf (Schnittstelle wie in Paperless: DOCUMENT_WORKING_PATH).
/// paperless-mrc ersetzt die Kopie nur, wenn das Ergebnis geprüft und kleiner ist.
enum Converter {
    /// So wird paperless-mrc gestartet.
    struct Runtime {
        let executable: URL
        let arguments: [String]
        let path: [String]
        let environment: [String: String]
    }

    /// Eigenständige App: Python, paperless-mrc und Werkzeuge liegen im App-Paket (build_app.sh --standalone).
    /// Sonst Homebrew-Installation (install.sh): paperless-mrc laut Info.plist, Werkzeuge aus Homebrew.
    static var runtime: Runtime? {
        let fm = FileManager.default
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        let python = resources.appendingPathComponent("python/bin/python3")
        if fm.isExecutableFile(atPath: python.path) {
            return Runtime(executable: python, arguments: ["-m", "paperless_mrc.main"],
                           path: [python.deletingLastPathComponent().path, contents.appendingPathComponent("Helpers").path,
                                  "/usr/bin", "/bin", "/usr/sbin", "/sbin"],
                           environment: ["TESSDATA_PREFIX": Languages.directory.path,
                                         // das App-Paket bleibt unverändert (Signatur), keine fremden Pakete
                                         "PYTHONDONTWRITEBYTECODE": "1", "PYTHONNOUSERSITE": "1",
                                         "PYMUPDF_SUGGEST_LAYOUT_ANALYZER": "0"])
        }
        let tool = homebrewTool
        guard fm.isExecutableFile(atPath: tool.path) else { return nil }
        return Runtime(executable: tool, arguments: [],
                       path: [tool.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin",
                              "/bin"],
                       environment: [:])
    }

    private static var homebrewTool: URL {
        if let path = Bundle.main.object(forInfoDictionaryKey: "MRCPaperlessPath") as? String {
            return URL(fileURLWithPath: path)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/paperless-mrc")
    }

    /// Komprimierte Arbeitskopie in einem temporären Ordner (vom Aufrufer zu löschen).
    struct CompressedCopy {
        let directory: URL
        let file: URL      // unter dem Originalnamen; unverändert, wenn changed == false
        let message: String
        let log: String
        let changed: Bool
        let result: MRCResult
    }

    /// progress: Anteil fertiger Seiten (0…1), gemeldet von paperless-mrc (MRC_PROGRESS).
    static func compressCopy(_ src: URL, with profile: Profile,
                             progress: (@Sendable (Double) -> Void)? = nil) throws -> CompressedCopy {
        let fm = FileManager.default
        guard let runtime else { throw ConversionError.toolMissing(homebrewTool.path) }
        if Languages.isManaged {
            try Languages.prepare()
            let missing = Languages.missing(profile.languages)
            guard missing.isEmpty else { throw LanguageError.missing(missing) }
        }

        // Arbeitskopie auf demselben Laufwerk, unter dem Originalnamen (für die Meldungen)
        let workDir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: src,
                                 create: true)
        do {
            let work = workDir.appendingPathComponent(src.lastPathComponent)
            try fm.copyItem(at: src, to: work)

            let prefix = "paperless-mrc: "
            let resultPrefix = "paperless-mrc-result: "
            let output = try run(runtime, on: work, with: profile, progress: progress).split(separator: "\n")
                .map(String.init)
            let lines = output.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
            // Ergebnis aus der maschinenlesbaren Zeile (übersetzbar); ältere paperless-mrc: letzte Meldung
            var message: String
            let json = output.last(where: { $0.hasPrefix(resultPrefix) }).flatMap {
                try? JSONSerialization.jsonObject(with: Data($0.dropFirst(resultPrefix.count).utf8)) as? [String: Any]
            }
            if let json {
                message = describeResult(json)
            } else {
                message = lines.last ?? L("No response from paperless-mrc")
                if message.hasPrefix(src.lastPathComponent + ": ") {
                    message.removeFirst(src.lastPathComponent.count + 2)
                }
            }
            var log = lines.joined(separator: "\n")
            var result = MRCResult(json)
            var changed = !fm.contentsEqual(atPath: src.path, andPath: work.path)
            if changed && !rendersWithQuartz(work) {
                // Ergebnis verwerfen: Arbeitskopie wieder wie das Original, Original bleibt unangetastet
                changed = false
                message = L("result could not be displayed by macOS – unchanged")
                log += (log.isEmpty ? "" : "\n") + message
                result.compressed = false
                result.sizeAfter = nil
                try? fm.removeItem(at: work)
                try fm.copyItem(at: src, to: work)
            }
            return CompressedCopy(directory: workDir, file: work, message: message, log: log, changed: changed,
                                  result: result)
        } catch {
            try? fm.removeItem(at: workDir)
            throw error
        }
    }

    static func convert(_ src: URL, with profile: Profile,
                        progress: (@Sendable (Double) -> Void)? = nil) throws -> Conversion {
        let fm = FileManager.default
        var dest = src
        if profile.output == .copy {
            guard !profile.suffix.isEmpty else { throw ConversionError.emptySuffix }
            dest = src.deletingLastPathComponent()
                .appendingPathComponent(src.deletingPathExtension().lastPathComponent + profile.suffix + ".pdf")
            if fm.fileExists(atPath: dest.path) {
                return Conversion(message: L("%@ already exists – skipped", dest.lastPathComponent), log: "",
                                  output: nil)
            }
        }
        let copy = try compressCopy(src, with: profile, progress: progress)
        defer { try? fm.removeItem(at: copy.directory) }
        let work = copy.file
        let message = copy.message
        let log = copy.log

        if !copy.changed {
            return Conversion(message: message, log: log, output: nil, result: copy.result)
        }
        if profile.output == .replace {
            // Ergebnis erst neben das Original legen; schlägt der Papierkorb fehl, bleibt das Original
            let staged = src.deletingLastPathComponent().appendingPathComponent(".\(src.lastPathComponent).mrc-neu")
            try? fm.removeItem(at: staged)  // Rest eines abgebrochenen früheren Laufs
            try fm.moveItem(at: work, to: staged)
            var trashed: NSURL?
            do {
                try fm.trashItem(at: src, resultingItemURL: &trashed)
            } catch {
                try? fm.removeItem(at: staged)
                throw error
            }
            do {
                try fm.moveItem(at: staged, to: src)
            } catch {
                // Original aus dem Papierkorb zurückholen, damit am alten Ort nichts fehlt
                if let trashed = trashed as URL? { try? fm.moveItem(at: trashed, to: src) }
                try? fm.removeItem(at: staged)
                throw error
            }
        } else {
            try fm.moveItem(at: work, to: dest)
        }
        return Conversion(message: message, log: log, output: dest, result: copy.result)
    }

    /// Prüfung des Ergebnisses mit dem PDF-Darsteller von macOS (statt Poppler in paperless-mrc,
    /// MRC_POPPLER_CHECK=false): Das Dokument muss sich öffnen und jede Seite zeichnen lassen.
    /// Seitenzahl und Textebene prüft paperless-mrc selbst.
    static func rendersWithQuartz(_ url: URL) -> Bool {
        guard let document = CGPDFDocument(url as CFURL), document.isUnlocked, document.numberOfPages > 0 else {
            return false
        }
        let size = 32
        for index in 1...document.numberOfPages {
            guard let page = document.page(at: index) else { return false }
            let box = page.getBoxRect(.mediaBox)
            guard box.width > 0, box.height > 0,
                  let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.scaleBy(x: CGFloat(size) / box.width, y: CGFloat(size) / box.height)
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(page)
        }
        return true
    }

    private static func run(_ runtime: Runtime, on work: URL, with profile: Profile,
                            progress: (@Sendable (Double) -> Void)?) throws -> String {
        let process = Process()
        process.executableURL = runtime.executable
        process.arguments = runtime.arguments
        var env = ProcessInfo.processInfo.environment
        env["PYTHONPATH"] = nil
        env["PYTHONHOME"] = nil
        env.merge(runtime.environment) { $1 }
        env.merge(profile.environment) { $1 }
        env["DOCUMENT_WORKING_PATH"] = work.path
        // Protokoll in der Sprache der App, mit Zeiten je Schritt (für den Verlauf)
        env["MRC_LANGUAGE"] = Bundle.main.preferredLocalizations.first == "de" ? "de" : "en"
        env["MRC_TIMING"] = "true"
        env["MRC_PROGRESS"] = progress == nil ? "false" : "true"
        // Ergebnisprüfung ohne Poppler (nicht mitgeliefert): stattdessen rendersWithQuartz
        env["MRC_POPPLER_CHECK"] = "false"
        env["PATH"] = runtime.path.joined(separator: ":")
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let output = Output(progress: progress)
        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { output.append(chunk) }
        }
        try process.run()
        // Zeitlimit: paperless-mrc meldet mit MRC_TIMING jede fertige Seite. Kommt so lange nichts, hängt ein
        // Werkzeug (z. B. Tesseract) – dann den ganzen Prozessbaum beenden, damit weitere Aufträge laufen können.
        var stalled = false
        while process.isRunning {
            Thread.sleep(forTimeInterval: 0.5)
            if output.idle > stallLimit {
                stalled = true
                killTree(process.processIdentifier)
                break
            }
        }
        process.waitUntilExit()
        reader.readabilityHandler = nil
        output.append(reader.readDataToEndOfFile())
        if stalled { throw ConversionError.stalled(max(Int(stallLimit / 60), 1)) }
        return output.text
    }

    /// So lange darf paperless-mrc ohne jede Ausgabe laufen (normal: eine Zeile je fertiger Seite, Sekunden bis
    /// wenige Minuten; paperless-mrc selbst bricht ein einzelnes Werkzeug nach 30 Minuten ab).
    static let stallLimit: TimeInterval =
        ProcessInfo.processInfo.environment["PDFMRC_STALL_SECONDS"].flatMap(Double.init) ?? 30 * 60  // Variable: CI

    /// Ausgabe des Prozesses, mitgelesen auf einem anderen Thread; merkt sich die Zeit der letzten Ausgabe und meldet
    /// Fortschrittszeilen („paperless-mrc-progress: {"done": n, "total": m}“) sofort weiter.
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var last = Date()
        private var scanned = 0  // bis hier nach vollständigen Zeilen durchsucht
        private let progress: (@Sendable (Double) -> Void)?
        private static let prefix = Data("paperless-mrc-progress: ".utf8)

        init(progress: (@Sendable (Double) -> Void)?) {
            self.progress = progress
        }

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            last = Date()
            var values: [Double] = []
            while progress != nil, let newline = data[scanned...].firstIndex(of: UInt8(ascii: "\n")) {
                let line = data[scanned..<newline]
                scanned = newline + 1
                guard line.starts(with: Self.prefix),
                      let json = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(Self.prefix.count)))
                          as? [String: Any],
                      let done = (json["done"] as? NSNumber)?.doubleValue,
                      let total = (json["total"] as? NSNumber)?.doubleValue, total > 0 else { continue }
                values.append(min(done / total, 1))
            }
            lock.unlock()
            values.forEach { progress?($0) }
        }

        var idle: TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return Date().timeIntervalSince(last)
        }

        /// Ausgabe ohne die Fortschrittszeilen (gehören nicht ins Protokoll).
        var text: String {
            lock.lock()
            defer { lock.unlock() }
            let all = String(decoding: data, as: UTF8.self)
            guard progress != nil else { return all }
            return all.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.hasPrefix("paperless-mrc-progress: ") }
                .joined(separator: "\n")
        }
    }

    /// Beendet einen Prozess samt aller Nachkommen (Python-Werker, Tesseract, recode_pdf …).
    static func killTree(_ root: pid_t) {
        var all: [pid_t] = []
        var queue = [root]
        while let pid = queue.popLast() {
            all.append(pid)
            let pgrep = Process()
            pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            pgrep.arguments = ["-P", String(pid)]
            let out = Pipe()
            pgrep.standardOutput = out
            guard (try? pgrep.run()) != nil else { continue }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            pgrep.waitUntilExit()
            queue += String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { pid_t($0) }
        }
        for pid in all.reversed() { kill(pid, SIGKILL) }
    }
}
