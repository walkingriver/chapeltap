import Foundation
import os

/// Small file logger. The menu shows the last error; the log file is where
/// you look afterwards to see whether the camera, the network, or ffmpeg
/// was at fault. Rotates at ~1 MB, keeping one previous file.
final class Log: @unchecked Sendable {
    static let shared = Log()

    private let queue = DispatchQueue(label: "chapeltap.log")
    private let osLog = Logger(subsystem: "io.github.walkingriver.chapeltap", category: "app")
    private let maxBytes = 1_000_000

    var fileURL: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Logs/ChapelTap/chapeltap.log")
    }

    func info(_ message: String) {
        osLog.info("\(message, privacy: .public)")
        append("INFO  \(message)")
    }

    func error(_ message: String) {
        osLog.error("\(message, privacy: .public)")
        append("ERROR \(message)")
    }

    /// Raw ffmpeg stderr lines. Kept out of the unified log; they are noisy.
    func ffmpeg(_ line: String) {
        append("FFMPEG \(line)")
    }

    private func append(_ message: String) {
        queue.async { [self] in
            let url = fileURL
            let directory = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            rotateIfNeeded(url)
            let stamp = ISO8601DateFormatter().string(from: Date())
            let line = "\(stamp) \(message)\n"
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    private func rotateIfNeeded(_ url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? Int, size > maxBytes
        else { return }
        let previous = url.deletingPathExtension().appendingPathExtension("log.1")
        try? FileManager.default.removeItem(at: previous)
        try? FileManager.default.moveItem(at: url, to: previous)
    }
}
