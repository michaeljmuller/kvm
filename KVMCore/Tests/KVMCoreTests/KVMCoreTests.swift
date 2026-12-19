@testable import KVMCore
import XCTest

final class HIDMessageTests: XCTestCase {
    // Expected bytes follow the device web UI's encoder (see README, "Protocol").
    func testKey() {
        XCTAssertEqual([UInt8](HIDMessage.key("KeyA", down: true)), [1, 1] + Array("KeyA".utf8))
        XCTAssertEqual([UInt8](HIDMessage.key("KeyA", down: false)), [1, 0] + Array("KeyA".utf8))
    }

    func testMouseButton() {
        XCTAssertEqual([UInt8](HIDMessage.mouseButton("left", down: true)), [2, 1] + Array("left".utf8))
    }

    func testMouseMove() {
        XCTAssertEqual([UInt8](HIDMessage.mouseMove(x: -32768, y: 32767)), [3, 0x80, 0x00, 0x7F, 0xFF])
        XCTAssertEqual([UInt8](HIDMessage.mouseMove(x: 258, y: -1)), [3, 0x01, 0x02, 0xFF, 0xFF])
    }

    func testWheelAndRelative() {
        XCTAssertEqual([UInt8](HIDMessage.mouseWheel(x: 0, y: -5)), [5, 0, 0, 0xFB])
        XCTAssertEqual([UInt8](HIDMessage.mouseRelative([(1, -1), (2, 3)])), [4, 1, 1, 0xFF, 2, 3])
    }

    func testScale() {
        XCTAssertEqual(HIDMessage.scale(0, size: 100), -32768)
        XCTAssertEqual(HIDMessage.scale(100, size: 100), 32767)
        XCTAssertEqual(HIDMessage.scale(-5, size: 100), -32768)
    }
}

final class H264Tests: XCTestCase {
    func testNalSplit() {
        let stream = Data([0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 4, 5])
        let units = H264Depacketizer.nalUnits(stream)
        XCTAssertEqual(units, [Data([0x67, 1, 2]), Data([0x68, 3]), Data([0x65, 4, 5])])
    }

    func testNoPictureWithoutParameterSets() throws {
        let d = H264Depacketizer()
        XCTAssertNil(try d.sampleBuffer(annexB: Data([0, 0, 0, 1, 0x41, 1, 2, 3])))
    }
}


final class KeyboardStateTests: XCTestCase {
    var sent: [String] = []
    lazy var kb = KeyboardState { [unowned self] data in
        let bytes = [UInt8](data)
        self.sent.append((bytes[1] == 1 ? "+" : "-") + String(decoding: bytes[2...], as: UTF8.self))
    }

    func testCommandAloneSendsNothingUntilAnotherKey() {
        kb.metaDown("MetaLeft", at: 0)
        XCTAssertEqual(sent, [])
        kb.keyDown("KeyE")
        kb.keyUp("KeyE")
        XCTAssertFalse(kb.metaUp("MetaLeft"))
        XCTAssertEqual(sent, ["+MetaLeft", "+KeyE", "-KeyE", "-MetaLeft"])
    }

    func testCommandTabAwaySendsNothing() {
        // macOS takes the Tab, then the window loses focus.
        kb.metaDown("MetaLeft", at: 0)
        kb.releaseAll()
        XCTAssertEqual(sent, [])
    }

    func testLoneCommandIsTapRequest() {
        kb.metaDown("MetaLeft", at: 0)
        XCTAssertTrue(kb.metaUp("MetaLeft"))
        XCTAssertEqual(sent, [])
        kb.tap("MetaLeft")
        XCTAssertEqual(sent, ["+MetaLeft", "-MetaLeft"])
    }

    func testReleaseAllReleasesHeldKeys() {
        kb.keyDown("ControlLeft")
        kb.keyDown("KeyR")
        kb.releaseAll()
        XCTAssertEqual(sent, ["+ControlLeft", "+KeyR", "-KeyR", "-ControlLeft"])
        XCTAssertEqual(kb.pressed, [])
    }

    func testChordReleasesHeldKeysFirst() {
        kb.keyDown("ShiftLeft")
        kb.metaDown("MetaLeft", at: 0)
        kb.chord(["ControlLeft", "AltLeft", "Delete"])
        XCTAssertEqual(sent, ["+ShiftLeft", "-ShiftLeft", "+ControlLeft", "+AltLeft", "+Delete",
                              "-Delete", "-AltLeft", "-ControlLeft"])
        XCTAssertEqual(kb.pressed, [])
    }

    func testRepeatIsNotResent() {
        kb.keyDown("KeyA")
        kb.keyDown("KeyA")
        XCTAssertEqual(sent, ["+KeyA"])
    }

    func testReleaseNonModifiers() {
        kb.metaDown("MetaLeft", at: 0)
        kb.keyDown("KeyC")
        kb.releaseNonModifiers()
        XCTAssertEqual(sent, ["+MetaLeft", "+KeyC", "-KeyC"])
        XCTAssertEqual(kb.pressed, ["MetaLeft"])
    }
}

final class AudioTests: XCTestCase {
    func functions(_ changes: [String: Any] = [:]) throws -> USBFunctions {
        // The answer of a GL-RM10 with firmware 1.10.1.
        var result: [String: Any] = [
            "apply_error": NSNull(), "applying": false, "enable_camera": false, "enable_keyboard": true,
            "enable_mic": false, "enable_mouse": true, "enable_mouse_alt": true, "enable_mtp": false,
            "ready": true, "start_cdrom": false, "start_flash": false,
        ]
        result.merge(changes) { $1 }
        return try USBFunctions(json: JSONSerialization.data(withJSONObject: ["ok": true, "result": result]))
    }

    func testUSBFunctions() throws {
        let usb = try functions()
        XCTAssertFalse(usb.microphone)
        XCTAssertTrue(usb.settled)
        XCTAssertNil(usb.error)
        XCTAssertTrue(try functions(["enable_mic": true]).microphone)
        XCTAssertFalse(try functions(["applying": true]).settled)
        XCTAssertFalse(try functions(["ready": false]).settled)
        XCTAssertEqual(try functions(["apply_error": "busy"]).error, "busy")
    }

    func testFirmwareWithoutUSBMicrophone() {
        XCTAssertThrowsError(try USBFunctions(json: Data(#"{"ok": true, "result": {"enable_mouse": true}}"#.utf8)))
    }

    func testRoomForMicrophone() throws {
        XCTAssertTrue(try functions().hasRoomForMicrophone)
        XCTAssertTrue(try functions(["start_flash": true, "start_cdrom": true]).hasRoomForMicrophone)
        XCTAssertFalse(try functions(["start_flash": true, "start_cdrom": true, "enable_camera": true]).hasRoomForMicrophone)
    }

    func testConfigAsksForAudioOnly() {
        let config = AudioSocket.config(speaker: true, mic: false)
        XCTAssertEqual(config["speaker"] as? Bool, true)
        for key in ["video", "hid", "mic"] { XCTAssertEqual(config[key] as? Bool, false, key) }
    }
}

final class PCMBufferTests: XCTestCase {
    let buffer = PCMBuffer()

    /// Frame n has n on the left and -n on the right.
    func write(_ frames: Range<Int>) {
        buffer.write(frames.reduce(into: Data()) { data, n in
            for value in [Int16(n), Int16(-n)] { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        })
    }

    func read(_ frames: Int, line: UInt = #line) -> [Int] {
        var left = [Float](repeating: 9, count: frames), right = left
        buffer.read(left: &left, right: &right, frames: frames)
        XCTAssertEqual(left, right.map { -$0 }, line: line)
        return left.map { Int($0 * 32768) }
    }

    func testWaitsForReserve() {
        write(1..<PCMBuffer.reserve)
        XCTAssertEqual(read(3), [0, 0, 0])
        write(PCMBuffer.reserve..<PCMBuffer.reserve + 1)
        XCTAssertEqual(read(3), [1, 2, 3])
    }

    func testWaitsAgainAfterGap() {
        write(1..<PCMBuffer.reserve + 1)
        XCTAssertEqual(read(PCMBuffer.reserve + 2).suffix(3), [PCMBuffer.reserve, 0, 0])
        write(1..<10)
        XCTAssertEqual(read(2), [0, 0])
    }

    func testDropsOldestSound() {
        write(1..<PCMBuffer.limit + 1)
        write(PCMBuffer.limit + 1..<PCMBuffer.limit + 2)
        // The last `reserve` frames before the limit, then the frame that did not fit.
        XCTAssertEqual(read(1), [PCMBuffer.limit - PCMBuffer.reserve + 1])
        XCTAssertEqual(read(PCMBuffer.reserve).last, PCMBuffer.limit + 1)
        XCTAssertEqual(read(1), [0])
    }

    func testWrapsAround() {
        write(1..<PCMBuffer.reserve + 1)
        var next = 1, last = PCMBuffer.reserve
        for _ in 0..<40 {
            XCTAssertEqual(read(960), Array(next..<next + 960))
            next += 960
            write(last + 1..<last + 961)
            last += 960
            if last > 30000 { break }
        }
    }

    func testIgnoresIncompleteFrame() {
        write(1..<PCMBuffer.reserve)
        buffer.write(Data([1, 2, 3]))
        buffer.write(Data())
        XCTAssertEqual(read(1), [0])
    }
}

final class SSHTunnelTests: XCTestCase {
    func fixture(_ name: String) -> String {
        Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)!.path
    }

    func settings(_ auth: SSHSettings.Auth, secret: String? = nil) -> SSHSettings {
        SSHSettings(host: "example.org", user: "test", auth: auth, secret: secret)
    }

    func assertError(_ expected: String, _ s: SSHSettings, line: UInt = #line) {
        XCTAssertThrowsError(try SSHTunnel.authentication(s), line: line) { error in
            XCTAssertEqual("\(error)", expected, line: line)
        }
    }

    func testPasswordNeedsSecret() throws {
        assertError("SSH needs a password or passphrase", settings(.password))
        XCTAssertFalse(try SSHTunnel.authentication(settings(.password, secret: "pw")).1)
    }

    func testPlainKeys() throws {
        XCTAssertFalse(try SSHTunnel.authentication(settings(.key(path: fixture("test-key-plain")))).1)
        XCTAssertTrue(try SSHTunnel.authentication(settings(.key(path: fixture("test-key-rsa")))).1)
    }

    func testEncryptedKey() throws {
        let key = SSHSettings.Auth.key(path: fixture("test-key-encrypted"))
        assertError("SSH needs a password or passphrase", settings(key))
        assertError("SSH login failed", settings(key, secret: "wrong"))
        XCTAssertNoThrow(try SSHTunnel.authentication(settings(key, secret: "test-passphrase")))
    }

    func testBadKeyFiles() {
        assertError("SSH key: cannot read /nonexistent", settings(.key(path: "/nonexistent")))
        assertError("SSH key: \(fixture("test-key-plain.pub")) is not an OpenSSH private key",
                    settings(.key(path: fixture("test-key-plain.pub"))))
    }

    func testFingerprintMatchesSSHKeygen() throws {
        let pub = try String(contentsOfFile: fixture("test-key-plain.pub"), encoding: .utf8)
        XCTAssertEqual(SSHTunnel.fingerprint(openSSH: pub), "SHA256:VXuY9gVZJzbKraA4zB9XTdB2H3k+yKggpOVTXIPqHcs")
    }
}

final class ConnectionMessageTests: XCTestCase {
    let ssh = SSHSettings(host: "ssh.example.org", user: "test", auth: .password)

    @MainActor
    func testUnreachableKVM() {
        let error = URLError(.cannotConnectToHost)
        XCTAssertEqual(Session.describe(error, kvmHost: "192.168.4.42", ssh: nil),
                       "No answer from the KVM at 192.168.4.42. Check that the KVM is on and that its address in Settings is right.")
        XCTAssertTrue(Session.describe(error, kvmHost: "192.168.4.42", ssh: ssh)
            .hasPrefix("The SSH server cannot reach the KVM at 192.168.4.42."))
    }

    @MainActor
    func testUnreachableSSHServer() {
        let error = SSHServerUnreachable(underlying: URLError(.timedOut))
        XCTAssertTrue(Session.describe(error, kvmHost: "192.168.4.42", ssh: ssh)
            .hasPrefix("No answer from the SSH server ssh.example.org:22."))
    }

    @MainActor
    func testOtherErrors() {
        XCTAssertEqual(Session.describe(URLError(.cannotFindHost), kvmHost: "kvm.lan", ssh: nil),
                       "The name kvm.lan is not known. Check the address in Settings.")
        XCTAssertEqual(Session.describe(KVMError.http(502, "<html>"), kvmHost: "kvm.lan", ssh: nil),
                       "The KVM at kvm.lan answered with an error (HTTP 502).")
    }
}

final class KVMAddressTests: XCTestCase {
    func testAccepted() {
        for (text, host) in [
            ("192.168.4.42", "192.168.4.42"), (" kvm.local\n", "kvm.local"), ("my_kvm", "my_kvm"),
            ("https://192.168.4.42", "192.168.4.42"), ("HTTPS://kvm.example.org:443/login?x=1#y", "kvm.example.org"),
            ("http://192.168.4.42/", "192.168.4.42"), ("192.168.4.42/", "192.168.4.42"),
            ("192.168.4.42:443", "192.168.4.42"), ("fe80::1", "fe80::1"), ("[fe80::1]", "fe80::1"),
            ("https://[fe80::1]:443/", "fe80::1"),
        ] { XCTAssertEqual(KVMAddress.normalize(text), host, text) }
    }

    func testRejected() {
        for text in ["", " ", "https://", "ftp://kvm", "my kvm", "192.168.4.42:8443", "user@kvm", "[fe80::1", "[kvm]",
                     "[fe80::1]:80", "a:b", "%", "..", "kvm\\x"] {
            XCTAssertNil(KVMAddress.normalize(text), text)
        }
    }

    func testClientURLs() throws {
        XCTAssertEqual(try DeviceClient(host: "https://kvm.local/").url("/api").absoluteString, "https://kvm.local/api")
        XCTAssertEqual(try DeviceClient(host: "fe80::1", port: 8443).url("/api").absoluteString, "https://[fe80::1]:8443/api")
        XCTAssertThrowsError(try DeviceClient(host: "my kvm"))
        // Every accepted address must make a URL: url() unwraps it.
        for host in ["-", "a-", "_", "1.2.3", "999.999.999.999", "a..b", ".a"] {
            if let client = try? DeviceClient(host: host) { _ = client.url("/api") }
        }
    }
}

final class WindowFitTests: XCTestCase {
    let hd = CGSize(width: 1920, height: 1080)

    func testKeepsTheWantedScaleWhenItFits() {
        let big = CGSize(width: 3840, height: 1560)
        XCTAssertEqual(WindowFit.contentSize(pixels: hd, pointsPerPixel: 1, available: big), hd)
        XCTAssertEqual(WindowFit.contentSize(pixels: hd, pointsPerPixel: 0.5, available: big), CGSize(width: 960, height: 540))
    }

    func testShrinksToFit() {
        XCTAssertEqual(WindowFit.contentSize(pixels: hd, pointsPerPixel: 1, available: CGSize(width: 1470, height: 890)),
                       CGSize(width: 1470, height: 826))
        XCTAssertEqual(WindowFit.contentSize(pixels: hd, pointsPerPixel: 1, available: CGSize(width: 1920, height: 1000)),
                       CGSize(width: 1777, height: 1000))
    }

    func testMovedIntoScreen() {
        let screen = CGRect(x: 0, y: 50, width: 1470, height: 880)
        XCTAssertEqual(WindowFit.moved(CGRect(x: 255, y: -20, width: 1400, height: 800), into: screen),
                       CGRect(x: 70, y: 50, width: 1400, height: 800))
        let inside = CGRect(x: 10, y: 60, width: 100, height: 100)
        XCTAssertEqual(WindowFit.moved(inside, into: screen), inside)
    }
}

final class EDIDTests: XCTestCase {
    func testPresetsAreValidAndMatchTheirNames() {
        XCTAssertEqual(EDID.presets.count, 15)
        for p in EDID.presets {
            XCTAssertEqual(p.edid.bytes.count, 256, p.id)
            XCTAssertTrue(p.edid.checksumsValid, p.id)
            let m = p.edid.preferredMode!
            XCTAssertTrue(p.id.hasPrefix("E\(m.width)x\(m.height)"), "\(p.id): \(m)")
        }
        XCTAssertEqual(Set(EDID.presets.map(\.id)).count, EDID.presets.count)
    }

    func testTitles() {
        let epson = EDID.presets.first { $0.id == "E1920x1200" }!
        XCTAssertEqual(epson.title, "1920 × 1200, 60 Hz (Epson)")
        XCTAssertEqual(EDID.presets.first { $0.id == "E1920x1080AOC" }!.edid.preferredMode?.refresh, 90)
        XCTAssertEqual(EDID.presets.first { $0.id == "E3840x2160" }!.edid.preferredMode?.refresh, 30)
    }

    func testDeviceTextRoundTrip() {
        // The device returns the text in this layout (GET /api/upgrade/get_edid, firmware of December 2026).
        let asus = EDID.presets.first { $0.id == "E1920x1080" }!.edid
        let text = asus.deviceText
        XCTAssertTrue(text.hasPrefix("00 ff ff ff ff ff ff 00 06 b3 b2 24 01 01 01 01\n        21 1e"))
        XCTAssertTrue(text.contains("01 99\n\n        02 03 1a"))
        XCTAssertEqual(EDID(hex: text), asus)
        XCTAssertEqual(EDID(hex: text.uppercased())?.preset?.id, "E1920x1080")
    }

    func testRejectsBadText() {
        XCTAssertNil(EDID(hex: ""))
        XCTAssertNil(EDID(hex: "00 ff"))
        XCTAssertNil(EDID(hex: String(repeating: "zz", count: 128)))
    }
}
