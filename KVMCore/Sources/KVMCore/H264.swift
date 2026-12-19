import CoreMedia
import Foundation

/// Converts the device's Annex B access units into CMSampleBuffers for VideoToolbox /
/// AVSampleBufferDisplayLayer.
public final class H264Depacketizer {
    public private(set) var formatDescription: CMVideoFormatDescription?
    private var sps: Data?
    private var pps: Data?

    public init() {}

    public var dimensions: CMVideoDimensions? {
        formatDescription.map { CMVideoFormatDescriptionGetDimensions($0) }
    }

    /// Split an Annex B byte stream into NAL units (start codes removed).
    public static func nalUnits(_ data: Data) -> [Data] {
        var units: [Data] = []
        let bytes = [UInt8](data)
        let n = bytes.count
        var i = 0
        var start = -1
        while i + 2 < n {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                if start >= 0 {
                    var end = i
                    if end > start, bytes[end - 1] == 0 { end -= 1 } // 4-byte start code
                    units.append(Data(bytes[start..<end]))
                }
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        if start >= 0, start < n { units.append(Data(bytes[start..<n])) }
        return units
    }

    /// Returns a sample buffer for one access unit, or nil if it holds no picture yet
    /// (e.g. no SPS/PPS seen so far).
    public func sampleBuffer(annexB: Data) throws -> CMSampleBuffer? {
        var avcc = Data()
        var newParams = false
        for nal in Self.nalUnits(annexB) {
            guard let header = nal.first else { continue }
            switch header & 0x1F {
            case 7:
                if nal != sps { sps = nal; newParams = true }
            case 8:
                if nal != pps { pps = nal; newParams = true }
            case 9:
                break // access unit delimiter
            default:
                var len = UInt32(nal.count).bigEndian
                avcc.append(Data(bytes: &len, count: 4))
                avcc.append(nal)
            }
        }
        if newParams || formatDescription == nil { try makeFormat() }
        guard let formatDescription, !avcc.isEmpty else { return nil }

        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: avcc.count, flags: 0, blockBufferOut: &block)
        guard status == noErr, let block else { throw KVMError.protocolError("CMBlockBuffer \(status)") }
        status = avcc.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: avcc.count)
        }
        guard status == noErr else { throw KVMError.protocolError("CMBlockBuffer copy \(status)") }

        var sample: CMSampleBuffer?
        var size = avcc.count
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: formatDescription,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw KVMError.protocolError("CMSampleBuffer \(status)") }
        // Show each frame as soon as it is decoded; there is no presentation clock.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }

    private func makeFormat() throws {
        guard let sps, let pps else { return }
        var fmt: CMFormatDescription?
        let status = sps.withUnsafeBytes { spsPtr in
            pps.withUnsafeBytes { ppsPtr in
                let ptrs = [spsPtr.bindMemory(to: UInt8.self).baseAddress!, ppsPtr.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
            }
        }
        guard status == noErr, let fmt else { throw KVMError.protocolError("bad SPS/PPS (\(status))") }
        formatDescription = fmt
    }
}
