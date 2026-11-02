import AVFoundation
import AppKit
import QuickReelCore

/// Scripted end-to-end run used to verify real capture (screen, camera bubble,
/// system audio, mic) through the actual app and its permissions:
///
///   open QuickReel.app --args --autotest seconds=8 quick=1 pauseAt=3 report=/tmp/r.json
///
/// Options: seconds, quick (0/1), pauseAt, pauseFor, hideCameraAt, showCameraAt,
/// crashAt (SIGKILL mid-recording), trim (standard mode: save a trimmed copy), report, quit.
@MainActor
final class AutoTest {
    private var options: [String: String] = [:]
    private var report: [String: Any] = [:]

    init?(arguments: [String]) {
        guard let index = arguments.firstIndex(of: "--autotest") else { return nil }
        for argument in arguments[(index + 1)...] {
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { options[parts[0]] = parts[1] }
        }
    }

    private func double(_ key: String) -> Double? { options[key].flatMap(Double.init) }
    private var reportURL: URL {
        URL(fileURLWithPath: options["report"] ?? NSTemporaryDirectory() + "quickreel-autotest.json")
    }

    func run(controller: RecorderController) {
        Task { @MainActor in
            await self.execute(controller)
        }
    }

    private func execute(_ c: RecorderController) async {
        let seconds = double("seconds") ?? 8
        c.prefs.quickRecord = options["quick"].map { $0 == "1" } ?? true
        if let fps = options["fps"].flatMap(Int.init) { c.prefs.fps = fps }
        if let res = options["resolution"].flatMap(ResolutionPreset.init(rawValue:)) { c.prefs.resolution = res }
        report["screenPermission"] = CGPreflightScreenCaptureAccess()
        report["cameraAuth"] = AVCaptureDevice.authorizationStatus(for: .video).rawValue
        report["micAuth"] = AVCaptureDevice.authorizationStatus(for: .audio).rawValue
        report["cameraID"] = c.prefs.cameraID
        report["micID"] = c.prefs.micID
        report["systemAudio"] = c.prefs.systemAudio
        report["quick"] = c.prefs.quickRecord

        try? await Task.sleep(nanoseconds: 2_500_000_000) // camera warm-up
        report["bubbleVisibleAtStart"] = c.bubble.isVisible
        report["bubbleWindowID"] = Int(c.bubble.windowID)
        report["bubbleFrame"] = NSStringFromRect(c.bubble.panel.frame)
        if let screen = c.bubble.panel.screen { report["screenFrame"] = NSStringFromRect(screen.frame) }

        var finished: Result<RecordingResult, Error>?
        var review: ReviewWindowController?
        c.onFinished = { finished = $0 }
        c.onReviewOpened = { review = $0 }
        c.startRecording(skipCountdown: true)

        let startDeadline = Date().addingTimeInterval(10)
        while c.phase != .recording && finished == nil && Date() < startDeadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard c.phase == .recording else {
            if case .failure(let error)? = finished { report["error"] = "\(error)" }
            report["error"] = report["error"] ?? "Recording did not start (phase \(c.phase))"
            return write(quit: true)
        }
        report["recordingURL"] = c.currentRecordingURL?.path
        let started = Date()
        var didPause = false, didResume = false, didHide = false, didShow = false
        while Date().timeIntervalSince(started) < seconds + (didPause ? (double("pauseFor") ?? 1.5) : 0) {
            let t = Date().timeIntervalSince(started)
            if let crashAt = double("crashAt"), t >= crashAt {
                report["crashedAt"] = t
                write(quit: false)
                kill(getpid(), SIGKILL)
            }
            if let pauseAt = double("pauseAt"), t >= pauseAt, !didPause {
                c.togglePause(); didPause = true
                report["pausedAt"] = t
            }
            if didPause, !didResume, let pauseAt = double("pauseAt"), t >= pauseAt + (double("pauseFor") ?? 1.5) {
                c.togglePause(); didResume = true
                report["resumedAt"] = t
            }
            if let at = double("hideCameraAt"), t >= at, !didHide {
                c.toggleCameraBubble(); didHide = true
                report["bubbleVisibleAfterHide"] = c.bubble.isVisible
            }
            if let at = double("showCameraAt"), t >= at, !didShow {
                c.toggleCameraBubble(); didShow = true
                report["bubbleVisibleAfterShow"] = c.bubble.isVisible
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        report["uiElapsedAtStop"] = c.elapsed
        let stopRequested = Date()
        c.stopRecording()
        while finished == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        report["stopToFileReadySeconds"] = Date().timeIntervalSince(stopRequested)

        switch finished! {
        case .failure(let error):
            report["error"] = "\(error)"
        case .success(let result):
            report["result"] = [
                "url": result.url.path, "duration": result.duration, "width": result.width, "height": result.height,
                "codec": result.codec, "videoFrames": result.videoFrames, "droppedVideoFrames": result.droppedVideoFrames,
                "audioBuffers": result.audioBuffers, "droppedAudioBuffers": result.droppedAudioBuffers,
                "firstSampleLatency": result.firstSampleLatency,
                "audioStats": result.audioStats.mapValues {
                    ["seconds": $0.seconds, "rms": $0.rms, "peak": Double($0.peak), "buffers": $0.buffers] as [String: Any]
                },
            ]
            if let media = try? await MediaInspector.inspect(result.url),
               let data = try? JSONEncoder().encode(media),
               let json = try? JSONSerialization.jsonObject(with: data) {
                report["media"] = json
            }
            if !c.prefs.quickRecord {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if let review {
                    report["reviewOpened"] = true
                    if options["trim"] == "1" {
                        review.model.setTrim(CMTimeRange(start: CMTime(seconds: 1, preferredTimescale: 600),
                                                         end: CMTime(seconds: min(4, result.duration), preferredTimescale: 600)))
                    }
                    review.save()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    let saved = c.library.items.first?.url
                    report["savedURL"] = saved?.path
                    report["draftStillExists"] = FileManager.default.fileExists(atPath: result.url.path)
                    if let saved, let media = try? await MediaInspector.inspect(saved),
                       let data = try? JSONEncoder().encode(media),
                       let json = try? JSONSerialization.jsonObject(with: data) {
                        report["savedMedia"] = json
                    }
                } else {
                    report["reviewOpened"] = false
                }
            }
        }
        write(quit: options["quit"] != "0")
    }

    private func write(quit: Bool) {
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: reportURL)
        }
        Log.info("Autotest report written to \(reportURL.path)")
        if quit { NSApp.terminate(nil) }
    }
}
