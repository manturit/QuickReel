import AVFoundation
import CoreMedia
import Foundation
import QuickReelCore

// Headless tests for the recording pipeline. They feed synthetic screen frames and
// audio through the same writer/mixer the app uses, then inspect the resulting files.
//
//   SelfTest                      run every test
//   SelfTest --inspect <file>     print a JSON MediaReport for a movie
//   SelfTest --crash-child <file> (internal) write in real time until killed

setvbuf(stdout, nil, _IONBF, 0)
Log.echoToStderr = true
var failures = 0

func check(_ condition: Bool, _ message: String) {
    print((condition ? "  ✅ " : "  ❌ ") + message)
    if !condition { failures += 1 }
}

func section(_ title: String) { print("\n▶︎ \(title)") }

func fmt(_ value: Double) -> String { String(format: "%.3f", value) }

let workDir: URL = {
    let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SELFTEST_DIR"]
                  ?? NSTemporaryDirectory()).appendingPathComponent("quickreel-selftest", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}()

func runSync<T>(_ body: @escaping () async throws -> T) throws -> T {
    var result: Result<T, Error>!
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        do { result = .success(try await body()) } catch { result = .failure(error) }
        semaphore.signal()
    }
    semaphore.wait()
    return try result.get()
}

// MARK: - Synthetic media

final class FrameFactory {
    let width: Int
    let height: Int
    private var pool: CVPixelBufferPool?

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
    }

    /// A dark frame with a bright bar whose position encodes the frame index.
    func frame(_ index: Int) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &buffer)
        let pb = buffer!
        CVPixelBufferLockBaseAddress(pb, [])
        let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let barX = (index * 16) % max(width - 80, 1)
        for row in 0..<height {
            let line = yBase + row * yStride
            memset(line, 40, width)
            memset(line + barX, 220, 80)
        }
        let uvBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!
        memset(uvBase, 128, CVPixelBufferGetBytesPerRowOfPlane(pb, 1) * CVPixelBufferGetHeightOfPlane(pb, 1))
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }
}

/// Generates a continuous sine tone in an arbitrary PCM format, as CMSampleBuffers.
final class ToneSource {
    let format: AVAudioFormat
    let frequency: Double
    let amplitude: Double
    private var phaseFrame: Int64 = 0

    init(frequency: Double, amplitude: Double, sampleRate: Double, channels: AVAudioChannelCount,
         common: AVAudioCommonFormat, interleaved: Bool) {
        format = AVAudioFormat(commonFormat: common, sampleRate: sampleRate, channels: channels, interleaved: interleaved)!
        self.frequency = frequency
        self.amplitude = amplitude
    }

    func next(frames: Int, pts: CMTime) -> CMSampleBuffer {
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        pcm.frameLength = AVAudioFrameCount(frames)
        let channels = Int(format.channelCount)
        let rate = format.sampleRate
        for i in 0..<frames {
            let value = amplitude * sin(2 * .pi * frequency * Double(phaseFrame + Int64(i)) / rate)
            for c in 0..<channels {
                switch format.commonFormat {
                case .pcmFormatFloat32:
                    if format.isInterleaved { pcm.floatChannelData![0][i * channels + c] = Float(value) }
                    else { pcm.floatChannelData![c][i] = Float(value) }
                case .pcmFormatInt16:
                    let sample = Int16(max(-32767, min(32767, value * 32767)))
                    if format.isInterleaved { pcm.int16ChannelData![0][i * channels + c] = sample }
                    else { pcm.int16ChannelData![c][i] = sample }
                default: break
                }
            }
        }
        phaseFrame += Int64(frames)

        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)),
                                        presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
                             makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                             sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                             sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sampleBuffer)
        CMSampleBufferSetDataBufferFromAudioBufferList(sampleBuffer!, blockBufferAllocator: kCFAllocatorDefault,
                                                       blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0,
                                                       bufferList: pcm.audioBufferList)
        CMSampleBufferSetDataReady(sampleBuffer!)
        return sampleBuffer!
    }
}

/// Relative power of `frequency` in `samples` (Goertzel algorithm).
func tonePower(_ samples: ArraySlice<Float>, frequency: Double, sampleRate: Double = 48_000) -> Double {
    let coefficient = 2 * cos(2 * .pi * frequency / sampleRate)
    var s1 = 0.0, s2 = 0.0
    for x in samples {
        let s0 = Double(x) + coefficient * s1 - s2
        s2 = s1
        s1 = s0
    }
    let power = s1 * s1 + s2 * s2 - coefficient * s1 * s2
    return power / Double(max(samples.count, 1) * max(samples.count, 1))
}

func interleavedFloats(from buffers: [CMSampleBuffer]) -> (left: [Float], right: [Float]) {
    var left: [Float] = [], right: [Float] = []
    for buffer in buffers {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
        let length = CMBlockBufferGetDataLength(block)
        var data = [Float](repeating: 0, count: length / 4)
        data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
        for i in stride(from: 0, to: data.count - 1, by: 2) {
            left.append(data[i])
            right.append(data[i + 1])
        }
    }
    return (left, right)
}

/// Decodes a file's audio to 48 kHz stereo float.
func decodeAudio(_ url: URL) throws -> (left: [Float], right: [Float]) {
    let asset = AVURLAsset(url: url)
    let track = try runSync { try await asset.loadTracks(withMediaType: .audio).first }
    guard let track else { return ([], []) }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
    ])
    reader.add(output)
    reader.startReading()
    var buffers: [CMSampleBuffer] = []
    while let buffer = output.copyNextSampleBuffer() { buffers.append(buffer) }
    return interleavedFloats(from: buffers)
}

func videoTimestamps(_ url: URL) throws -> [Double] {
    let asset = AVURLAsset(url: url)
    let track = try runSync { try await asset.loadTracks(withMediaType: .video).first }
    guard let track else { return [] }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    reader.startReading()
    var times: [Double] = []
    while let buffer = output.copyNextSampleBuffer() {
        if CMSampleBufferGetNumSamples(buffer) > 0 {
            times.append(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer)))
        }
    }
    return times.sorted()
}

func ffmpegDecodeErrors(_ url: URL) -> (exit: Int32, stderr: String)? {
    let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
    guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = ["-v", "error", "-i", url.path, "-fps_mode", "passthrough", "-f", "null", "-"]
    let pipe = Pipe()
    process.standardError = pipe
    process.standardOutput = FileHandle.nullDevice
    try? process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

// MARK: - Tests

func testGeometry() {
    section("Output size & codec selection")
    let mbp = OutputGeometry.make(nativeSize: CGSize(width: 3024, height: 1964), preset: .p1080, fps: 30)
    check(mbp.height == 1080 && mbp.width == 1662 && mbp.codec == .h264, "MacBook Pro 3024×1964 @1080p → \(mbp.width)×\(mbp.height) \(mbp.codec.rawValue)")
    let native = OutputGeometry.make(nativeSize: CGSize(width: 3024, height: 1964), preset: .native, fps: 60)
    check(native.width == 3024 && native.height == 1964 && native.codec == .h264, "Native Retina stays H.264 \(native.width)×\(native.height), \(native.bitrate / 1_000_000) Mbps")
    let fiveK = OutputGeometry.make(nativeSize: CGSize(width: 5120, height: 2880), preset: .native, fps: 30)
    check(fiveK.codec == .hevc, "5K native switches to HEVC")
    let noUpscale = OutputGeometry.make(nativeSize: CGSize(width: 1920, height: 1080), preset: .p1440, fps: 30)
    check(noUpscale.width == 1920 && noUpscale.height == 1080, "Never upscales (1080p display @1440p stays 1920×1080)")
    let portrait = OutputGeometry.make(nativeSize: CGSize(width: 1080, height: 1920), preset: .p720, fps: 30)
    check(portrait.width == 720 && portrait.height == 1280, "Portrait display @720p → \(portrait.width)×\(portrait.height)")
    let odd = OutputGeometry.make(nativeSize: CGSize(width: 1513, height: 983), preset: .native, fps: 30)
    check(odd.width % 2 == 0 && odd.height % 2 == 0, "Odd sizes rounded to even (\(odd.width)×\(odd.height))")
}

func testMixer() {
    section("Audio mixer: system (48k stereo float) + mic (44.1k mono int16), jittered timestamps")
    let origin = CMTime(seconds: 1000, preferredTimescale: 1_000_000_000)
    let mixer = AudioMixer(origin: origin)
    let system = ToneSource(frequency: 440, amplitude: 0.25, sampleRate: 48_000, channels: 2, common: .pcmFormatFloat32, interleaved: false)
    let mic = ToneSource(frequency: 880, amplitude: 0.25, sampleRate: 44_100, channels: 1, common: .pcmFormatInt16, interleaved: true)
    var output: [CMSampleBuffer] = []
    var systemFrame: Int64 = 0
    var micFrame: Int64 = 24_255 // mic starts 0.55 s in
    let total = 3.0
    var rng = SystemRandomNumberGenerator()
    while Double(systemFrame) / 48_000 < total || Double(micFrame) / 44_100 < total {
        let systemTime = Double(systemFrame) / 48_000
        let micTime = Double(micFrame) / 44_100
        if systemTime <= micTime, systemTime < total {
            let jitter = Double.random(in: -0.002...0.002, using: &rng)
            let pts = CMTimeAdd(origin, CMTime(seconds: systemTime + jitter, preferredTimescale: 1_000_000_000))
            output += mixer.add(system.next(frames: 1024, pts: pts), source: .system, at: pts)
            systemFrame += 1024
        } else if micTime < total {
            let jitter = Double.random(in: -0.003...0.003, using: &rng)
            let pts = CMTimeAdd(origin, CMTime(seconds: micTime + jitter, preferredTimescale: 1_000_000_000))
            output += mixer.add(mic.next(frames: 441, pts: pts), source: .microphone, at: pts)
            micFrame += 441
        } else {
            break
        }
    }
    output += mixer.flush(upTo: CMTimeAdd(origin, CMTime(seconds: total, preferredTimescale: 600)))

    var contiguous = true
    var expected = origin
    for buffer in output {
        let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
        if abs(CMTimeGetSeconds(CMTimeSubtract(pts, expected))) > 1e-6 { contiguous = false }
        expected = CMTimeAdd(pts, CMTime(value: CMTimeValue(CMSampleBufferGetNumSamples(buffer)), timescale: 48_000))
    }
    let (left, right) = interleavedFloats(from: output)
    check(left.count == 144_000, "Produced exactly 3.000 s of 48 kHz audio (\(left.count) frames)")
    check(contiguous, "Output timestamps are gapless")

    let early = left[4_800..<24_000]   // 0.1–0.5 s: system only
    check(tonePower(early, frequency: 440) > 1e-3 && tonePower(early, frequency: 880) < 1e-5,
          "Before the mic starts only the system tone is present")
    for (name, channel) in [("left", left), ("right", right)] {
        let mid = channel[48_000..<96_000]
        let p440 = tonePower(mid, frequency: 440), p880 = tonePower(mid, frequency: 880), p660 = tonePower(mid, frequency: 660)
        check(p440 > 1e-3 && p880 > 1e-3 && p660 < 1e-5,
              "Both tones mixed into \(name) channel (440 Hz \(String(format: "%.4f", p440)), 880 Hz \(String(format: "%.4f", p880)), control \(String(format: "%.6f", p660)))")
    }
    var maxStep: Float = 0
    for i in 30_000..<139_000 { maxStep = max(maxStep, abs(left[i] - left[i - 1])) }
    check(maxStep < 0.08, "No clicks from timestamp jitter (max sample step \(String(format: "%.4f", maxStep)))")
    let stats = mixer.stats
    check((stats[.system]?.rms ?? 0) > 0.1 && (stats[.microphone]?.rms ?? 0) > 0.1,
          "Per-source level stats (system rms \(fmt(stats[.system]?.rms ?? 0)), mic rms \(fmt(stats[.microphone]?.rms ?? 0)))")
}

/// 12 s of "capture": frames 0–4 s, a static screen 4–7 s, paused 7–9 s, frames 9–12 s.
/// Expected movie: 10 s with no gaps.
@discardableResult
func testWriter() throws -> URL {
    section("Fragmented writer: frames, static screen, pause/resume, mixed audio")
    let url = workDir.appendingPathComponent("writer-test.mp4")
    let writer = try MovieWriter(settings: .init(url: url, width: 1920, height: 1080, fps: 30, codec: .h264,
                                                 bitrate: 6_000_000, includeAudio: true, fragmentInterval: 1,
                                                 waitForEncoder: true))
    let frames = FrameFactory(width: 1920, height: 1080)
    let system = ToneSource(frequency: 440, amplitude: 0.25, sampleRate: 48_000, channels: 2, common: .pcmFormatFloat32, interleaved: false)
    let mic = ToneSource(frequency: 880, amplitude: 0.25, sampleRate: 48_000, channels: 1, common: .pcmFormatFloat32, interleaved: false)
    let base = CMTime(seconds: 5000, preferredTimescale: 1_000_000_000)
    let pausedTotal = 2.0
    var frameIndex = 0
    var lastTick = -1.0
    for step in 0..<(12 * 30) {
        let t = Double(step) / 30
        if t >= 7 && t < 9 { continue }                       // paused: nothing captured
        let adjusted = t >= 9 ? t - pausedTotal : t
        let pts = CMTimeAdd(base, CMTime(seconds: adjusted, preferredTimescale: 1_000_000_000))
        if t < 4 || t >= 9 {
            writer.appendVideo(frames.frame(frameIndex), at: pts)
            frameIndex += 1
        }
        writer.appendAudio(system.next(frames: 1600, pts: pts), source: .system, at: pts)
        writer.appendAudio(mic.next(frames: 1600, pts: pts), source: .microphone, at: pts)
        if adjusted - lastTick >= 0.5 {
            writer.tick(now: pts)
            lastTick = adjusted
        }
    }
    let end = CMTimeAdd(base, CMTime(seconds: 10, preferredTimescale: 600))
    let duration = try runSync { () async throws -> Double in
        try await withCheckedThrowingContinuation { continuation in
            writer.finish(at: end) { continuation.resume(with: $0) }
        }
    }
    check(abs(duration - 10) < 0.05, "Writer reports \(fmt(duration)) s (expected 10.000)")
    check(writer.droppedVideoFrames == 0 && writer.droppedAudioBuffers == 0,
          "Nothing dropped (\(writer.videoFrames) frames, \(writer.audioBuffers) audio buffers)")

    let report = try runSync { try await MediaInspector.inspect(url) }
    check(abs(report.duration - 10) < 0.1, "File duration \(fmt(report.duration)) s")
    check(report.videoTracks == 1 && report.videoCodec == "avc1" && report.width == 1920 && report.height == 1080,
          "One H.264 video track, \(report.width)×\(report.height)")
    check(report.audioTracks == 1 && report.audioCodec == "aac" && report.audioChannels == 2 && report.audioSampleRate == 48_000,
          "Exactly one AAC stereo 48 kHz audio track (mic + system mixed)")
    check(abs(report.videoDuration - report.audioDuration) < 0.1,
          "Audio and video end together (video \(fmt(report.videoDuration)) s, audio \(fmt(report.audioDuration)) s)")
    check(report.boxes["moov"] == 1 && report.boxes["moof"] == nil,
          "Stopped file is a standard MP4 (boxes: \(report.boxes.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: " ")))")

    let times = try videoTimestamps(url)
    var maxGap = 0.0
    for i in 1..<times.count { maxGap = max(maxGap, times[i] - times[i - 1]) }
    check(times.first.map { abs($0) < 0.001 } ?? false, "Video starts at 0")
    check(maxGap <= 1.5, "No frozen gaps: longest frame gap \(fmt(maxGap)) s (static screen kept alive, pause closed up)")

    let (left, right) = try decodeAudio(url)
    check(Double(left.count) / 48_000 > 9.9, "Decoded \(fmt(Double(left.count) / 48_000)) s of audio")
    for (label, range) in [("before pause", 48_000..<144_000), ("after pause", 384_000..<456_000)] {
        guard range.upperBound <= left.count else { check(false, "Audio too short for \(label) check"); continue }
        let l = left[range], r = right[range]
        check(tonePower(l, frequency: 440) > 1e-3 && tonePower(l, frequency: 880) > 1e-3
              && tonePower(r, frequency: 440) > 1e-3 && tonePower(r, frequency: 880) > 1e-3,
              "System + mic both audible \(label)")
    }
    if let ff = ffmpegDecodeErrors(url) {
        check(ff.exit == 0 && ff.stderr.isEmpty, "ffmpeg decodes the whole file without errors" + (ff.stderr.isEmpty ? "" : ": \(ff.stderr.prefix(200))"))
    }
    return url
}

/// Stopping must not depend on recording length (no hidden render/remux step).
func testStopIsInstant() throws {
    section("Stop is instant: finalize time for a long, high-bitrate recording")
    let frames = FrameFactory(width: 1920, height: 1080)
    // Pre-made noisy frames force a realistic, high bitrate.
    var noisy: [CVPixelBuffer] = []
    for i in 0..<24 {
        let pb = frames.frame(i * 7)
        CVPixelBufferLockBaseAddress(pb, [])
        let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
        let count = CVPixelBufferGetBytesPerRowOfPlane(pb, 0) * 1080
        var seed = UInt32(i + 1)
        for j in stride(from: 0, to: count, by: 3) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            base[j] = UInt8(truncatingIfNeeded: seed >> 24)
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        noisy.append(pb)
    }
    for seconds in [10.0, 90.0] {
        let url = workDir.appendingPathComponent("stop-\(Int(seconds))s.mp4")
        let writer = try MovieWriter(settings: .init(url: url, width: 1920, height: 1080, fps: 30, codec: .h264,
                                                     bitrate: 20_000_000, includeAudio: true, waitForEncoder: true))
        let system = ToneSource(frequency: 440, amplitude: 0.25, sampleRate: 48_000, channels: 2, common: .pcmFormatFloat32, interleaved: false)
        let base = CMTime(seconds: 100, preferredTimescale: 1_000_000_000)
        let count = Int(seconds * 30)
        for i in 0..<count {
            let pts = CMTimeAdd(base, CMTime(value: CMTimeValue(i), timescale: 30))
            writer.appendVideo(noisy[i % noisy.count], at: pts)
            writer.appendAudio(system.next(frames: 1600, pts: pts), source: .system, at: pts)
        }
        let started = Date()
        _ = try runSync { () async throws -> Double in
            try await withCheckedThrowingContinuation { continuation in
                writer.finish(at: CMTimeAdd(base, CMTime(seconds: seconds, preferredTimescale: 600))) { continuation.resume(with: $0) }
            }
        }
        let elapsed = Date().timeIntervalSince(started)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let report = try runSync { try await MediaInspector.inspect(url) }
        check(elapsed < 1.0 && abs(report.duration - seconds) < 0.1,
              "\(Int(seconds)) s recording (\(size / 1_000_000) MB) finalized in \(fmt(elapsed)) s → \(fmt(report.duration)) s playable MP4")
        try? FileManager.default.removeItem(at: url)
    }
}

func testTrim(_ source: URL) throws {
    section("Standard mode trim (passthrough export, no re-encode)")
    let destination = workDir.appendingPathComponent("trim-test.mp4")
    let started = Date()
    try runSync {
        try await VideoExporter.trim(source, to: destination,
                                     range: CMTimeRange(start: CMTime(seconds: 2, preferredTimescale: 600),
                                                        end: CMTime(seconds: 6, preferredTimescale: 600)))
    }
    let elapsed = Date().timeIntervalSince(started)
    let report = try runSync { try await MediaInspector.inspect(destination) }
    check(abs(report.duration - 4) < 0.2, "Trimmed 2–6 s → \(fmt(report.duration)) s in \(fmt(elapsed)) s")
    check(report.videoTracks == 1 && report.audioTracks == 1, "Trimmed file keeps video + audio")
    if let ff = ffmpegDecodeErrors(destination) {
        check(ff.exit == 0 && ff.stderr.isEmpty, "ffmpeg decodes trimmed file cleanly")
    }
}

/// Writes in real time until killed — the parent kills it with SIGKILL mid-recording.
func crashChild(_ path: String, fragmented: Bool) throws -> Never {
    let url = URL(fileURLWithPath: path)
    let writer = try MovieWriter(settings: .init(url: url, width: 1280, height: 720, fps: 30, codec: .h264,
                                                 bitrate: 4_000_000, includeAudio: true,
                                                 fragmentInterval: fragmented ? 2 : 100_000))
    let frames = FrameFactory(width: 1280, height: 720)
    let system = ToneSource(frequency: 440, amplitude: 0.25, sampleRate: 48_000, channels: 2, common: .pcmFormatFloat32, interleaved: false)
    let start = ScreenRecorder.hostNow
    var index = 0
    while true {
        let now = ScreenRecorder.hostNow
        writer.appendVideo(frames.frame(index), at: now)
        writer.appendAudio(system.next(frames: 1600, pts: now), source: .system, at: now)
        if index % 15 == 0 { writer.tick(now: now) }
        index += 1
        let next = CMTimeGetSeconds(CMTimeSubtract(start, now)) + Double(index) / 30
        if next > 0 { usleep(UInt32(next * 1_000_000)) }
    }
}

func runCrashChild(fragmented: Bool) throws -> URL {
    let url = workDir.appendingPathComponent(fragmented ? "crash-fragmented.mp4" : "crash-plain.mp4")
    try? FileManager.default.removeItem(at: url)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    process.arguments = [fragmented ? "--crash-child" : "--crash-child-plain", url.path]
    try process.run()
    Thread.sleep(forTimeInterval: 6.5)
    kill(process.processIdentifier, SIGKILL)
    process.waitUntilExit()
    return url
}

func testCrashSafety() throws {
    section("Quick Record crash safety: kill -9 the writer 6.5 s into a real-time recording")
    let url = try runCrashChild(fragmented: true)
    let report = try? runSync { try await MediaInspector.inspect(url) }
    check(report != nil, "Killed recording still opens in AVFoundation")
    if let report {
        check(report.duration >= 4, "Recovered \(fmt(report.duration)) s of the 6.5 s recorded (fragments every 2 s)")
        check(report.videoTracks == 1 && report.audioTracks == 1, "Recovered file has video + audio")
    }
    if let ff = ffmpegDecodeErrors(url) {
        check(ff.exit == 0, "ffmpeg plays the killed file (exit \(ff.exit))")
    }

    let plain = try runCrashChild(fragmented: false)
    let plainReport = try? runSync { try await MediaInspector.inspect(plain) }
    let plainPlayable = (plainReport?.duration ?? 0) > 0.5
    print("  ℹ️  For comparison, a normal (non-fragmented) MP4 killed the same way is " +
          (plainPlayable ? "playable (\(fmt(plainReport!.duration)) s)" : "unplayable — that's the data loss Quick Record avoids"))
}

// MARK: - Entry point

let args = CommandLine.arguments
if args.count >= 3, args[1] == "--crash-child" { try crashChild(args[2], fragmented: true) }
if args.count >= 3, args[1] == "--crash-child-plain" { try crashChild(args[2], fragmented: false) }
if args.count >= 3, args[1] == "--inspect" {
    let report = try runSync { try await MediaInspector.inspect(URL(fileURLWithPath: args[2])) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(data: try encoder.encode(report), encoding: .utf8)!)
    exit(0)
}

print("QuickReel pipeline self-test (files in \(workDir.path))")
testGeometry()
testMixer()
let writerFile = try testWriter()
try testStopIsInstant()
try testTrim(writerFile)
try testCrashSafety()
print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) FAILED.")
exit(failures == 0 ? 0 : 1)
