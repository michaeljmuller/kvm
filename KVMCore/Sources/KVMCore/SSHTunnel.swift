import Citadel
import CryptoKit
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// How to reach and log in to the SSH server.
public struct SSHSettings: Sendable, Equatable {
    public enum Auth: Sendable, Equatable {
        case password
        /// An OpenSSH private key file (ed25519 or RSA).
        case key(path: String)
    }

    public var host: String
    public var port: Int
    public var user: String
    public var auth: Auth
    /// The password, or the passphrase of an encrypted key. Nil when not known yet.
    public var secret: String?
    /// The host key accepted earlier, in OpenSSH format ("ssh-ed25519 AAAA...").
    public var hostKey: String?

    public init(host: String, port: Int = 22, user: String, auth: Auth, secret: String? = nil, hostKey: String? = nil) {
        self.host = host
        self.port = port
        self.user = user
        self.auth = auth
        self.secret = secret
        self.hostKey = hostKey
    }
}

public enum SSHTunnelError: Error, CustomStringConvertible {
    /// A password or key passphrase is needed and none was given.
    case needsSecret
    /// The server rejected the password or key, or the passphrase does not decrypt the key.
    case loginFailed
    case hostKeyRejected
    case badPort(Int)
    case keyFile(String)

    public var description: String {
        switch self {
        case .needsSecret: return "SSH needs a password or passphrase"
        case .loginFailed: return "SSH login failed"
        case .hostKeyRejected: return "SSH host key not trusted"
        case let .badPort(port): return "\(port) is not a valid SSH port"
        case let .keyFile(msg): return "SSH key: \(msg)"
        }
    }
}

/// A local port forward through an SSH connection: 127.0.0.1:localPort on this Mac
/// reaches `targetHost:targetPort` from the SSH server.
public final class SSHTunnel: @unchecked Sendable {
    public private(set) var localPort: UInt16 = 0
    /// Called once when the SSH connection ends without `stop`.
    public var onExit: ((String) -> Void)?

    private let settings: SSHSettings
    private let targetHost: String
    private let targetPort: Int
    private let verifyHostKey: @Sendable (NIOSSHPublicKey) async -> Bool
    private var client: SSHClient?
    private var listener: Channel?
    private let lock = NSLock()
    private var stopped = false

    /// - Parameter verifyHostKey: decides whether to trust the server's host key.
    public init(settings: SSHSettings, targetHost: String, targetPort: Int,
                verifyHostKey: @escaping @Sendable (NIOSSHPublicKey) async -> Bool) {
        self.settings = settings
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.verifyHostKey = verifyHostKey
    }

    /// Connect, log in and start listening on a free local port.
    public func start() async throws {
        // SwiftNIO stops the app on a port outside this range.
        guard (1...65535).contains(settings.port) else { throw SSHTunnelError.badPort(settings.port) }
        let (auth, rsa) = try Self.authentication(settings)
        let validator = SSHHostKeyValidator.custom(HostKeyCheck(verify: verifyHostKey))
        let client: SSHClient
        do {
            client = try await SSHClient.connect(host: settings.host, port: settings.port, authenticationMethod: auth,
                                                 hostKeyValidator: validator, reconnect: .never,
                                                 algorithms: rsa ? .all : SSHAlgorithms(), connectTimeout: .seconds(10))
        } catch is InvalidHostKey {
            throw SSHTunnelError.hostKeyRejected
        } catch is HostKeyNotTrusted {
            throw SSHTunnelError.hostKeyRejected
        } catch let error as SSHClientError {
            switch error {
            case .allAuthenticationOptionsFailed, .unsupportedPasswordAuthentication, .unsupportedPrivateKeyAuthentication:
                throw SSHTunnelError.loginFailed
            default:
                throw error
            }
        } catch is AuthenticationFailed {
            throw SSHTunnelError.loginFailed
        }
        self.client = client
        client.onDisconnect { [weak self] in self?.ended("SSH connection closed") }

        let targetHost = targetHost, targetPort = targetPort
        // One event loop for the listener, its connections and the SSH connection: the glue
        // handlers touch both sides of a connection.
        let listener = try await ServerBootstrap(group: client.eventLoop)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { inbound in
                inbound.eventLoop.makeFutureWithTask {
                    let (ours, theirs) = GlueHandler.matchedPair()
                    let origin = try inbound.remoteAddress ?? SocketAddress(ipAddress: "127.0.0.1", port: 0)
                    _ = try await client.createDirectTCPIPChannel(
                        using: .init(targetHost: targetHost, targetPort: targetPort, originatorAddress: origin)
                    ) { child in
                        child.pipeline.addHandler(ours).flatMap { inbound.pipeline.addHandler(theirs) }
                    }
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        self.listener = listener
        localPort = UInt16(listener.localAddress?.port ?? 0)
        if isStopped { stop() }
    }

    public func stop() {
        lock.lock()
        stopped = true
        onExit = nil
        let client = client, listener = listener
        lock.unlock()
        listener?.close(promise: nil)
        if let client { Task { try? await client.close() } }
    }

    deinit { stop() }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    private func ended(_ reason: String) {
        lock.lock()
        let callback = stopped ? nil : onExit
        onExit = nil
        lock.unlock()
        listener?.close(promise: nil)
        callback?(reason)
    }

    /// The login method, and whether it needs the RSA algorithms (not enabled by default).
    static func authentication(_ s: SSHSettings) throws -> (SSHAuthenticationMethod, Bool) {
        switch s.auth {
        case .password:
            guard let password = s.secret else { throw SSHTunnelError.needsSecret }
            return (.passwordBased(username: s.user, password: password), false)
        case let .key(path):
            let file = (path as NSString).expandingTildeInPath
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else {
                throw SSHTunnelError.keyFile("cannot read \(path)")
            }
            let type: SSHKeyType
            do { type = try SSHKeyDetection.detectPrivateKeyType(from: text) } catch {
                throw SSHTunnelError.keyFile("\(path) is not an OpenSSH private key")
            }
            let passphrase = s.secret.map { Data($0.utf8) }
            do {
                switch type {
                case .ed25519:
                    return (.ed25519(username: s.user, privateKey: try .init(sshEd25519: text, decryptionKey: passphrase)), false)
                case .rsa:
                    return (.rsa(username: s.user, privateKey: try .init(sshRsa: text, decryptionKey: passphrase)), true)
                default:
                    throw SSHTunnelError.keyFile("\(type) keys are not supported; use ed25519 or RSA")
                }
            } catch let error as SSHTunnelError {
                throw error
            } catch {
                // An encrypted key without a passphrase, or a wrong passphrase.
                throw passphrase == nil ? SSHTunnelError.needsSecret : SSHTunnelError.loginFailed
            }
        }
    }

    /// "SHA256:..." as printed by ssh-keygen -l.
    public static func fingerprint(_ key: NIOSSHPublicKey) -> String {
        fingerprint(openSSH: String(openSSHPublicKey: key)) ?? "?"
    }

    public static func fingerprint(openSSH: String) -> String? {
        let parts = openSSH.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return nil }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }
}

private struct HostKeyNotTrusted: Error {}

private struct HostKeyCheck: NIOSSHClientServerAuthenticationDelegate {
    let verify: @Sendable (NIOSSHPublicKey) async -> Bool

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        Task {
            if await verify(hostKey) {
                validationCompletePromise.succeed(())
            } else {
                validationCompletePromise.fail(HostKeyNotTrusted())
            }
        }
    }
}

/// Passes bytes between the local TCP connection and the SSH channel, with back-pressure.
/// From the swift-nio-ssh example client.
private final class GlueHandler {
    private var partner: GlueHandler?
    private var context: ChannelHandlerContext?
    private var pendingRead = false

    static func matchedPair() -> (GlueHandler, GlueHandler) {
        let first = GlueHandler()
        let second = GlueHandler()
        first.partner = second
        second.partner = first
        return (first, second)
    }

    private func partnerWrite(_ data: NIOAny) { context?.write(data, promise: nil) }
    private func partnerFlush() { context?.flush() }
    private func partnerWriteEOF() { context?.close(mode: .output, promise: nil) }
    private func partnerCloseFull() { context?.close(promise: nil) }

    private func partnerBecameWritable() {
        if pendingRead {
            pendingRead = false
            context?.read()
        }
    }

    private var partnerWritable: Bool { context?.channel.isWritable ?? false }
}

extension GlueHandler: ChannelDuplexHandler {
    typealias InboundIn = NIOAny
    typealias OutboundIn = NIOAny
    typealias OutboundOut = NIOAny

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        if context.channel.isWritable { partner?.partnerBecameWritable() }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        partner = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) { partner?.partnerWrite(data) }
    func channelReadComplete(context: ChannelHandlerContext) { partner?.partnerFlush() }
    func channelInactive(context: ChannelHandlerContext) { partner?.partnerCloseFull() }
    func errorCaught(context: ChannelHandlerContext, error: Error) { partner?.partnerCloseFull() }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let event = event as? ChannelEvent, case .inputClosed = event { partner?.partnerWriteEOF() }
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable { partner?.partnerBecameWritable() }
    }

    func read(context: ChannelHandlerContext) {
        if let partner, partner.partnerWritable {
            context.read()
        } else {
            pendingRead = true
        }
    }
}
