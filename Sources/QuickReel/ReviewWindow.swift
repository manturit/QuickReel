import AVFoundation
import AVKit
import AppKit
import QuickReelCore
import SwiftUI

/// Standard mode: watch the take, optionally trim, then save (or discard).
@MainActor
final class ReviewModel: ObservableObject {
    struct Saved {
        let url: URL
        let duration: Double
    }

    let draftURL: URL
    let duration: Double
    let player: AVPlayer
    @Published var title: String
    @Published private(set) var trimRange: CMTimeRange?
    @Published private(set) var isSaving = false
    @Published var errorMessage: String?
    weak var playerView: AVPlayerView?
    private let library: RecordingLibrary
    private(set) var resolved = false

    init(draftURL: URL, duration: Double, library: RecordingLibrary) {
        self.draftURL = draftURL
        self.duration = duration
        self.library = library
        player = AVPlayer(url: draftURL)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        title = "QuickReel \(formatter.string(from: Date()))"
    }

    var infoText: String {
        if let trimRange {
            return "Trimmed to \(Format.duration(trimRange.duration.seconds)) of \(Format.duration(duration))"
        }
        return Format.duration(duration)
    }

    func beginTrim() {
        guard let playerView, playerView.canBeginTrimming else { return }
        playerView.beginTrimming { [weak self] result in
            guard let self, result == .okButton, let item = self.player.currentItem else { return }
            let start = item.reversePlaybackEndTime.isValid ? item.reversePlaybackEndTime : .zero
            let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime : item.duration
            let range = CMTimeRange(start: start, end: end)
            self.trimRange = range.duration.seconds < self.duration - 0.05 ? range : nil
        }
    }

    func setTrim(_ range: CMTimeRange?) { trimRange = range }

    /// Without a trim this is a file move (instant). With a trim it's a passthrough export.
    func save() async -> Saved? {
        guard !resolved else { return nil }
        isSaving = true
        defer { isSaving = false }
        player.pause()
        let destination = library.uniqueURL(named: title)
        do {
            if let trimRange {
                try await VideoExporter.trim(draftURL, to: destination, range: trimRange)
                player.replaceCurrentItem(with: nil)
                try? FileManager.default.trashItem(at: draftURL, resultingItemURL: nil)
                resolved = true
                return Saved(url: destination, duration: trimRange.duration.seconds)
            }
            player.replaceCurrentItem(with: nil)
            try FileManager.default.moveItem(at: draftURL, to: destination)
            resolved = true
            return Saved(url: destination, duration: duration)
        } catch {
            errorMessage = error.localizedDescription
            Log.error("Save failed: \(error)")
            return nil
        }
    }

    func discard() {
        guard !resolved else { return }
        player.pause()
        player.replaceCurrentItem(with: nil)
        try? FileManager.default.trashItem(at: draftURL, resultingItemURL: nil)
        resolved = true
    }
}

struct PlayerView: NSViewRepresentable {
    let model: ReviewModel

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = model.player
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        model.playerView = view
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
}

struct ReviewView: View {
    @ObservedObject var model: ReviewModel
    let onSave: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            PlayerView(model: model)
                .frame(minWidth: 720, minHeight: 405)
                .clipShape(RoundedRectangle(cornerRadius: Radius.md))
                .accessibilityLabel("Recording preview")
            HStack(spacing: Space.md) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Title").font(TypeScale.footnote).foregroundStyle(Theme.textSecondary)
                    TextField("Title", text: $model.title)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 300)
                        .labelsHidden()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Length").font(TypeScale.footnote).foregroundStyle(Theme.textSecondary)
                    Text(model.infoText).font(TypeScale.label).monospacedDigit()
                        .frame(height: 22)
                }
                Spacer()
                Button {
                    model.beginTrim()
                } label: {
                    Label("Trim…", systemImage: "timeline.selection")
                }
                .help("Drag the yellow handles, then click Trim")
                Button("Move to Trash", role: .destructive, action: onDiscard)
                Button(action: onSave) {
                    HStack(spacing: 6) {
                        if model.isSaving { ProgressView().controlSize(.small) }
                        Text(model.isSaving ? "Saving…" : "Save")
                    }
                    .frame(minWidth: 64)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSaving)
            }
            .controlSize(.large)
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.octagon.fill")
                    .font(TypeScale.footnote)
                    .foregroundStyle(Theme.danger)
            }
            Text("Closing this window keeps the recording. Move to Trash can be undone from the Trash.")
                .font(TypeScale.footnote)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(Space.lg)
        .tint(Theme.accent)
        .background(Theme.surface.ignoresSafeArea())
    }
}

@MainActor
final class ReviewWindowController: NSObject, NSWindowDelegate {
    private static var openControllers: [ReviewWindowController] = []
    let model: ReviewModel
    private let window: NSWindow
    private let onSaved: (ReviewModel.Saved) -> Void

    init(draftURL: URL, duration: Double, library: RecordingLibrary, onSaved: @escaping (ReviewModel.Saved) -> Void) {
        model = ReviewModel(draftURL: draftURL, duration: duration, library: library)
        self.onSaved = onSaved
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Review Recording"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: ReviewView(
            model: model,
            onSave: { [weak self] in self?.save() },
            onDiscard: { [weak self] in self?.discard() }))
        window.center()
    }

    func show() {
        Self.openControllers.append(self)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        model.player.play()
    }

    func save() {
        Task {
            if let saved = await model.save() {
                onSaved(saved)
                close()
            }
        }
    }

    func discard() {
        model.discard()
        close()
    }

    private func close() {
        window.delegate = nil
        window.close()
        Self.openControllers.removeAll { $0 === self }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing without choosing keeps the take (untrimmed) so nothing is ever lost.
        if !model.resolved { save(); return false }
        return true
    }
}
