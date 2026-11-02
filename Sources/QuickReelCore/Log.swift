import Foundation
import os

/// Tiny logger: unified logging plus ~/Library/Logs/QuickReel.log for troubleshooting.
public enum Log {
    private static let logger = Logger(subsystem: "com.mantusaw.QuickReel", category: "app")
    private static let queue = DispatchQueue(label: "com.mantusaw.QuickReel.log")
    public static var echoToStderr = false

    public static let fileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("QuickReel.log")
    }()

    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        let line = "\(stamp.string(from: Date())) \(message)\n"
        if echoToStderr { FileHandle.standardError.write(Data(line.utf8)) }
        queue.async { append(line) }
    }

    public static func error(_ message: String) {
        info("ERROR: " + message)
    }

    private static func append(_ line: String) {
        let data = Data(line.utf8)
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: fileURL)
        }
    }
}
