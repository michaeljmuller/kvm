import Foundation

/// Binary HID messages for /api/ws, byte-for-byte as the device web UI sends them.
public enum HIDMessage {
    /// key names are kvmd/Web key codes: "KeyA", "ControlLeft", "MetaLeft", "Enter", ...
    public static func key(_ name: String, down: Bool) -> Data {
        Data([0x01, down ? 1 : 0]) + Data(name.utf8)
    }

    /// button: "left", "right", "middle", "up", "down"
    public static func mouseButton(_ name: String, down: Bool) -> Data {
        Data([0x02, down ? 1 : 0]) + Data(name.utf8)
    }

    /// Absolute position; x and y are in -32768...32767 across the remote screen.
    public static func mouseMove(x: Int16, y: Int16) -> Data {
        let ux = UInt16(bitPattern: x), uy = UInt16(bitPattern: y)
        return Data([0x03, UInt8(ux >> 8), UInt8(ux & 0xFF), UInt8(uy >> 8), UInt8(uy & 0xFF)])
    }

    public static func mouseRelative(_ deltas: [(x: Int8, y: Int8)], squash: Bool = true) -> Data {
        deltaMessage(0x04, deltas, squash: squash)
    }

    public static func mouseWheel(x: Int8, y: Int8) -> Data {
        deltaMessage(0x05, [(x, y)], squash: false)
    }

    private static func deltaMessage(_ type: UInt8, _ deltas: [(x: Int8, y: Int8)], squash: Bool) -> Data {
        var d = Data([type, squash ? 1 : 0])
        for delta in deltas {
            d.append(UInt8(bitPattern: delta.x))
            d.append(UInt8(bitPattern: delta.y))
        }
        return d
    }

    /// Map a position in 0..<size to the device's -32768...32767 range.
    public static func scale(_ value: Double, size: Double) -> Int16 {
        guard size > 0 else { return 0 }
        let v = (value / size * 65535 - 32768).rounded()
        return Int16(max(-32768, min(32767, v)))
    }
}

/// The /api/ws session: carries HID input and the device state events.
/// The device only runs its video encoder while a client holds this socket open.
public final class HIDSocket: @unchecked Sendable {
    public var onEvent: ((_ type: String, _ event: [String: Any]) -> Void)?
    public var onClose: ((Error?) -> Void)?

    private let client: DeviceClient
    private var task: URLSessionWebSocketTask?
    private var pingTimer: DispatchSourceTimer?

    public init(client: DeviceClient) {
        self.client = client
    }

    public func start() {
        let task = client.webSocket("/api/ws")
        self.task = task
        task.resume()
        receive(task)
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            self?.task?.send(.string(#"{"event_type":"ping","event":{}}"#)) { _ in }
        }
        timer.resume()
        pingTimer = timer
    }

    public func stop() {
        pingTimer?.cancel()
        pingTimer = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    public func send(_ message: Data) {
        task?.send(.data(message)) { _ in }
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self, self.task === task else { return }
            switch result {
            case let .failure(error):
                self.stop()
                self.onClose?(error)
                return
            case let .success(.string(text)):
                if let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                   let type = obj["event_type"] as? String {
                    self.onEvent?(type, obj["event"] as? [String: Any] ?? [:])
                }
            default:
                break
            }
            self.receive(task)
        }
    }
}
