import ChapelTapCore
import Darwin
import Foundation
import Network
import Observation

/// One device found by a LAN scan.
struct ScanResult: Identifiable, Equatable, Sendable {
    var host: String
    var openPorts: [Int] = []
    var rtspServer: String?
    var suggestedStreamURL: String?
    var hasAudioTrack: Bool?
    var audioCodec: String?
    var hasVideoTrack: Bool?
    var requiresAuth = false
    var httpTitle: String?
    var discoveredVia: [String] = []

    var id: String { host }

    var looksLikeCamera: Bool {
        suggestedStreamURL != nil
            || openPorts.contains(554)
            || openPorts.contains(8554)
            || discoveredVia.contains("ONVIF")
            || discoveredVia.contains("Bonjour")
    }

    var summary: String {
        var parts: [String] = []
        if let rtspServer { parts.append(rtspServer) }
        if requiresAuth {
            parts.append("needs credentials")
        } else if hasAudioTrack == true {
            parts.append("audio: \(audioCodec ?? "yes")")
        } else if hasAudioTrack == false {
            parts.append("no audio track")
        }
        if let httpTitle, !httpTitle.isEmpty { parts.append(httpTitle) }
        if !openPorts.isEmpty {
            parts.append("ports " + openPorts.map(String.init).joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}

/// On-demand discovery of IP cameras on the local network.
///
/// This runs only when the user asks. It is a guest on someone else's
/// network (often a church or venue LAN), so: local subnet plus any extra
/// private ranges the user explicitly names in Settings, bounded
/// concurrency, short timeouts, credential-free probes only, and it stops
/// probing a host the moment that host asks for authentication. It never
/// guesses passwords.
///
/// Order of operations, cheapest and quietest first:
/// 1. ONVIF WS-Discovery multicast probe.
/// 2. Bonjour browse for RTSP-ish services.
/// 3. TCP connect scan of the local subnet (and named extra ranges, for
///    buildings where cameras live on another subnet/VLAN) on
///    camera-ish ports. Multicast discovery cannot cross subnets, which
///    is exactly why the extra ranges exist.
/// 4. RTSP DESCRIBE fingerprinting of anything that answers, to confirm
///    whether the stream actually carries audio.
@MainActor
@Observable
final class CameraScanner {
    private(set) var results: [ScanResult] = []
    private(set) var isScanning = false
    private(set) var statusMessage = ""
    private(set) var progress: Double = 0

    private var scanTask: Task<Void, Never>?
    private var scanGeneration = 0

    func scan(existingPresets: [CameraPreset], additionalRanges: [String] = []) {
        guard !isScanning else { return }
        scanGeneration += 1
        let generation = scanGeneration
        isScanning = true
        results = []
        progress = 0
        statusMessage = "Looking for cameras…"

        scanTask = Task { [weak self] in
            let found = await Self.performScan(additionalRanges: additionalRanges) { message, fraction in
                Task { @MainActor [weak self] in
                    self?.statusMessage = message
                    self?.progress = fraction
                }
            }
            guard let self, generation == self.scanGeneration else { return }
            self.results = found
            self.isScanning = false
            self.progress = 1
            let cameras = found.filter(\.looksLikeCamera).count
            self.statusMessage = found.isEmpty
                ? "No cameras found. If the camera is on a different subnet or VLAN than this Mac, enter its URL manually."
                : "Found \(cameras) likely camera\(cameras == 1 ? "" : "s") (\(found.count) device\(found.count == 1 ? "" : "s") total)."
            _ = existingPresets // Matching against presets happens in the view.
        }
    }

    /// Trigger the macOS Local Network permission prompt early. Without
    /// this, the first LAN access is ffmpeg, a child process, and macOS
    /// may simply refuse it with "No route to host" and no prompt at
    /// all. A short Bonjour browse from the app itself makes the prompt
    /// appear, attributed to ChapelTap.
    func primeLocalNetworkPermission() {
        Task.detached {
            _ = await Self.bonjourBrowse()
        }
    }

    func cancel() {
        // Invalidate the running scan so its late completion cannot
        // overwrite this state or a newer scan's results. isScanning
        // stays true until the task actually winds down between batches.
        scanGeneration += 1
        scanTask?.cancel()
        isScanning = false
        statusMessage = "Scan cancelled."
    }

    // MARK: - Scan pipeline (off the main actor)

    private nonisolated static func performScan(
        additionalRanges: [String],
        report: @escaping @Sendable (String, Double) -> Void
    ) async -> [ScanResult] {
        var byHost: [String: ScanResult] = [:]

        report("Sending ONVIF discovery probe…", 0.05)
        for host in await Task.detached { onvifDiscovery() }.value
        where Subnet.parseIPv4(host).map(Subnet.isPrivate) == true {
            var result = byHost[host] ?? ScanResult(host: host)
            result.discoveredVia.append("ONVIF")
            byHost[host] = result
        }

        report("Browsing Bonjour services…", 0.1)
        let bonjourNames = await bonjourBrowse()
        if !bonjourNames.isEmpty {
            report("Bonjour saw: \(bonjourNames.joined(separator: ", "))", 0.12)
        }

        let interfaces = localInterfaces()

        var hostsToProbe: [String] = []
        for range in additionalRanges {
            if let hosts = Subnet.hosts(cidr: range) {
                hostsToProbe.append(contentsOf: hosts)
            } else {
                report(
                    "Skipping scan range \(range): not a private CIDR range within the host cap.",
                    0.15)
            }
        }
        var notes: [String] = []
        for interface in interfaces {
            if let hosts = Subnet.hostsForInterface(
                address: interface.address, netmask: interface.netmask) {
                hostsToProbe.append(contentsOf: hosts)
                notes.append("\(interface.name) \(interface.address)/\(Subnet.prefixLength(netmask: interface.netmask) ?? 0)")
            } else {
                notes.append("skipped \(interface.name) \(interface.address) (not private)")
            }
        }
        if !additionalRanges.isEmpty {
            notes.append("extra ranges: \(additionalRanges.joined(separator: ", "))")
        }
        hostsToProbe = Array(Set(hostsToProbe)).sorted()
        Log.shared.info("Scan probing \(hostsToProbe.count) addresses; \(notes.joined(separator: "; "))")
        if hostsToProbe.isEmpty && byHost.isEmpty {
            report("Nothing to probe. Interfaces: \(notes.joined(separator: "; ")). Check Local Network permission for ChapelTap in System Settings → Privacy & Security.", 1)
            return []
        }
        // Always fingerprint ONVIF responders, even off-subnet.
        for host in byHost.keys where !hostsToProbe.contains(host) {
            hostsToProbe.append(host)
        }

        let total = max(hostsToProbe.count, 1)
        var completed = 0
        let batchSize = 64
        var index = 0
        while index < hostsToProbe.count {
            if Task.isCancelled { break }
            let batch = Array(hostsToProbe[index..<min(index + batchSize, hostsToProbe.count)])
            index += batch.count

            let batchResults = await withTaskGroup(of: ScanResult?.self) { group in
                for host in batch {
                    group.addTask {
                        await Task.detached { probeHost(host) }.value
                    }
                }
                var collected: [ScanResult] = []
                for await result in group {
                    if let result { collected.append(result) }
                }
                return collected
            }

            for var result in batchResults {
                if let existing = byHost[result.host] {
                    result.discoveredVia = Array(Set(result.discoveredVia + existing.discoveredVia))
                }
                byHost[result.host] = result
            }
            completed += batch.count
            report(
                "Probing \(completed) of \(total) addresses…",
                0.15 + 0.85 * Double(completed) / Double(total))
        }

        return byHost.values.sorted {
            if $0.looksLikeCamera != $1.looksLikeCamera { return $0.looksLikeCamera }
            return $0.host < $1.host
        }
    }

    // MARK: - Interfaces

    struct LocalInterface: Sendable {
        var name: String
        var address: String
        var netmask: String
    }

    nonisolated static func localInterfaces() -> [LocalInterface] {
        var interfaces: [LocalInterface] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0,
                  flags & IFF_LOOPBACK == 0,
                  let address = current.pointee.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET),
                  let netmask = current.pointee.ifa_netmask
            else { continue }

            let name = String(cString: current.pointee.ifa_name)
            let ip = ipv4String(address)
            let mask = ipv4String(netmask)
            if let ip, let mask, Subnet.parseIPv4(ip).map(Subnet.isPrivate) == true {
                interfaces.append(LocalInterface(name: name, address: ip, netmask: mask))
            }
        }
        return interfaces
    }

    private nonisolated static func ipv4String(
        _ address: UnsafeMutablePointer<sockaddr>
    ) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = getnameinfo(
            address, socklen_t(address.pointee.sa_len),
            &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        guard result == 0 else { return nil }
        return String(cString: host)
    }

    // MARK: - Host probing

    private nonisolated static let probePorts = [554, 8554, 80, 443, 8000, 8080, 8081]

    private nonisolated static func probeHost(_ host: String) -> ScanResult? {
        var result = ScanResult(host: host)
        for port in probePorts {
            if tcpConnect(host: host, port: port, timeout: 0.35) {
                result.openPorts.append(port)
            }
        }
        guard !result.openPorts.isEmpty else { return nil }

        // RTSP fingerprint: find a path that describes a stream, preferring
        // one with audio. Stop immediately on an auth challenge.
        for port in [554, 8554] where result.openPorts.contains(port) {
            for path in Parsing.commonStreamPaths {
                let url = Parsing.streamURL(host: host, port: port, path: path)
                guard let response = rtspDescribe(host: host, port: port, url: url)
                else { continue }
                result.rtspServer = response.server ?? result.rtspServer
                if response.requiresAuth {
                    result.requiresAuth = true
                    result.suggestedStreamURL = url
                    return result
                }
                if response.statusCode == 200 {
                    if response.hasAudioTrack {
                        result.hasAudioTrack = true
                        result.audioCodec = response.audioCodec
                        result.hasVideoTrack = response.hasVideoTrack
                        result.suggestedStreamURL = url
                        if result.openPorts.contains(80) {
                            result.httpTitle = httpTitle(host: host, port: 80)
                        }
                        return result
                    }
                    // Video-only on this path; a sibling path may carry
                    // audio, so keep looking. Remember only the first
                    // video-only suggestion, not the last.
                    if result.suggestedStreamURL == nil {
                        result.hasAudioTrack = false
                        result.hasVideoTrack = response.hasVideoTrack
                        result.suggestedStreamURL = url
                    }
                }
            }
            if result.suggestedStreamURL != nil { break }
        }

        if result.openPorts.contains(80) {
            result.httpTitle = httpTitle(host: host, port: 80)
        }
        return result
    }

    // MARK: - Sockets

    private nonisolated static func tcpConnect(
        host: String, port: Int, timeout: TimeInterval
    ) -> Bool {
        guard let fd = connectSocket(host: host, port: port, timeout: timeout)
        else { return false }
        close(fd)
        return true
    }

    private nonisolated static func connectSocket(
        host: String, port: Int, timeout: TimeInterval
    ) -> Int32? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &info) == 0, let first = info
        else { return nil }
        defer { freeaddrinfo(info) }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let connectResult = connect(fd, first.pointee.ai_addr, first.pointee.ai_addrlen)
        if connectResult != 0 {
            guard errno == EINPROGRESS else {
                close(fd)
                return nil
            }
            var pollFD = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&pollFD, 1, Int32(timeout * 1000))
            guard ready > 0 else {
                close(fd)
                return nil
            }
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0,
                  error == 0
            else {
                close(fd)
                return nil
            }
        }
        _ = fcntl(fd, F_SETFL, flags)
        var timeval = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeval, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeval, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    private nonisolated static func exchange(
        host: String, port: Int, request: String, maxBytes: Int = 32_768
    ) -> String? {
        guard let fd = connectSocket(host: host, port: port, timeout: 1.0)
        else { return nil }
        defer { close(fd) }

        let bytes = Array(request.utf8)
        var sent = 0
        while sent < bytes.count {
            let written = bytes.withUnsafeBufferPointer { buffer in
                send(fd, buffer.baseAddress!.advanced(by: sent), bytes.count - sent, 0)
            }
            guard written > 0 else { return nil }
            sent += written
        }

        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while received.count < maxBytes {
            let read = recv(fd, &chunk, chunk.count, 0)
            if read <= 0 { break }
            received.append(contentsOf: chunk[..<read])
            // Stop as soon as headers plus the declared body have arrived.
            // RTSP servers keep the connection open, so waiting for EOF
            // would burn the full receive timeout on every probe.
            if let text = String(data: received, encoding: .utf8),
               let headerEnd = text.range(of: "\r\n\r\n") {
                let headers = text[..<headerEnd.lowerBound]
                var contentLength = 0
                for line in headers.components(separatedBy: "\r\n")
                where line.lowercased().hasPrefix("content-length:") {
                    contentLength = Int(
                        line.dropFirst("content-length:".count)
                            .trimmingCharacters(in: .whitespaces)) ?? 0
                }
                let bodyBytes = received.count
                    - text[..<headerEnd.upperBound].utf8.count
                if bodyBytes >= contentLength { break }
            }
        }
        return String(data: received, encoding: .utf8)
    }

    private nonisolated static func rtspDescribe(
        host: String, port: Int, url: String
    ) -> Parsing.RTSPResponse? {
        let request = [
            "DESCRIBE \(url) RTSP/1.0",
            "CSeq: 1",
            "Accept: application/sdp",
            "User-Agent: ChapelTap/0.1",
            "", ""
        ].joined(separator: "\r\n")
        guard let text = exchange(host: host, port: port, request: request)
        else { return nil }
        return Parsing.parseRTSPResponse(text)
    }

    private nonisolated static func httpTitle(host: String, port: Int) -> String? {
        let request = [
            "GET / HTTP/1.0",
            "Host: \(host)",
            "User-Agent: ChapelTap/0.1",
            "", ""
        ].joined(separator: "\r\n")
        guard let text = exchange(host: host, port: port, request: request, maxBytes: 16_384)
        else { return nil }
        if let range = text.range(
            of: #"(?is)<title>(.*?)</title>"#, options: .regularExpression) {
            let title = text[range]
                .replacingOccurrences(of: #"(?is)</?title>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return title }
        }
        for line in text.components(separatedBy: .newlines)
        where line.lowercased().hasPrefix("server:") {
            return String(line.dropFirst("server:".count))
                .trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    // MARK: - ONVIF WS-Discovery

    /// Sends one WS-Discovery Probe to the multicast group and collects
    /// responders for two seconds. Returns responder IP addresses parsed
    /// from their XAddrs.
    private nonisolated static func onvifDiscovery() -> [String] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var ttl: UInt8 = 1
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
        var timeval = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeval, socklen_t(MemoryLayout<timeval>.size))

        let messageID = UUID().uuidString
        let probe = """
        <?xml version="1.0" encoding="UTF-8"?>
        <e:Envelope xmlns:e="http://www.w3.org/2003/05/soap-envelope" \
        xmlns:w="http://schemas.xmlsoap.org/ws/2004/08/addressing" \
        xmlns:d="http://schemas.xmlsoap.org/ws/2005/04/discovery" \
        xmlns:dn="http://www.onvif.org/ver10/network/wsdl">
        <e:Header>
        <w:MessageID>uuid:\(messageID)</w:MessageID>
        <w:To>urn:schemas-xmlsoap-org:ws:2005:04:discovery</w:To>
        <w:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</w:Action>
        </e:Header>
        <e:Body><d:Probe><d:Types>dn:NetworkVideoTransmitter</d:Types></d:Probe></e:Body>
        </e:Envelope>
        """

        var destination = sockaddr_in()
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = UInt16(3702).bigEndian
        destination.sin_addr.s_addr = inet_addr("239.255.255.250")

        let bytes = Array(probe.utf8)
        let sent = bytes.withUnsafeBufferPointer { buffer in
            withUnsafePointer(to: &destination) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddress in
                    sendto(fd, buffer.baseAddress, bytes.count, 0,
                           sockAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent > 0 else { return [] }

        var hosts: Set<String> = []
        let deadline = Date().addingTimeInterval(2)
        var chunk = [UInt8](repeating: 0, count: 8192)
        while Date() < deadline {
            let read = recv(fd, &chunk, chunk.count, 0)
            guard read > 0,
                  let text = String(bytes: chunk[..<read], encoding: .utf8)
            else { continue }
            // XAddrs looks like http://192.168.1.50/onvif/device_service
            if let regex = try? NSRegularExpression(
                pattern: #"https?://(\d+\.\d+\.\d+\.\d+)"#) {
                let range = NSRange(text.startIndex..., in: text)
                for match in regex.matches(in: text, range: range) {
                    if let hostRange = Range(match.range(at: 1), in: text) {
                        hosts.insert(String(text[hostRange]))
                    }
                }
            }
        }
        return Array(hosts)
    }

    // MARK: - Bonjour

    /// Browses briefly for RTSP-ish Bonjour services. Names only: resolving
    /// a service to an address takes a second step, and the port scan that
    /// follows finds the address anyway. The names are a useful hint that
    /// a camera is present even before the scan reaches it.
    private nonisolated static func bonjourBrowse() async -> [String] {
        let types = ["_rtsp._tcp", "_axis-video._tcp", "_onvif._tcp"]
        var names: Set<String> = []
        for type in types {
            let found = await browse(type: type, seconds: 1.5)
            names.formUnion(found)
        }
        return Array(names).sorted()
    }

    private nonisolated static func browse(type: String, seconds: Double) async -> [String] {
        await withCheckedContinuation { continuation in
            let browser = NWBrowser(
                for: .bonjour(type: type, domain: nil),
                using: NWParameters())
            let box = ResumeOnce(continuation)
            browser.browseResultsChangedHandler = { [weak browser] results, _ in
                var names: [String] = []
                for result in results {
                    if case .service(let name, _, _, _) = result.endpoint {
                        names.append(name)
                    }
                }
                if !names.isEmpty {
                    box.resume(names)
                    browser?.cancel()
                }
            }
            browser.stateUpdateHandler = { [weak browser] state in
                if case .failed = state {
                    box.resume([])
                    browser?.cancel()
                }
            }
            browser.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                box.resume([])
                browser.cancel()
            }
        }
    }
}

/// Guards a checked continuation against double-resume from racing callbacks.
private final class ResumeOnce: @unchecked Sendable {
    private var continuation: CheckedContinuation<[String], Never>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<[String], Never>) {
        self.continuation = continuation
    }

    func resume(_ value: [String]) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
