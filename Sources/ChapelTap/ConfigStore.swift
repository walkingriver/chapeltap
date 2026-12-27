import ChapelTapCore
import Foundation
import Observation

/// Owns the configuration file:
/// `~/Library/Application Support/ChapelTap/config.json`
///
/// Plain JSON on purpose. Presets are the kind of thing you want to copy to
/// a second Mac, paste into a message to whoever runs the next building, or
/// fix by hand when a camera's IP changes five minutes before a meeting.
@MainActor
@Observable
final class ConfigStore {
    private(set) var config: ChapelTapConfig

    var fileURL: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ChapelTap/config.json")
    }

    init() {
        config = ChapelTapConfig()
        load()
    }

    var presets: [CameraPreset] { config.presets }
    var settings: AppSettings { config.settings }

    var selectedPreset: CameraPreset? {
        if let id = config.selectedPresetID,
           let preset = config.presets.first(where: { $0.id == id }) {
            return preset
        }
        return config.presets.first
    }

    func select(_ preset: CameraPreset) {
        config.selectedPresetID = preset.id
        save()
    }

    func addPreset(_ preset: CameraPreset) {
        config.presets.append(preset)
        config.selectedPresetID = preset.id
        save()
    }

    func updatePreset(_ preset: CameraPreset) {
        guard let index = config.presets.firstIndex(where: { $0.id == preset.id })
        else { return }
        config.presets[index] = preset
        save()
    }

    func removePreset(_ preset: CameraPreset) {
        config.presets.removeAll { $0.id == preset.id }
        if config.selectedPresetID == preset.id {
            config.selectedPresetID = config.presets.first?.id
        }
        save()
    }

    func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        mutate(&config.settings)
        save()
    }

    // MARK: - Persistence

    private func load() {
        let url = fileURL
        guard let data = try? Data(contentsOf: url) else {
            // First run: seed one clearly-labelled example so the menu is
            // not empty and the file format is discoverable.
            config = ChapelTapConfig(presets: [CameraPreset.example])
            config.selectedPresetID = config.presets.first?.id
            save()
            return
        }
        do {
            config = try JSONDecoder().decode(ChapelTapConfig.self, from: data)
        } catch {
            Log.shared.error("Could not read config at \(url.path): \(error). Starting empty; the old file was left untouched.")
            config = ChapelTapConfig()
        }
    }

    private func save() {
        let url = fileURL
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try data.write(to: url, options: .atomic)
        } catch {
            Log.shared.error("Could not save config: \(error)")
        }
    }
}
