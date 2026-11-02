import AVFoundation
import CoreMedia
import ScreenCaptureKit

public struct RecordingResult {
    public var url: URL
    public var duration: Double
    public var width: Int
    public var height: Int
    public var codec: String
    public var videoFrames: Int
    public var droppedVideoFrames: Int
    public var audioBuffers: Int
    public var droppedAudioBuffers: Int
    public var audioStats: [String: AudioMixer.SourceStats]
    /// Seconds between capture time and delivery for the first sample of each stream.
    public var firstSampleLatency: [String: Double]
}

/// Records one display with ScreenCaptureKit: screen, system audio and microphone
/// arrive on one clock and go straight into a `MovieWriter`.
///
/// QuickReel's own windows are left out of the capture, except the ones listed in
/// `includedWindowIDs` (the camera bubble), which is how the bubble ends up in the video.
public final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    public struct Configuration {
        public var displayID: CGDirectDisplayID?
        public var includedWindowIDs: [CGWindowID] = []
        public var systemAudio = true
        public var microphone = true
        public var microphoneID: String?
        public var resolution: ResolutionPreset = .p1080
        public var fps = 30
        public var showsCursor = true
        public var showsClicks = true
        public var outputURL: URL
        public var fragmentInterval: Double = 2

        public init(outputURL: URL) { self.outputURL = outputURL }
    }

    public enum RecorderError: LocalizedError {
        case permissionDenied
        case noDisplay
        case notRecording

        public var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "QuickReel needs Screen Recording permission. Enable it in System Settings › Privacy & Security › Screen & System Audio Recording, then relaunch QuickReel."
            case .noDisplay: return "No display is available to record."
            case .notRecording: return "Nothing is being recorded."
            }
        }
    }

    public private(set) var configuration: Configuration
    public private(set) var geometry: OutputGeometry?
    /// Called on the capture queue when macOS ends the stream on its own
    /// (e.g. the user clicked Stop in the menu bar, or a display was unplugged).
    public var onStreamStopped: ((Error) -> Void)?

    private let queue = DispatchQueue(label: "com.mantusaw.QuickReel.capture", qos: .userInteractive)
    private var stream: SCStream?
    private var writer: MovieWriter?
    private var heartbeat: DispatchSourceTimer?
    private var displayID: CGDirectDisplayID?
    private var paused = false
    private var pauseBegan: CMTime?
    private var resumedAt: CMTime = .zero
    private var pausedTotal: CMTime = .zero
    private var latency: [String: Double] = [:]

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    public static var hostNow: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    public func start() async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            if (error as NSError).code == SCStreamError.userDeclined.rawValue { throw RecorderError.permissionDenied }
            throw error
        }
        guard let display = content.displays.first(where: { $0.displayID == configuration.displayID })
                ?? content.displays.first else { throw RecorderError.noDisplay }
        displayID = display.displayID

        let filter = makeFilter(content: content, display: display, included: configuration.includedWindowIDs)
        let scale = CGFloat(filter.pointPixelScale)
        let native = CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale)
        let geometry = OutputGeometry.make(nativeSize: native, preset: configuration.resolution, fps: configuration.fps)
        self.geometry = geometry

        let config = SCStreamConfiguration()
        config.width = geometry.width
        config.height = geometry.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(configuration.fps))
        config.queueDepth = 8
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = configuration.showsCursor
        config.showMouseClicks = configuration.showsClicks
        config.capturesAudio = configuration.systemAudio
        config.sampleRate = Int(AudioMixer.sampleRate)
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        config.captureMicrophone = configuration.microphone
        if configuration.microphone, let mic = configuration.microphoneID, !mic.isEmpty {
            config.microphoneCaptureDeviceID = mic
        }

        let writer = try MovieWriter(settings: .init(
            url: configuration.outputURL, width: geometry.width, height: geometry.height,
            fps: configuration.fps, codec: geometry.codec, bitrate: geometry.bitrate,
            includeAudio: configuration.systemAudio || configuration.microphone,
            fragmentInterval: configuration.fragmentInterval))
        queue.sync { self.writer = writer }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if configuration.systemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
            if configuration.microphone { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
            try await stream.startCapture()
        } catch {
            queue.sync { self.writer?.cancel(); self.writer = nil }
            try? FileManager.default.removeItem(at: configuration.outputURL)
            if (error as NSError).code == SCStreamError.userDeclined.rawValue { throw RecorderError.permissionDenied }
            throw error
        }
        self.stream = stream
        startHeartbeat()
        Log.info("Capture started: display \(display.displayID) \(geometry.width)x\(geometry.height) \(geometry.codec.rawValue) @\(configuration.fps)fps, system audio \(configuration.systemAudio), mic \(configuration.microphone) (\(configuration.microphoneID ?? "default")), keep windows \(configuration.includedWindowIDs)")
    }

    public func pause() {
        queue.async {
            guard !self.paused else { return }
            self.paused = true
            self.pauseBegan = Self.hostNow
        }
    }

    public func resume() {
        queue.async {
            guard self.paused, let began = self.pauseBegan else { return }
            let now = Self.hostNow
            self.pausedTotal = CMTimeAdd(self.pausedTotal, CMTimeSubtract(now, began))
            self.resumedAt = now
            self.pauseBegan = nil
            self.paused = false
        }
    }

    /// Re-applies the capture filter, e.g. after the camera bubble was shown mid-recording.
    public func updateIncludedWindows(_ ids: [CGWindowID]) async {
        configuration.includedWindowIDs = ids
        guard let stream,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
        do {
            try await stream.updateContentFilter(makeFilter(content: content, display: display, included: ids))
        } catch {
            Log.error("updateContentFilter: \(error.localizedDescription)")
        }
    }

    /// Stops capture and closes the file. Returns as soon as the last fragment is written.
    public func stop() async throws -> RecordingResult {
        let requested = Self.hostNow
        heartbeat?.cancel()
        heartbeat = nil
        if let stream {
            do { try await stream.stopCapture() } catch { Log.error("stopCapture: \(error.localizedDescription)") }
        }
        stream = nil
        let geometry = self.geometry
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard let writer else {
                    continuation.resume(throwing: RecorderError.notRecording)
                    return
                }
                self.writer = nil
                let endHost = paused ? (pauseBegan ?? requested) : requested
                let end = CMTimeSubtract(endHost, pausedTotal)
                let latency = self.latency
                writer.finish(at: end) { result in
                    switch result {
                    case .success(let duration):
                        var stats: [String: AudioMixer.SourceStats] = [:]
                        for (source, value) in writer.mixer?.stats ?? [:] { stats[source.name] = value }
                        let recording = RecordingResult(
                            url: writer.settings.url, duration: duration,
                            width: geometry?.width ?? 0, height: geometry?.height ?? 0,
                            codec: geometry?.codec.rawValue ?? "",
                            videoFrames: writer.videoFrames, droppedVideoFrames: writer.droppedVideoFrames,
                            audioBuffers: writer.audioBuffers, droppedAudioBuffers: writer.droppedAudioBuffers,
                            audioStats: stats, firstSampleLatency: latency)
                        Log.info("Recording finished: \(String(format: "%.2f", duration))s, \(writer.videoFrames) frames (\(writer.droppedVideoFrames) dropped), audio buffers \(writer.audioBuffers) (\(writer.droppedAudioBuffers) dropped) → \(writer.settings.url.path)")
                        continuation.resume(returning: recording)
                    case .failure(let error):
                        Log.error("Finishing failed: \(error.localizedDescription)")
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    // MARK: - SCStreamOutput / SCStreamDelegate

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, let writer else { return }
        let pts = sampleBuffer.presentationTimeStamp
        guard pts.isValid else { return }
        let key: String
        switch type {
        case .screen: key = "screen"
        case .audio: key = "system"
        case .microphone: key = "microphone"
        @unknown default: return
        }
        if latency[key] == nil {
            let seconds = CMTimeGetSeconds(CMTimeSubtract(Self.hostNow, pts))
            latency[key] = seconds
            Log.info("First \(key) sample, latency \(String(format: "%.3f", seconds))s")
        }
        // Drop anything captured while paused, then close the gap in the timeline.
        if paused || CMTimeCompare(pts, resumedAt) < 0 { return }
        let time = CMTimeSubtract(pts, pausedTotal)
        switch type {
        case .screen:
            guard Self.isCompleteFrame(sampleBuffer), let pixelBuffer = sampleBuffer.imageBuffer else { return }
            writer.appendVideo(pixelBuffer, at: time)
        case .audio:
            writer.appendAudio(sampleBuffer, source: .system, at: time)
        case .microphone:
            writer.appendAudio(sampleBuffer, source: .microphone, at: time)
        @unknown default:
            break
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.error("Stream stopped by the system: \(error.localizedDescription)")
        queue.async { self.onStreamStopped?(error) }
    }

    // MARK: - Helpers

    private func makeFilter(content: SCShareableContent, display: SCDisplay, included: [CGWindowID]) -> SCContentFilter {
        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == pid }
        let keep = content.windows.filter { included.contains($0.windowID) }
        if ownApps.isEmpty {
            let ownWindows = content.windows.filter { $0.owningApplication?.processID == pid && !included.contains($0.windowID) }
            return SCContentFilter(display: display, excludingWindows: ownWindows)
        }
        return SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: keep)
    }

    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self, !self.paused, let writer = self.writer else { return }
            writer.tick(now: CMTimeSubtract(Self.hostNow, self.pausedTotal))
        }
        timer.resume()
        heartbeat = timer
    }

    static func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }
}
