import Foundation

/// One camera you return to: a building, a room, a stage, anywhere with an
/// RTSP camera whose audio you want in a virtual audio device.
///
/// The full stream URL is stored, not just an IP address, because cameras
/// disagree about paths (`/1`, `/stream1`, no path at all) and about
/// credentials. Some cameras with RTSP authentication switched off actively
/// reject URLs that carry credentials, so a preset that works is worth
/// preserving exactly as written.
public struct CameraPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var streamURL: String
    /// Gain applied before the audio reaches the output device, in dB.
    public var gainDB: Double
    public var notes: String

    public init(
        id: UUID = UUID(),
        name: String,
        streamURL: String,
        gainDB: Double = 0,
        notes: String = ""
    ) {
        self.id = id
        self.name = name
        self.streamURL = streamURL
        self.gainDB = gainDB
        self.notes = notes
    }

    /// Host portion of the stream URL, for reachability probes and display.
    public var host: String? {
        URLComponents(string: streamURL)?.host
    }

    /// Explicit port from the URL, or the RTSP default.
    public var port: Int {
        URLComponents(string: streamURL)?.port ?? 554
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, streamURL, gainDB, notes
    }

    /// Tolerant decoding: a hand-edited config missing a field, or written
    /// by an older version, should still load its presets.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Camera"
        streamURL = try container.decodeIfPresent(String.self, forKey: .streamURL) ?? ""
        gainDB = try container.decodeIfPresent(Double.self, forKey: .gainDB) ?? 0
        notes = try container.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    public var isValid: Bool {
        guard let components = URLComponents(string: streamURL),
              components.scheme?.lowercased() == "rtsp",
              let host = components.host, !host.isEmpty
        else { return false }
        return true
    }

    public static let example = CameraPreset(
        name: "Example Chapel",
        streamURL: "rtsp://192.168.1.50:554/1",
        notes: "Replace with your camera's stream URL."
    )
}

/// User-tunable behaviour. Persisted as JSON next to the presets so the whole
/// configuration is one file a person can read, copy, and back up.
public struct AppSettings: Codable, Equatable, Sendable {
    /// Name of the CoreAudio output device to feed. BlackHole 2ch by default,
    /// but any virtual device (Loopback, VB-Cable, an aggregate) works.
    public var outputDeviceName: String = "BlackHole 2ch"
    /// Escape hatch: if device-name resolution ever disagrees with ffmpeg's
    /// own indexing on a particular machine, pin the index here.
    public var outputDeviceIndexOverride: Int? = nil
    /// Explicit ffmpeg path. Nil means "search the usual Homebrew locations".
    public var ffmpegPath: String? = nil
    /// Start feeding automatically when exactly one preset is reachable.
    public var autoStartWhenSinglePresetReachable: Bool = false
    /// Restart the feed when ffmpeg exits or stalls.
    public var autoRecover: Bool = true
    /// Seconds without ffmpeg progress before the stream is declared stalled.
    public var stallTimeoutSeconds: Double = 15
    /// Socket read timeout handed to ffmpeg, in seconds.
    public var socketTimeoutSeconds: Double = 10
    /// Show a live level meter (adds an ebur128 filter to the chain).
    public var levelMeterEnabled: Bool = true
    /// Notify only after the feed has been down this long, not on every blip.
    public var failureNotificationAfterSeconds: Double = 60
    /// Extra CIDR ranges for the camera scan, e.g. ["192.168.50.0/24"].
    /// Buildings often put cameras on a different subnet or VLAN than the
    /// Wi-Fi the laptop joins; naming the range lets the scan look there
    /// too, as long as the network routes between them. Private ranges
    /// only, same host cap as the local scan.
    public var additionalScanRanges: [String] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case outputDeviceName, outputDeviceIndexOverride, ffmpegPath
        case autoStartWhenSinglePresetReachable, autoRecover
        case stallTimeoutSeconds, socketTimeoutSeconds
        case levelMeterEnabled, failureNotificationAfterSeconds
        case additionalScanRanges
    }

    /// Tolerant decoding, as with presets: unknown or missing keys fall
    /// back to defaults instead of discarding the whole config.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        outputDeviceName = try container.decodeIfPresent(
            String.self, forKey: .outputDeviceName) ?? defaults.outputDeviceName
        outputDeviceIndexOverride = try container.decodeIfPresent(
            Int.self, forKey: .outputDeviceIndexOverride)
        ffmpegPath = try container.decodeIfPresent(String.self, forKey: .ffmpegPath)
        autoStartWhenSinglePresetReachable = try container.decodeIfPresent(
            Bool.self, forKey: .autoStartWhenSinglePresetReachable)
            ?? defaults.autoStartWhenSinglePresetReachable
        autoRecover = try container.decodeIfPresent(
            Bool.self, forKey: .autoRecover) ?? defaults.autoRecover
        stallTimeoutSeconds = try container.decodeIfPresent(
            Double.self, forKey: .stallTimeoutSeconds) ?? defaults.stallTimeoutSeconds
        socketTimeoutSeconds = try container.decodeIfPresent(
            Double.self, forKey: .socketTimeoutSeconds) ?? defaults.socketTimeoutSeconds
        levelMeterEnabled = try container.decodeIfPresent(
            Bool.self, forKey: .levelMeterEnabled) ?? defaults.levelMeterEnabled
        failureNotificationAfterSeconds = try container.decodeIfPresent(
            Double.self, forKey: .failureNotificationAfterSeconds)
            ?? defaults.failureNotificationAfterSeconds
        additionalScanRanges = try container.decodeIfPresent(
            [String].self, forKey: .additionalScanRanges)
            ?? defaults.additionalScanRanges
    }
}

/// The on-disk configuration file.
public struct ChapelTapConfig: Codable, Equatable, Sendable {
    public var presets: [CameraPreset]
    public var settings: AppSettings
    public var selectedPresetID: UUID?

    public init(
        presets: [CameraPreset] = [],
        settings: AppSettings = AppSettings(),
        selectedPresetID: UUID? = nil
    ) {
        self.presets = presets
        self.settings = settings
        self.selectedPresetID = selectedPresetID
    }

    private enum CodingKeys: String, CodingKey {
        case presets, settings, selectedPresetID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        presets = try container.decodeIfPresent(
            [CameraPreset].self, forKey: .presets) ?? []
        settings = try container.decodeIfPresent(
            AppSettings.self, forKey: .settings) ?? AppSettings()
        selectedPresetID = try container.decodeIfPresent(
            UUID.self, forKey: .selectedPresetID)
    }
}

/// Lifecycle of the audio feed, as shown by the menu-bar icon.
public enum FeedState: Equatable, Sendable {
    case stopped
    case starting(presetName: String)
    case live(presetName: String, since: Date)
    case reconnecting(presetName: String, attempt: Int, nextRetryInSeconds: Double)
    case failed(message: String)

    public var isRunning: Bool {
        switch self {
        case .stopped, .failed: return false
        case .starting, .live, .reconnecting: return true
        }
    }

    public var headline: String {
        switch self {
        case .stopped: return "Stopped"
        case .starting(let name): return "Starting \(name)…"
        case .live(let name, _): return "Live: \(name)"
        case .reconnecting(let name, let attempt, _):
            return "Reconnecting to \(name) (attempt \(attempt))…"
        case .failed(let message): return "Failed: \(message)"
        }
    }
}

/// Restart backoff: quick at first (a network blip), then patient (a camera
/// rebooting), capped so recovery is never more than half a minute away.
public enum Backoff {
    public static let schedule: [Double] = [2, 5, 10, 20, 30]

    public static func delay(forAttempt attempt: Int) -> Double {
        guard attempt > 0 else { return schedule[0] }
        return schedule[min(attempt - 1, schedule.count - 1)]
    }
}
