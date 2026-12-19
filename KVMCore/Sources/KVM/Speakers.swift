import AudioToolbox
import CoreAudio
import Foundation
import KVMCore
import os

/// The sound outputs of the Mac.
enum Speakers {
    struct Output: Equatable {
        let id: AudioDeviceID
        /// Stays the same when the output is connected again. `id` does not.
        let uid: String
        let name: String
    }

    static var all: [Output] {
        var address = address(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size).compactMap { id in
            guard hasOutput(id), !isHidden(id), let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName),
                  // macOS makes these for its own use while an app plays or records sound.
                  !uid.hasPrefix("CADefaultDeviceAggregate"), !uid.hasPrefix("VPAUAggregate") else { return nil }
            return Output(id: id, uid: uid, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func find(_ uid: String) -> Output? { all.first { $0.uid == uid } }

    /// Calls `changed` on the main queue when a device is connected or disconnected.
    static func watch(_ changed: @escaping () -> Void) {
        var address = address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in changed() }
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func hasOutput(_ id: AudioDeviceID) -> Bool {
        var address = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func isHidden(_ id: AudioDeviceID) -> Bool {
        var address = address(kAudioDevicePropertyIsHidden)
        var hidden: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &hidden) == noErr && hidden != 0
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}

/// Plays sound on one output. It never changes to another one: if the output is not
/// connected, there is no sound until `refresh` finds it again.
@MainActor
final class SpeakerPlayer {
    let uid: String
    private let buffer = PCMBuffer()
    private var unit: OutputUnit?
    private let log = Logger(subsystem: "org.themullers.kvm", category: "audio")

    init(uid: String) {
        self.uid = uid
        refresh()
    }

    /// Call when a device was connected or disconnected.
    func refresh() {
        let output = Speakers.find(uid)
        if let unit, unit.device == output?.id { return }
        unit = nil
        guard let output else { return }
        do {
            unit = try OutputUnit(device: output.id, buffer: buffer)
        } catch {
            log.error("cannot play on \(output.name, privacy: .public): \(error, privacy: .public)")
        }
    }

    func play(_ pcm: Data) {
        // Without an output, do not keep old sound for later.
        if unit != nil { buffer.write(pcm) }
    }
}

/// A Core Audio output unit for one device. Unlike AVAudioEngine, this type of unit does
/// not follow the system default.
private final class OutputUnit {
    let device: AudioDeviceID
    private let unit: AudioUnit
    private let buffer: PCMBuffer // the render callback does not retain it

    init(device: AudioDeviceID, buffer: PCMBuffer) throws {
        func check(_ status: OSStatus) throws {
            if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FailedInitialization))
        }
        var created: AudioUnit?
        try check(AudioComponentInstanceNew(component, &created))
        guard let unit = created else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FailedInitialization))
        }
        // From here on, deinit disposes of the unit, also after an error.
        self.device = device
        self.unit = unit
        self.buffer = buffer

        var id = device
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &id, UInt32(MemoryLayout<AudioDeviceID>.size)))
        // The unit converts this to the format of the device.
        var format = AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
            mBitsPerChannel: 32, mReserved: 0)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                       &format, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)))
        var callback = AURenderCallbackStruct(inputProc: { context, _, _, _, frames, data in
            guard let data else { return noErr }
            let list = UnsafeMutableAudioBufferListPointer(data)
            guard list.count == 2, let left = list[0].mData, let right = list[1].mData else { return noErr }
            Unmanaged<PCMBuffer>.fromOpaque(context).takeUnretainedValue()
                .read(left: left.assumingMemoryBound(to: Float.self),
                      right: right.assumingMemoryBound(to: Float.self), frames: Int(frames))
            return noErr
        }, inputProcRefCon: Unmanaged.passUnretained(buffer).toOpaque())
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                       &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)))
        try check(AudioUnitInitialize(unit))
        try check(AudioOutputUnitStart(unit))
    }

    deinit {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }
}
