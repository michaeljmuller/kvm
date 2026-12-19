import CoreMedia
import Foundation
import Network
import NIOSSH
import os

/// One connection to a device: login, certificate pinning, the HID socket and the video
/// stream, with automatic reconnect. All callbacks run on the main queue.
@MainActor
public final class Session {
    public enum State: Equatable {
        case idle
        case connecting
        case streaming
        case noSignal
        /// `message` is a full sentence for the window. With `retrying` set, the session
        /// tries again on its own; otherwise it waits for a new `connect`.
        case failed(String, retrying: Bool)
    }

    public enum Route: Equatable {
        case direct
        case ssh
    }

    public struct Config {
        public var host: String
        public var user: String
        public var password: String
        /// SHA-256 of the device certificate accepted earlier, or nil on first connect.
        public var pinnedFingerprint: String?
        /// When set, the connection goes through an SSH tunnel; when nil, directly.
        public var ssh: SSHSettings?
        public init(host: String, user: String, password: String, pinnedFingerprint: String?,
                    ssh: SSHSettings? = nil) {
            self.host = host
            self.user = user
            self.password = password
            self.pinnedFingerprint = pinnedFingerprint
            self.ssh = ssh
        }
    }

    public var onState: ((State) -> Void)?
    public var onSample: ((CMSampleBuffer) -> Void)?
    public var onDimensions: ((CMVideoDimensions) -> Void)?
    /// Asked when the certificate is new or changed. `stored` is nil for a new device.
    /// Return true to trust and store the fingerprint.
    public var verifyCertificate: ((_ fingerprint: String, _ stored: String?) async -> Bool)?
    public var onFingerprintAccepted: ((String) -> Void)?
    /// Asked for the SSH password or key passphrase. `retry` is true after a rejected one.
    /// Return nil to cancel.
    public var askSSHSecret: ((_ settings: SSHSettings, _ retry: Bool) async -> String?)?
    /// Asked when the SSH host key is new or changed. Fingerprints look like "SHA256:...".
    public var verifySSHHostKey: ((_ fingerprint: String, _ stored: String?) async -> Bool)?
    /// The SSH host key was accepted. Called before the login, so a failed login does not
    /// make the app ask about the key again.
    public var onSSHHostKeyAccepted: ((String) -> Void)?
    /// The SSH login worked with these settings: the secret used and the accepted host key.
    public var onSSHLogin: ((SSHSettings) -> Void)?

    public private(set) var state: State = .idle {
        didSet { if state != oldValue { onState?(state) } }
    }
    public private(set) var client: DeviceClient?
    public private(set) var route: Route?
    public private(set) var dimensions = CMVideoDimensions(width: 0, height: 0)
    public private(set) var framesSinceLastCheck = 0

    private var config: Config?
    private var hid: HIDSocket?
    private var tunnel: SSHTunnel?
    private var media: MediaStream?
    private var depack = H264Depacketizer()
    private var generation = 0
    private var retryTask: Task<Void, Never>?
    private var watchdog: Timer?
    private var lastFrame = Date.distantPast

    private let log = Logger(subsystem: "org.themullers.kvm", category: "session")
    private let pathMonitor = NWPathMonitor()
    private var sawFirstPath = false

    public init() {
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.networkChanged() }
        }
        pathMonitor.start(queue: .global())
    }

    deinit {
        pathMonitor.cancel()
    }

    /// After a network change, retry at once instead of waiting for the retry timer. A
    /// running stream is left alone: if the change breaks it, `lost` starts over.
    private func networkChanged() {
        guard sawFirstPath else { sawFirstPath = true; return }
        switch state {
        case .connecting, .failed:
            // retryTask is set only while the session waits. An attempt that is in progress
            // can have a question on the screen, and a second attempt would ask it again.
            guard config != nil, let waiting = retryTask else { return }
            waiting.cancel()
            retryTask = nil
            generation += 1
            let next = generation
            state = .connecting
            Task { await self.open(next) }
        default:
            break
        }
    }

    public func connect(_ config: Config) {
        disconnect()
        self.config = config
        generation += 1
        let gen = generation
        state = .connecting
        Task { await self.open(gen) }
    }

    public func disconnect() {
        generation += 1
        retryTask?.cancel()
        retryTask = nil
        watchdog?.invalidate()
        watchdog = nil
        media?.stop()
        hid?.stop()
        media = nil
        hid = nil
        tunnel?.stop()
        tunnel = nil
        client = nil
        route = nil
        state = .idle
    }

    public func send(_ message: Data) {
        hid?.send(message)
    }

    public func takeFrameCount() -> Int {
        defer { framesSinceLastCheck = 0 }
        return framesSinceLastCheck
    }

    private func open(_ gen: Int) async {
        guard var config, gen == generation else { return }
        tunnel?.stop()
        tunnel = nil
        do {
            guard let kvmHost = KVMAddress.normalize(config.host) else { throw KVMError.badAddress(config.host) }
            config.host = kvmHost
            var host = config.host
            var port: Int?
            var route = Route.direct
            if config.ssh != nil {
                guard let tunnel = try await openTunnel(&config, gen) else { return }
                host = "127.0.0.1"
                port = Int(tunnel.localPort)
                route = .ssh
            }
            let seen = try await Self.fingerprint(host: host, port: port)
            guard gen == generation else { return }
            if seen != config.pinnedFingerprint {
                let ok = await verifyCertificate?(seen, config.pinnedFingerprint) ?? false
                guard gen == generation else { return }
                guard ok else {
                    state = .failed("The certificate of the KVM was not trusted.", retrying: false)
                    return
                }
                config.pinnedFingerprint = seen
                self.config = config
                onFingerprintAccepted?(seen)
            }

            // Only now: a retry while the certificate question is on the screen would ask it
            // again. If the tunnel ended before this point, the login fails and retries.
            tunnel?.onExit = { [weak self] _ in
                DispatchQueue.main.async { self?.lost(gen) }
            }
            let client = try DeviceClient(host: host, port: port, pinnedFingerprint: config.pinnedFingerprint)
            try await client.login(user: config.user, password: config.password)
            try await client.setStreamerParams(["video_format": "0"])
            guard gen == generation else { return }
            self.client = client
            self.route = route
            startStreams(client, gen)
        } catch let KVMError.badAddress(address) {
            guard gen == generation else { return }
            state = .failed("\"\(address)\" is not a valid address. Enter only the IP address or name of the KVM in Settings.",
                            retrying: false)
        } catch KVMError.badCredentials {
            guard gen == generation else { return }
            log.error("login to \(config.host, privacy: .public) rejected")
            tunnel?.stop()
            tunnel = nil
            state = .failed("The KVM did not accept the user name or password. Check them in Settings.",
                            retrying: false)
        } catch {
            guard gen == generation else { return }
            log.error("connection to \(config.host, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            state = .failed(Self.describe(error, kvmHost: config.host, ssh: config.ssh), retrying: true)
            scheduleRetry(gen)
        }
    }

    /// Logs in to the SSH server, asking for a secret or the host key when needed. Returns
    /// nil when the attempt is out of date or the person cancelled.
    private func openTunnel(_ config: inout Config, _ gen: Int) async throws -> SSHTunnel? {
        guard var ssh = config.ssh else { return nil }
        while gen == generation {
            let pinned = ssh.hostKey
            // Citadel allows 10 seconds for the handshake and login, too short to compare a
            // fingerprint. So an unknown key ends the connection, the question comes after
            // that, and a new connection must show the accepted key.
            let offered = HostKeyBox()
            let tunnel = SSHTunnel(settings: ssh, targetHost: config.host, targetPort: 443) { key in
                let text = String(openSSHPublicKey: key)
                offered.value = text
                return text == pinned
            }
            self.tunnel = tunnel
            do {
                try await tunnel.start()
            } catch SSHTunnelError.needsSecret {
                guard gen == generation else { return nil }
                guard let secret = await askSSHSecret?(ssh, false) else {
                    return cancelled("SSH login cancelled", gen)
                }
                ssh.secret = secret
                continue
            } catch SSHTunnelError.loginFailed {
                guard gen == generation else { return nil }
                // A key without a passphrase that the server rejects: asking does not help.
                if case .key = ssh.auth, ssh.secret == nil { return cancelled("SSH server rejected the key", gen) }
                guard let ask = askSSHSecret, let secret = await ask(ssh, true) else {
                    return cancelled("SSH login failed", gen)
                }
                ssh.secret = secret
                continue
            } catch SSHTunnelError.hostKeyRejected {
                guard gen == generation else { return nil }
                guard let key = offered.value, let fingerprint = SSHTunnel.fingerprint(openSSH: key),
                      await verifySSHHostKey?(fingerprint, pinned.flatMap(SSHTunnel.fingerprint(openSSH:))) ?? false
                else { return cancelled("SSH host key not trusted", gen) }
                guard gen == generation else { return nil }
                ssh.hostKey = key
                config.ssh?.hostKey = key
                self.config = config
                onSSHHostKeyAccepted?(key)
                continue
            } catch let error as SSHTunnelError {
                return cancelled("\(error)", gen)
            } catch {
                throw SSHServerUnreachable(underlying: error)
            }
            guard gen == generation else { tunnel.stop(); return nil }
            config.ssh = ssh
            self.config = config
            onSSHLogin?(ssh)
            return tunnel
        }
        return nil
    }

    /// Stops without a retry: retrying would ask the same question again.
    private func cancelled(_ reason: String, _ gen: Int) -> SSHTunnel? {
        guard gen == generation else { return nil }
        log.error("SSH stopped: \(reason, privacy: .public)")
        tunnel?.stop()
        tunnel = nil
        state = .failed(reason.hasSuffix(".") ? reason : reason + ".", retrying: false)
        return nil
    }

    /// Reads the certificate without sending credentials. Throws the network error if
    /// nothing answers.
    private static func fingerprint(host: String, port: Int?, timeout: TimeInterval = 10) async throws -> String {
        let probe = try DeviceClient(host: host, port: port, timeout: timeout)
        var failure: Error?
        do { try await probe.get("/api/auth/check") } catch { failure = error }
        if let seen = probe.trust.seenFingerprint { return seen }
        throw failure ?? KVMError.protocolError("no certificate from \(host)")
    }

    /// A sentence for the window that says what failed and what to check.
    static func describe(_ error: Error, kvmHost: String, ssh: SSHSettings?) -> String {
        let localNetwork = "System Settings > Privacy & Security > Local Network allows KVM."
        let check = "Check that the KVM is on and that its address in Settings is right."
        if let e = error as? SSHServerUnreachable {
            let server = ssh.map { "\($0.host):\($0.port)" } ?? "the SSH server"
            return "No answer from the SSH server \(server). Check its address and port in Settings. If it is on the local network, also check that \(localNetwork) (\(e.underlying))"
        }
        if let e = error as? KVMError, case let .http(code, _) = e {
            return "The KVM at \(kvmHost) answered with an error (HTTP \(code))."
        }
        guard let e = error as? URLError else { return "\(error)" }
        switch e.code {
        case .notConnectedToInternet:
            // macOS also reports this error when it blocks the app from the local network.
            return "This Mac cannot reach the KVM at \(kvmHost). Check that the Mac is connected to a network and that \(localNetwork)"
        case .cannotFindHost, .dnsLookupFailed:
            return "The name \(kvmHost) is not known. Check the address in Settings."
        case .timedOut, .cannotConnectToHost, .networkConnectionLost, .badServerResponse:
            return ssh != nil ? "The SSH server cannot reach the KVM at \(kvmHost). \(check)"
                              : "No answer from the KVM at \(kvmHost). \(check)"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .cancelled:
            return "The secure connection to the KVM at \(kvmHost) failed."
        default:
            return "Cannot connect to the KVM at \(kvmHost): \(e.localizedDescription)"
        }
    }

    private func startStreams(_ client: DeviceClient, _ gen: Int) {
        depack = H264Depacketizer()
        let hid = HIDSocket(client: client)
        hid.onEvent = { [weak self] type, event in
            guard type == "streamer" else { return }
            let streamer = event["streamer"] as? [String: Any]
            let hdmi = streamer?["hdmi"] as? [String: Any]
            if let signal = hdmi?["signal"] as? Bool {
                DispatchQueue.main.async {
                    guard let self, gen == self.generation else { return }
                    self.signalChanged(signal)
                }
            }
        }
        hid.onClose = { [weak self] _ in
            DispatchQueue.main.async { self?.lost(gen) }
        }
        let media = MediaStream(client: client)
        media.onFrame = { [weak self] key, data in
            DispatchQueue.main.async { self?.frame(key: key, data: data, gen: gen) }
        }
        media.onClose = { [weak self] _ in
            DispatchQueue.main.async { self?.lost(gen) }
        }
        self.hid = hid
        self.media = media
        hid.start()
        media.start()
        lastFrame = Date()
        watchdog = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, gen == self.generation else { return }
                if Self.stalled(self.state, silence: Date().timeIntervalSince(self.lastFrame)) { self.lost(gen) }
            }
        }
    }

    /// A still screen still gets a keyframe each second, so silence means trouble. Without
    /// an HDMI signal, silence is normal. The connection must stay open then, because
    /// its keyboard input can wake the remote machine. The heartbeat of the media
    /// socket still finds a dead connection.
    static func stalled(_ state: State, silence: TimeInterval) -> Bool {
        state != .noSignal && silence > 5
    }

    private func signalChanged(_ signal: Bool) {
        if !signal {
            state = .noSignal
        } else if state == .noSignal {
            // Give the first frame the full time to arrive.
            lastFrame = Date()
            state = .connecting
            media?.requestKeyframe()
        }
    }

    private func frame(key: Bool, data: Data, gen: Int) {
        guard gen == generation else { return }
        lastFrame = Date()
        do {
            guard let sample = try depack.sampleBuffer(annexB: data) else { return }
            framesSinceLastCheck += 1
            if let d = depack.dimensions, d.width != dimensions.width || d.height != dimensions.height {
                dimensions = d
                onDimensions?(d)
            }
            state = .streaming
            onSample?(sample)
        } catch {
            media?.requestKeyframe()
        }
    }

    private func lost(_ gen: Int) {
        guard gen == generation else { return }
        log.notice("connection lost; reconnecting")
        watchdog?.invalidate()
        watchdog = nil
        media?.stop()
        hid?.stop()
        media = nil
        hid = nil
        tunnel?.stop()
        tunnel = nil
        route = nil
        state = .connecting
        scheduleRetry(gen)
    }

    private func scheduleRetry(_ gen: Int) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, gen == self.generation else { return }
            self.retryTask = nil
            self.generation += 1
            let next = self.generation
            await self.open(next)
        }
    }
}

/// The SSH server did not answer or the connection to it failed before login.
struct SSHServerUnreachable: Error {
    let underlying: Error
}

/// Carries the host key that the server offered during the SSH handshake back to the session.
private final class HostKeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String?
    var value: String? {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
