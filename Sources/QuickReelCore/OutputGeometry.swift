import AVFoundation
import CoreGraphics

public enum ResolutionPreset: String, CaseIterable, Identifiable, Sendable {
    case p720, p1080, p1440, native

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .p720: return "720p"
        case .p1080: return "1080p"
        case .p1440: return "1440p"
        case .native: return "Native"
        }
    }

    /// Target for the shorter side of the frame; nil keeps the display's pixel size.
    var shortSide: CGFloat? {
        switch self {
        case .p720: return 720
        case .p1080: return 1080
        case .p1440: return 1440
        case .native: return nil
        }
    }
}

/// Size, codec and bitrate of the encoded video for a given display.
public struct OutputGeometry: Equatable {
    public var width: Int
    public var height: Int
    public var codec: AVVideoCodecType
    public var bitrate: Int

    public static func make(nativeSize: CGSize, preset: ResolutionPreset, fps: Int) -> OutputGeometry {
        var scale: CGFloat = 1
        let nativeShort = min(nativeSize.width, nativeSize.height)
        if let target = preset.shortSide, nativeShort > target {
            scale = target / nativeShort
        }
        var width = Int((nativeSize.width * scale).rounded())
        var height = Int((nativeSize.height * scale).rounded())
        width = max(2, width - width % 2)
        height = max(2, height - height % 2)

        // H.264 is the most upload-friendly codec, but hardware H.264 tops out around 4K.
        let useHEVC = max(width, height) > 4096 || width * height > 4096 * 2304
        let pixelRate = Double(width * height) * (fps <= 30 ? 30 : 45)
        var bitrate = pixelRate * 0.1
        if useHEVC { bitrate *= 0.7 }
        let clamped = Int(min(max(bitrate, 2_500_000), 40_000_000))
        return OutputGeometry(width: width, height: height, codec: useHEVC ? .hevc : .h264, bitrate: clamped)
    }
}
