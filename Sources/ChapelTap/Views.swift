import ChapelTapCore
import SwiftUI

// MARK: - Menu-bar popover

struct MenuView: View {
    @Environment(ConfigStore.self) private var store
    @Environment(FeedController.self) private var feed
    @Environment(CameraScanner.self) private var scanner
    @Environment(\.openWindow) private var openWindow
    @State private var addingPreset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            statusHeader
            Divider()
            presetList
            Divider()
            controls
            if let error = feed.lastError, !feed.isRunning {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
                if error.contains("No route to host") {
                    Text("If the camera answers from Terminal, macOS is blocking ChapelTap itself: System Settings → Privacy & Security → Local Network → allow ChapelTap, then relaunch it.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Divider()
            footer
            Text("ChapelTap \(AppVersion.display)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 320)
        .sheet(isPresented: $addingPreset) {
            PresetEditor(
                preset: CameraPreset(name: "New Camera", streamURL: "rtsp://")
            ) { saved in
                store.addPreset(saved)
            }
        }
    }

    private var statusHeader: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(feed.state.headline)
                    .font(.headline)
                if case .live = feed.state {
                    Text(liveDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if feed.isRunning {
                levelMeter
            }
        }
    }

    private var liveDetail: String {
        var parts: [String] = []
        if let uptime = feed.uptime {
            parts.append("up \(Self.duration(uptime))")
        }
        if feed.restartCount > 0 {
            parts.append("\(feed.restartCount) restart\(feed.restartCount == 1 ? "" : "s")")
        }
        parts.append("into \(store.settings.outputDeviceName)")
        return parts.joined(separator: " · ")
    }

    private var statusColor: Color {
        switch feed.state {
        case .stopped: return .gray
        case .starting, .reconnecting: return .orange
        case .live: return .green
        case .failed: return .red
        }
    }

    /// LUFS roughly -60 (silence) to 0 (full scale), drawn as a simple bar.
    private var levelMeter: some View {
        let fraction = feed.levelLUFS.map { max(0, min(1, ($0 + 60) / 60)) } ?? 0
        return VStack(alignment: .trailing, spacing: 2) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.secondary.opacity(0.25))
                RoundedRectangle(cornerRadius: 3)
                    .fill(fraction > 0.85 ? Color.red : Color.green)
                    .frame(width: 64 * fraction)
            }
            .frame(width: 64, height: 8)
            Text(feed.levelLUFS.map { String(format: "%.0f LUFS", $0) } ?? "silent")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var presetList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Cameras")
                .font(.caption)
                .foregroundStyle(.secondary)
            if store.presets.isEmpty {
                Text("No presets yet. Scan the network, or add a camera by its RTSP URL.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Button {
                addingPreset = true
            } label: {
                Label("Add Camera Manually", systemImage: "plus")
            }
            .buttonStyle(.link)
            ForEach(store.presets) { preset in
                Button {
                    store.select(preset)
                    if feed.isRunning {
                        feed.start(preset: preset, settings: store.settings)
                    }
                } label: {
                    HStack {
                        Image(systemName: store.selectedPreset?.id == preset.id
                            ? "largecircle.fill.circle" : "circle")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(preset.name)
                            Text(preset.streamURL)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        if feed.currentPreset?.id == preset.id, feed.isRunning {
                            Image(systemName: "waveform")
                                .foregroundStyle(.green)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var controls: some View {
        HStack {
            if feed.isRunning {
                Button("Stop") { feed.stop() }
                    .keyboardShortcut(".")
            } else {
                Button("Start") {
                    if let preset = store.selectedPreset {
                        feed.start(preset: preset, settings: store.settings)
                    }
                }
                .disabled(store.selectedPreset == nil)
                .keyboardShortcut(.return)
            }
            Spacer()
            Button {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openWindow(id: "scan")
            } label: {
                Label("Scan for Cameras", systemImage: "antenna.radiowaves.left.and.right")
            }
        }
    }

    private var footer: some View {
        HStack {
            Button {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openWindow(id: "settings")
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .keyboardShortcut(",")
            Button {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openWindow(id: "about")
            } label: {
                Label("About", systemImage: "info.circle")
            }
            Spacer()
            Button("Open Log") {
                NSWorkspace.shared.open(Log.shared.fileURL)
            }
            Button("Quit") {
                feed.stopForQuit()
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .font(.callout)
    }

    static func duration(_ interval: TimeInterval) -> String {
        let seconds = Int(interval)
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds / 3600)h \((seconds % 3600) / 60)m"
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(ConfigStore.self) private var store
    @State private var editingPreset: CameraPreset?

    var body: some View {
        TabView {
            presetsTab
                .tabItem { Label("Cameras", systemImage: "video") }
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            diagnosticsTab
                .tabItem { Label("Diagnostics", systemImage: "stethoscope") }
        }
        .frame(width: 560, height: 420)
        .sheet(item: $editingPreset) { preset in
            PresetEditor(preset: preset) { saved in
                if store.presets.contains(where: { $0.id == saved.id }) {
                    store.updatePreset(saved)
                } else {
                    store.addPreset(saved)
                }
            }
        }
    }

    private var presetsTab: some View {
        VStack(alignment: .leading) {
            List {
                ForEach(store.presets) { preset in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.name)
                            Text(preset.streamURL)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Edit") { editingPreset = preset }
                        Button(role: .destructive) {
                            store.removePreset(preset)
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                }
            }
            HStack {
                Button {
                    editingPreset = CameraPreset(name: "New Camera", streamURL: "rtsp://")
                } label: {
                    Label("Add Camera", systemImage: "plus")
                }
                Spacer()
                Button("Reveal Config File") {
                    NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
                }
            }
            .padding(8)
        }
    }

    private var generalTab: some View {
        Form {
            TextField(
                "Output device name",
                text: Binding(
                    get: { store.settings.outputDeviceName },
                    set: { value in store.updateSettings { $0.outputDeviceName = value } }))
            TextField(
                "ffmpeg path (blank = auto-detect)",
                text: Binding(
                    get: { store.settings.ffmpegPath ?? "" },
                    set: { value in
                        store.updateSettings { $0.ffmpegPath = value.isEmpty ? nil : value }
                    }))
            Toggle(
                "Auto-recover when the stream drops or stalls",
                isOn: Binding(
                    get: { store.settings.autoRecover },
                    set: { value in store.updateSettings { $0.autoRecover = value } }))
            Toggle(
                "Show level meter",
                isOn: Binding(
                    get: { store.settings.levelMeterEnabled },
                    set: { value in store.updateSettings { $0.levelMeterEnabled = value } }))
            TextField(
                "Extra scan ranges (CIDR, comma-separated)",
                text: Binding(
                    get: { store.settings.additionalScanRanges.joined(separator: ", ") },
                    set: { value in
                        store.updateSettings {
                            $0.additionalScanRanges = Subnet.parseRangeList(value)
                        }
                    }))
            Text("Buildings often put cameras on a different subnet than Wi-Fi. Name those ranges here, e.g. 192.168.50.0/24, and the scan will look there too. Private ranges only.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Stepper(
                "Stall timeout: \(Int(store.settings.stallTimeoutSeconds))s",
                value: Binding(
                    get: { store.settings.stallTimeoutSeconds },
                    set: { value in store.updateSettings { $0.stallTimeoutSeconds = value } }),
                in: 5...60, step: 5)
        }
        .formStyle(.grouped)
    }

    private var diagnosticsTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Audio devices (index is what ffmpeg uses)")
                .font(.headline)
            ScrollView {
                Text(AudioDevices.diagnosticList())
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            HStack {
                Button("Copy Device List") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        AudioDevices.diagnosticList(), forType: .string)
                }
                Button("Open Log") {
                    NSWorkspace.shared.open(Log.shared.fileURL)
                }
            }
            Text("If the feed lands in the wrong device, pin the correct index in the config file as outputDeviceIndexOverride and file a bug with this list attached.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

struct PresetEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var preset: CameraPreset
    var onSave: (CameraPreset) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Camera Preset").font(.headline)
            Form {
                TextField("Name", text: $preset.name)
                TextField("RTSP stream URL", text: $preset.streamURL)
                Stepper(
                    "Gain: \(preset.gainDB, specifier: "%.0f") dB",
                    value: $preset.gainDB, in: -24...24, step: 1)
                TextField("Notes", text: $preset.notes)
            }
            if !preset.isValid {
                Text("URL should look like rtsp://192.168.1.50:554/1. Some cameras need no path at all; some reject URLs containing credentials.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    onSave(preset)
                    dismiss()
                }
                .disabled(!preset.isValid || preset.name.isEmpty)
                .keyboardShortcut(.return)
            }
        }
        .padding()
        .frame(width: 440)
    }
}

// MARK: - Scan window

struct ScanView: View {
    @Environment(ConfigStore.self) private var store
    @Environment(CameraScanner.self) private var scanner
    @Environment(FeedController.self) private var feed
    @State private var namingResult: ScanResult?
    @State private var newPresetName = ""
    @State private var addingPreset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scan for Cameras").font(.headline)
                    Text("Probes this Mac's local subnet plus any extra ranges named in Settings, only when you ask. No passwords are guessed; a camera that wants credentials is labelled, not attacked. Know the URL already? Add it manually.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add Manually") { addingPreset = true }
                if scanner.isScanning {
                    Button("Cancel") { scanner.cancel() }
                } else {
                    Button("Scan") {
                        scanner.scan(
                            existingPresets: store.presets,
                            additionalRanges: store.settings.additionalScanRanges)
                    }
                        .keyboardShortcut(.return)
                }
            }

            if scanner.isScanning {
                ProgressView(value: scanner.progress)
            }
            if !scanner.statusMessage.isEmpty {
                Text(scanner.statusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            List(scanner.results) { result in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: result.looksLikeCamera ? "video.fill" : "questionmark.circle")
                        .foregroundStyle(result.looksLikeCamera ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(result.host).font(.headline)
                            if isExistingPreset(result) {
                                Text("already a preset")
                                    .font(.caption)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.2))
                                    .clipShape(Capsule())
                            }
                            if !result.discoveredVia.isEmpty {
                                Text(result.discoveredVia.joined(separator: ", "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !result.summary.isEmpty {
                            Text(result.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let url = result.suggestedStreamURL {
                            Text(url)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    Spacer()
                    if let url = result.suggestedStreamURL {
                        VStack(spacing: 6) {
                            Button("Add as Preset") {
                                newPresetName = result.httpTitle ?? "Camera \(result.host)"
                                namingResult = result
                            }
                            Button("Test Feed") {
                                let preset = CameraPreset(
                                    name: "Test \(result.host)", streamURL: url)
                                feed.start(preset: preset, settings: store.settings)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding()
        .frame(width: 640, height: 480)
        .sheet(isPresented: $addingPreset) {
            PresetEditor(
                preset: CameraPreset(name: "New Camera", streamURL: "rtsp://")
            ) { saved in
                store.addPreset(saved)
            }
        }
        .alert("Name this camera", isPresented: Binding(
            get: { namingResult != nil },
            set: { if !$0 { namingResult = nil } }
        )) {
            TextField("Building or room name", text: $newPresetName)
            Button("Cancel", role: .cancel) { namingResult = nil }
            Button("Add") {
                if let result = namingResult, let url = result.suggestedStreamURL {
                    store.addPreset(CameraPreset(
                        name: newPresetName.isEmpty ? "Camera \(result.host)" : newPresetName,
                        streamURL: url,
                        notes: result.summary))
                }
                namingResult = nil
            }
        }
    }

    private func isExistingPreset(_ result: ScanResult) -> Bool {
        store.presets.contains { $0.host == result.host }
    }
}


/// Version from the app bundle, so the menu, About screen, and Info.plist
/// can never disagree. Falls back gracefully when running unbundled
/// (swift run), where there is no Info.plist to read.
enum AppVersion {
    static var display: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "v\(version) (build \(build))"
    }
}

// MARK: - About

struct AboutView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 44))
                .foregroundStyle(.green)
            Text("ChapelTap")
                .font(.title)
                .fontWeight(.semibold)
            Text(AppVersion.display)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("Tap a chapel camera's audio into BlackHole, from the menu bar.")
                .multilineTextAlignment(.center)
            Text("ChapelTap remembers each building's RTSP camera, feeds its audio into a virtual audio device with ffmpeg, and restarts the feed on its own when the stream drops or stalls.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Link("github.com/walkingriver/chapeltap",
                 destination: URL(string: "https://github.com/walkingriver/chapeltap")!)
            Text("MIT License · Copyright © 2026 Michael Callaghan")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 380)
    }
}
