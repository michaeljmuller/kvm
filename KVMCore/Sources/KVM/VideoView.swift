import AppKit
import AVFoundation
import KVMCore

/// Shows the remote screen and turns keyboard and mouse events into HID messages.
final class VideoView: NSView {
    let displayLayer = AVSampleBufferDisplayLayer()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var keyboard = KeyboardState { [weak self] in self?.send?($0) }

    var send: ((Data) -> Void)?
    var hidePointer = true { didSet { window?.invalidateCursorRects(for: self) } }
    var streaming = false {
        didSet {
            statusLabel.isHidden = streaming
            if !streaming { displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil) }
            window?.invalidateCursorRects(for: self)
        }
    }
    var dimensions = CMVideoDimensions(width: 0, height: 0) { didSet { needsLayout = true } }

    private var pendingMove: (x: Int16, y: Int16)?
    private var sentMove: (x: Int16, y: Int16)?
    private var link: CADisplayLink?
    private var scrollAccumulator = CGPoint.zero
    private var focusGeneration = 0
    private static let blankCursor = NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(displayLayer)
        // The background is always black, so the text needs the dark appearance colors.
        appearance = NSAppearance(named: .darkAqua)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: 15)
        statusLabel.alignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(statusLabel)
        // Keep the text above the video layer, which AppKit can otherwise put on top.
        statusLabel.wantsLayer = true
        statusLabel.layer?.zPosition = 1
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setStatus(_ text: String) {
        statusLabel.stringValue = text
    }

    func enqueue(_ sample: CMSampleBuffer) {
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
    }

    // MARK: Layout

    /// The part of the view that shows the picture (letterboxed in full screen).
    var videoRect: CGRect {
        guard dimensions.width > 0, dimensions.height > 0 else { return bounds }
        return AVMakeRect(aspectRatio: CGSize(width: Int(dimensions.width), height: Int(dimensions.height)),
                          insideRect: bounds)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
        // Whole-number scales copy pixels exactly; other scales (full screen) are smoothed.
        let backing = window?.backingScaleFactor ?? 2
        let scale = videoRect.width * backing / CGFloat(max(1, dimensions.width))
        let whole = abs(scale - scale.rounded()) < 0.01
        displayLayer.magnificationFilter = whole ? .nearest : .linear
        displayLayer.minificationFilter = whole ? .nearest : .linear
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard let window else { return }
        let link = displayLink(target: self, selector: #selector(displayTick))
        link.add(to: .main, forMode: .common)
        self.link = link
        NotificationCenter.default.addObserver(self, selector: #selector(focusLost),
                                               name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(focusLost),
                                               name: NSApplication.didResignActiveNotification, object: nil)
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func resetCursorRects() {
        if hidePointer, streaming { addCursorRect(videoRect, cursor: Self.blankCursor) }
    }

    /// Cursor rects alone miss a fast entry into the window, so the cursor is also set on
    /// cursor updates and on every move.
    private func updateCursor(_ event: NSEvent) {
        let inside = videoRect.contains(convert(event.locationInWindow, from: nil))
        if hidePointer, streaming, inside {
            Self.blankCursor.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(event)
    }

    // MARK: Keyboard

    override var acceptsFirstResponder: Bool { true }

    @objc private func focusLost() {
        focusGeneration += 1
        keyboard.releaseAll()
    }

    func releaseAllKeys() {
        keyboard.releaseAll()
    }

    func sendChord(_ names: [String]) {
        keyboard.chord(names)
    }

    /// Shortcuts that stay with the Mac: Command-Q, -W, -H, -M, -comma, and any
    /// Command-Control chord. Everything else goes to the remote machine.
    static func isAppShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        if flags == [.command, .control] { return true }
        guard flags == [.command] else { return false }
        return ["q", "w", "h", "m", ","].contains(event.charactersIgnoringModifiers?.lowercased() ?? "")
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true, window?.firstResponder === self else { return false }
        if Self.isAppShortcut(event) {
            keyboard.cancelPending()
            return false
        }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard !event.isARepeat, let name = KeyMap.names[event.keyCode] else { return }
        keyboard.keyDown(name)
    }

    override func keyUp(with event: NSEvent) {
        guard let name = KeyMap.names[event.keyCode] else { return }
        keyboard.keyUp(name)
    }

    override func flagsChanged(with event: NSEvent) {
        let code = event.keyCode
        guard let name = KeyMap.names[code] else { return }
        if code == 57 { // Caps Lock: each press toggles it, send one tap
            keyboard.tap(name)
            return
        }
        let down = Self.isDown(code, event.modifierFlags)
        if KeyMap.commandKeyCodes.contains(code) {
            if down {
                keyboard.metaDown(name, at: ProcessInfo.processInfo.systemUptime)
            } else {
                // AppKit sends no keyUp for keys released while Command was down.
                keyboard.releaseNonModifiers()
                let downTime = keyboard.pendingMeta?.time
                if keyboard.metaUp(name), let downTime {
                    scheduleMetaTap(name, downTime: downTime)
                }
            }
        } else if down {
            keyboard.keyDown(name)
        } else {
            keyboard.keyUp(name)
        }
    }

    /// Device-dependent modifier bits from IOKit (NX_DEVICE*KEYMASK).
    private static func isDown(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
        let raw = flags.rawValue
        switch code {
        case 59: return raw & 0x0001 != 0
        case 62: return raw & 0x2000 != 0
        case 56: return raw & 0x0002 != 0
        case 60: return raw & 0x0004 != 0
        case 58: return raw & 0x0020 != 0
        case 61: return raw & 0x0040 != 0
        case 55: return raw & 0x0008 != 0
        case 54: return raw & 0x0010 != 0
        default: return false
        }
    }

    /// A lone Command press becomes a Windows-key tap, unless macOS took a key while
    /// Command was down (Command-Tab, Command-Space) or the window lost focus right after.
    private func scheduleMetaTap(_ name: String, downTime: TimeInterval) {
        let heldFor = ProcessInfo.processInfo.systemUptime - downTime
        let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        if sinceKey < heldFor { return }
        let gen = focusGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, gen == self.focusGeneration, NSApp.isActive, self.window?.isKeyWindow == true else { return }
            self.keyboard.tap(name)
        }
    }

    // MARK: Mouse

    private func remotePosition(_ event: NSEvent) -> (x: Int16, y: Int16) {
        let p = convert(event.locationInWindow, from: nil)
        let r = videoRect
        return (HIDMessage.scale(p.x - r.minX, size: r.width), HIDMessage.scale(r.maxY - p.y, size: r.height))
    }

    @objc private func displayTick() {
        guard let move = pendingMove else { return }
        pendingMove = nil
        if let sent = sentMove, sent == move { return }
        sentMove = move
        send?(HIDMessage.mouseMove(x: move.x, y: move.y))
    }

    private func moved(_ event: NSEvent) {
        guard streaming else { return }
        pendingMove = remotePosition(event)
    }

    private func button(_ event: NSEvent, _ name: String, down: Bool) {
        guard streaming else { return }
        if down {
            window?.makeFirstResponder(self)
            keyboard.flushPending()
        }
        // Send the position first, so the click lands where the pointer is.
        let pos = remotePosition(event)
        pendingMove = nil
        sentMove = pos
        send?(HIDMessage.mouseMove(x: pos.x, y: pos.y))
        send?(HIDMessage.mouseButton(name, down: down))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override func mouseMoved(with event: NSEvent) {
        updateCursor(event)
        // Without a button held, a pointer outside the picture is not sent. Otherwise the
        // remote pointer would rest on the screen edge after the Mac pointer leaves.
        guard videoRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        moved(event)
    }
    override func mouseDragged(with event: NSEvent) { moved(event) }
    override func rightMouseDragged(with event: NSEvent) { moved(event) }
    override func otherMouseDragged(with event: NSEvent) { moved(event) }
    override func mouseDown(with event: NSEvent) { button(event, "left", down: true) }
    override func mouseUp(with event: NSEvent) { button(event, "left", down: false) }
    override func rightMouseDown(with event: NSEvent) { button(event, "right", down: true) }
    override func rightMouseUp(with event: NSEvent) { button(event, "right", down: false) }

    private static func otherButtonName(_ event: NSEvent) -> String? {
        switch event.buttonNumber {
        case 2: return "middle"
        case 3: return "down" // back
        case 4: return "up" // forward
        default: return nil
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        if let name = Self.otherButtonName(event) { button(event, name, down: true) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if let name = Self.otherButtonName(event) { button(event, name, down: false) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard streaming else { return }
        // A trackpad sends many small deltas in points; a wheel sends whole lines.
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 12 : 1
        scrollAccumulator.x += event.scrollingDeltaX
        scrollAccumulator.y += event.scrollingDeltaY
        let dx = (scrollAccumulator.x / step).rounded(.towardZero)
        let dy = (scrollAccumulator.y / step).rounded(.towardZero)
        if event.phase == .ended || event.momentumPhase == .ended { scrollAccumulator = .zero }
        guard dx != 0 || dy != 0 else { return }
        scrollAccumulator.x -= dx * step
        scrollAccumulator.y -= dy * step
        let clamp = { (v: CGFloat) in Int8(max(-127, min(127, v))) }
        // macOS deltas already follow the "natural scrolling" setting; the HID wheel uses
        // positive for up, which matches a positive scrollingDeltaY.
        send?(HIDMessage.mouseWheel(x: clamp(-dx), y: clamp(dy)))
    }
}
