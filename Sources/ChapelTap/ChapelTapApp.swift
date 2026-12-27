import ChapelTapCore
import SwiftUI
import UserNotifications

/// ChapelTap: tap a chapel camera's audio into BlackHole, from the menu bar.
///
/// The job is small and specific. A camera on the building LAN carries the
/// room audio over RTSP. A browser translation app (or Zoom, or OBS) needs
/// that audio as a microphone. BlackHole is the virtual device in the
/// middle, and ffmpeg is the pump. ChapelTap is the part that remembers
/// each building's camera, starts the pump with one click, notices when it
/// stalls, and restarts it without being asked.
@main
struct ChapelTapApp: App {
    @State private var store = ConfigStore()
    @State private var feed = FeedController()
    @State private var scanner = CameraScanner()

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environment(store)
                .environment(feed)
                .environment(scanner)
        } label: {
            Image(systemName: menuBarSymbol)
        }
        .menuBarExtraStyle(.window)

        Window("Scan for Cameras", id: "scan") {
            ScanView()
                .environment(store)
                .environment(feed)
                .environment(scanner)
        }
        .windowResizability(.contentSize)

        // A regular Window, not the Settings scene: in an LSUIElement
        // menu-bar app the Settings scene frequently refuses to come
        // forward (SettingsLink and openSettings both fail silently on
        // some macOS versions). A window we open ourselves always works,
        // the same way the Scan window does.
        Window("ChapelTap Settings", id: "settings") {
            SettingsView()
                .environment(store)
        }
        .windowResizability(.contentSize)

        Window("About ChapelTap", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
    }

    private var menuBarSymbol: String {
        switch feed.state {
        case .stopped: return "waveform.slash"
        case .starting, .reconnecting: return "waveform.badge.exclamationmark"
        case .live: return "waveform"
        case .failed: return "exclamationmark.triangle"
        }
    }

    init() {
        // Ask once, quietly. Notifications are only for a feed that has
        // been down for a while, never for routine reconnects.
        UNUserNotificationCenter.current().requestAuthorization(
            options: [.alert, .sound]) { _, _ in }
        Log.shared.info("ChapelTap launched.")
        scanner.primeLocalNetworkPermission()
    }
}
