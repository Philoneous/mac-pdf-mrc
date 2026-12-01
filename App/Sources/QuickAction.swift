// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Finder-Schnellaktionen in ~/Library/Services. Die Vorlagen legt build_app.sh in Contents/Resources ab.
/// Fest ist nur noch „Send to Paperless“; Komprimieren läuft über eigene Einträge (ContextEntries, ab 1.4).
struct QuickAction {
    /// Englischer Name = Dateiname des Workflows; der Menütitel wird beim Einrichten in die Systemsprache übersetzt.
    let name: String
    /// Dateiname bis Version 1.0.1 (deutsch); wird beim Start durch den neuen ersetzt.
    let legacyName: String

    static let compress = QuickAction(name: "Compress PDF (MRC)", legacyName: "PDF komprimieren (MRC)")
    static let send = QuickAction(name: "Send to Paperless", legacyName: "An Paperless senden")
    static let compressAndSend = QuickAction(name: "Compress and Send to Paperless",
                                             legacyName: "Komprimieren und an Paperless senden")

    /// Beim Start der App (und vom Installer): „Send to Paperless“ neu schreiben (aktueller Pfad der App, Menütitel in
    /// der Systemsprache); die festen Komprimier-Schnellaktionen bis 1.3 durch eigene Einträge ersetzen.
    /// Rückgabe: Meldungen zu Einträgen, die nicht eingerichtet werden konnten.
    @discardableResult
    static func setUp() -> [String] {
        if send.migrateLegacy() || send.isInstalled {
            try? send.setInstalled(true)
        }
        AppSettings.migrateFile()  // übernimmt die festen Einträge (liest dafür, welche eingerichtet waren)
        for fixed in [compress, compressAndSend] {
            fixed.removeFixed()
        }
        let problems = ContextEntries.sync(AppSettings.load().entries)
        UserDefaults.standard.set(true, forKey: "quickActionsSetUp")
        UserDefaults.standard.set(true, forKey: "contextEntriesSetUp")
        return problems
    }

    private var fileName: String { "\(name).workflow" }

    static let services = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Services")

    private var installedURL: URL { Self.services.appendingPathComponent(fileName) }
    private var legacyURL: URL { Self.services.appendingPathComponent("\(legacyName).workflow") }

    /// Entfernt den Workflow mit dem alten deutschen Dateinamen; true, wenn er eingeschaltet war.
    private func migrateLegacy() -> Bool {
        guard FileManager.default.fileExists(atPath: legacyURL.path) else { return false }
        try? FileManager.default.removeItem(at: legacyURL)
        return true
    }

    var isInstalled: Bool {
        FileManager.default.fileExists(atPath: installedURL.path)
    }

    /// Bis 1.3 eingerichtet (englischer oder alter deutscher Dateiname, noch nicht durch einen Eintrag ersetzt).
    var isInstalledAnyName: Bool {
        [installedURL, legacyURL].contains { FileManager.default.fileExists(atPath: $0.path) && ContextEntries.owner($0) == nil }
    }

    /// Feste Schnellaktion bis 1.3 entfernen – nicht aber einen eigenen Eintrag gleichen Namens.
    private func removeFixed() {
        for url in [installedURL, legacyURL] where ContextEntries.owner(url) == nil {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func setInstalled(_ on: Bool) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: installedURL.path) {
            try fm.removeItem(at: installedURL)
        }
        if on {
            try Self.copyTemplate(name, to: installedURL)
            try Self.writeCommand(installedURL, replacing: nil)
            try Self.writeMenu(installedURL, title: L(name), owner: nil)
            Self.enableInFinder(title: L(name))
        }
        Self.flushServices()
    }

    static func copyTemplate(_ name: String, to url: URL) throws {
        let fm = FileManager.default
        guard let template = Bundle.main.resourceURL?.appendingPathComponent("\(name).workflow"),
              fm.fileExists(atPath: template.path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "\(name).workflow"])
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: template, to: url)
    }

    /// Trägt den Pfad dieser App in den Workflow ein (Platzhalter aus build_app.sh); replacing: Aufrufargumente der
    /// Vorlage durch andere ersetzen (eigene Einträge).
    static func writeCommand(_ workflow: URL, replacing: (old: String, new: String)?) throws {
        let workflowURL = workflow.appendingPathComponent("Contents/document.wflow")
        // Der Pfad steht im Befehl in doppelten Anführungszeichen: \ " $ ` für die Shell maskieren, dann für XML
        var executable = Bundle.main.executablePath ?? ""
        for character in ["\\", "\"", "$", "`"] {
            executable = executable.replacingOccurrences(of: character, with: "\\" + character)
        }
        executable = executable.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        var text = try String(contentsOf: workflowURL, encoding: .utf8)
            .replacingOccurrences(of: "__APP_EXECUTABLE__", with: executable)
        if let replacing {
            guard text.contains(replacing.old) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: workflowURL.path])
            }
            text = text.replacingOccurrences(of: replacing.old, with: replacing.new)
        }
        try text.write(to: workflowURL, atomically: true, encoding: .utf8)
    }

    /// Menütitel setzen; owner: Kennung eines eigenen Eintrags (woran die App ihre Workflows erkennt).
    static func writeMenu(_ workflow: URL, title: String, owner: UUID?) throws {
        let plistURL = workflow.appendingPathComponent("Contents/Info.plist")
        let data = try Data(contentsOf: plistURL)
        guard var plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              var services = plist["NSServices"] as? [[String: Any]], !services.isEmpty else { return }
        services[0]["NSMenuItem"] = ["default": title]
        plist["NSServices"] = services
        if let owner { plist[ContextEntries.ownerKey] = owner.uuidString }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)
    }

    /// macOS führt Schnellaktionen, die ein Programm in ~/Library/Services ablegt, im Finder zunächst als
    /// ausgeschaltet (Systemeinstellungen → Erweiterungen → Finder). Wie dort beim Einschalten den Status speichern,
    /// solange macOS für diesen Titel noch keinen hat; eine dort ausgeschaltete Schnellaktion bleibt aus.
    static func enableInFinder(title: String) {
        let domain = "pbs" as CFString
        let key = "NSServicesStatus" as CFString
        var status = CFPreferencesCopyAppValue(key, domain) as? [String: Any] ?? [:]
        let service = "(null) - \(title) - runWorkflowAsService"
        guard status[service] == nil else { return }
        status[service] = ["presentation_modes": ["ContextMenu": true, "FinderPreview": true, "ServicesMenu": true,
                                                  "TouchBar": false]]
        CFPreferencesSetAppValue(key, status as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)
    }

    /// Dienste-Menü neu einlesen.
    static func flushServices() {
        let pbs = Process()
        pbs.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs")
        pbs.arguments = ["-flush"]
        try? pbs.run()
    }
}

/// Schnellaktionen der eigenen Kontextmenü-Einträge: je eingeschaltetem Eintrag „<Name>.workflow“ mit dessen
/// Kennung im Info.plist; der Workflow ruft „--eintrag <Kennung>“ auf, Aktion und Einstellungen liest die App beim
/// Auftrag aus settings.json.
enum ContextEntries {
    static let ownerKey = "PDFMRCEntry"

    /// Kennung des Eintrags, zu dem ein Workflow gehört (nil: nicht von der App für einen Eintrag angelegt).
    static func owner(_ workflow: URL) -> String? {
        let plistURL = workflow.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist[ownerKey] as? String
    }

    /// Ist für den Eintrag eine Schnellaktion eingerichtet?
    static func isInstalled(_ id: UUID) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: QuickAction.services.path)) ?? []
        return files.contains { $0.hasSuffix(".workflow") && owner(QuickAction.services.appendingPathComponent($0)) == id.uuidString }
    }

    /// Dateiname im Dienste-Ordner; „/“ und „:“ sind dort nicht erlaubt.
    static func fileName(_ name: String) -> String {
        var clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty || clean.hasPrefix(".") { clean = "PDF MRC " + clean }
        return clean + ".workflow"
    }

    /// Workflows der eingeschalteten Einträge schreiben, eigene übrige entfernen. Rückgabe: Meldungen zu Einträgen,
    /// die nicht eingerichtet werden konnten (doppelter Name, fremde Schnellaktion gleichen Namens …).
    @discardableResult
    static func sync(_ entries: [ContextEntry]) -> [String] {
        let fm = FileManager.default
        let services = QuickAction.services
        let wanted = entries.filter(\.enabled)
        for file in (try? fm.contentsOfDirectory(atPath: services.path)) ?? [] where file.hasSuffix(".workflow") {
            let url = services.appendingPathComponent(file)
            guard let id = owner(url) else { continue }
            if !wanted.contains(where: { $0.id.uuidString == id && fileName($0.name) == file }) {
                try? fm.removeItem(at: url)
            }
        }
        var problems: [String] = []
        var used = Set<String>()
        // Bei gleichem Namen behält der Eintrag, dem die Schnellaktion schon gehört, sie; sonst der obere
        let owns = { (entry: ContextEntry) in
            ContextEntries.owner(services.appendingPathComponent(ContextEntries.fileName(entry.name))) == entry.id.uuidString
        }
        for entry in wanted.filter(owns) + wanted.filter({ !owns($0) }) {
            let title = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                problems.append(L("An entry without a name is not shown in the context menu."))
                continue
            }
            let file = fileName(entry.name)
            guard used.insert(file.lowercased()).inserted else {
                problems.append(L("“%@”: another entry has the same name.", entry.name))
                continue
            }
            let url = services.appendingPathComponent(file)
            if fm.fileExists(atPath: url.path) && owner(url) != entry.id.uuidString {
                problems.append(L("“%@”: a Quick Action with this name already exists.", entry.name))
                continue
            }
            do {
                try? fm.removeItem(at: url)
                try QuickAction.copyTemplate(QuickAction.compress.name, to: url)
                try QuickAction.writeCommand(url, replacing: ("--auftrag compress", "--eintrag \(entry.id.uuidString)"))
                try QuickAction.writeMenu(url, title: title, owner: entry.id)
                QuickAction.enableInFinder(title: title)
            } catch {
                try? fm.removeItem(at: url)
                problems.append(L("“%@”: %@", entry.name, error.localizedDescription))
            }
        }
        QuickAction.flushServices()
        return problems
    }
}
