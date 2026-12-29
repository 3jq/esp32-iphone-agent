import CoreMedia
import Foundation
import VideoToolbox

/// H.264 from the phone's video chip, one answer for each picture in, in order: its access unit, or nil if it was dropped.
final class ScreenEncoder {
    struct Unit {
        var key: Bool
        var config: Data?  // SPS and PPS (Annex-B), with a keyframe
        var data: Data  // Annex-B
        var ts: UInt32
    }

    let width: Int32
    let height: Int32
    private var session: VTCompressionSession?
    var bitrate: Int { didSet { if bitrate != oldValue, let s = session { rate(s) } } }
    private let output: (UInt32, Unit?) -> Void

    /// The picture is scaled to at most `longest` on its longer side.
    init(sourceWidth: Int, sourceHeight: Int, longest: Int, bitrate: Int, output: @escaping (UInt32, Unit?) -> Void) {
        let scale = min(1, Double(longest) / Double(max(sourceWidth, sourceHeight)))
        func even(_ v: Int) -> Int32 { Int32((Double(v) * scale / 2).rounded()) * 2 }
        width = even(sourceWidth)
        height = even(sourceHeight)
        self.bitrate = bitrate
        self.output = output
    }

    deinit { close() }

    func close() {
        if let s = session { VTCompressionSessionInvalidate(s) }
        session = nil
    }

    private func open() -> VTCompressionSession? {
        var s: VTCompressionSession?
        var spec: [CFString: Any] = [:]
        #if os(macOS)
        spec[kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder] = true
        #endif
        let status = VTCompressionSessionCreate(
            allocator: nil, width: width, height: height, codecType: kCMVideoCodecType_H264,
            encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard status == noErr, let s else { return nil }
        let set = { (k: CFString, v: Any) in _ = VTSessionSetProperty(s, key: k, value: v as CFTypeRef) }
        set(kVTCompressionPropertyKey_RealTime, true)
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_AllowFrameReordering, false)  // no picture waits for a later one
        set(kVTCompressionPropertyKey_MaxFrameDelayCount, 0)  // nor for the next one, where the chip can do that
        set(kVTCompressionPropertyKey_ExpectedFrameRate, 60)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 480)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 8)  // so a viewer never has much to catch up on
        rate(s)
        VTCompressionSessionPrepareToEncodeFrames(s)
        return s
    }

    private func rate(_ s: VTCompressionSession) {
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: [bitrate / 50, 0.1] as CFArray)
        // = 1.6 times the average in any tenth of a second: a big picture would hold up all after it on a slow network
    }

    /// Brings out pictures the encoder still holds: some keep the last one until the next comes.
    func flush() {
        if let s = session { VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid) }
    }

    func encode(_ picture: CVPixelBuffer, ts: UInt32, key: Bool) {
        if session == nil { session = open() }
        guard let s = session else { return output(ts, nil) }
        let options = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(
            s, imageBuffer: picture, presentationTimeStamp: CMTime(value: CMTimeValue(ts), timescale: 1000),
            duration: .invalid, frameProperties: options, infoFlagsOut: nil
        ) { [output] status, _, sample in
            output(ts, status == noErr ? sample.flatMap { Self.unit($0, ts) } : nil)
        }
        guard status != noErr else { return }
        close()  // the system took the chip back (a call, sleep): a new session next time
        output(ts, nil)
    }

    private static let start = Data([0, 0, 0, 1])

    private static func unit(_ sample: CMSampleBuffer, _ ts: UInt32) -> Unit? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let n = CMBlockBufferGetDataLength(block)
        var data = Data(count: n)
        let ok = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n, destination: $0.baseAddress!) }
        guard ok == noErr else { return nil }
        // [u32 BE length][NAL]… to start codes, in place
        var at = 0
        while at + 4 <= n {
            let len = (0..<4).reduce(0) { $0 << 8 | Int(data[at + $1]) }
            guard len > 0, at + 4 + len <= n else { return nil }
            data.replaceSubrange(at..<at + 4, with: start)
            at += 4 + len
        }
        let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = !(info?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var config: Data?
        if key, let format = CMSampleBufferGetFormatDescription(sample) {
            var c = Data()
            for i in 0..<2 {
                var p: UnsafePointer<UInt8>?
                var size = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p
                else { return nil }
                c += start + Data(bytes: p, count: size)
            }
            config = c
        }
        return Unit(key: key, config: config, data: data, ts: ts)
    }
}
