import AppKit
import AVFoundation
import KVMCore
import OSLog

/// One window and one connection per device. Menu actions with no target reach the
/// controller of the key window through the responder chain.
@MainActor
final class DeviceWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let deviceID: UUID
    let session = Session()
    let videoView = VideoView(frame: NSRect(x: 0, y: 0, width: 960, height: 540))
    var onClose: ((DeviceWindowController) -> Void)?
    /// Called when the password is missing, to open the device in Settings.
    var onNeedsSettings: ((UUID) -> Void)?
    private var statsTimer: Timer?
    private var fps = 0
    /// An SSH password or passphrase typed in but not saved, kept while the window is open.
    private var typedSSHSecret: String?
    private var audio: AudioLink?
    /// Saved, because the title uses it each second.
    private var speakersConnected = true
    private var audioRetry: Task<Void, Never>?
    /// The connection that the microphone was switched on for. A new connection has a new
    /// client, so the microphone never comes back on its own.
    private var micClient: DeviceClient?
    /// A microphone question or a change of the USB devices is in progress.
    private var micBusy = false
    /// The connection that the remote display was checked for.
    private var edidClient: DeviceClient?
    /// The preset that the KVM did not accept, to tell about it only once.
    private var edidFailure: String?
    private let edidLog = Logger(subsystem: "org.themullers.kvm", category: "edid")

    var device: Device? { DeviceStore.shared.device(deviceID) }
    private var name: String { device?.displayName ?? "KVM" }

    init(deviceID: UUID) {
        self.deviceID = deviceID
        let window = NSWindow(contentRect: videoView.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentView = videoView
        window.delegate = self
        let frameName = "RemoteScreen.\(deviceID.uuidString)"
        if !window.setFrameUsingName(frameName) { window.center() }
        window.setFrameAutosaveName(frameName)
        window.makeFirstResponder(videoView)
        videoView.hidePointer = Prefs.hidePointer
        videoView.send = { [weak self] in self?.session.send($0) }

        session.onSample = { [weak self] in self?.videoView.enqueue($0) }
        session.onDimensions = { [weak self] d in
            self?.videoView.dimensions = d
            self?.fitWindow()
        }
        session.onState = { [weak self] in self?.stateChanged($0) }
        session.verifyCertificate = { [weak self] fp, stored in await self?.askTrust(fp, stored) ?? false }
        session.onFingerprintAccepted = { DeviceStore.shared.setFingerprint($0, for: deviceID) }
        session.askSSHSecret = { [weak self] settings, retry in await self?.askSSHSecret(settings, retry) }
        session.verifySSHHostKey = { [weak self] fp, stored in await self?.askHostKey(fp, stored) ?? false }
        session.onSSHHostKeyAccepted = { [weak self] in self?.hostKeyAccepted($0) }
        session.onSSHLogin = { [weak self] settings in self?.sshLoginWorked(settings) }

        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fps = self.session.takeFrameCount()
                self.updateTitle()
            }
        }
        stateChanged(.idle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Stop the connection without the callbacks that update the window.
    func shutdown() {
        statsTimer?.invalidate()
        videoView.releaseAllKeys()
        session.onState = nil
        session.disconnect()
        updateAudio()
    }

    func windowWillClose(_ notification: Notification) {
        shutdown()
        onClose?(self)
    }

    // MARK: Connection

    @objc func connect() {
        showWindow(nil)
        guard let device, !device.host.isEmpty, let password = Keychain.password(for: deviceID) else {
            onNeedsSettings?(deviceID)
            return
        }
        DeviceStore.shared.lastID = deviceID
        session.connect(.init(host: device.host, user: device.user, password: password,
                              pinnedFingerprint: device.fingerprint, ssh: sshSettings(device)))
    }

    private func sshSettings(_ d: Device) -> SSHSettings? {
        guard d.tunnels else { return nil }
        let saved = d.sshSaveSecret ? Keychain.sshSecret(for: deviceID) : typedSSHSecret
        return SSHSettings(host: d.sshHost, port: d.sshPort, user: d.sshLogin,
                           auth: d.sshAuth == .password ? .password : .key(path: d.sshKeyPath),
                           secret: saved.flatMap { $0.isEmpty ? nil : $0 }, hostKey: d.sshHostKey)
    }

    private func hostKeyAccepted(_ key: String) {
        guard var d = device else { return }
        d.sshHostKey = key
        DeviceStore.shared.save(d)
    }

    private func sshLoginWorked(_ settings: SSHSettings) {
        guard let d = device else { return }
        if d.sshSaveSecret {
            if settings.secret != Keychain.sshSecret(for: deviceID) { Keychain.setSSHSecret(settings.secret, for: deviceID) }
        } else {
            typedSSHSecret = settings.secret
        }
    }

    /// Asks for the SSH password or key passphrase, with the option to save it.
    private func askSSHSecret(_ settings: SSHSettings, _ retry: Bool) async -> String? {
        guard let window, var d = device else { return nil }
        let alert = NSAlert()
        switch settings.auth {
        case .password:
            alert.messageText = retry ? "The SSH password was not accepted" : "SSH password for \(name)"
            alert.informativeText = "Password for \(settings.user)@\(settings.host):"
        case let .key(path):
            alert.messageText = retry ? "The passphrase was not accepted" : "Key passphrase for \(name)"
            alert.informativeText = "Passphrase for the SSH key \(path):"
        }
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Save in Keychain"
        alert.suppressionButton?.state = d.sshSaveSecret ? .on : .off
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
        let save = alert.suppressionButton?.state == .on
        if save != d.sshSaveSecret {
            d.sshSaveSecret = save
            DeviceStore.shared.save(d)
            if !save { Keychain.setSSHSecret(nil, for: deviceID) }
        }
        return field.stringValue
    }

    private func askHostKey(_ fingerprint: String, _ stored: String?) async -> Bool {
        guard let window, let d = device else { return false }
        let alert = NSAlert()
        if stored == nil {
            alert.messageText = "Trust the SSH server \(d.sshHost)?"
            alert.informativeText = "This is the first SSH connection for \(name). The host key fingerprint is:\n\n\(fingerprint)\n\nThe app remembers it and warns if it changes. On the server, ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub prints it."
            alert.alertStyle = .informational
        } else {
            alert.messageText = "The SSH host key of \(d.sshHost) changed"
            alert.informativeText = "This happens after the server was reinstalled, but it can also mean that another computer answers at this address. Stored fingerprint:\n\n\(stored!)\n\nNew fingerprint:\n\n\(fingerprint)"
            alert.alertStyle = .warning
        }
        alert.addButton(withTitle: "Trust")
        alert.addButton(withTitle: "Cancel")
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    @objc func disconnect() {
        videoView.releaseAllKeys()
        session.disconnect()
    }

    @objc func toggleSSH() {
        guard var d = device else { return }
        d.useSSH.toggle()
        DeviceStore.shared.save(d)
        if session.state != .idle { connect() }
    }

    private func stateChanged(_ state: Session.State) {
        videoView.streaming = state == .streaming
        switch state {
        case .idle: videoView.setStatus("Not connected")
        case .connecting: videoView.setStatus("Connecting to \(name)…")
        case .streaming: break
        case .noSignal: videoView.setStatus("No HDMI signal")
        case let .failed(msg, retrying):
            let next = retrying ? "Trying again…" : "Choose Connection > Connect to try again."
            videoView.setStatus("Cannot connect to \(name)\n\n\(msg)\n\n\(next)")
        }
        updateAudio()
        updateTitle()
        if state == .streaming || state == .noSignal { applyRemoteDisplay() }
    }

    private func updateTitle() {
        guard let window else { return }
        var audioStatus = micOn ? ", microphone on" : ""
        if audio?.speaker == true, !speakersConnected {
            audioStatus += ", speakers not connected"
        }
        if session.state == .streaming {
            let d = session.dimensions
            let via = session.route == .ssh ? " via SSH" : ""
            window.title = "\(name)\(via) — \(d.width)×\(d.height), \(fps) fps\(audioStatus)"
        } else {
            window.title = name + audioStatus
        }
    }

    private func askTrust(_ fingerprint: String, _ stored: String?) async -> Bool {
        guard let window else { return false }
        let alert = NSAlert()
        let pretty = stride(from: 0, to: fingerprint.count, by: 2).map {
            let i = fingerprint.index(fingerprint.startIndex, offsetBy: $0)
            return String(fingerprint[i..<fingerprint.index(i, offsetBy: 2)])
        }.joined(separator: ":")
        if stored == nil {
            alert.messageText = "Trust the certificate of \(name)?"
            alert.informativeText = "This is the first connection to this KVM. Its SHA-256 fingerprint is:\n\n\(pretty)\n\nThe app remembers it and warns if it changes."
            alert.alertStyle = .informational
        } else {
            alert.messageText = "The certificate of \(name) changed"
            alert.informativeText = "This happens after a firmware reset or a new certificate, but it can also mean that another KVM answers at this address. New fingerprint:\n\n\(pretty)"
            alert.alertStyle = .warning
        }
        alert.addButton(withTitle: "Trust")
        alert.addButton(withTitle: "Cancel")
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    // MARK: Audio

    /// The client of a direct connection. WebRTC uses UDP, which the SSH tunnel cannot carry.
    private var audioClient: DeviceClient? { session.route == .direct ? session.client : nil }

    private var micOn: Bool { micClient != nil && micClient === audioClient }

    /// Starts, restarts or stops the audio to match the connection and the menu choices.
    func updateAudio() {
        if !micOn { micClient = nil }
        let speaker = device?.speaker ?? false
        if let audio, audio.client === audioClient, audio.speaker == speaker, audio.mic == micOn,
           !micOn || audio.micName == Prefs.microphone { return }
        audioRetry?.cancel()
        audioRetry = nil
        audio?.stop()
        audio = nil
        guard let client = audioClient, speaker || micOn else { return }
        let link = AudioLink(client: client, speaker: speaker, mic: micOn, micName: Prefs.microphone, host: videoView)
        link.onFailure = { [weak self] in self?.audioFailed($0) }
        checkSpeakers()
        link.setOutput(Prefs.speakers?.uid)
        audio = link
        link.start()
    }

    private func checkSpeakers() {
        speakersConnected = Prefs.speakers.map { Speakers.find($0.uid) != nil } ?? true
    }

    /// The chosen sound output changed, or a device was connected or disconnected.
    func updateOutput() {
        checkSpeakers()
        audio?.setOutput(Prefs.speakers?.uid)
        updateTitle()
    }

    private func audioFailed(_ failure: AudioLink.Failure) {
        audio = nil
        switch failure {
        case .connection:
            audioRetry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.updateAudio()
            }
        case .microphone:
            micClient = nil
            updateAudio()
            updateTitle()
            Task {
                await showAlert(Prefs.microphone.map { "\"\($0)\" is not available" } ?? "The Mac microphone is not available",
                                "The microphone is now off. Connect the microphone, or choose another one in Audio > Microphone. Keep the window of the KVM visible while you turn the microphone on.")
            }
        }
    }

    @objc func toggleSpeaker() {
        guard var d = device else { return }
        d.speaker.toggle()
        DeviceStore.shared.save(d)
        updateAudio()
    }

    @objc func toggleMicrophone() {
        if micOn {
            micClient = nil
            updateAudio()
            updateTitle()
            return
        }
        changeMicrophone { [self] client in
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                await showAlert("KVM cannot use the microphone",
                                "Allow KVM in System Settings > Privacy & Security > Microphone.")
                return
            }
            let usb = try await client.usbFunctions()
            if !usb.microphone {
                guard usb.hasRoomForMicrophone else {
                    await showAlert("The KVM has no room for a USB microphone",
                                    "It presents too many USB devices to the remote machine. Turn one off on the web page of the KVM, for example the camera or the virtual drive.")
                    return
                }
                guard await confirm("Add a USB microphone to the remote machine?",
                                    "The remote machine will see a new USB device. If an organization manages that machine, its rules can forbid this. The keyboard and mouse can stop for a moment.\n\nThe USB microphone stays after you disconnect. To remove it, choose Audio > Remove USB Microphone from Remote Machine.",
                                    button: "Add Microphone"), client === audioClient else { return }
                videoView.releaseAllKeys()
                try await client.setUSBMicrophone(true)
            }
            guard client === audioClient else { return }
            micClient = client
            updateAudio()
            updateTitle()
        }
    }

    @objc func removeUSBMicrophone() {
        changeMicrophone { [self] client in
            guard try await client.usbFunctions().microphone else {
                await showAlert("There is no USB microphone to remove",
                                "The KVM does not present a USB microphone to the remote machine.")
                return
            }
            guard await confirm("Remove the USB microphone from the remote machine?",
                                "This also stops the microphone for other people who use this KVM. The keyboard and mouse can stop for a moment.",
                                button: "Remove"), client === session.client, session.route != nil else { return }
            micClient = nil
            updateAudio()
            updateTitle()
            videoView.releaseAllKeys()
            try await client.setUSBMicrophone(false)
        }
    }

    /// Runs one microphone change at a time and shows its error.
    private func changeMicrophone(_ change: @escaping @MainActor (DeviceClient) async throws -> Void) {
        guard !micBusy, session.route != nil, let client = session.client else { return }
        micBusy = true
        Task {
            do {
                try await change(client)
            } catch {
                await showAlert("The microphone change failed", "\(error)")
            }
            micBusy = false
        }
    }

    private func showAlert(_ message: String, _ info: String) async {
        guard let window, window.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        _ = await alert.beginSheetModal(for: window)
    }

    private func confirm(_ message: String, _ info: String, button: String) async -> Bool {
        guard let window, window.isVisible else { return false }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    // MARK: Remote display

    /// Once for each connection: sends the EDID chosen in Settings if the KVM presents another one.
    private func applyRemoteDisplay() {
        guard let client = session.client, client !== edidClient else { return }
        edidClient = client
        guard let id = device?.remoteDisplay else { return }
        guard let preset = EDID.presets.first(where: { $0.id == id }) else {
            edidLog.error("Unknown EDID preset \(id, privacy: .public)")
            return
        }
        Task {
            do {
                guard try await client.edid() != preset.edid, client === session.client else { return }
                edidLog.info("Sending the EDID \(id, privacy: .public)")
                videoView.releaseAllKeys()
                try await client.setEDID(preset.edid)
                edidFailure = nil
            } catch {
                edidLog.error("The EDID change failed: \(String(describing: error), privacy: .public)")
                // Tell once for each choice, not again at each reconnection.
                guard edidFailure != id else { return }
                edidFailure = id
                await showAlert("The remote display was not changed",
                                "The KVM did not accept \(preset.title). The choice is in Settings.\n\n\(error)")
            }
        }
    }

    // MARK: Window size

    /// Lock the window to the remote screen size at the chosen scale, or smaller if the
    /// window does not fit on the Mac screen at that scale.
    func fitWindow() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let d = session.dimensions
        guard d.width > 0 else { return }
        let pixels = NSSize(width: Int(d.width), height: Int(d.height))
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame
        let titleBar = window.frame.height - window.contentLayoutRect.height
        let available = visible.map { NSSize(width: $0.width, height: $0.height - titleBar) } ?? pixels
        let size = WindowFit.contentSize(pixels: pixels,
                                         pointsPerPixel: Prefs.pixelForPixel ? 1 / window.backingScaleFactor : 1,
                                         available: available)
        let old = window.frame
        window.contentMinSize = size
        window.contentMaxSize = size
        window.setContentSize(size)
        var frame = window.frame
        frame.origin.y = old.maxY - frame.height
        // Keep the position from before, unless a new size can push the window off the screen.
        if let visible, frame.size != old.size { frame = WindowFit.moved(frame, into: visible) }
        window.setFrame(frame, display: true)
        videoView.needsLayout = true
    }

    /// A display was connected, removed or changed.
    @objc private func screensChanged() {
        fitWindow()
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        window?.contentMinSize = NSSize(width: 100, height: 100)
        window?.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        fitWindow()
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        fitWindow()
    }

    // MARK: Input

    @objc func pasteAsKeystrokes() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty,
              let client = session.client else { return }
        if text.count > 2000 {
            let alert = NSAlert()
            alert.messageText = "Type \(text.count) characters on the remote machine?"
            alert.informativeText = "Typing a long text takes some time."
            alert.addButton(withTitle: "Type")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        videoView.releaseAllKeys()
        Task {
            do { try await client.typeText(text) } catch { NSSound.beep() }
        }
    }

    @objc func sendControlAltDelete() {
        videoView.sendChord(["ControlLeft", "AltLeft", "Delete"])
    }

    @objc func releaseAllKeys() { videoView.releaseAllKeys() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(disconnect): return session.state != .idle
        case #selector(pasteAsKeystrokes): return session.state == .streaming
        // Also without a signal, because a key press can wake the remote machine.
        case #selector(sendControlAltDelete): return session.state == .streaming || session.state == .noSignal
        case #selector(toggleSpeaker):
            item.state = device?.speaker == true ? .on : .off
            item.toolTip = device?.tunnels == true ? "Sound does not work through the SSH tunnel." : nil
            return device?.tunnels == false
        case #selector(toggleMicrophone):
            item.state = micOn ? .on : .off
            item.toolTip = device?.tunnels == true ? "The microphone does not work through the SSH tunnel." : nil
            return audioClient != nil && !micBusy
        case #selector(removeUSBMicrophone): return session.route != nil && session.client != nil && !micBusy
        case #selector(toggleSSH):
            item.state = device?.useSSH == true ? .on : .off
            return !(device?.sshHost.isEmpty ?? true)
        default: return true
        }
    }
}
