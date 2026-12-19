import CryptoKit
import Foundation

public enum KVMError: Error, CustomStringConvertible {
    case badAddress(String)
    case badCredentials
    case http(Int, String)
    case noToken
    case protocolError(String)

    public var description: String {
        switch self {
        case let .badAddress(host): return "\"\(host)\" is not a valid address"
        case .badCredentials: return "login rejected (bad user or password)"
        case let .http(code, body): return "HTTP \(code): \(body)"
        case .noToken: return "login succeeded but no auth_token cookie was returned"
        case let .protocolError(msg): return "protocol error: \(msg)"
        }
    }
}

/// Accepts the device's self-signed certificate and records its SHA-256 fingerprint.
/// If `pinnedFingerprint` is set, only a certificate with that fingerprint is accepted.
public final class TrustDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    public var pinnedFingerprint: String?
    public private(set) var seenFingerprint: String?

    public init(pinnedFingerprint: String? = nil) {
        self.pinnedFingerprint = pinnedFingerprint
    }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let der = SecCertificateCopyData(leaf) as Data
        let fp = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        seenFingerprint = fp
        if let pinned = pinnedFingerprint, pinned != fp {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

/// REST access to the device (kvmd API).
public final class DeviceClient: @unchecked Sendable {
    public let host: String
    public let port: Int?
    public let trust: TrustDelegate
    public let session: URLSession
    public private(set) var token: String?

    /// Throws `badAddress` when `host` is not a host name or IP address.
    public init(host: String, port: Int? = nil, pinnedFingerprint: String? = nil, timeout: TimeInterval = 10) throws {
        guard let clean = KVMAddress.normalize(host) else { throw KVMError.badAddress(host) }
        self.host = clean
        self.port = port
        trust = TrustDelegate(pinnedFingerprint: pinnedFingerprint)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        session = URLSession(configuration: config, delegate: trust, delegateQueue: nil)
    }

    public func url(_ path: String, scheme: String = "https", query: [String: String] = [:]) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = KVMAddress.isIPv6(host) ? "[\(host)]" : host
        c.port = port
        c.path = path
        if !query.isEmpty {
            c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return c.url!
    }

    func authorized(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        if let token { req.setValue("auth_token=\(token)", forHTTPHeaderField: "Cookie") }
        return req
    }

    public func login(user: String, password: String) async throws {
        var req = URLRequest(url: url("/api/auth/login"))
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "user", value: user), URLQueryItem(name: "passwd", value: password)]
        // URLComponents leaves "+" unescaped, which a form decoder reads as a space.
        let body = (form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        req.httpBody = Data(body.utf8)
        let (data, resp) = try await session.data(for: req)
        let http = resp as! HTTPURLResponse
        if http.statusCode == 403 || http.statusCode == 401 { throw KVMError.badCredentials }
        guard http.statusCode == 200 else {
            throw KVMError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:],
                                         for: req.url!)
        guard let t = cookies.first(where: { $0.name == "auth_token" })?.value else { throw KVMError.noToken }
        token = t
    }

    @discardableResult
    public func get(_ path: String, query: [String: String] = [:]) async throws -> Data {
        let (data, resp) = try await session.data(for: authorized(url(path, query: query)))
        try check(resp, data)
        return data
    }

    @discardableResult
    public func post(_ path: String, query: [String: String] = [:], body: Data? = nil) async throws -> Data {
        var req = authorized(url(path, query: query))
        req.httpMethod = "POST"
        req.httpBody = body
        let (data, resp) = try await session.data(for: req)
        try check(resp, data)
        return data
    }

    private func check(_ resp: URLResponse, _ data: Data) throws {
        let code = (resp as! HTTPURLResponse).statusCode
        guard code == 200 else { throw KVMError.http(code, String(decoding: data.prefix(500), as: UTF8.self)) }
    }

    /// POST /api/streamer/set_params, e.g. ["video_format": "0", "h264_bitrate": "20000", "h264_gop": "60"].
    public func setStreamerParams(_ params: [String: String]) async throws {
        try await post("/api/streamer/set_params", query: params)
    }

    /// Types text on the remote machine using the device's keymap.
    public func typeText(_ text: String) async throws {
        try await post("/api/hid/print", query: ["limit": "0"], body: Data(text.utf8))
    }

    public func webSocket(_ path: String, query: [String: String] = [:]) -> URLSessionWebSocketTask {
        var q = query
        if let token { q["auth_token"] = token }
        let task = session.webSocketTask(with: authorized(url(path, scheme: "wss", query: q)))
        task.maximumMessageSize = 16 * 1024 * 1024
        return task
    }
}
