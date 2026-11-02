import AVFoundation
import CoreMedia

public enum VideoExporter {
    public enum ExportError: LocalizedError {
        case unavailable
        public var errorDescription: String? { "This video can't be trimmed." }
    }

    /// Trims without re-encoding (passthrough), so it takes seconds, not minutes.
    public static func trim(_ source: URL, to destination: URL, range: CMTimeRange) async throws {
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw ExportError.unavailable
        }
        session.timeRange = range
        try? FileManager.default.removeItem(at: destination)
        try await session.export(to: destination, as: .mp4)
    }
}

/// Facts about a movie file, used by the self-tests and the app's autotest report.
public struct MediaReport: Codable {
    public var path: String
    public var fileSize: Int64
    public var duration: Double
    public var videoTracks: Int
    public var audioTracks: Int
    public var width: Int
    public var height: Int
    public var videoCodec: String
    public var videoDuration: Double
    public var audioCodec: String
    public var audioChannels: Int
    public var audioSampleRate: Double
    public var audioDuration: Double
    /// Count of each top-level MP4 box; `moof` > 0 means the file is fragmented.
    public var boxes: [String: Int]
}

public enum MediaInspector {
    public static func inspect(_ url: URL) async throws -> MediaReport {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let audios = try await asset.loadTracks(withMediaType: .audio)
        var report = MediaReport(
            path: url.path,
            fileSize: (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0,
            duration: CMTimeGetSeconds(duration), videoTracks: videos.count, audioTracks: audios.count,
            width: 0, height: 0, videoCodec: "", videoDuration: 0, audioCodec: "", audioChannels: 0,
            audioSampleRate: 0, audioDuration: 0, boxes: topLevelBoxes(url))
        if let video = videos.first {
            let size = try await video.load(.naturalSize)
            report.width = Int(size.width)
            report.height = Int(size.height)
            report.videoDuration = CMTimeGetSeconds(try await video.load(.timeRange).duration)
            if let description = try await video.load(.formatDescriptions).first {
                report.videoCodec = fourCC(CMFormatDescriptionGetMediaSubType(description))
            }
        }
        if let audio = audios.first {
            report.audioDuration = CMTimeGetSeconds(try await audio.load(.timeRange).duration)
            if let description = try await audio.load(.formatDescriptions).first {
                report.audioCodec = fourCC(CMFormatDescriptionGetMediaSubType(description))
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                    report.audioChannels = Int(asbd.mChannelsPerFrame)
                    report.audioSampleRate = asbd.mSampleRate
                }
            }
        }
        return report
    }

    public static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "\(code)"
    }

    public static func topLevelBoxes(_ url: URL) -> [String: Int] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [:] }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        var offset: UInt64 = 0
        var counts: [String: Int] = [:]
        while offset + 8 <= fileSize {
            try? handle.seek(toOffset: offset)
            guard let header = try? handle.read(upToCount: 16), header.count >= 8 else { break }
            var size = UInt64(header[0]) << 24 | UInt64(header[1]) << 16 | UInt64(header[2]) << 8 | UInt64(header[3])
            let type = String(bytes: header[4..<8], encoding: .ascii) ?? "????"
            if size == 1, header.count >= 16 {
                size = header[8..<16].reduce(0) { $0 << 8 | UInt64($1) }
            } else if size == 0 {
                size = fileSize - offset
            }
            guard size >= 8 else { break }
            counts[type, default: 0] += 1
            offset += size
        }
        return counts
    }
}
