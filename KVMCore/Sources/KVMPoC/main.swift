// KVMPoC: proof-of-concept window. Shows the Direct H.264 stream and can send one key.
//
// usage: KVM_PASSWORD=... swift run KVMPoC <host> [h264_bitrate_kbps] [h264_gop]
import AppKit
import AVFoundation
import KVMCore

final class VideoView: NSView {
    let displayLayer = AVSampleBufferDisplayLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        displayLayer.videoGravity = .resizeAspect
        displayLayer.magnificationFilter = .nearest
        displayLayer.backgroundColor = NSColor.black.cgColor
        layer = displayLayer
    }

    required init?(coder: NSCoder) { fatalError() }

    func enqueue(_ sample: CMSampleBuffer) {
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let host: String
    let password: String
    let bitrate: String?
    let gop: String?
    var window: NSWindow!
    let view = VideoView(frame: NSRect(x: 0, y: 0, width: 960, height: 540))
    var client: DeviceClient!
    var hid: HIDSocket!
    var media: MediaStream!
    let depack = H264Depacketizer()
    var dims = CMVideoDimensions(width: 0, height: 0)
    var actualPixels = true
    var frames = 0

    init(host: String, password: String, bitrate: String?, gop: String?) {
        self.host = host
        self.password = password
        self.bitrate = bitrate
        self.gop = gop
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "KVM PoC – \(host) – connecting"
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        connect()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.window.title = "KVM PoC – \(self.host) – \(self.dims.width)x\(self.dims.height) – \(self.frames) fps"
            self.frames = 0
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        appItem.submenu!.addItem(withTitle: "Quit KVM PoC", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(appItem)

        let viewItem = NSMenuItem()
        viewItem.submenu = NSMenu(title: "View")
        viewItem.submenu!.addItem(withTitle: "Actual Pixels", action: #selector(setActualPixels), keyEquivalent: "1")
        viewItem.submenu!.addItem(withTitle: "Point Size", action: #selector(setPointSize), keyEquivalent: "2")
        main.addItem(viewItem)

        let testItem = NSMenuItem()
        testItem.submenu = NSMenu(title: "Test")
        testItem.submenu!.addItem(withTitle: "Send Key A", action: #selector(sendKeyA), keyEquivalent: "a")
        testItem.submenu!.items.last!.keyEquivalentModifierMask = [.command, .control]
        testItem.submenu!.addItem(withTitle: "Request Keyframe", action: #selector(requestKeyframe), keyEquivalent: "k")
        testItem.submenu!.items.last!.keyEquivalentModifierMask = [.command, .control]
        main.addItem(testItem)
        NSApp.mainMenu = main
    }

    func connect() {
        do { client = try DeviceClient(host: host) } catch {
            window.title = "KVM PoC – \(error)"
            return
        }
        hid = HIDSocket(client: client)
        media = MediaStream(client: client)
        Task { @MainActor in
            do {
                try await client.login(user: ProcessInfo.processInfo.environment["KVM_USER"] ?? "admin", password: password)
                var params = ["video_format": "0"]
                if let bitrate { params["h264_bitrate"] = bitrate }
                if let gop { params["h264_gop"] = gop }
                try await client.setStreamerParams(params)
                hid.start()
                media.onFrame = { [weak self] key, data in
                    DispatchQueue.main.async { self?.handleFrame(key: key, data: data) }
                }
                media.onClose = { error in print("media closed: \(String(describing: error))") }
                media.start()
            } catch {
                window.title = "KVM PoC – \(host) – \(error)"
            }
        }
    }

    func handleFrame(key: Bool, data: Data) {
        do {
            guard let sample = try depack.sampleBuffer(annexB: data) else { return }
            frames += 1
            if let d = depack.dimensions, d.width != dims.width || d.height != dims.height {
                dims = d
                resizeWindow()
            }
            view.enqueue(sample)
        } catch {
            print("frame error: \(error)")
            media.requestKeyframe()
        }
    }

    func resizeWindow() {
        guard dims.width > 0 else { return }
        let scale = actualPixels ? (window.backingScaleFactor) : 1
        let size = NSSize(width: CGFloat(dims.width) / scale, height: CGFloat(dims.height) / scale)
        window.setContentSize(size)
        window.contentMinSize = size
        window.contentMaxSize = size
    }

    @objc func setActualPixels() { actualPixels = true; resizeWindow() }
    @objc func setPointSize() { actualPixels = false; resizeWindow() }
    @objc func requestKeyframe() { media.requestKeyframe() }

    @objc func sendKeyA() {
        hid.send(HIDMessage.key("KeyA", down: true))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [hid] in
            hid?.send(HIDMessage.key("KeyA", down: false))
        }
    }
}

let args = CommandLine.arguments
guard args.count >= 2, let password = ProcessInfo.processInfo.environment["KVM_PASSWORD"] else {
    print("usage: KVM_PASSWORD=... KVMPoC <host> [h264_bitrate_kbps] [h264_gop]")
    exit(2)
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate(host: args[1], password: password,
                           bitrate: args.count > 2 ? args[2] : nil, gop: args.count > 3 ? args[3] : nil)
app.delegate = delegate
app.run()
