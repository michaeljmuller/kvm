import Citadel
import CryptoKit
@testable import KVMCore
import NIOCore
import NIOSSH
import XCTest

/// Runs Session against an SSH server in this process. The server has no KVM behind it, so
/// the tests end at the SSH login.
final class SessionTests: XCTestCase {
    private struct PasswordLogin: NIOSSHServerUserAuthenticationDelegate {
        var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .password }

        func requestReceived(request: NIOSSHUserAuthenticationRequest,
                             responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
            if case let .password(p) = request.request, p.password == "test-password" {
                responsePromise.succeed(.success)
            } else {
                responsePromise.succeed(.failure)
            }
        }
    }

    private let hostKey = NIOSSHPrivateKey(ed25519Key: .init())

    /// Starts the server on a free port.
    private func startServer() async throws -> (SSHServer, Int) {
        for _ in 0..<20 {
            let port = Int.random(in: 20000...60000)
            if let server = try? await SSHServer.host(host: "127.0.0.1", port: port, hostKeys: [hostKey],
                                                      authenticationDelegate: PasswordLogin()) {
                return (server, port)
            }
        }
        throw XCTSkip("no free port")
    }

    private func config(port: Int, secret: String, hostKey: String? = nil) -> Session.Config {
        .init(host: "192.0.2.1", user: "admin", password: "x", pinnedFingerprint: nil,
              ssh: SSHSettings(host: "127.0.0.1", port: port, user: "test", auth: .password, secret: secret,
                               hostKey: hostKey))
    }

    /// The question stays open for longer than the 10 seconds that Citadel allows for a login.
    @MainActor
    func testSlowAnswerToHostKeyQuestion() async throws {
        let (server, port) = try await startServer()
        let session = Session()
        var questions = 0
        var accepted: String?
        let login = expectation(description: "SSH login")
        login.assertForOverFulfill = false
        session.verifySSHHostKey = { _, stored in
            questions += 1
            XCTAssertNil(stored)
            try? await Task.sleep(for: .seconds(12))
            return true
        }
        session.onSSHHostKeyAccepted = { accepted = $0 }
        session.onSSHLogin = { XCTAssertEqual($0.hostKey, accepted); login.fulfill() }
        session.connect(config(port: port, secret: "test-password"))
        await fulfillment(of: [login], timeout: 25)
        session.disconnect()
        XCTAssertEqual(questions, 1)
        XCTAssertEqual(accepted, String(openSSHPublicKey: hostKey.publicKey))
        try await server.close()
    }

    @MainActor
    func testChangedHostKeyRefused() async throws {
        let (server, port) = try await startServer()
        let session = Session()
        let old = String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: .init()).publicKey)
        let failed = expectation(description: "stopped")
        session.verifySSHHostKey = { _, stored in
            XCTAssertEqual(stored, SSHTunnel.fingerprint(openSSH: old))
            return false
        }
        session.onSSHHostKeyAccepted = { _ in XCTFail("accepted") }
        session.onSSHLogin = { _ in XCTFail("logged in") }
        session.onState = {
            if case let .failed(message, retrying) = $0 {
                XCTAssertEqual(message, "SSH host key not trusted.")
                XCTAssertFalse(retrying)
                failed.fulfill()
            }
        }
        session.connect(config(port: port, secret: "test-password", hostKey: old))
        await fulfillment(of: [failed], timeout: 10)
        session.disconnect()
        try await server.close()
    }

    /// A key accepted before a failed login stays accepted.
    @MainActor
    func testHostKeyKeptAfterFailedLogin() async throws {
        let (server, port) = try await startServer()
        let session = Session()
        var accepted: String?
        let failed = expectation(description: "stopped")
        session.verifySSHHostKey = { _, _ in true }
        session.onSSHHostKeyAccepted = { accepted = $0 }
        session.askSSHSecret = { _, retry in XCTAssertTrue(retry); return nil }
        session.onState = { if case .failed = $0 { failed.fulfill() } }
        session.connect(config(port: port, secret: "wrong"))
        await fulfillment(of: [failed], timeout: 15)
        session.disconnect()
        XCTAssertNotNil(accepted)
        try await server.close()
    }

    @MainActor
    func testBadAddressAndPortStopWithAMessage() async {
        for (config, text) in [
            (Session.Config(host: "my kvm", user: "a", password: "b", pinnedFingerprint: nil), "not a valid address"),
            (config(port: 70000, secret: "x"), "70000 is not a valid SSH port"),
        ] {
            let session = Session()
            let failed = expectation(description: text)
            session.onState = {
                if case let .failed(message, retrying) = $0 {
                    XCTAssertTrue(message.contains(text), message)
                    XCTAssertFalse(retrying)
                    failed.fulfill()
                }
            }
            session.connect(config)
            await fulfillment(of: [failed], timeout: 5)
        }
    }

    @MainActor
    func testNoSignalIsNotAStall() {
        XCTAssertFalse(Session.stalled(.noSignal, silence: 60))
        XCTAssertFalse(Session.stalled(.streaming, silence: 4))
        XCTAssertTrue(Session.stalled(.streaming, silence: 6))
        XCTAssertTrue(Session.stalled(.connecting, silence: 6))
    }

    @MainActor
    func testBlockedLocalNetworkMessage() {
        let message = Session.describe(URLError(.notConnectedToInternet), kvmHost: "192.168.4.42", ssh: nil)
        XCTAssertTrue(message.contains("Privacy & Security > Local Network"), message)
    }
}
