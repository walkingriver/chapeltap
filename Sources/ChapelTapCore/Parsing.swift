import Foundation

/// Pure parsing helpers, kept in the core target so they can be unit-tested
/// without a camera, a Mac audio stack, or ffmpeg.
public enum Parsing {

    // MARK: - ffmpeg output

    /// Extracts the `time=HH:MM:SS.ss` progress value from an ffmpeg stats
    /// line, in seconds. The watchdog uses this to tell a live stream from a
    /// hung process: if the value stops advancing, the stream has stalled
    /// even though ffmpeg is still running.
    public static func ffmpegProgressSeconds(from line: String) -> Double? {
        guard let range = line.range(of: #"time=(\d+):(\d{2}):(\d{2}(?:\.\d+)?)"#,
                                     options: .regularExpression)
        else { return nil }
        let stamp = String(line[range]).dropFirst("time=".count)
        let parts = stamp.split(separator: ":")
        guard parts.count == 3,
              let hours = Double(parts[0]),
              let minutes = Double(parts[1]),
              let seconds = Double(parts[2])
        else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }

    /// Extracts momentary loudness (`M: -23.4`) from an ebur128 log line.
    /// Silence is reported as `-Double.infinity`, distinct from nil (not an
    /// ebur128 line at all), so a level meter can fall back to silent
    /// instead of freezing at the last loud value.
    public static func ebur128MomentaryLUFS(from line: String) -> Double? {
        guard line.contains("Parsed_ebur128") || line.contains("M:") else { return nil }
        if line.contains("M: -inf") { return -Double.infinity }
        guard let range = line.range(of: #"M:\s*(-?\d+(?:\.\d+)?)"#,
                                     options: .regularExpression)
        else { return nil }
        let token = String(line[range])
        let value = token.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return Double(value)
    }

    /// Parses one line of `ffmpeg -f audiotoolbox -list_devices true` output.
    /// The exact format has varied between ffmpeg versions, so this accepts
    /// the shapes seen in the wild:
    ///   `[audiotoolbox @ 0x…] [0] BlackHole 2ch`
    ///   `[0] BlackHole 2ch (BlackHole2ch_UID)`
    ///   `0: BlackHole 2ch`
    public static func audioDeviceListingLine(_ line: String) -> (index: Int, name: String)? {
        let patterns = [
            #"\[(\d+)\]\s+(.+?)(?:\s+\([^)]*\))?\s*$"#,
            #"^\s*(\d+)[:.]\s+(.+?)\s*$"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(
                      in: line,
                      range: NSRange(line.startIndex..., in: line)),
                  match.numberOfRanges == 3,
                  let indexRange = Range(match.range(at: 1), in: line),
                  let nameRange = Range(match.range(at: 2), in: line),
                  let index = Int(line[indexRange])
            else { continue }
            let name = String(line[nameRange]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return (index, name) }
        }
        return nil
    }

    // MARK: - RTSP / SDP

    public struct RTSPResponse: Equatable, Sendable {
        public var statusCode: Int
        public var server: String?
        public var hasAudioTrack: Bool
        public var audioCodec: String?
        public var hasVideoTrack: Bool
        public var videoCodec: String?
        public var requiresAuth: Bool { statusCode == 401 }
    }

    /// Parses an RTSP response (status line, headers, and SDP body from a
    /// DESCRIBE) well enough to answer the only questions that matter here:
    /// did it answer, does it want credentials, and does the stream carry
    /// audio?
    public static func parseRTSPResponse(_ text: String) -> RTSPResponse? {
        let lines = text.components(separatedBy: .newlines)
        guard let statusLine = lines.first(where: { $0.hasPrefix("RTSP/") }) else {
            return nil
        }
        let fields = statusLine.split(separator: " ")
        guard fields.count >= 2, let status = Int(fields[1]) else { return nil }

        var server: String?
        var hasAudio = false
        var hasVideo = false
        var audioCodec: String?
        var videoCodec: String?
        // Payload type -> codec name, from a=rtpmap lines.
        var codecsByPayload: [String: String] = [:]
        var audioPayloads: [String] = []
        var videoPayloads: [String] = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("server:") {
                server = String(line.dropFirst("server:".count))
                    .trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("m=audio") {
                hasAudio = true
                audioPayloads = line.split(separator: " ").dropFirst(3).map(String.init)
            } else if line.hasPrefix("m=video") {
                hasVideo = true
                videoPayloads = line.split(separator: " ").dropFirst(3).map(String.init)
            } else if line.hasPrefix("a=rtpmap:") {
                // a=rtpmap:96 MPEG4-GENERIC/48000/2
                let rest = line.dropFirst("a=rtpmap:".count)
                let halves = rest.split(separator: " ", maxSplits: 1)
                if halves.count == 2 {
                    let codec = halves[1].split(separator: "/").first.map(String.init)
                    codecsByPayload[String(halves[0])] = codec
                }
            }
        }
        audioCodec = audioPayloads.compactMap { codecsByPayload[$0] }.first
        videoCodec = videoPayloads.compactMap { codecsByPayload[$0] }.first

        return RTSPResponse(
            statusCode: status,
            server: server,
            hasAudioTrack: hasAudio,
            audioCodec: audioCodec,
            hasVideoTrack: hasVideo,
            videoCodec: videoCodec
        )
    }

    /// Stream paths worth trying when a camera answers on the RTSP port but
    /// the root path does not describe a stream. Ordered by how often they
    /// are the right answer on common camera families.
    public static let commonStreamPaths: [String] = [
        "",
        "1",
        "stream1",
        "live",
        "live.sdp",
        "Streaming/Channels/101",
        "cam/realmonitor?channel=1&subtype=0",
        "h264Preview_01_main",
        "axis-media/media.amp",
        "media/video1",
        "video1",
        "2"
    ]

    public static func streamURL(host: String, port: Int, path: String) -> String {
        if path.isEmpty {
            return port == 554 ? "rtsp://\(host)" : "rtsp://\(host):\(port)"
        }
        return "rtsp://\(host):\(port)/\(path)"
    }
}
