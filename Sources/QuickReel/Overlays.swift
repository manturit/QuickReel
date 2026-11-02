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
        // Overlays are always dark so dynamic tokens resolve to their dark variants.
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A grip that drags its window.
struct DragHandle: NSViewRepresentable {
    final class HandleView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ nsView: HandleView, context: Context) {}
}

// MARK: - Recording HUD

struct HUDButton: View {
    let symbol: String
    let label: String
    var shortcut: String?
    var tint: Color = Theme.overlayText
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
        }
        .buttonStyle(IconButtonStyle(size: 32, onOverlay: true))
        .help(shortcut.map { "\(label)  \($0)" } ?? label)
        .accessibilityLabel(label)
    }
}

struct RecordingHUDView: View {
    @ObservedObject var controller: RecorderController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private var busy: Bool { controller.phase == .starting || controller.phase == .finishing }
    private var paused: Bool { controller.phase == .paused }

    var body: some View {
        HStack(spacing: 2) {
            ZStack {
                DragHandle().frame(width: 18, height: 32)
                Image(systemName: "ellipsis")
                    .rotationEffect(.degrees(90))
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(Theme.overlaySecondary)
                    .allowsHitTesting(false)
            }
            .help("Drag to move")
            .accessibilityHidden(true)

            status
                .frame(width: 118, alignment: .leading)
                .padding(.leading, 2)

            Rectangle().fill(Theme.overlayStroke).frame(width: 1, height: 20).padding(.horizontal, 4)
                .accessibilityHidden(true)

            HUDButton(symbol: "stop.fill", label: "Stop and save", shortcut: "⌥⇧R",
                      tint: Color(nsColor: NSColor(hex: 0xF87171))) { controller.stopRecording() }
            HUDButton(symbol: paused ? "play.fill" : "pause.fill", label: paused ? "Resume" : "Pause",
                      shortcut: "⌥⇧P") { controller.togglePause() }
            HUDButton(symbol: "arrow.counterclockwise", label: "Restart (this take goes to the Trash)") {
                controller.restartRecording()
            }
            HUDButton(symbol: "trash", label: "Discard (moves to the Trash)") { controller.discardRecording() }
            HUDButton(symbol: controller.cameraVisible ? "video.fill" : "video.slash.fill",
                      label: controller.cameraVisible ? "Hide camera" : "Show camera") {
                controller.toggleCameraBubble()
            }
        }
        .disabled(busy)
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: Radius.lg).fill(Theme.overlay))
        .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(Theme.overlayStroke))
        .foregroundStyle(Theme.overlayText)
        .environment(\.colorScheme, .dark)
        .fixedSize()
        .onAppear { pulse = true }
    }

    private var status: some View {
        HStack(spacing: 7) {
            if busy {
                ProgressView().controlSize(.mini).frame(width: 10, height: 10)
            } else {
                Circle()
                    .fill(paused ? Theme.paused : Theme.record)
                    .frame(width: 10, height: 10)
                    .opacity(!paused && pulse && !reduceMotion ? 0.35 : 1)
                    .animation(paused || reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                               value: pulse)
            }
            Text(timeText).font(TypeScale.timer)
            if paused {
                Text("Paused")
                    .font(TypeScale.badge)
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.paused))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityStatus)
    }

    private var timeText: String {
        switch controller.phase {
        case .starting: return "Starting"
        case .finishing: return "Saving"
        default: return Format.duration(controller.elapsed)
        }
    }

    private var accessibilityStatus: String {
        switch controller.phase {
        case .paused: return "Paused at \(Format.duration(controller.elapsed))"
        case .recording: return "Recording, \(Format.duration(controller.elapsed))"
        default: return timeText
        }
    }
}

/// Floating stop/pause bar. It is never captured in the video.
@MainActor
final class RecordingHUDController {
    private let panel: FloatingPanel

    init(controller: RecorderController) {
        let host = FirstMouseHostingView(rootView: RecordingHUDView(controller: controller))
        let size = host.fittingSize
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Space.md) {
            Button(action: onSkip) {
                VStack(spacing: 2) {
                    Text("\(model.value)")
                        .font(.system(size: 88, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                    Text("Click to start now")
                        .font(TypeScale.footnote)
                        .foregroundStyle(Theme.overlaySecondary)
                }
                .foregroundStyle(Theme.overlayText)
                .frame(width: 180, height: 180)
                .background(Circle().fill(Theme.overlay))
                .overlay(Circle().strokeBorder(Theme.overlayStroke))
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Recording starts in \(model.value). Start now")

            Button(action: onCancel) {
                Text("Cancel")
                    .font(TypeScale.headline)
                    .foregroundStyle(Theme.overlayText)
                    .padding(.horizontal, Space.lg)
                    .frame(height: 32)
                    .background(Capsule().fill(Theme.overlay))
                    .overlay(Capsule().strokeBorder(Theme.overlayStroke))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel recording")
        }
        .padding(Space.sm)
        .environment(\.colorScheme, .dark)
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
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for value in stride(from: seconds, through: 1, by: -1) {
            withAnimation(Motion.animation(Motion.standard, reduceMotion: reduceMotion)) { model.value = value }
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

    private var title: String {
        let item = RecordingItem(url: url, date: Date(), size: size, duration: duration)
        return item.hasDefaultName ? "Recording · \(item.displayName)" : item.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success).accessibilityHidden(true)
                Text("Saved — ready to upload").font(TypeScale.headline)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(IconButtonStyle(size: 24))
                .accessibilityLabel("Dismiss")
            }
            HStack(spacing: Space.md) {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.sm).fill(Theme.cardHover)
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "film").foregroundStyle(Theme.textSecondary)
                    }
                }
                .frame(width: 92, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
                .overlay(RoundedRectangle(cornerRadius: Radius.sm).strokeBorder(Theme.border))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(TypeScale.label)
                        .lineLimit(1).truncationMode(.middle)
                        .help(url.lastPathComponent)
                    Text("\(Format.duration(duration)) · \(Format.size(size)) · MP4")
                        .font(TypeScale.footnote).foregroundStyle(Theme.textSecondary)
                    Label("Drag into any upload page", systemImage: "hand.draw")
                        .font(TypeScale.footnote).foregroundStyle(Theme.textSecondary)
                }
            }
            .contentShape(Rectangle())
            .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Drag the file into an upload page, or use the buttons below")
            HStack(spacing: Space.sm) {
                // Custom fill: this popup never becomes key, so .borderedProminent would render grey.
                Button(action: onReveal) {
                    Text("Show in Finder").font(TypeScale.label).padding(.horizontal, 10).frame(height: 24)
                }
                .buttonStyle(PrimaryButtonStyle(fill: Theme.accent, pressedFill: Theme.accentText))
                Button {
                    onCopy()
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy File", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                Button("Play", action: onOpen)
            }
            .controlSize(.regular)
            .tint(Theme.accent)
        }
        .padding(Space.lg)
        .frame(width: 344)
        .foregroundStyle(Theme.textPrimary)
        .background(RoundedRectangle(cornerRadius: Radius.lg).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(Theme.border))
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
                if !inside { self?.scheduleDismiss(after: 6) }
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
        panel.title = "QuickReel Saved"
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
