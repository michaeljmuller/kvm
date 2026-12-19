import AppKit

/// AppKit drops the keyUp of a key released while Command is down. Pass it on, so the
/// remote machine does not see a stuck key.
final class KVMApplication: NSApplication {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyUp, event.modifierFlags.contains(.command),
           let responder = keyWindow?.firstResponder as? VideoView {
            responder.keyUp(with: event)
            return
        }
        super.sendEvent(event)
    }
}

let app = KVMApplication.shared
app.setActivationPolicy(.regular)
MainActor.assumeIsolated {
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
