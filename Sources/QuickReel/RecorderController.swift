import AVFoundation
import AppKit
import Combine
import QuickReelCore

/// Orchestrates a recording: permissions, countdown, camera bubble, HUD, the
/// ScreenRecorder itself, and what happens after you stop.
@MainActor
final class RecorderController: ObservableObject {
    enum Phase: Equatable {
        case idle, countdown, starting, recording, paused, finishing
    }

    @Published private(set) var phase: Phase = .idle { didSet { refreshMicMonitor() } }
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var cameraVisible = false
    @Published private(set) var screenPermission = CGPreflightScreenCaptureAccess()
    @Published var errorMessage: String?
    @Published private(set) var cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var micAccess = AVCaptureDevice.authorizationStatus(for: .audio)

    let prefs: Preferences
    let catalog: DeviceCatalog
    let library: RecordingLibrary
    let camera = CameraManager()
    let micMonitor = MicLevelMonitor()
    let bubble: CameraBubbleController
    private var hud: RecordingHUDController?
    private let countdown = CountdownController()
    private var recorder: ScreenRecorder?
    private var recordingIsQuick = false
    private var timer: Timer?
    private var segmentStart: Date?
    private var accumulated: TimeInterval = 0
    private var cameraHiddenByUser = false
    private var bag = Set<AnyCancellable>()

    /// True while the main window is open: the bubble shows so you can place it.
    var panelVisible = false {
        didSet {
            refreshBubble()
            refreshMicMonitor()
        }
    }
    /// Autotest hooks.
    var onFinished: ((Result<RecordingResult, Error>) -> Void)?
    var onReviewOpened: ((ReviewWindowController) -> Void)?

    var isRecording: Bool { phase == .recording || phase == .paused }
    var currentRecordingURL: URL? { recorder?.configuration.outputURL }

    init(prefs: Preferences, catalog: DeviceCatalog, library: RecordingLibrary) {
        self.prefs = prefs
        self.catalog = catalog
        self.library = library
        bubble = CameraBubbleController(session: camera.session)
        bubble.onSizeChange = { [weak self] size in self?.prefs.bubbleSize = size }
        bubble.onMirrorToggle = { [weak self] in self?.prefs.mirrorCamera.toggle() }
        bubble.onHideRequest = { [weak self] in self?.toggleCameraBubble() }

        prefs.$cameraID.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.cameraSelectionChanged() }.store(in: &bag)
        prefs.$micID.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] id in
                guard let self else { return }
                if !id.isEmpty { self.requestAccess(.audio) }
                self.refreshMicMonitor()
            }.store(in: &bag)
        prefs.$bubbleSize.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] size in self?.bubble.setSize(size) }.store(in: &bag)
        prefs.$mirrorCamera.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] mirrored in self?.bubble.setMirrored(mirrored) }.store(in: &bag)
        prefs.$displayID.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshBubble(reposition: true) }.store(in: &bag)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshAccess()
                self?.screenPermission = CGPreflightScreenCaptureAccess()
            }
        }
    }

    var targetScreen: NSScreen { catalog.screen(for: prefs.displayID) }

    // MARK: - Public actions

    func toggleRecording() {
        switch phase {
        case .idle: startRecording()
        case .recording, .paused: stopRecording()
        case .countdown: countdown.cancel()
        case .starting, .finishing: break
        }
    }

    func startRecording(skipCountdown: Bool = false) {
        guard phase == .idle else { return }
        errorMessage = nil
        Task { await startFlow(skipCountdown: skipCountdown) }
    }

    func togglePause() {
        guard let recorder else { return }
        if phase == .recording {
            recorder.pause()
            accumulated += Date().timeIntervalSince(segmentStart ?? Date())
            segmentStart = nil
            phase = .paused
        } else if phase == .paused {
            recorder.resume()
            segmentStart = Date()
            phase = .recording
        }
        updateElapsed()
    }

    func stopRecording() { finish(discard: false, restart: false) }
    func discardRecording() { finish(discard: true, restart: false) }
    func restartRecording() { finish(discard: true, restart: true) }

    func toggleCameraBubble() {
        if prefs.cameraID.isEmpty {
            prefs.cameraID = catalog.cameras.first?.id ?? ""
            return
        }
        cameraHiddenByUser.toggle()
        refreshBubble()
    }

    /// Finalizes an in-progress recording before the app quits, so nothing is lost.
    func finishForTermination(_ done: @escaping () -> Void) {
        guard isRecording, let recorder else { done(); return }
        phase = .finishing
        Task {
            _ = try? await recorder.stop()
            done()
        }
    }

    /// First-launch onboarding: ask for everything the selected sources need, once.
    func requestMissingPermissions() {
        Task {
            if !prefs.cameraID.isEmpty { await requestAccessAsync(.video) }
            if !prefs.micID.isEmpty { await requestAccessAsync(.audio) }
            refreshBubble()
            if !CGPreflightScreenCaptureAccess() { requestScreenPermission() }
        }
    }

    func requestScreenPermission() {
        screenPermission = CGRequestScreenCaptureAccess()
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"\(path)\""]
        try? task.run()
        NSApp.terminate(nil)
    }

    // MARK: - Flow

    private func startFlow(skipCountdown: Bool) async {
        screenPermission = CGPreflightScreenCaptureAccess()
        guard screenPermission else {
            requestScreenPermission()   // the panel's permission banner explains what to do
            return
        }
        if !prefs.cameraID.isEmpty { await requestAccessAsync(.video) }
        if !prefs.micID.isEmpty { await requestAccessAsync(.audio) }

        phase = .countdown
        refreshBubble()
        if prefs.countdown && !skipCountdown {
            let proceed = await countdown.run(on: targetScreen)
            guard proceed else {
                phase = .idle
                refreshBubble()
                return
            }
        }
        await beginCapture()
    }

    private func beginCapture() async {
        phase = .starting
        let quick = prefs.quickRecord
        let url = quick ? library.newRecordingURL() : library.newDraftURL()
        var config = ScreenRecorder.Configuration(outputURL: url)
        config.displayID = prefs.displayID
        config.includedWindowIDs = [bubble.windowID]
        config.systemAudio = prefs.systemAudio
        let micAllowed = !prefs.micID.isEmpty && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        config.microphone = micAllowed
        config.microphoneID = micAllowed ? prefs.micID : nil
        config.resolution = prefs.resolution
        config.fps = prefs.fps
        config.showsClicks = prefs.showClicks

        let recorder = ScreenRecorder(configuration: config)
        recorder.onStreamStopped = { [weak self] error in
            DispatchQueue.main.async { self?.streamStopped(error) }
        }
        let hud = RecordingHUDController(controller: self)
        hud.show(on: targetScreen)
        self.hud = hud
        do {
            try await recorder.start()
        } catch {
            hud.close()
            self.hud = nil
            phase = .idle
            refreshBubble()
            report(error)
            onFinished?(.failure(error))
            return
        }
        self.recorder = recorder
        recordingIsQuick = quick
        accumulated = 0
        segmentStart = Date()
        startTimer()
        phase = .recording
    }

    private func finish(discard: Bool, restart: Bool) {
        if phase == .countdown {
            countdown.cancel()
            return
        }
        guard isRecording, let recorder else { return }
        phase = .finishing
        stopTimer()
        let quick = recordingIsQuick
        Task {
            let result: Result<RecordingResult, Error>
            do { result = .success(try await recorder.stop()) } catch { result = .failure(error) }
            self.recorder = nil
            self.hud?.close()
            self.hud = nil
            self.phase = .idle
            self.cameraHiddenByUser = false
            switch result {
            case .success(let recording):
                if discard {
                    self.library.trash(recording.url)
                } else if quick {
                    self.library.refresh()
                    SavedToastController.shared.show(url: recording.url, duration: recording.duration,
                                                     on: self.targetScreen, library: self.library)
                } else {
                    self.openReview(recording)
                }
            case .failure(let error):
                self.report(error)
            }
            self.onFinished?(result)
            if restart {
                self.startRecording()
            } else {
                self.refreshBubble()
            }
        }
    }

    private func streamStopped(_ error: Error) {
        guard isRecording else { return }
        errorMessage = "macOS stopped the capture (\(error.localizedDescription)). Your recording was saved."
        stopRecording()
    }

    private func openReview(_ recording: RecordingResult) {
        let review = ReviewWindowController(draftURL: recording.url, duration: recording.duration,
                                            library: library) { [weak self] saved in
            guard let self else { return }
            self.library.refresh()
            SavedToastController.shared.show(url: saved.url, duration: saved.duration,
                                             on: self.targetScreen, library: self.library)
        }
        review.show()
        onReviewOpened?(review)
    }

    private func report(_ error: Error) {
        Log.error("Recording error: \(error)")
        if case ScreenRecorder.RecorderError.permissionDenied = error { screenPermission = false }
        errorMessage = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Camera bubble

    func refreshBubble(reposition: Bool = false) {
        let wantsCamera = !prefs.cameraID.isEmpty && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        let inContext = panelVisible || phase != .idle
        let show = wantsCamera && inContext && !cameraHiddenByUser
        if show {
            camera.start(deviceID: prefs.cameraID) { [weak self] in self?.bubble.cameraDidStart() }
            let wasVisible = bubble.isVisible
            bubble.show(on: targetScreen, size: prefs.bubbleSize, mirrored: prefs.mirrorCamera, reposition: reposition)
            if !wasVisible, let recorder {
                let id = bubble.windowID
                Task { await recorder.updateIncludedWindows([id]) }
            }
        } else {
            bubble.hide()
            if !(wantsCamera && isRecording) { camera.stop() }
        }
        cameraVisible = show
    }

    private func cameraSelectionChanged() {
        cameraHiddenByUser = false
        if !prefs.cameraID.isEmpty, AVCaptureDevice.authorizationStatus(for: .video) != .authorized {
            requestAccess(.video)
        } else {
            refreshBubble()
        }
    }

    private func requestAccess(_ type: AVMediaType) {
        Task {
            await requestAccessAsync(type)
            refreshBubble()
        }
    }

    private func requestAccessAsync(_ type: AVMediaType) async {
        if AVCaptureDevice.authorizationStatus(for: type) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: type)
        }
        refreshAccess()
    }

    /// Denied access is shown inline next to the camera / microphone picker.
    func refreshAccess() {
        cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
        micAccess = AVCaptureDevice.authorizationStatus(for: .audio)
        refreshMicMonitor()
    }

    func openPrivacySettings(for type: AVMediaType) {
        let pane = type == .video ? "Privacy_Camera" : "Privacy_Microphone"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Live mic level in the panel, so you can see the right mic is picked before recording.
    func refreshMicMonitor() {
        let run = panelVisible && phase == .idle && !prefs.micID.isEmpty && micAccess == .authorized
        if run { micMonitor.start(deviceID: prefs.micID) } else { micMonitor.stop() }
    }

    // MARK: - Timer

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateElapsed() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        updateElapsed()
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func updateElapsed() {
        elapsed = accumulated + (segmentStart.map { Date().timeIntervalSince($0) } ?? 0)
    }
}
