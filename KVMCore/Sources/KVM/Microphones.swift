import AVFoundation

/// The microphones of the Mac. WebKit gives its own ids to them, and the ids change, so
/// the app identifies a microphone by its name. The list needs no microphone permission.
enum Microphones {
    static var names: [String] {
        var seen = Set<String>()
        return AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
            .devices.map(\.localizedName).filter { seen.insert($0).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
