import AVFoundation
import AppKit
import SwiftUI

/// Runs the webcam for the bubble preview.
final class CameraManager {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.mantusaw.QuickReel.camera")
    private var input: AVCaptureDeviceInput?
    private var activeDeviceID: String?

    func start(deviceID: String, completion: (() -> Void)? = nil) {
        queue.async { [self] in
            if activeDeviceID != deviceID {
                session.beginConfiguration()
                if let input { session.removeInput(input) }
                input = nil
                if let device = AVCaptureDevice(uniqueID: deviceID),
                   let newInput = try? AVCaptureDeviceInput(device: device),
                   session.canAddInput(newInput) {
                    session.addInput(newInput)
                    input = newInput
                }
                session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
                session.commitConfiguration()
                activeDeviceID = deviceID
            }
            if !session.isRunning { session.startRunning() }
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }
}

final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// NSHostingView that reacts to the first click even when the app isn't active.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The round camera view. Drag anywhere on it to move the bubble.
final class BubbleView: NSView {
    let previewLayer: AVCaptureVideoPreviewLayer
    private let circle = CALayer()
    var onHover: ((Bool) -> Void)?
    var mirrored = true { didSet { needsLayout = true } }

    init(session: AVCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        circle.masksToBounds = true
        circle.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        circle.borderColor = NSColor.white.withAlphaComponent(0.92).cgColor
        circle.borderWidth = 3
        previewLayer.videoGravity = .resizeAspectFill
        circle.addSublayer(previewLayer)
        layer?.addSublayer(circle)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        circle.frame = bounds
        circle.cornerRadius = bounds.width / 2
        previewLayer.bounds = circle.bounds
        previewLayer.position = CGPoint(x: circle.bounds.midX, y: circle.bounds.midY)
        previewLayer.setAffineTransform(mirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        CATransaction.commit()
        window?.invalidateShadow()
    }

    /// We mirror ourselves, so turn off AVFoundation's automatic mirroring.
    func resetConnectionMirroring() {
        guard let connection = previewLayer.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

final class BubbleControlsModel: ObservableObject {
    @Published var size: BubbleSize = .medium
}

struct BubbleControlsView: View {
    @ObservedObject var model: BubbleControlsModel
    let onSize: (BubbleSize) -> Void
    let onMirror: () -> Void
    let onHide: () -> Void
    let onHover: (Bool) -> Void

    private func name(_ size: BubbleSize) -> String {
        switch size {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(BubbleSize.allCases) { size in
                Button { onSize(size) } label: {
                    Text(size.label)
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(model.size == size ? Theme.overlayPressed : Color.clear))
                }
                .buttonStyle(IconButtonStyle(size: 28, onOverlay: true))
                .help("\(name(size)) bubble")
                .accessibilityLabel("\(name(size)) bubble")
                .accessibilityAddTraits(model.size == size ? .isSelected : [])
            }
            Rectangle().fill(Theme.overlayStroke).frame(width: 1, height: 16).padding(.horizontal, 3)
                .accessibilityHidden(true)
            Button(action: onMirror) { Image(systemName: "arrow.left.and.right") }
                .buttonStyle(IconButtonStyle(size: 28, onOverlay: true))
                .help("Mirror camera")
                .accessibilityLabel("Mirror camera")
            Button(action: onHide) { Image(systemName: "eye.slash") }
                .buttonStyle(IconButtonStyle(size: 28, onOverlay: true))
                .help("Hide camera bubble")
                .accessibilityLabel("Hide camera bubble")
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Theme.overlayText)
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(Capsule().fill(Theme.overlay))
        .overlay(Capsule().strokeBorder(Theme.overlayStroke))
        .environment(\.colorScheme, .dark)
        .fixedSize()
        .onHover(perform: onHover)
    }
}

/// The floating camera circle. It is a normal on-screen window that the screen
/// recorder is told to keep, so it appears in the video exactly where you see it.
/// Its hover controls live in a separate child window that is *not* recorded.
final class CameraBubbleController {
    let panel: BubblePanel
    let view: BubbleView
    private let controls: NSPanel
    private let controlsModel = BubbleControlsModel()
    private var hoverBubble = false
    private var hoverControls = false
    private var hideWork: DispatchWorkItem?

    var onSizeChange: ((BubbleSize) -> Void)?
    var onMirrorToggle: (() -> Void)?
    var onHideRequest: (() -> Void)?

    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }
    var isVisible: Bool { panel.isVisible }

    init(session: AVCaptureSession) {
        let diameter = BubbleSize.medium.diameter
        panel = BubblePanel(contentRect: NSRect(x: 0, y: 0, width: diameter, height: diameter),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.title = "QuickReel Camera"
        view = BubbleView(session: session)
        panel.contentView = view

        controls = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 30),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        controls.isOpaque = false
        controls.backgroundColor = .clear
        controls.hasShadow = true
        controls.level = .statusBar
        controls.hidesOnDeactivate = false
        controls.isReleasedWhenClosed = false
        controls.appearance = NSAppearance(named: .darkAqua)
        let host = FirstMouseHostingView(rootView: BubbleControlsView(
            model: controlsModel,
            onSize: { [weak self] in self?.onSizeChange?($0) },
            onMirror: { [weak self] in self?.onMirrorToggle?() },
            onHide: { [weak self] in self?.onHideRequest?() },
            onHover: { [weak self] inside in
                self?.hoverControls = inside
                self?.updateControls()
            }))
        host.frame.size = host.fittingSize
        controls.setContentSize(host.fittingSize)
        controls.contentView = host

        view.onHover = { [weak self] inside in
            self?.hoverBubble = inside
            self?.updateControls()
        }
    }

    func show(on screen: NSScreen, size: BubbleSize, mirrored: Bool, reposition: Bool) {
        view.mirrored = mirrored
        controlsModel.size = size
        let wasVisible = panel.isVisible
        if !wasVisible || reposition || !screen.frame.intersects(panel.frame) {
            let visible = screen.visibleFrame
            panel.setFrame(NSRect(x: visible.minX + 32, y: visible.minY + 32,
                                  width: size.diameter, height: size.diameter), display: true)
        } else {
            setSize(size)
        }
        panel.orderFrontRegardless()
    }

    func hide() {
        hideControlsNow()
        panel.orderOut(nil)
    }

    func setSize(_ size: BubbleSize) {
        controlsModel.size = size
        let old = panel.frame
        var frame = NSRect(x: old.midX - size.diameter / 2, y: old.midY - size.diameter / 2,
                           width: size.diameter, height: size.diameter)
        if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        panel.setFrame(frame, display: true, animate: panel.isVisible)
        if controls.isVisible { positionControls() }
    }

    func setMirrored(_ mirrored: Bool) { view.mirrored = mirrored }

    func cameraDidStart() { view.resetConnectionMirroring() }

    // MARK: Hover controls

    private func updateControls() {
        if hoverBubble || hoverControls {
            hideWork?.cancel()
            hideWork = nil
            if !controls.isVisible, panel.isVisible {
                positionControls()
                panel.addChildWindow(controls, ordered: .above)
                controls.orderFront(nil)
            }
        } else {
            let work = DispatchWorkItem { [weak self] in self?.hideControlsNow() }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }
    }

    private func hideControlsNow() {
        hideWork?.cancel()
        hideWork = nil
        panel.removeChildWindow(controls)
        controls.orderOut(nil)
    }

    private func positionControls() {
        let bubble = panel.frame
        let size = controls.frame.size
        var origin = NSPoint(x: bubble.midX - size.width / 2, y: bubble.minY - size.height - 6)
        if let visible = panel.screen?.visibleFrame, origin.y < visible.minY {
            origin.y = bubble.maxY + 6
        }
        controls.setFrameOrigin(origin)
    }
}
