import Foundation

/// Direct H.264 stream from /api/media/ws.
///
/// Wire format (from the device web UI):
/// - server text: {"event_type":"media","event":{"video":{"h264":{"profile_level_id":"..."}}}}
/// - client text: {"event_type":"start","event":{"type":"video","format":"h264"}}
/// - server binary: [0x01, keyframe(0/1), Annex B H.264 ...]; [0xFF] answers a ping
/// - client binary: [0x00] is a ping, sent once a second; also asks for a keyframe
public final class MediaStream: @unchecked Sendable {
    public var onMedia: ((_ profileLevelID: String?) -> Void)?
    public var onFrame: ((_ keyframe: Bool, _ data: Data) -> Void)?
    public var onClose: ((Error?) -> Void)?

    private let client: DeviceClient
    private var task: URLSessionWebSocketTask?
    private var pingTimer: DispatchSourceTimer?
    private var missedPongs = 0
    private let queue = DispatchQueue(label: "kvm.media")

    public init(client: DeviceClient) {
        self.client = client
    }

    public func start() {
        let task = client.webSocket("/api/media/ws")
        self.task = task
        task.resume()
        receive(task)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.ping() }
        timer.resume()
        pingTimer = timer
    }

    public func stop() {
        pingTimer?.cancel()
        pingTimer = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    /// Ask the device for a fresh keyframe.
    public func requestKeyframe() {
        task?.send(.data(Data([0]))) { _ in }
    }

    private func ping() {
        missedPongs += 1
        if missedPongs >= 5 {
            finish(KVMError.protocolError("too many missed heartbeats"))
            return
        }
        task?.send(.data(Data([0]))) { _ in }
    }

    private func finish(_ error: Error?) {
        guard task != nil else { return }
        stop()
        onClose?(error)
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self, self.task === task else { return }
            switch result {
            case let .failure(error):
                self.queue.async { self.finish(error) }
                return
            case let .success(.string(text)):
                self.handleText(text)
            case let .success(.data(data)):
                self.handleBinary(data)
            case .success:
                break
            }
            self.receive(task)
        }
    }

    private func handleText(_ text: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              obj["event_type"] as? String == "media"
        else { return }
        let event = obj["event"] as? [String: Any]
        let video = event?["video"] as? [String: Any]
        let h264 = video?["h264"] as? [String: Any]
        onMedia?(h264?["profile_level_id"] as? String)
        if h264 != nil {
            let start = #"{"event_type":"start","event":{"type":"video","format":"h264"}}"#
            task?.send(.string(start)) { _ in }
        }
    }

    private func handleBinary(_ data: Data) {
        guard let first = data.first else { return }
        switch first {
        case 0xFF:
            queue.async { self.missedPongs = 0 }
        case 0x01 where data.count > 2:
            let key = data[data.startIndex + 1] != 0
            onFrame?(key, data.subdata(in: (data.startIndex + 2)..<data.endIndex))
        default:
            break
        }
    }
}
