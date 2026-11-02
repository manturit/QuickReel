import AVFoundation
import AppKit

struct DisplayOption: Identifiable, Hashable {
    let id: CGDirectDisplayID
    let name: String
}

struct DeviceOption: Identifiable, Hashable {
    let id: String
    let name: String
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}

/// Displays, cameras and microphones currently available; refreshes on hot-plug.
final class DeviceCatalog: ObservableObject {
    @Published private(set) var displays: [DisplayOption] = []
    @Published private(set) var cameras: [DeviceOption] = []
    @Published private(set) var microphones: [DeviceOption] = []

    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            })
        }
        refresh()
    }

    func refresh() {
        // Only add the size when two displays share a name, so the picker isn't truncated.
        let screens = NSScreen.screens
        let names = screens.map(\.localizedName)
        displays = screens.compactMap { screen in
            guard let id = screen.displayID else { return nil }
            let duplicate = names.filter { $0 == screen.localizedName }.count > 1
            let size = "\(Int(screen.frame.width))×\(Int(screen.frame.height))"
            return DisplayOption(id: id, name: duplicate ? "\(screen.localizedName) · \(size)" : screen.localizedName)
        }
        cameras = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices.map { DeviceOption(id: $0.uniqueID, name: $0.localizedName) }
        microphones = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
        ).devices.map { DeviceOption(id: $0.uniqueID, name: $0.localizedName) }
    }

    func screen(for displayID: CGDirectDisplayID) -> NSScreen {
        NSScreen.screens.first { $0.displayID == displayID } ?? NSScreen.main ?? NSScreen.screens[0]
    }
}

/// Live input level for the selected microphone while the panel is open.
final class MicLevelMonitor: NSObject, ObservableObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    /// 0…1, roughly -55 dBFS…0 dBFS.
    @Published private(set) var level: Double = 0

    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "com.mantusaw.QuickReel.miclevel")
    private var input: AVCaptureDeviceInput?
    private var deviceID: String?
    private var smoothed = 0.0
    private var lastPublish: CFAbsoluteTime = 0

    override init() {
        super.init()
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
    }

    func start(deviceID: String) {
        queue.async { [self] in
            if self.deviceID != deviceID {
                session.beginConfiguration()
                if let input { session.removeInput(input) }
                input = nil
                if let device = AVCaptureDevice(uniqueID: deviceID),
                   let newInput = try? AVCaptureDeviceInput(device: device), session.canAddInput(newInput) {
                    session.addInput(newInput)
                    input = newInput
                }
                session.commitConfiguration()
                self.deviceID = deviceID
            }
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
            smoothed = 0
            DispatchQueue.main.async { self.level = 0 }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let decibels = connection.audioChannels.map { Double($0.averagePowerLevel) }.max() ?? -160
        let linear = max(0, min(1, (decibels + 55) / 55))
        // Fast attack, slow release, like a real meter.
        smoothed = linear > smoothed ? linear : smoothed * 0.82 + linear * 0.18
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastPublish > 0.05 else { return }
        lastPublish = now
        let value = smoothed
        DispatchQueue.main.async { self.level = value }
    }
}
