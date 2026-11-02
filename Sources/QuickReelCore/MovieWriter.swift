import AVFoundation
import CoreMedia

/// Writes video frames and mixed audio straight into a fragmented MP4.
///
/// Fragmented writing is what makes Quick Record work: every couple of seconds a
/// self-contained fragment is flushed to disk, so the file is always playable while
/// recording (even after a crash), and stopping only has to close the last fragment.
/// There is no export or render step afterwards.
public final class MovieWriter {
    public struct Settings {
        public var url: URL
        public var width: Int
        public var height: Int
        public var fps: Int
        public var codec: AVVideoCodecType
        public var bitrate: Int
        public var includeAudio: Bool
        public var fragmentInterval: Double
        /// Only for tests that feed media faster than real time.
        public var waitForEncoder: Bool

        public init(url: URL, width: Int, height: Int, fps: Int, codec: AVVideoCodecType, bitrate: Int,
                    includeAudio: Bool, fragmentInterval: Double = 2, waitForEncoder: Bool = false) {
            self.url = url
            self.width = width
            self.height = height
            self.fps = fps
            self.codec = codec
            self.bitrate = bitrate
            self.includeAudio = includeAudio
            self.fragmentInterval = fragmentInterval
            self.waitForEncoder = waitForEncoder
        }
    }

    public enum WriterError: LocalizedError {
        case noVideo
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .noVideo: return "No video frames were captured."
            case .failed(let message): return message
            }
        }
    }

    public let settings: Settings
    public private(set) var startTime: CMTime?
    public private(set) var lastVideoTime: CMTime = .invalid
    public private(set) var videoFrames = 0
    public private(set) var droppedVideoFrames = 0
    public private(set) var audioBuffers = 0
    public private(set) var droppedAudioBuffers = 0
    public private(set) var mixer: AudioMixer?

    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audioInput: AVAssetWriterInput?
    private var lastPixelBuffer: CVPixelBuffer?
    private let frameDuration: CMTime
    private var reportedFailure = false

    public var error: Error? { writer.error }

    public init(settings: Settings) throws {
        self.settings = settings
        frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(settings.fps, 1)))
        let fm = FileManager.default
        try fm.createDirectory(at: settings.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: settings.url)

        writer = try AVAssetWriter(outputURL: settings.url, fileType: .mp4)
        writer.movieFragmentInterval = CMTime(seconds: settings.fragmentInterval, preferredTimescale: 600)
        writer.shouldOptimizeForNetworkUse = false

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: settings.bitrate,
            AVVideoExpectedSourceFrameRateKey: settings.fps,
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
            // B-frames + movie fragments + variable frame timing (screen capture only
            // delivers frames when something changes) makes the encoder fail mid-recording.
            AVVideoAllowFrameReorderingKey: false,
        ]
        if settings.codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: settings.codec,
            AVVideoWidthKey: settings.width,
            AVVideoHeightKey: settings.height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        // Screen capture delivers frames only when something changes; a 90 kHz track
        // timescale keeps long static stretches well inside MP4's 32-bit sample durations.
        videoInput.mediaTimeScale = 90_000
        guard writer.canAdd(videoInput) else { throw WriterError.failed("Cannot add the video track.") }
        writer.add(videoInput)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: nil)

        if settings.includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: Double(AudioMixer.sampleRate),
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 160_000,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw WriterError.failed("Cannot add the audio track.") }
            writer.add(input)
            audioInput = input
        } else {
            audioInput = nil
        }

        guard writer.startWriting() else {
            throw WriterError.failed(writer.error?.localizedDescription ?? "Could not start writing the movie.")
        }
    }

    /// Appends a frame. The first frame starts the movie timeline.
    @discardableResult
    public func appendVideo(_ pixelBuffer: CVPixelBuffer, at time: CMTime) -> Bool {
        appendVideo(pixelBuffer, at: time, force: false)
    }

    /// Keeps the file growing while the screen is static: repeats the last frame and
    /// flushes audio, so a crash never loses more than a fragment.
    public func tick(now: CMTime) {
        guard writer.status == .writing, startTime != nil else { return }
        if let pixelBuffer = lastPixelBuffer, lastVideoTime.isValid,
           CMTimeGetSeconds(CMTimeSubtract(now, lastVideoTime)) > 1.0 {
            appendVideo(pixelBuffer, at: CMTimeSubtract(now, CMTime(value: 1, timescale: 10)), force: false)
        }
        if let mixer {
            writeAudio(mixer.flush(upTo: CMTimeSubtract(now, CMTime(value: 1, timescale: 1))), force: false)
        }
    }

    public func appendAudio(_ sampleBuffer: CMSampleBuffer, source: AudioMixer.Source, at time: CMTime) {
        guard writer.status == .writing, let mixer else { return }
        writeAudio(mixer.add(sampleBuffer, source: source, at: time), force: false)
    }

    /// Closes the movie at `endTime`. Only the final fragment is written; no re-encode.
    public func finish(at endTime: CMTime, completion: @escaping (Result<Double, Error>) -> Void) {
        guard writer.status == .writing, let start = startTime else {
            let error = writer.error ?? WriterError.noVideo
            writer.cancelWriting()
            completion(.failure(error))
            return
        }
        var end = endTime
        if lastVideoTime.isValid, CMTimeCompare(end, CMTimeAdd(lastVideoTime, frameDuration)) < 0 {
            end = CMTimeAdd(lastVideoTime, frameDuration)
        }
        // Hold the last frame until the end so video and audio stop together.
        let holdTime = CMTimeSubtract(end, frameDuration)
        if let pixelBuffer = lastPixelBuffer,
           CMTimeGetSeconds(CMTimeSubtract(holdTime, lastVideoTime)) > CMTimeGetSeconds(frameDuration) / 2 {
            appendVideo(pixelBuffer, at: holdTime, force: true)
        }
        if let mixer { writeAudio(mixer.flush(upTo: end), force: true) }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        writer.endSession(atSourceTime: end)
        let duration = CMTimeGetSeconds(CMTimeSubtract(end, start))
        let writer = self.writer
        lastPixelBuffer = nil
        writer.finishWriting {
            if writer.status == .completed {
                completion(.success(duration))
            } else {
                completion(.failure(writer.error ?? WriterError.failed("The movie could not be finalized.")))
            }
        }
    }

    public func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
        lastPixelBuffer = nil
    }

    // MARK: - Internals

    @discardableResult
    private func appendVideo(_ pixelBuffer: CVPixelBuffer, at time: CMTime, force: Bool) -> Bool {
        guard writer.status == .writing else { return false }
        if startTime == nil {
            writer.startSession(atSourceTime: time)
            startTime = time
            if audioInput != nil { mixer = AudioMixer(origin: time) }
        }
        if lastVideoTime.isValid, CMTimeCompare(time, lastVideoTime) <= 0 {
            droppedVideoFrames += 1
            return false
        }
        guard waitUntilReady(videoInput, force: force),
              adaptor.append(pixelBuffer, withPresentationTime: time) else {
            droppedVideoFrames += 1
            reportFailureIfNeeded("video append at \(CMTimeGetSeconds(CMTimeSubtract(time, startTime ?? time))) frame \(videoFrames)")
            return false
        }
        lastVideoTime = time
        lastPixelBuffer = pixelBuffer
        videoFrames += 1
        return true
    }

    private func writeAudio(_ buffers: [CMSampleBuffer], force: Bool) {
        guard let audioInput else { return }
        for buffer in buffers {
            if waitUntilReady(audioInput, force: force), audioInput.append(buffer) {
                audioBuffers += 1
            } else {
                droppedAudioBuffers += 1
                reportFailureIfNeeded("audio append")
            }
        }
    }

    private func reportFailureIfNeeded(_ context: String) {
        guard writer.status == .failed, !reportedFailure else { return }
        reportedFailure = true
        Log.error("Writer failed during \(context): \(writer.error.map { "\($0)" } ?? "unknown")")
    }

    private func waitUntilReady(_ input: AVAssetWriterInput, force: Bool) -> Bool {
        if input.isReadyForMoreMediaData { return true }
        guard settings.waitForEncoder || force else { return false }
        for _ in 0..<2_000 {
            usleep(1_000)
            if input.isReadyForMoreMediaData { return true }
            if writer.status != .writing { return false }
        }
        return false
    }
}
