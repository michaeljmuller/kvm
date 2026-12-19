import Foundation
import os

/// Holds sound between its arrival and its playback: 48 kHz stereo. It waits for a short
/// reserve before it plays, at the start and after a gap. If too much sound collects, it
/// drops the oldest part, so the delay stays small. `write` and `read` can run on
/// different threads.
public final class PCMBuffer: @unchecked Sendable {
    static let reserve = 2880 // frames, 60 ms
    static let limit = 9600 // frames, 200 ms

    private let lock = OSAllocatedUnfairLock()
    // Fixed memory, because `read` runs on the audio thread, which must not allocate.
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: PCMBuffer.limit * 2)
    private var start = 0
    private var count = 0
    private var playing = false

    public init() {}

    deinit { samples.deallocate() }

    /// Adds interleaved 16-bit samples, left first. Ignores an incomplete frame at the end.
    public func write(_ data: Data) {
        data.withUnsafeBytes { bytes in
            let frames = bytes.count / 4
            lock.lock()
            defer { lock.unlock() }
            for frame in max(0, frames - Self.limit)..<frames {
                if count == Self.limit {
                    start = (start + Self.limit - Self.reserve) % Self.limit
                    count = Self.reserve
                }
                let at = (start + count) % Self.limit
                for channel in 0..<2 {
                    let value = bytes.loadUnaligned(fromByteOffset: frame * 4 + channel * 2, as: Int16.self)
                    samples[at * 2 + channel] = Float(Int16(littleEndian: value)) / 32768
                }
                count += 1
            }
        }
    }

    /// Fills both channels, with silence where there is no sound.
    public func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        lock.lock()
        defer { lock.unlock() }
        if !playing, count >= Self.reserve { playing = true }
        let available = playing ? min(frames, count) : 0
        for i in 0..<available {
            let at = (start + i) % Self.limit
            left[i] = samples[at * 2]
            right[i] = samples[at * 2 + 1]
        }
        for i in available..<max(available, frames) {
            left[i] = 0
            right[i] = 0
        }
        start = (start + available) % Self.limit
        count -= available
        if available < frames { playing = false }
    }
}
