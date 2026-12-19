import Foundation

/// The monitor description (EDID) that the KVM presents to the remote machine over HDMI.
/// The remote machine chooses its screen resolution from it.
public struct EDID: Equatable, Sendable {
    public let bytes: [UInt8]

    /// Reads hexadecimal text, in any case and with any white space, as the device and its
    /// web page write it. Returns nil if the text is not whole 128-byte blocks of hex.
    public init?(hex: String) {
        let digits = hex.filter { !$0.isWhitespace }
        guard !digits.isEmpty, digits.count % 256 == 0 else { return nil }
        var bytes: [UInt8] = []
        var i = digits.startIndex
        while i < digits.endIndex {
            let j = digits.index(i, offsetBy: 2)
            guard let b = UInt8(digits[i..<j], radix: 16) else { return nil }
            bytes.append(b)
            i = j
        }
        self.bytes = bytes
    }

    /// The text for `POST /api/upgrade/edid`, laid out as the web page sends it:
    /// 16 bytes on each line, and an empty line between the 128-byte blocks.
    public var deviceText: String {
        var text = ""
        for start in stride(from: 0, to: bytes.count, by: 16) {
            if start > 0 { text += start % 128 == 0 ? "\n\n        " : "\n        " }
            text += bytes[start..<start + 16].map { String(format: "%02x", $0) }.joined(separator: " ")
        }
        return text
    }

    /// Each 128-byte block adds up to 0 modulo 256.
    public var checksumsValid: Bool {
        stride(from: 0, to: bytes.count, by: 128).allSatisfy { start in
            bytes[start..<start + 128].reduce(0) { $0 &+ $1 } == 0
        }
    }

    public struct Mode: Equatable, Sendable {
        public let width: Int
        public let height: Int
        /// Rounded to whole hertz.
        public let refresh: Int
    }

    /// The preferred mode: the first detailed timing of the base block.
    public var preferredMode: Mode? {
        guard bytes.count >= 128 else { return nil }
        let d = Array(bytes[54..<72])
        let clock = (Int(d[0]) | Int(d[1]) << 8) * 10_000
        guard clock > 0 else { return nil }
        let width = Int(d[2]) | Int(d[4] & 0xF0) << 4
        let hBlank = Int(d[3]) | Int(d[4] & 0x0F) << 8
        let height = Int(d[5]) | Int(d[7] & 0xF0) << 4
        let vBlank = Int(d[6]) | Int(d[7] & 0x0F) << 8
        let total = (width + hBlank) * (height + vBlank)
        guard total > 0 else { return nil }
        return Mode(width: width, height: height, refresh: Int((Double(clock) / Double(total)).rounded()))
    }

    /// A short description for a menu, e.g. "1920 × 1200, 60 Hz".
    public var title: String {
        guard let m = preferredMode else { return "Unknown resolution" }
        return "\(m.width) × \(m.height), \(m.refresh) Hz"
    }

    public struct Preset: Sendable {
        /// The name in the web page, e.g. "E1920x1200".
        public let id: String
        /// The maker of the monitor that the EDID copies.
        public let maker: String
        public let edid: EDID

        init(id: String, maker: String, hex: String) {
            self.id = id
            self.maker = maker
            edid = EDID(hex: hex)!
        }

        /// E.g. "1920 × 1200, 60 Hz (Epson)".
        public var title: String { "\(edid.title) (\(maker))" }
    }

    /// The preset with the same bytes, if any.
    public var preset: Preset? { EDID.presets.first { $0.edid == self } }
}

extension DeviceClient {
    /// GET /api/upgrade/get_edid.
    public func edid() async throws -> EDID {
        let data = try await get("/api/upgrade/get_edid")
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let text = result["edid"] as? String,
              let edid = EDID(hex: text)
        else { throw KVMError.protocolError("unexpected EDID response") }
        return edid
    }

    /// POST /api/upgrade/edid with the form field "edid", as the web page sends it.
    /// The remote machine then sees the monitor change.
    public func setEDID(_ edid: EDID) async throws {
        let boundary = "KVM-\(UUID().uuidString)"
        var body = "--\(boundary)\r\n"
        body += "Content-Disposition: form-data; name=\"edid\"\r\n\r\n"
        body += edid.deviceText + "\r\n"
        body += "--\(boundary)--\r\n"
        var req = authorized(url("/api/upgrade/edid"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(body.utf8)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as! HTTPURLResponse).statusCode
        guard code == 200 else { throw KVMError.http(code, String(decoding: data.prefix(500), as: UTF8.self)) }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["ok"] as? Bool == false {
            throw KVMError.protocolError(String(decoding: data.prefix(500), as: UTF8.self))
        }
    }
}
