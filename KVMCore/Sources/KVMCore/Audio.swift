import Foundation

/// The USB devices that the KVM presents to the remote machine (/api/system/otg_functions).
public struct USBFunctions: Equatable {
    /// USB endpoints that each function uses, from the device web page.
    static let endpoints = ["enable_keyboard": 1, "enable_mouse": 2, "enable_mic": 2, "enable_camera": 2,
                            "start_flash": 2, "start_cdrom": 2]
    /// The web page allows 9 or 10, depending on the processor of the device. 9 fits all.
    static let endpointLimit = 9

    public let enabled: Set<String>
    /// False while the device applies a change.
    public let settled: Bool
    public let error: String?

    public init(json: Data) throws {
        guard let top = try JSONSerialization.jsonObject(with: json) as? [String: Any],
              let result = top["result"] as? [String: Any], result["enable_mic"] is Bool
        else { throw KVMError.protocolError("this KVM has no setting for a USB microphone") }
        enabled = Set(result.filter { $0.value as? Bool == true }.keys)
        settled = !enabled.contains("applying") && result["ready"] as? Bool != false
        error = result["apply_error"].flatMap { $0 is NSNull ? nil : "\($0)" }
    }

    public var microphone: Bool { enabled.contains("enable_mic") }

    public var hasRoomForMicrophone: Bool {
        Self.endpoints.filter { enabled.contains($0.key) || $0.key == "enable_mic" }.values.reduce(0, +) <= Self.endpointLimit
    }
}

extension DeviceClient {
    public func usbFunctions() async throws -> USBFunctions {
        try USBFunctions(json: try await get("/api/system/otg_functions"))
    }

    /// Adds the USB microphone to the remote machine or removes it, and waits for the result.
    public func setUSBMicrophone(_ on: Bool) async throws {
        try await post("/api/system/otg_functions", query: ["enable_mic": on ? "true" : "false"])
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(500))
            let usb = try await usbFunctions()
            guard usb.settled else { continue }
            if let error = usb.error { throw KVMError.protocolError(error) }
            if usb.microphone == on { return }
        }
        throw KVMError.protocolError("the KVM did not change its USB devices")
    }
}

/// Signaling for a WebRTC session that carries only audio (/pion/ws). The messages are JSON
/// text. `sdp` is the base64 form of a JSON session description.
public final class AudioSocket: @unchecked Sendable {
    /// Both callbacks run on the main queue.
    public var onMessage: (([String: Any]) -> Void)?
    public var onClose: ((Error) -> Void)?

    private let client: DeviceClient
    private var task: URLSessionWebSocketTask?
    private var pingTimer: DispatchSourceTimer?

    public init(client: DeviceClient) {
        self.client = client
    }

    static func config(speaker: Bool, mic: Bool) -> [String: Any] {
        ["type": "config", "video": false, "speaker": speaker, "mic": mic, "hid": false, "offerer": true]
    }

    public func start(speaker: Bool, mic: Bool) {
        let task = client.webSocket("/pion/ws")
        self.task = task
        task.resume()
        receive(task)
        send(Self.config(speaker: speaker, mic: mic))
        // Signaling is silent after the start. Pings keep the socket from timing out.
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in self?.task?.sendPing { _ in } }
        timer.resume()
        pingTimer = timer
    }

    public func stop() {
        pingTimer?.cancel()
        pingTimer = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    public func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        task?.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.task === task else { return }
                switch result {
                case let .failure(error):
                    self.stop()
                    self.onClose?(error)
                    return
                case let .success(.string(text)):
                    if let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                        self.onMessage?(obj)
                    }
                default:
                    break
                }
                self.receive(task)
            }
        }
    }
}
