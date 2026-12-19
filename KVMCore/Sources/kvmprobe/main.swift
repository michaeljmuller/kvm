// kvmprobe: log in, start the Direct H.264 stream, record it, and print stream statistics.
//
// usage: KVM_PASSWORD=... kvmprobe <host> [seconds] [out.h264] [h264_bitrate_kbps] [h264_gop]
// With KVM_SSH=user@host[:port] the probe goes through an SSH tunnel. It logs in with the
// key file in KVM_SSH_KEY (passphrase in KVM_SSH_PASSPHRASE), or else with KVM_SSH_PASSWORD.
// It prints the host key fingerprint and accepts any host key.
import Foundation
import KVMCore
import NIOSSH

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: KVM_PASSWORD=... kvmprobe <host> [seconds] [out.h264] [bitrate_kbps] [gop]\n".utf8))
    exit(2)
}
let host = args[1]
let seconds = args.count > 2 ? Double(args[2]) ?? 10 : 10
let outPath = args.count > 3 ? args[3] : nil
let bitrate = args.count > 4 ? args[4] : nil
let gop = args.count > 5 ? args[5] : nil
let env = ProcessInfo.processInfo.environment
let user = env["KVM_USER"] ?? "admin"
guard let password = env["KVM_PASSWORD"] else {
    FileHandle.standardError.write(Data("KVM_PASSWORD is not set\n".utf8))
    exit(2)
}

final class Stats: @unchecked Sendable {
    let lock = NSLock()
    var frames = 0, keyframes = 0, bytes = 0, maxFrame = 0
    var firstFrame: Date?
    var lastKey: Date?
    var keyIntervals: [Double] = []
    var gaps: [Double] = []
    var last: Date?
    var out: FileHandle?
    var dims: String = "?"
    let depack = H264Depacketizer()
}

let stats = Stats()
if let outPath {
    FileManager.default.createFile(atPath: outPath, contents: nil)
    stats.out = FileHandle(forWritingAtPath: outPath)
}

var client: DeviceClient
do { client = try DeviceClient(host: host) } catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(2)
}
var tunnel: SSHTunnel?
if let ssh = env["KVM_SSH"] {
    let (login, server) = ssh.contains("@") ? (String(ssh.split(separator: "@")[0]), String(ssh.split(separator: "@")[1]))
                                            : (NSUserName(), ssh)
    let hostPort = server.split(separator: ":")
    let settings = SSHSettings(host: String(hostPort[0]), port: hostPort.count > 1 ? Int(hostPort[1]) ?? 22 : 22, user: login,
                               auth: env["KVM_SSH_KEY"].map { .key(path: $0) } ?? .password,
                               secret: env["KVM_SSH_KEY"] != nil ? env["KVM_SSH_PASSPHRASE"] : env["KVM_SSH_PASSWORD"])
    let t = SSHTunnel(settings: settings, targetHost: host, targetPort: 443) { key in
        print("ssh host key \(SSHTunnel.fingerprint(key))")
        return true
    }
    let started = Date()
    let sem = DispatchSemaphore(value: 0)
    var failure: Error?
    Task { do { try await t.start() } catch { failure = error }; sem.signal() }
    sem.wait()
    if let failure { print("tunnel failed: \(failure)"); exit(1) }
    print(String(format: "tunnel up on 127.0.0.1:%d after %.1f s", t.localPort, Date().timeIntervalSince(started)))
    tunnel = t
    client = try DeviceClient(host: "127.0.0.1", port: Int(t.localPort))
}
let hid = HIDSocket(client: client)
let media = MediaStream(client: client)

Task {
    do {
        try await client.login(user: user, password: password)
        print("login ok; cert sha256 \(client.trust.seenFingerprint ?? "?")")
        let streamer = try await client.get("/api/streamer")
        print("streamer: \(String(decoding: streamer.prefix(1500), as: UTF8.self))")
        var params = ["video_format": "0"]
        if let bitrate { params["h264_bitrate"] = bitrate }
        if let gop { params["h264_gop"] = gop }
        try await client.setStreamerParams(params)
        print("set_params \(params)")
        hid.onEvent = { type, event in
            if type == "streamer" || type == "loop" {
                let summary = (try? JSONSerialization.data(withJSONObject: event)).map { String(decoding: $0.prefix(400), as: UTF8.self) } ?? ""
                print("ws event \(type): \(summary)")
            }
        }
        hid.start()
        media.onMedia = { print("media event: profile_level_id=\($0 ?? "none")") }
        var firstBytesShown = 0
        media.onFrame = { key, data in
            stats.lock.lock(); defer { stats.lock.unlock() }
            let now = Date()
            if firstBytesShown < 3 {
                firstBytesShown += 1
                print("frame key=\(key) size=\(data.count) head=\(data.prefix(24).map { String(format: "%02x", $0) }.joined(separator: " "))")
            }
            if stats.firstFrame == nil { stats.firstFrame = now }
            if let last = stats.last { stats.gaps.append(now.timeIntervalSince(last)) }
            stats.last = now
            stats.frames += 1
            stats.bytes += data.count
            stats.maxFrame = max(stats.maxFrame, data.count)
            if key {
                stats.keyframes += 1
                if let lk = stats.lastKey { stats.keyIntervals.append(now.timeIntervalSince(lk)) }
                stats.lastKey = now
            }
            stats.out?.write(data)
            if stats.dims == "?" {
                _ = try? stats.depack.sampleBuffer(annexB: data)
                if let d = stats.depack.dimensions { stats.dims = "\(d.width)x\(d.height)" }
            }
        }
        media.onClose = { print("media closed: \(String(describing: $0))") }
        media.start()
    } catch {
        print("error: \(error)")
        exit(1)
    }
}

DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 2) {
    media.stop()
    hid.stop()
    stats.lock.lock()
    let dur = stats.last.flatMap { l in stats.firstFrame.map { l.timeIntervalSince($0) } } ?? 0
    print("---")
    print("resolution      \(stats.dims)")
    print("frames          \(stats.frames) (\(stats.keyframes) keyframes) in \(String(format: "%.1f", dur)) s")
    if dur > 0 {
        print(String(format: "fps             %.1f", Double(stats.frames) / dur))
        print(String(format: "bitrate         %.0f kbit/s", Double(stats.bytes) * 8 / dur / 1000))
    }
    print("max frame       \(stats.maxFrame) bytes")
    if !stats.keyIntervals.isEmpty {
        print(String(format: "keyframe every  %.2f s", stats.keyIntervals.reduce(0, +) / Double(stats.keyIntervals.count)))
    }
    if !stats.gaps.isEmpty {
        let sorted = stats.gaps.sorted()
        print(String(format: "frame gap ms    median %.1f  p95 %.1f  max %.1f",
                     sorted[sorted.count / 2] * 1000, sorted[sorted.count * 95 / 100] * 1000, sorted.last! * 1000))
    }
    try? stats.out?.close()
    tunnel?.stop()
    exit(0)
}

dispatchMain()
