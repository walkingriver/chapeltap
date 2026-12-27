import XCTest
@testable import ChapelTapCore

final class ParsingTests: XCTestCase {

    func testFFmpegProgress() {
        let line = "size=    1024kB time=01:02:03.50 bitrate= 128.0kbits/s speed=1x"
        XCTAssertEqual(Parsing.ffmpegProgressSeconds(from: line) ?? -1, 3723.5, accuracy: 0.01)
        XCTAssertNil(Parsing.ffmpegProgressSeconds(from: "no progress here"))
    }

    func testEbur128Level() {
        let line = "[Parsed_ebur128_0 @ 0x600] t: 12.3  TARGET:-23 LUFS    M: -31.2 S: -28.0"
        XCTAssertEqual(Parsing.ebur128MomentaryLUFS(from: line) ?? 0, -31.2, accuracy: 0.01)
        XCTAssertEqual(Parsing.ebur128MomentaryLUFS(from: "M: -inf"), -Double.infinity)
        XCTAssertNil(Parsing.ebur128MomentaryLUFS(from: "unrelated line"))
    }

    func testAudioDeviceListing() {
        let parsed = Parsing.audioDeviceListingLine(
            "[audiotoolbox @ 0x7f9] [0] BlackHole 2ch (BlackHole2ch_UID)")
        XCTAssertEqual(parsed?.index, 0)
        XCTAssertEqual(parsed?.name, "BlackHole 2ch")

        let colon = Parsing.audioDeviceListingLine("2: MacBook Pro Speakers")
        XCTAssertEqual(colon?.index, 2)
        XCTAssertEqual(colon?.name, "MacBook Pro Speakers")
    }

    func testRTSPDescribeWithAudio() {
        let response = """
        RTSP/1.0 200 OK\r
        CSeq: 1\r
        Server: ExampleCam/1.0\r
        Content-Type: application/sdp\r
        \r
        v=0\r
        m=video 0 RTP/AVP 96\r
        a=rtpmap:96 H264/90000\r
        m=audio 0 RTP/AVP 97\r
        a=rtpmap:97 MPEG4-GENERIC/48000/2\r
        """
        let parsed = Parsing.parseRTSPResponse(response)
        XCTAssertEqual(parsed?.statusCode, 200)
        XCTAssertEqual(parsed?.server, "ExampleCam/1.0")
        XCTAssertEqual(parsed?.hasAudioTrack, true)
        XCTAssertEqual(parsed?.audioCodec, "MPEG4-GENERIC")
        XCTAssertEqual(parsed?.hasVideoTrack, true)
        XCTAssertEqual(parsed?.videoCodec, "H264")
        XCTAssertEqual(parsed?.requiresAuth, false)
    }

    func testRTSPAuthChallenge() {
        let response = "RTSP/1.0 401 Unauthorized\r\nCSeq: 1\r\nWWW-Authenticate: Digest realm=\"camera\"\r\n\r\n"
        let parsed = Parsing.parseRTSPResponse(response)
        XCTAssertEqual(parsed?.statusCode, 401)
        XCTAssertEqual(parsed?.requiresAuth, true)
    }

    func testStreamURLShapes() {
        XCTAssertEqual(Parsing.streamURL(host: "192.168.1.50", port: 554, path: ""),
                       "rtsp://192.168.1.50")
        XCTAssertEqual(Parsing.streamURL(host: "192.168.1.50", port: 554, path: "1"),
                       "rtsp://192.168.1.50:554/1")
        XCTAssertEqual(Parsing.streamURL(host: "192.168.1.50", port: 8554, path: ""),
                       "rtsp://192.168.1.50:8554")
    }
}

final class SubnetTests: XCTestCase {

    func testHostsInSlash24() {
        let hosts = Subnet.hosts(address: "192.168.1.10", netmask: "255.255.255.0")
        XCTAssertEqual(hosts?.count, 253) // 254 usable, minus this Mac
        XCTAssertEqual(hosts?.first, "192.168.1.1")
        XCTAssertFalse(hosts?.contains("192.168.1.10") ?? true)
        XCTAssertFalse(hosts?.contains("192.168.1.0") ?? true)
        XCTAssertFalse(hosts?.contains("192.168.1.255") ?? true)
    }

    func testRejectsPublicAndHugeSubnets() {
        XCTAssertNil(Subnet.hosts(address: "8.8.8.8", netmask: "255.255.255.0"))
        XCTAssertNil(Subnet.hosts(address: "10.0.0.5", netmask: "255.0.0.0"))
    }

    func testPrivateRanges() {
        XCTAssertTrue(Subnet.isPrivate(Subnet.parseIPv4("172.16.0.1")!))
        XCTAssertFalse(Subnet.isPrivate(Subnet.parseIPv4("172.32.0.1")!))
        XCTAssertTrue(Subnet.isPrivate(Subnet.parseIPv4("192.168.0.1")!))
        XCTAssertFalse(Subnet.isPrivate(Subnet.parseIPv4("192.169.0.1")!))
    }
}

final class ModelTests: XCTestCase {

    func testPresetValidation() {
        XCTAssertTrue(CameraPreset(name: "A", streamURL: "rtsp://192.168.1.50").isValid)
        XCTAssertTrue(CameraPreset(name: "A", streamURL: "rtsp://192.168.1.50:554/1").isValid)
        XCTAssertFalse(CameraPreset(name: "A", streamURL: "http://192.168.1.50").isValid)
        XCTAssertFalse(CameraPreset(name: "A", streamURL: "rtsp://").isValid)
    }

    func testBackoffSchedule() {
        XCTAssertEqual(Backoff.delay(forAttempt: 1), 2)
        XCTAssertEqual(Backoff.delay(forAttempt: 2), 5)
        XCTAssertEqual(Backoff.delay(forAttempt: 99), 30)
    }

    func testConfigToleratesMissingFields() throws {
        // Hand-edited or older config: missing notes, gain, most settings.
        let json = #"{"presets":[{"name":"Chapel","streamURL":"rtsp://192.168.1.50"}]}"#
        let decoded = try JSONDecoder().decode(
            ChapelTapConfig.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.presets.count, 1)
        XCTAssertEqual(decoded.presets.first?.gainDB, 0)
        XCTAssertEqual(decoded.settings.outputDeviceName, "BlackHole 2ch")
    }

    func testConfigRoundTrip() throws {
        let config = ChapelTapConfig(presets: [CameraPreset.example])
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ChapelTapConfig.self, from: data)
        XCTAssertEqual(decoded, config)
    }
}
