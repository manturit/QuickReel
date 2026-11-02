import AVFoundation
import CoreMedia

/// Mixes timestamped PCM from several sources (system audio, microphone) into one
/// 48 kHz stereo track. A single mixed track matters: browsers and upload sites
/// only play the first audio track, so separate tracks would silently drop your voice.
public final class AudioMixer {
    public enum Source: Int, CaseIterable, Sendable {
        case system = 0
        case microphone = 1

        public var name: String { self == .system ? "system" : "microphone" }
    }

    public struct SourceStats: Codable, Sendable {
        public var buffers = 0
        public var frames: Int64 = 0
        public var peak: Float = 0
        public var sumSquares: Double = 0

        public var rms: Double { frames > 0 ? (sumSquares / Double(frames)).squareRoot() : 0 }
        public var seconds: Double { Double(frames) / Double(AudioMixer.sampleRate) }
    }

    public static let sampleRate: Int32 = 48_000

    /// Timeline zero: the first video frame of the recording.
    public let origin: CMTime
    public private(set) var stats: [Source: SourceStats] = [:]
    public var gains: [Source: Float] = [.system: 1.0, .microphone: 1.0]

    private struct Track {
        var converter: AVAudioConverter?
        var converterInput: AVAudioFormat?
        var nextFrame: Int64?
    }

    private var tracks: [Source: Track] = [:]
    private let capacity: Int64
    private var left: [Float]
    private var right: [Float]
    private var emitted: Int64 = 0
    private var highest: Int64 = 0
    private let latency: Int64
    private let snapTolerance: Int64
    private let outputDescription: CMAudioFormatDescription

    public init(origin: CMTime, latencySeconds: Double = 0.3, bufferSeconds: Double = 12) {
        self.origin = origin
        let rate = Double(Self.sampleRate)
        capacity = Int64(rate * bufferSeconds)
        left = Array(repeating: 0, count: Int(capacity))
        right = Array(repeating: 0, count: Int(capacity))
        latency = Int64(rate * latencySeconds)
        // Buffers whose timestamp is within 40 ms of where the previous one ended are
        // butted up against it; timestamp jitter would otherwise cause clicks.
        snapTolerance = Int64(rate * 0.04)

        var asbd = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var description: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
        outputDescription = description!
    }

    /// Adds a buffer whose pause-adjusted presentation time is `time`.
    /// Returns mixed buffers that are now final and can be written.
    public func add(_ sampleBuffer: CMSampleBuffer, source: Source, at time: CMTime) -> [CMSampleBuffer] {
        guard let input = Self.pcmBuffer(from: sampleBuffer) else { return [] }
        var track = tracks[source] ?? Track()
        defer { tracks[source] = track }
        guard let pcm = convert(input, track: &track), pcm.frameLength > 0,
              let channels = pcm.floatChannelData else { return [] }

        let count = Int64(pcm.frameLength)
        var start = frameIndex(for: time)
        if let next = track.nextFrame, abs(start - next) <= snapTolerance { start = next }
        track.nextFrame = start + count

        var output: [CMSampleBuffer] = []
        if start + count - emitted > capacity {
            output += emit(upTo: start + count - capacity, force: true)
        }

        let l = channels[0]
        let r = pcm.format.channelCount > 1 ? channels[1] : channels[0]
        let gain = gains[source] ?? 1
        var s = stats[source] ?? SourceStats()
        left.withUnsafeMutableBufferPointer { lb in
            right.withUnsafeMutableBufferPointer { rb in
                for i in 0..<Int(count) {
                    let lv = l[i] * gain
                    let rv = r[i] * gain
                    let m = max(abs(lv), abs(rv))
                    if m > s.peak { s.peak = m }
                    s.sumSquares += Double((lv * lv + rv * rv) * 0.5)
                    let frame = start + Int64(i)
                    guard frame >= emitted else { continue }
                    let index = Int(frame % capacity)
                    lb[index] += lv
                    rb[index] += rv
                }
            }
        }
        s.buffers += 1
        s.frames += count
        stats[source] = s
        highest = max(highest, start + count)
        output += emit(upTo: highest - latency, force: false)
        return output
    }

    /// Emits everything up to `time`, filling silence where no source delivered audio.
    public func flush(upTo time: CMTime) -> [CMSampleBuffer] {
        emit(upTo: frameIndex(for: time), force: true)
    }

    public var emittedTime: CMTime {
        CMTimeAdd(origin, CMTime(value: emitted, timescale: Self.sampleRate))
    }

    // MARK: - Internals

    private func frameIndex(for time: CMTime) -> Int64 {
        let seconds = CMTimeGetSeconds(CMTimeSubtract(time, origin))
        guard seconds.isFinite else { return emitted }
        return Int64((seconds * Double(Self.sampleRate)).rounded())
    }

    private func emit(upTo target: Int64, force: Bool) -> [CMSampleBuffer] {
        var output: [CMSampleBuffer] = []
        let chunk: Int64 = 9_600
        while emitted < target {
            let n = min(target - emitted, chunk)
            if !force && n < 1_024 { break }
            var interleaved = [Float](repeating: 0, count: Int(n) * 2)
            for i in 0..<Int(n) {
                let index = Int((emitted + Int64(i)) % capacity)
                interleaved[2 * i] = min(max(left[index], -1), 1)
                interleaved[2 * i + 1] = min(max(right[index], -1), 1)
                left[index] = 0
                right[index] = 0
            }
            if let buffer = makeSampleBuffer(interleaved, frames: Int(n), startFrame: emitted) {
                output.append(buffer)
            }
            emitted += n
        }
        return output
    }

    private func convert(_ buffer: AVAudioPCMBuffer, track: inout Track) -> AVAudioPCMBuffer? {
        let inFormat = buffer.format
        let channels = min(inFormat.channelCount, 2)
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Self.sampleRate),
                                         channels: channels, interleaved: false) else { return nil }
        if inFormat.commonFormat == .pcmFormatFloat32, !inFormat.isInterleaved,
           inFormat.sampleRate == target.sampleRate, inFormat.channelCount == channels {
            return buffer
        }
        if track.converter == nil || track.converterInput != inFormat {
            track.converter = AVAudioConverter(from: inFormat, to: target)
            track.converterInput = inFormat
        }
        guard let converter = track.converter else { return nil }
        let ratio = target.sampleRate / inFormat.sampleRate
        let outCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outCapacity) else { return nil }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        return status == .error ? nil : out
    }

    static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0 else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }

    private func makeSampleBuffer(_ samples: [Float], frames: Int, startFrame: Int64) -> CMSampleBuffer? {
        let bytes = frames * 8
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return nil }
        let copied = samples.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: bytes)
        }
        guard copied == noErr else { return nil }
        let pts = CMTimeAdd(origin, CMTime(value: startFrame, timescale: Self.sampleRate))
        var sampleBuffer: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: outputDescription,
            sampleCount: frames, presentationTimeStamp: pts, packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer) == noErr else { return nil }
        return sampleBuffer
    }
}
