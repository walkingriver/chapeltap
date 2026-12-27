import ChapelTapCore
import CoreAudio
import Foundation

/// Resolving "BlackHole 2ch" to the numeric index ffmpeg wants.
///
/// ffmpeg's audiotoolbox output device enumerates CoreAudio devices and
/// refers to them by position in that list. The position shifts whenever
/// audio hardware comes and goes (AirPods, a phone used as a microphone, a
/// Zoom audio device), so a hardcoded index eventually feeds the chapel
/// audio into somebody's headphones. ChapelTap therefore resolves the
/// device by name on every start, using the same CoreAudio device list
/// ffmpeg walks, and offers a manual override in Settings for machines
/// where the two ever disagree.
enum AudioDevices {

    struct Device: Identifiable, Equatable {
        var index: Int
        var name: String
        var uid: String
        var id: String { uid.isEmpty ? "\(index)-\(name)" : uid }
    }

    /// All CoreAudio devices, in enumeration order. The index in this list
    /// is the index ffmpeg's `-audio_device_index` expects.
    static func allDevices() -> [Device] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize
        ) == noErr, dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var deviceIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
            &dataSize, &deviceIDs
        ) == noErr else { return [] }

        return deviceIDs.enumerated().map { index, deviceID in
            Device(
                index: index,
                name: stringProperty(deviceID, kAudioObjectPropertyName) ?? "Unknown device",
                uid: stringProperty(deviceID, kAudioDevicePropertyDeviceUID) ?? "")
        }
    }

    static func index(ofDeviceNamed name: String) -> Int? {
        let devices = allDevices()
        if let exact = devices.first(where: { $0.name == name }) {
            return exact.index
        }
        // Tolerate trailing channel-count differences ("BlackHole 2ch" vs
        // "BlackHole 16ch" is a real distinction, but case and spacing are
        // not worth failing a meeting over).
        let wanted = name.lowercased()
        return devices.first(where: { $0.name.lowercased() == wanted })?.index
    }

    /// Human-readable device list for diagnostics and bug reports.
    static func diagnosticList() -> String {
        allDevices()
            .map { "[\($0.index)] \($0.name) (\($0.uid))" }
            .joined(separator: "\n")
    }

    private static func stringProperty(
        _ deviceID: AudioObjectID, _ selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var dataSize = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString?
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, pointer)
        }
        guard status == noErr else { return nil }
        return value as String?
    }
}

/// Locating ffmpeg. ChapelTap uses the ffmpeg already on the machine rather
/// than bundling one: it is smaller, it stays current with Homebrew, and
/// there is no licence question about redistributing a particular build.
enum FFmpegLocator {
    static let candidatePaths = [
        "/opt/homebrew/bin/ffmpeg",   // Apple Silicon Homebrew
        "/usr/local/bin/ffmpeg",      // Intel Homebrew
        "/opt/local/bin/ffmpeg",      // MacPorts
        "/usr/bin/ffmpeg"
    ]

    static func locate(override: String?) -> String? {
        if let override, !override.isEmpty {
            return FileManager.default.isExecutableFile(atPath: override) ? override : nil
        }
        return candidatePaths.first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    static func probePath(beside ffmpegPath: String) -> String? {
        let directory = (ffmpegPath as NSString).deletingLastPathComponent
        let candidate = (directory as NSString).appendingPathComponent("ffprobe")
        return FileManager.default.isExecutableFile(atPath: candidate) ? candidate : nil
    }
}
