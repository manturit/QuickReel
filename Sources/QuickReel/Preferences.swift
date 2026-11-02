import AVFoundation
import AppKit
import QuickReelCore

enum BubbleSize: String, CaseIterable, Identifiable {
    case small, medium, large

    var id: String { rawValue }
    var diameter: CGFloat {
        switch self {
        case .small: return 150
        case .medium: return 230
        case .large: return 330
        }
    }
    var label: String {
        switch self {
        case .small: return "S"
        case .medium: return "M"
        case .large: return "L"
        }
    }
}

/// User settings, persisted in UserDefaults.
final class Preferences: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var displayID: CGDirectDisplayID { didSet { defaults.set(Int(displayID), forKey: "displayID") } }
    /// Empty string = camera off.
    @Published var cameraID: String { didSet { defaults.set(cameraID, forKey: "cameraID") } }
    /// Empty string = microphone off.
    @Published var micID: String { didSet { defaults.set(micID, forKey: "micID") } }
    @Published var systemAudio: Bool { didSet { defaults.set(systemAudio, forKey: "systemAudio") } }
    @Published var quickRecord: Bool { didSet { defaults.set(quickRecord, forKey: "quickRecord") } }
    @Published var resolution: ResolutionPreset { didSet { defaults.set(resolution.rawValue, forKey: "resolution") } }
    @Published var fps: Int { didSet { defaults.set(fps, forKey: "fps") } }
    @Published var countdown: Bool { didSet { defaults.set(countdown, forKey: "countdown") } }
    @Published var showClicks: Bool { didSet { defaults.set(showClicks, forKey: "showClicks") } }
    @Published var mirrorCamera: Bool { didSet { defaults.set(mirrorCamera, forKey: "mirrorCamera") } }
    @Published var bubbleSize: BubbleSize { didSet { defaults.set(bubbleSize.rawValue, forKey: "bubbleSize") } }
    @Published var outputFolder: URL { didSet { defaults.set(outputFolder.path, forKey: "outputFolder") } }

    init() {
        let d = UserDefaults.standard
        let mainDisplay = CGMainDisplayID()
        displayID = (d.object(forKey: "displayID") as? Int).map { CGDirectDisplayID($0) } ?? mainDisplay
        cameraID = d.string(forKey: "cameraID") ?? (AVCaptureDevice.default(for: .video)?.uniqueID ?? "")
        micID = d.string(forKey: "micID") ?? (AVCaptureDevice.default(for: .audio)?.uniqueID ?? "")
        systemAudio = d.object(forKey: "systemAudio") as? Bool ?? true
        quickRecord = d.object(forKey: "quickRecord") as? Bool ?? true
        resolution = ResolutionPreset(rawValue: d.string(forKey: "resolution") ?? "") ?? .p1080
        fps = d.object(forKey: "fps") as? Int ?? 30
        countdown = d.object(forKey: "countdown") as? Bool ?? true
        showClicks = d.object(forKey: "showClicks") as? Bool ?? true
        mirrorCamera = d.object(forKey: "mirrorCamera") as? Bool ?? true
        bubbleSize = BubbleSize(rawValue: d.string(forKey: "bubbleSize") ?? "") ?? .medium
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first!
        outputFolder = d.string(forKey: "outputFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? movies.appendingPathComponent("QuickReel", isDirectory: true)
    }
}
