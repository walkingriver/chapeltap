import ChapelTapCore
import Foundation
import IOKit.pwr_mgt
import Observation
import UserNotifications

/// Supervises one ffmpeg process that pulls a camera's RTSP audio and plays
/// it into a virtual audio device (BlackHole by default), where a browser
/// translation app or a meeting app picks it up as a microphone.
///
/// Recovery is the whole point, and it has two layers:
///
/// 1. If ffmpeg exits (network drop, camera reboot), restart it with
///    backoff.
/// 2. If ffmpeg stays alive but its progress clock stops advancing, the
///    stream has stalled in a way a shell `while true` loop cannot see.
///    Kill it and restart.
///
/// A socket timeout passed to ffmpeg is a third, cheaper layer underneath
/// both.
@MainActor
@Observable
final class FeedController {
    private(set) var state: FeedState = .stopped
    private(set) var currentPreset: CameraPreset?
    private(set) var restartCount = 0
    private(set) var lastError: String?
    /// Momentary loudness in LUFS, nil when silent or unknown.
    private(set) var levelLUFS: Double?
    private(set) var lastAudioAt: Date?

    private var process: Process?
    private var stderrPipe: Pipe?
    private var generation = 0
    private var intentionalStop = false
    private var attempt = 0
    private var startedAt: Date?
    private var stableSince: Date?
    private var lastProgressSeconds: Double = -1
    private var lastProgressAt = Date()
    private var watchdog: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var sleepAssertion: IOPMAssertionID = 0
    private var failureNotified = false
    private var downSince: Date?
    private var partialLine = ""
    private var settings = AppSettings()

    var isRunning: Bool { state.isRunning }

    var uptime: TimeInterval? {
        guard case .live(_, let since) = state else { return nil }
        return Date().timeIntervalSince(since)
    }

    // MARK: - Public control

    func start(preset: CameraPreset, settings: AppSettings) {
        stopInternal(reason: "switching preset")
        self.settings = settings
        currentPreset = preset
        intentionalStop = false
        attempt = 0
        restartCount = 0
        failureNotified = false
        downSince = nil
        lastError = nil
        launch()
        startWatchdog()
    }

    func stop() {
        intentionalStop = true
        stopInternal(reason: "stopped by user")
        state = .stopped
        currentPreset = nil
        levelLUFS = nil
    }

    // MARK: - Launching ffmpeg

    private func launch() {
        guard let preset = currentPreset else { return }
        generation += 1
        let thisGeneration = generation

        guard let ffmpeg = FFmpegLocator.locate(override: settings.ffmpegPath) else {
            fail("ffmpeg not found. Install it (brew install ffmpeg) or set its path in Settings.")
            return
        }

        let deviceIndex: Int
        if let override = settings.outputDeviceIndexOverride {
            deviceIndex = override
        } else if let resolved = AudioDevices.index(ofDeviceNamed: settings.outputDeviceName) {
            deviceIndex = resolved
        } else {
            fail("\(settings.outputDeviceName) not found. Is BlackHole installed? Devices seen:\n\(AudioDevices.diagnosticList())")
            return
        }

        state = attempt == 0
            ? .starting(presetName: preset.name)
            : .reconnecting(
                presetName: preset.name,
                attempt: attempt,
                nextRetryInSeconds: 0)

        let arguments = Self.ffmpegArguments(
            preset: preset, settings: settings, deviceIndex: deviceIndex)
        Log.shared.info("Starting feed for \(preset.name): \(ffmpeg) \(Self.redacted(arguments).joined(separator: " "))")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                // EOF. Nil the handler or it spins on empty reads.
                handle.readabilityHandler = nil
                return
            }
            guard let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                self?.consumeFFmpegOutput(text, generation: thisGeneration)
            }
        }

        process.terminationHandler = { [weak self] finished in
            Task { @MainActor [weak self] in
                self?.processExited(
                    status: finished.terminationStatus,
                    generation: thisGeneration)
            }
        }

        do {
            try process.run()
        } catch {
            fail("Could not launch ffmpeg: \(error.localizedDescription)")
            return
        }

        self.process = process
        self.stderrPipe = pipe
        startedAt = Date()
        stableSince = nil
        lastProgressSeconds = -1
        lastProgressAt = Date()
        acquireSleepAssertion()
    }

    /// The exact command, factored out so it can be shown in the UI and
    /// pasted into a terminal when debugging. It is the same recipe that
    /// works by hand:
    ///
    ///     ffmpeg -rtsp_transport tcp -i 'rtsp://camera' \
    ///       -vn -ac 2 -ar 48000 \
    ///       -f audiotoolbox -audio_device_index 0 -
    ///
    /// plus timeouts, optional gain, and an optional level meter.
    static func ffmpegArguments(
        preset: CameraPreset, settings: AppSettings, deviceIndex: Int
    ) -> [String] {
        var filters: [String] = []
        if preset.gainDB != 0 {
            filters.append(String(
                format: "volume=%.1fdB",
                locale: Locale(identifier: "en_US_POSIX"),
                preset.gainDB))
        }
        if settings.levelMeterEnabled {
            filters.append("ebur128=peak=true")
        }

        var arguments = [
            "-nostdin",
            "-hide_banner",
            "-loglevel", "info",
            "-rtsp_transport", "tcp",
            // RTSP socket I/O timeout, in microseconds. (-rw_timeout
            // was removed for RTSP in ffmpeg 9 and now aborts startup
            // with "Option rw_timeout not found".)
            "-timeout", String(Int(settings.socketTimeoutSeconds * 1_000_000)),
            "-i", preset.streamURL,
            "-vn",
            "-ac", "2",
            "-ar", "48000"
        ]
        if !filters.isEmpty {
            arguments += ["-af", filters.joined(separator: ",")]
        }
        arguments += [
            "-f", "audiotoolbox",
            "-audio_device_index", String(deviceIndex),
            "-"
        ]
        return arguments
    }

    // MARK: - ffmpeg output

    private func consumeFFmpegOutput(_ text: String, generation: Int) {
        guard generation == self.generation else { return }
        // Pipe chunks split lines arbitrarily; hold the partial tail.
        let combined = partialLine + text
        var lines = combined.components(separatedBy: "\n")
        partialLine = lines.removeLast()
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if let progress = Parsing.ffmpegProgressSeconds(from: line) {
                if progress > lastProgressSeconds {
                    lastProgressSeconds = progress
                    lastProgressAt = Date()
                    markLiveIfNeeded()
                }
                continue
            }
            if let level = Parsing.ebur128MomentaryLUFS(from: line) {
                levelLUFS = level.isFinite ? level : nil
                if level > -60 {
                    lastAudioAt = Date()
                }
                continue
            }
            // Everything else is diagnostics worth keeping.
            Log.shared.ffmpeg(Self.redacted([line]).first ?? line)
            if line.localizedCaseInsensitiveContains("error")
                || line.localizedCaseInsensitiveContains("failed")
                || line.localizedCaseInsensitiveContains("401")
                || line.localizedCaseInsensitiveContains("405") {
                lastError = Self.redacted([line]).first ?? line
            }
        }
    }

    private func markLiveIfNeeded() {
        guard let preset = currentPreset else { return }
        if case .live = state { return }
        state = .live(presetName: preset.name, since: Date())
        stableSince = Date()
        failureNotified = false
        downSince = nil
        Log.shared.info("Feed live: \(preset.name)")
    }

    // MARK: - Recovery

    private func processExited(status: Int32, generation: Int) {
        guard generation == self.generation else { return }
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        process = nil
        levelLUFS = nil
        if intentionalStop { return }

        Log.shared.error("ffmpeg exited with status \(status). Last error: \(lastError ?? "none recorded")")
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard settings.autoRecover, let preset = currentPreset else {
            fail(lastError ?? "ffmpeg exited and auto-recovery is off.")
            return
        }
        if downSince == nil { downSince = Date() }
        attempt += 1
        restartCount += 1
        let delay = Backoff.delay(forAttempt: attempt)
        state = .reconnecting(
            presetName: preset.name, attempt: attempt, nextRetryInSeconds: delay)
        maybeNotifyFailure(presetName: preset.name)

        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, !self.intentionalStop else { return }
            self.launch()
        }
    }

    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !self.intentionalStop else { return }
                self.watchdogTick()
            }
        }
    }

    private func watchdogTick() {
        // A minute of stable audio earns a clean slate on backoff.
        if let stableSince, Date().timeIntervalSince(stableSince) > 60, attempt > 0 {
            attempt = 0
            self.stableSince = nil
        }

        guard process != nil else { return }
        let stalledFor = Date().timeIntervalSince(lastProgressAt)
        // Give a fresh process time to connect before judging it.
        let grace = max(settings.stallTimeoutSeconds, 20)
        let processAge = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        if processAge > grace, stalledFor > settings.stallTimeoutSeconds {
            Log.shared.error("Stream stalled: no progress for \(Int(stalledFor))s. Restarting ffmpeg.")
            lastError = "Stream stalled (no audio progress for \(Int(stalledFor))s)"
            killProcess()
            // terminationHandler drives the retry.
        }
    }

    private func maybeNotifyFailure(presetName: String) {
        guard !failureNotified,
              let downSince,
              Date().timeIntervalSince(downSince) > settings.failureNotificationAfterSeconds
        else { return }
        failureNotified = true
        let content = UNMutableNotificationContent()
        content.title = "ChapelTap feed is down"
        content.body = "Still reconnecting to \(presetName). Last error: \(lastError ?? "unknown")"
        let request = UNNotificationRequest(
            identifier: "chapeltap-feed-down", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Stopping

    private func stopInternal(reason: String) {
        generation += 1
        retryTask?.cancel()
        watchdog?.cancel()
        killProcess()
        releaseSleepAssertion()
        Log.shared.info("Feed stopped (\(reason)).")
    }

    private func killProcess() {
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        if let process, process.isRunning {
            process.terminate()
            // ffmpeg normally exits promptly on SIGTERM. If it is wedged in
            // a socket read it may not, so escalate shortly after.
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                if kill(pid, 0) == 0 {
                    kill(pid, SIGKILL)
                }
            }
        }
        process = nil
        stderrPipe = nil
    }

    private func fail(_ message: String) {
        watchdog?.cancel()
        retryTask?.cancel()
        lastError = message
        state = .failed(message: message)
        releaseSleepAssertion()
        Log.shared.error(message)
    }

    /// Strips userinfo (`user:pass@`) from any argument before it reaches
    /// a log file. Camera credentials belong in the config, not the log.
    static func redacted(_ arguments: [String]) -> [String] {
        arguments.map { argument in
            guard var components = URLComponents(string: argument),
                  components.scheme != nil,
                  components.user != nil || components.password != nil
            else {
                // Also catch URLs embedded in a longer line.
                return argument.replacingOccurrences(
                    of: #"(rtsp://)[^/@\s]+@"#,
                    with: "$1•••@",
                    options: .regularExpression)
            }
            components.user = nil
            components.password = nil
            return components.string ?? argument
        }
    }

    /// Synchronous stop for app quit: SIGTERM, brief wait, SIGKILL. The
    /// async escalation in killProcess dies with the app, which would
    /// orphan a wedged ffmpeg still feeding BlackHole.
    func stopForQuit() {
        intentionalStop = true
        generation += 1
        retryTask?.cancel()
        watchdog?.cancel()
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        if let process, process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        process = nil
        stderrPipe = nil
        releaseSleepAssertion()
    }

    // MARK: - Sleep prevention

    /// The built-in equivalent of running under `caffeinate -dims`: a
    /// meeting-length feed should not die because the Mac went to sleep.
    private func acquireSleepAssertion() {
        guard sleepAssertion == 0 else { return }
        var assertionID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "ChapelTap is feeding camera audio" as CFString,
            &assertionID)
        if result == kIOReturnSuccess {
            sleepAssertion = assertionID
        }
    }

    private func releaseSleepAssertion() {
        guard sleepAssertion != 0 else { return }
        IOPMAssertionRelease(sleepAssertion)
        sleepAssertion = 0
    }
}
