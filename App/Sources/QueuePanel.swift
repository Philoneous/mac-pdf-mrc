// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import SwiftUI

private let panelWidth: CGFloat = 360

/// Fortschrittsfenster: listet oben rechts auf dem Bildschirm jedes Dokument der Aufträge aus dem Kontextmenü (wartend,
/// in Arbeit mit Fortschritt, fertig mit Ergebnis), ohne die App zu aktivieren. Eingeschaltet ersetzt es die
/// Mitteilungen. Fertige Einträge verschwinden nach der eingestellten Zeit, Fehler erst per Klick; solange die Maus über
/// dem Fenster ist, läuft die Zeit nicht ab. Bewusst nicht am Menüleistensymbol ausgerichtet: Ob macOS das Symbol zeigt
/// („In der Menüleiste erlauben“ ab macOS 26, Kamerakerbe), kann die App nicht feststellen.
@MainActor
final class QueuePanel: ObservableObject {
    static let shared = QueuePanel()

    /// Einstellungen in UserDefaults (wie Sprache und Updates; nur die laufende App liest sie).
    nonisolated static let enabledKey = "queuePanel"
    nonisolated static let secondsKey = "queuePanelSeconds"
    nonisolated static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    nonisolated static var seconds: Int { UserDefaults.standard.object(forKey: secondsKey) as? Int ?? 10 }

    /// Fertige Aufträge im Fenster, in der Reihenfolge ihres Abschlusses.
    @Published private(set) var results: [HistoryEntry] = []
    private var expiry: [UUID: Date] = [:]  // Fehler stehen hier nicht: sie bleiben bis zum Klick
    private var hoverSince: Date?
    private var closed = false  // per ✕ geschlossen: bis zum nächsten Auftrag oder Fehler
    private var panel: NSPanel?
    private var content: NSHostingView<QueueView>?
    private var revealAt = Date.distantPast  // bis dahin unsichtbar (Größe steht nach dem Einblenden noch nicht fest)
    private var tracker: HoverTracker?  // Besitzer des Mausbereichs (NSTrackingArea hält ihn nicht)
    private var area = NSRect.zero  // sichtbarer Bereich des Bildschirms beim Einblenden
    private var size = NSSize(width: panelWidth, height: 80)
    private var timer: Timer?

    var isShowing: Bool { panel?.isVisible ?? false }

    func jobAdded() {
        closed = false
        refresh()
    }

    func jobFinished(_ entry: HistoryEntry) {
        guard Self.enabled else { return }
        if entry.status == .failed {
            closed = false  // Fehler immer zeigen
        } else if closed {
            refresh()
            return
        }
        results.append(entry)
        if entry.status != .failed {
            expiry[entry.id] = Date().addingTimeInterval(TimeInterval(Self.seconds))
        }
        refresh()
    }

    func dismiss(_ id: UUID) {
        results.removeAll { $0.id == id }
        expiry[id] = nil
        refresh()
    }

    /// ✕: Fenster bis zum nächsten Auftrag schließen, fertige Einträge verwerfen.
    func close() {
        closed = true
        results.removeAll()
        expiry.removeAll()
        refresh()
    }

    /// Maus über dem Fenster: Zeit anhalten. Beim Verlassen läuft jede Frist um die Zeit später ab, die die Maus während
    /// ihrer Laufzeit über dem Fenster war (ein währenddessen fertig gewordenes Dokument hat danach seine volle Zeit).
    func hover(_ inside: Bool) {
        NSLog("PDFMRC panel hover %@", inside ? "on" : "off")
        if inside {
            if hoverSince == nil { hoverSince = Date() }
        } else if let since = hoverSince {
            let now = Date()
            let full = TimeInterval(Self.seconds)
            expiry = expiry.mapValues { due in
                let added = due.addingTimeInterval(-full)
                return due.addingTimeInterval(now.timeIntervalSince(max(since, added)))
            }
            hoverSince = nil
        }
    }

    /// Fenster zeigen oder ausblenden, je nach Einstellung, Aufträgen und Ergebnissen.
    func refresh() {
        if !Self.enabled {
            results.removeAll()
            expiry.removeAll()
        }
        if Self.enabled && !closed && (JobCenter.shared.isBusy || !results.isEmpty) {
            show()
        } else {
            hide()
        }
    }

    /// Fenstergröße an den Inhalt anpassen (ideale Größe der SwiftUI-Ansicht), oben rechts verankert; nach dem
    /// Einblenden erst sichtbar machen, wenn die Liste gemessen ist (zwei Layout-Durchgänge).
    private func resize() {
        guard let panel, let content else { return }
        let wanted = content.intrinsicContentSize
        if wanted.width > 0, wanted.height > 0, wanted != size {
            size = wanted
            place(panel)
        }
        if panel.alphaValue == 0, Date() >= revealAt { panel.alphaValue = 1 }
    }

    private func tick() {
        resize()
        guard hoverSince == nil else { return }
        let now = Date()
        let due = Set(expiry.filter { $0.value <= now }.keys)
        guard !due.isEmpty else { return }
        due.forEach { expiry[$0] = nil }
        results.removeAll { due.contains($0.id) }
        NSLog("PDFMRC panel: %ld finished removed", due.count)
        refresh()
    }

    private func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        guard !panel.isVisible else { return }
        area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        panel.alphaValue = 0
        revealAt = Date().addingTimeInterval(0.3)
        place(panel)
        panel.orderFrontRegardless()
        resize()
        NSLog("PDFMRC panel shown")
        timer?.invalidate()
        // Größe nachführen (Inhalt ändert sich mit jedem Auftrag) und Fristen prüfen
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            Task { @MainActor in QueuePanel.shared.tick() }
        }
    }

    private func hide() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        timer?.invalidate()
        timer = nil
        hoverSince = nil
        NSLog("PDFMRC panel hidden")
        JobCenter.shared.panelHidden()
    }

    private func place(_ panel: NSPanel) {
        let margin: CGFloat = 10
        let frame = NSRect(x: area.maxX - size.width - margin, y: area.maxY - size.height - margin,
                           width: size.width, height: size.height)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
        NSLog("PDFMRC panel frame %@", NSStringFromRect(frame))
    }

    private func makePanel() -> NSPanel {
        let panel = QueueWindow(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false  // die App ist nie aktiv, das Fenster soll trotzdem stehen bleiben
        panel.becomesKeyOnlyIfNeeded = true  // ein Klick auf einen Knopf nimmt der anderen App nicht die Tastatur
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = Self.roundedMask(radius: 12)
        // Nur die ideale Größe melden (intrinsicContentSize, liest resize()); den Rahmen setzt place(), nicht Auto Layout
        let content = NSHostingView(rootView: QueueView())
        content.sizingOptions = [.intrinsicContentSize]
        content.frame = background.bounds
        content.autoresizingMask = [.width, .height]
        background.addSubview(content)
        self.content = content
        // Maus über dem Fenster (eigener Bereich, unabhängig von den Bereichen, die SwiftUI selbst anlegt)
        let tracker = HoverTracker()
        background.addTrackingArea(NSTrackingArea(rect: .zero,
                                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                                  owner: tracker, userInfo: nil))
        self.tracker = tracker
        panel.contentView = background
        return panel
    }

    /// Maske für abgerundete Ecken des Hintergrunds (dehnbar, nur die Ecken bleiben fest).
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// Fenster ohne Rahmen, das Klicks annimmt, ohne die App zu aktivieren.
private final class QueueWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Empfängt Eintreten und Verlassen der Maus für das Fortschrittsfenster. Ausdrückliche Selektoren: ohne sie hießen die
/// Methoden in Objective-C „mouseEnteredWith:“, und AppKit fände sie nicht (kein NSResponder, nichts zu überschreiben).
@MainActor
private final class HoverTracker: NSObject {
    @objc(mouseEntered:) func mouseEntered(_ event: NSEvent) { QueuePanel.shared.hover(true) }
    @objc(mouseExited:) func mouseExited(_ event: NSEvent) { QueuePanel.shared.hover(false) }
}

/// Systemeinstellungen → Menüleiste: Ab macOS 26 lassen sich dort Symbole anderer Apps ausblenden („In der Menüleiste
/// erlauben“). Eine App kann diese Erlaubnis weder anfordern noch abfragen, nur die Seite öffnen.
enum MenuBarSettings {
    /// Ab macOS 26. Eine mit älterem SDK gebaute App sah dort je nach Version 16 statt 26.
    static var available: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 16 }

    static func open() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Inhalt

private struct ListHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Liste im Fortschrittsfenster: fertige Dokumente (in der Reihenfolge ihres Abschlusses), dann laufende und wartende.
struct QueueView: View {
    private static let maxListHeight: CGFloat = 420
    @ObservedObject private var center = JobCenter.shared
    @ObservedObject private var queue = QueuePanel.shared
    @State private var listHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: "PDF MRC").font(.headline)
                Spacer()
                Button { queue.close() } label: {
                    Image(systemName: "xmark").frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("Closes the window until the next job and removes the finished documents. An error opens it again.")
            }
            // Liste scrollt erst ab maxListHeight; bis dahin so hoch wie ihr Inhalt (gemessen)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(queue.results) { ResultRow(entry: $0) }
                    ForEach(center.jobs) { JobRow(job: $0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { Color.clear.preference(key: ListHeightKey.self, value: $0.size.height) })
            }
            .frame(height: min(listHeight, Self.maxListHeight))
            .onPreferenceChange(ListHeightKey.self) { listHeight = $0 }
        }
        .padding(12)
        .frame(width: panelWidth)
        .fixedSize(horizontal: false, vertical: true)  // ideale Größe = Inhalt (QueuePanel.resize)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct JobRow: View {
    let job: JobCenter.Job

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: job.stage == .queued ? "clock" : job.kind.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                if let progress = job.progress {
                    HStack(spacing: 8) {
                        ProgressView(value: progress).controlSize(.small)
                        Text(verbatim: "\(Int((progress * 100).rounded())) %")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                } else if job.stage != .queued {
                    ProgressView().progressViewStyle(.linear).controlSize(.small)
                }
                Text(job.stage.title).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ResultRow: View {
    let entry: HistoryEntry

    /// Ergebnis, sonst Original (wie im Verlauf).
    private var file: URL? {
        [entry.output, entry.source].compactMap { $0 }.map { URL(fileURLWithPath: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: entry.status.symbol)
                .foregroundStyle(entry.status.color)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.fileName).lineLimit(1).truncationMode(.middle)
                Text(entry.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                let shown = file
                if shown != nil || entry.paperlessLink != nil {
                    HStack(spacing: 12) {
                        if let shown {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([shown]) }
                        }
                        if let link = entry.paperlessLink {
                            Button("Open in Paperless") { NSWorkspace.shared.open(link) }
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
            Spacer(minLength: 0)
            Button { QueuePanel.shared.dismiss(entry.id) } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove from the list")
        }
    }
}
