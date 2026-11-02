import AVFoundation
import AppKit

struct RecordingItem: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let date: Date
    let size: Int64
    var duration: Double?

    var name: String { url.deletingPathExtension().lastPathComponent }

    /// True for auto-named files ("QuickReel 2026-11-03 at 02.56.10"), whose name is just a timestamp.
    var hasDefaultName: Bool {
        name.range(of: #"^QuickReel \d{4}-\d{2}-\d{2} at \d{2}\.\d{2}\.\d{2}( \d+)?$"#, options: .regularExpression) != nil
    }

    /// What the list shows: a readable date for auto-named files, otherwise the title you gave it.
    var displayName: String {
        guard hasDefaultName else { return name }
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "Today, \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday, \(time)" }
        return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}

enum Format {
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()
}

/// Recordings in the output folder, newest first.
@MainActor
final class RecordingLibrary: ObservableObject {
    @Published private(set) var items: [RecordingItem] = []
    let prefs: Preferences
    private var durations: [URL: (Int64, Double)] = [:]

    init(prefs: Preferences) {
        self.prefs = prefs
        try? FileManager.default.createDirectory(at: prefs.outputFolder, withIntermediateDirectories: true)
        refresh()
    }

    var folder: URL { prefs.outputFolder }
    var draftsFolder: URL { folder.appendingPathComponent(".drafts", isDirectory: true) }

    func refresh() {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let keys: [URLResourceKey] = [.creationDateKey, .fileSizeKey]
        let urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                options: [.skipsHiddenFiles])) ?? []
        items = urls.filter { ["mp4", "mov"].contains($0.pathExtension.lowercased()) }
            .compactMap { url -> RecordingItem? in
                let values = try? url.resourceValues(forKeys: Set(keys))
                let size = Int64(values?.fileSize ?? 0)
                let cached = durations[url].flatMap { $0.0 == size ? $0.1 : nil }
                return RecordingItem(url: url, date: values?.creationDate ?? .distantPast, size: size, duration: cached)
            }
            .sorted { $0.date > $1.date }
        for item in items.prefix(8) where item.duration == nil {
            Task { [weak self] in
                guard let seconds = try? await AVURLAsset(url: item.url).load(.duration).seconds,
                      seconds.isFinite else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.durations[item.url] = (item.size, seconds)
                    if let index = self.items.firstIndex(where: { $0.url == item.url }) {
                        self.items[index].duration = seconds
                    }
                }
            }
        }
    }

    private static let nameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f
    }()

    func newRecordingURL() -> URL {
        uniqueURL(named: "QuickReel \(Self.nameFormatter.string(from: Date()))", in: folder)
    }

    func newDraftURL() -> URL {
        try? FileManager.default.createDirectory(at: draftsFolder, withIntermediateDirectories: true)
        return uniqueURL(named: "Draft \(Self.nameFormatter.string(from: Date()))", in: draftsFolder)
    }

    func uniqueURL(named name: String, in directory: URL? = nil) -> URL {
        let dir = directory ?? folder
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = clean.isEmpty ? "QuickReel" : clean
        var url = dir.appendingPathComponent(base).appendingPathExtension("mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension("mp4")
            n += 1
        }
        return url
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func open(_ url: URL) { NSWorkspace.shared.open(url) }

    /// Puts the file itself on the clipboard, ready to paste into Slack, Mail, Drive, etc.
    func copyToPasteboard(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
    }

    /// Moves to the Trash (recoverable), never a hard delete.
    func trash(_ url: URL) {
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        refresh()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Use Folder"
        if panel.runModal() == .OK, let url = panel.url {
            prefs.outputFolder = url
            refresh()
        }
    }
}
