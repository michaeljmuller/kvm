import Foundation

/// macOS virtual key codes (kVK_*) to kvmd key names (Web KeyboardEvent.code values).
/// Keys are mapped by physical position, so the remote machine's layout decides the character.
public enum KeyMap {
    public static let names: [UInt16: String] = [
        0: "KeyA", 1: "KeyS", 2: "KeyD", 3: "KeyF", 4: "KeyH", 5: "KeyG", 6: "KeyZ", 7: "KeyX",
        8: "KeyC", 9: "KeyV", 10: "IntlBackslash", 11: "KeyB", 12: "KeyQ", 13: "KeyW", 14: "KeyE",
        15: "KeyR", 16: "KeyY", 17: "KeyT", 18: "Digit1", 19: "Digit2", 20: "Digit3", 21: "Digit4",
        22: "Digit6", 23: "Digit5", 24: "Equal", 25: "Digit9", 26: "Digit7", 27: "Minus", 28: "Digit8",
        29: "Digit0", 30: "BracketRight", 31: "KeyO", 32: "KeyU", 33: "BracketLeft", 34: "KeyI",
        35: "KeyP", 36: "Enter", 37: "KeyL", 38: "KeyJ", 39: "Quote", 40: "KeyK", 41: "Semicolon",
        42: "Backslash", 43: "Comma", 44: "Slash", 45: "KeyN", 46: "KeyM", 47: "Period", 48: "Tab",
        49: "Space", 50: "Backquote", 51: "Backspace", 53: "Escape",
        54: "MetaRight", 55: "MetaLeft", 56: "ShiftLeft", 57: "CapsLock", 58: "AltLeft",
        59: "ControlLeft", 60: "ShiftRight", 61: "AltRight", 62: "ControlRight",
        65: "NumpadDecimal", 67: "NumpadMultiply", 69: "NumpadAdd", 71: "NumLock",
        75: "NumpadDivide", 76: "NumpadEnter", 78: "NumpadSubtract", 81: "Equal",
        82: "Numpad0", 83: "Numpad1", 84: "Numpad2", 85: "Numpad3", 86: "Numpad4", 87: "Numpad5",
        88: "Numpad6", 89: "Numpad7", 91: "Numpad8", 92: "Numpad9", 93: "IntlYen", 94: "IntlRo",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11", 109: "F10",
        110: "ContextMenu", 111: "F12", 118: "F4", 120: "F2", 122: "F1",
        // F13-F15 sit where a PC keyboard has Print Screen, Scroll Lock and Pause.
        105: "PrintScreen", 107: "ScrollLock", 113: "Pause",
        114: "Insert", 115: "Home", 116: "PageUp", 117: "Delete", 119: "End", 121: "PageDown",
        123: "ArrowLeft", 124: "ArrowRight", 125: "ArrowDown", 126: "ArrowUp",
    ]

    public static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62]
    public static let commandKeyCodes: Set<UInt16> = [54, 55]
}

/// Tracks which keys the remote machine has seen pressed and decides what to send.
///
/// A Command (Meta) press on its own is held back. It is sent only when another key or a
/// mouse button follows while the window has focus. This stops Command-Tab and other
/// shortcuts that macOS handles from reaching the remote machine as a Windows key press.
/// A lone Command press and release becomes a Meta tap, but only if the caller confirms
/// that macOS did not take a key in between (see `metaUp`).
public final class KeyboardState {
    public var send: (Data) -> Void
    public private(set) var pressed: [String] = []
    public private(set) var pendingMeta: (name: String, time: TimeInterval)?

    public init(send: @escaping (Data) -> Void) {
        self.send = send
    }

    public func keyDown(_ name: String) {
        flushPending()
        guard !pressed.contains(name) else { return }
        pressed.append(name)
        send(HIDMessage.key(name, down: true))
    }

    public func keyUp(_ name: String) {
        guard let i = pressed.firstIndex(of: name) else { return }
        pressed.remove(at: i)
        send(HIDMessage.key(name, down: false))
    }

    public func metaDown(_ name: String, at time: TimeInterval) {
        if pressed.contains(name) || pendingMeta != nil { return }
        pendingMeta = (name, time)
    }

    /// Returns true when the press was a lone tap. The caller then decides, after a short
    /// delay, whether to call `tap` (the app still has focus and macOS took no key).
    public func metaUp(_ name: String) -> Bool {
        if let pending = pendingMeta, pending.name == name {
            pendingMeta = nil
            return true
        }
        keyUp(name)
        return false
    }

    public func tap(_ name: String) {
        send(HIDMessage.key(name, down: true))
        send(HIDMessage.key(name, down: false))
    }

    /// Release all keys, then press the given keys in order and release them in reverse order.
    public func chord(_ names: [String]) {
        releaseAll()
        names.forEach(keyDown)
        names.reversed().forEach(keyUp)
    }

    /// Send a held-back Meta press. Called before any key or mouse button.
    public func flushPending() {
        guard let pending = pendingMeta else { return }
        pendingMeta = nil
        pressed.append(pending.name)
        send(HIDMessage.key(pending.name, down: true))
    }

    /// Forget a held-back Meta press, for example when Command starts an app shortcut.
    public func cancelPending() {
        pendingMeta = nil
    }

    /// Forget a held-back Meta press and release every key the remote machine sees as down.
    /// Called when the window loses focus.
    public func releaseAll() {
        pendingMeta = nil
        for name in pressed.reversed() {
            send(HIDMessage.key(name, down: false))
        }
        pressed.removeAll()
    }

    /// Release every key except modifiers. AppKit sends no keyUp for a key released while
    /// Command is down, so the app calls this when Command goes up.
    public func releaseNonModifiers() {
        let modifierNames = Set(KeyMap.modifierKeyCodes.compactMap { KeyMap.names[$0] })
        for name in pressed.reversed() where !modifierNames.contains(name) {
            keyUp(name)
        }
    }
}
