import AVFoundation
import AppKit
import SwiftUI

/// Borderless floating panel that never steals focus from the app you're recording.
final class FloatingPanel: NSPanel {
    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A grip that drags its window.
struct DragHandle: NSViewRepresentable {
    final class HandleView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ nsView: HandleView, context: Context) {}
}

// MARK: - Recording HUD

struct HUDButton: View {
    let symbol: String
    var tint: Color = .white
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(hovering ? 0.16 : 0)))
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
    }
}

struct RecordingHUDView: View {
    @ObservedObject var controller: RecorderController

    var body: some View {
        HStack(spacing: 2) {
            ZStack {
                DragHandle().frame(width: 16, height: 28)
                Image(systemName: "ellipsis")
                    .rotationEffect(.degrees(90))
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(.white.opacity(0.5))
                    .allowsHitTesting(false)
            }
            HStack(spacing: 7) {
                Circle()
                    .fill(controller.phase == .paused ? Color.orange : Color.red)
                    .frame(width: 9, height: 9)
                Text(statusText)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .frame(width: 84, alignment: .leading)
            .padding(.trailing, 2)
            if controller.phase == .finishing || controller.phase == .starting {
                ProgressView().controlSize(.small).frame(width: 30, height: 28)
            } else {
                HUDButton(symbol: "stop.fill", tint: Color(red: 1, green: 0.32, blue: 0.32), help: "Stop and save (⌥⇧R)") {
                    controller.stopRecording()
                }
                HUDButton(symbol: controller.phase == .paused ? "play.fill" : "pause.fill",
                          help: controller.phase == .paused ? "Resume (⌥⇧P)" : "Pause (⌥⇧P)") {
                    controller.togglePause()
                }
                HUDButton(symbol: "arrow.counterclockwise", help: "Restart (current take goes to Trash)") {
                    controller.restartRecording()
                }
                HUDButton(symbol: "trash", help: "Discard (moves to Trash)") {
                    controller.discardRecording()
                }
                HUDButton(symbol: controller.cameraVisible ? "video.fill" : "video.slash.fill",
                          help: controller.cameraVisible ? "Hide camera" : "Show camera") {
                    controller.toggleCameraBubble()
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 13).fill(Color(white: 0.09).opacity(0.92)))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.white.opacity(0.12)))
        .fixedSize()
    }

    private var statusText: String {
        switch controller.phase {
        case .starting: return "Starting"
        case .finishing: return "Saving"
        default: return Format.duration(controller.elapsed)
        }
    }
}

/// Floating stop/pause bar. It is never captured in the video.
@MainActor
final class RecordingHUDController {
    private let panel: FloatingPanel

    init(controller: RecorderController) {
        let host = FirstMouseHostingView(rootView: RecordingHUDView(controller: controller))
        let size = NSSize(width: 290, height: 42)
        host.frame = NSRect(origin: .zero, size: size)
        panel = FloatingPanel(size: size)
        panel.contentView = host
        panel.title = "QuickReel Controls"
    }

    func show(on screen: NSScreen) {
        let visible = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 24))
        panel.orderFrontRegardless()
    }

    func close() { panel.orderOut(nil) }
}

// MARK: - Countdown

final class CountdownModel: ObservableObject {
    @Published var value = 3
}

struct CountdownView: View {
    @ObservedObject var model: CountdownModel
    let onSkip: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Button(action: onSkip) {
                Text("\(model.value)")
                    .font(.system(size: 96, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 180, height: 180)
                    .background(Circle().fill(Color.black.opacity(0.72)))
                    .contentTransition(.numericText(countsDown: true))
            }
            .buttonStyle(.plain)
            .help("Click to start now")
            Button("Cancel", action: onCancel)
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.black.opacity(0.6)))
        }
        .padding(10)
    }
}

@MainActor
final class CountdownController {
    private var panel: FloatingPanel?
    private let model = CountdownModel()
    private var skipped = false
    private var cancelled = false

    /// Returns false if the user cancelled.
    func run(on screen: NSScreen, seconds: Int = 3) async -> Bool {
        skipped = false
        cancelled = false
        model.value = seconds
        let host = FirstMouseHostingView(rootView: CountdownView(
            model: model, onSkip: { [weak self] in self?.skipped = true },
            onCancel: { [weak self] in self?.cancelled = true }))
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let panel = FloatingPanel(size: size)
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.isMovableByWindowBackground = false
        panel.contentView = host
        panel.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2))
        panel.orderFrontRegardless()
        self.panel = panel
        defer {
            panel.orderOut(nil)
            self.panel = nil
        }
        for value in stride(from: seconds, through: 1, by: -1) {
            withAnimation { model.value = value }
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if cancelled { return false }
                if skipped { return true }
            }
        }
        return !cancelled
    }

    func cancel() { cancelled = true }
}

// MARK: - "Saved" toast

struct SavedToastView: View {
    let url: URL
    let duration: Double
    let size: Int64
    let onReveal: () -> Void
    let onCopy: () -> Void
    let onOpen: () -> Void
    let onClose: () -> Void
    let onHover: (Bool) -> Void
    @State private var thumbnail: NSImage?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Saved — ready to upload").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.25))
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "film").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 88, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(url.lastPathComponent).font(.system(size: 12, weight: .medium))
                        .lineLimit(1).truncationMode(.middle)
                    Text("\(Format.duration(duration)) · \(Format.size(size))")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Text("Drag this into any upload page")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
            HStack(spacing: 8) {
                Button("Show in Finder", action: onReveal)
                Button(copied ? "Copied" : "Copy File") {
                    onCopy()
                    copied = true
                }
                Button("Play", action: onOpen)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 330)
        .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.08)))
        .onHover(perform: onHover)
        .task {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 200)
            if let image = try? await generator.image(at: CMTime(seconds: min(1, duration / 2), preferredTimescale: 600)).image {
                thumbnail = NSImage(cgImage: image, size: .zero)
            }
        }
    }
}

@MainActor
final class SavedToastController {
    static let shared = SavedToastController()
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?
    private var hovering = false

    func show(url: URL, duration: Double, on screen: NSScreen, library: RecordingLibrary) {
        close()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let host = FirstMouseHostingView(rootView: SavedToastView(
            url: url, duration: duration, size: size,
            onReveal: { library.reveal(url) },
            onCopy: { library.copyToPasteboard(url) },
            onOpen: { library.open(url) },
            onClose: { [weak self] in self?.close() },
            onHover: { [weak self] inside in
                self?.hovering = inside
                if !inside { self?.scheduleDismiss(after: 4) }
            }))
        let fitting = host.fittingSize
        host.frame = NSRect(origin: .zero, size: fitting)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: fitting),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: visible.maxX - fitting.width - 20, y: visible.minY + 20))
        panel.orderFrontRegardless()
        self.panel = panel
        scheduleDismiss(after: 25)
    }

    private func scheduleDismiss(after seconds: Double) {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.hovering else { return }
            self.close()
        }
    }

    func close() {
        dismissTask?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }
}
