import Foundation
import VideoToolbox
import CoreMedia

/// Compressão por hardware (HEVC, com H.264 como reserva) pensada para baixa latência:
/// tempo real, sem B-frames, keyframe a cada 60 frames (0,25 s a 240 fps).
final class VideoEncoder {
    private var session: VTCompressionSession?
    private(set) var codec: VideoCodec = .hevc
    private let lock = NSLock()
    private var _forceKeyframe = true

    /// Recebe pacotes prontos (parâmetros + frame) na ordem de saída.
    var onPacket: ((Data) -> Void)?
    var onDrop: (() -> Void)?

    static let bitRate = 80_000_000
    static let keyframeInterval = 60

    init?(width: Int32, height: Int32) {
        for (type, codec) in [(kCMVideoCodecType_HEVC, VideoCodec.hevc), (kCMVideoCodecType_H264, VideoCodec.h264)] {
            var s: VTCompressionSession?
            let status = VTCompressionSessionCreate(allocator: nil, width: width, height: height, codecType: type,
                                                    encoderSpecification: nil,
                                                    imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                    outputCallback: nil, refcon: nil, compressionSessionOut: &s)
            guard status == noErr, let s else { continue }
            let props: [CFString: Any] = [
                kVTCompressionPropertyKey_RealTime: true,
                kVTCompressionPropertyKey_AllowFrameReordering: false,
                kVTCompressionPropertyKey_ProfileLevel: codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel,
                kVTCompressionPropertyKey_AverageBitRate: VideoEncoder.bitRate,
                kVTCompressionPropertyKey_ExpectedFrameRate: 240,
                kVTCompressionPropertyKey_MaxKeyFrameInterval: VideoEncoder.keyframeInterval,
                kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality: true,
            ]
            for (k, v) in props { VTSessionSetProperty(s, key: k, value: v as CFTypeRef) }
            VTCompressionSessionPrepareToEncodeFrames(s)
            session = s
            self.codec = codec
            break
        }
        if session == nil { return nil }
    }

    deinit {
        if let session { VTCompressionSessionInvalidate(session) }
    }

    func forceKeyframe() { lock.lock(); _forceKeyframe = true; lock.unlock() }

    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime, seq: UInt64) {
        guard let session else { return }
        lock.lock(); let force = _forceKeyframe; _forceKeyframe = false; lock.unlock()
        let props: CFDictionary? = force ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixelBuffer, presentationTimeStamp: pts,
                                                     duration: CMTime(value: 1, timescale: 240),
                                                     frameProperties: props, infoFlagsOut: nil) { [weak self] status, flags, sbuf in
            guard let self else { return }
            guard status == noErr, let sbuf, !flags.contains(.frameDropped) else {
                if status != noErr { self.markFailed() }
                self.onDrop?(); self.forceKeyframe(); return
            }
            self.handle(sbuf, seq: seq)
        }
        if status != noErr { markFailed(); onDrop?(); forceKeyframe() }
    }

    private var _failed = false
    /// O iOS invalida a sessão de compressão quando o app vai para segundo plano.
    /// Quando isso acontece, quem usa o codificador deve criar outro.
    var hasFailed: Bool { lock.lock(); defer { lock.unlock() }; return _failed }
    private func markFailed() { lock.lock(); _failed = true; lock.unlock() }

    private func handle(_ sbuf: CMSampleBuffer, seq: UInt64) {
        var isKey = true
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sbuf, createIfNecessary: false) as? [[CFString: Any]],
           let first = atts.first {
            isKey = !((first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        }
        guard let bb = CMSampleBufferGetDataBuffer(sbuf) else { return }
        let len = CMBlockBufferGetDataLength(bb)
        var frame = Data(count: len)
        frame.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: len, destination: $0.baseAddress!) }

        let pts = CMSampleBufferGetPresentationTimeStamp(sbuf)
        let ptsNs = CMTimeConvertScale(pts, timescale: 1_000_000_000, method: .default).value

        var out = Data()
        if isKey, let fd = CMSampleBufferGetFormatDescription(sbuf) {
            let sets = VideoEncoder.parameterSets(fd, codec: codec)
            out.append(PacketHeader.packet(type: .formatDescription, seq: seq, ptsNanos: ptsNs,
                                           payload: FormatPayload.encode(codec: codec, parameterSets: sets)))
        }
        out.append(PacketHeader.packet(type: .frame, flags: isKey ? PacketHeader.keyframeFlag : 0,
                                       seq: seq, ptsNanos: ptsNs, payload: frame))
        onPacket?(out)
    }

    static func parameterSets(_ fd: CMFormatDescription, codec: VideoCodec) -> [Data] {
        var count = 0
        func get(_ i: Int, _ ptr: UnsafeMutablePointer<UnsafePointer<UInt8>?>?, _ size: UnsafeMutablePointer<Int>?,
                 _ cnt: UnsafeMutablePointer<Int>?) -> OSStatus {
            codec == .hevc
                ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fd, parameterSetIndex: i, parameterSetPointerOut: ptr,
                                                                     parameterSetSizeOut: size, parameterSetCountOut: cnt,
                                                                     nalUnitHeaderLengthOut: nil)
                : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: i, parameterSetPointerOut: ptr,
                                                                     parameterSetSizeOut: size, parameterSetCountOut: cnt,
                                                                     nalUnitHeaderLengthOut: nil)
        }
        guard get(0, nil, nil, &count) == noErr else { return [] }
        var sets: [Data] = []
        for i in 0..<count {
            var p: UnsafePointer<UInt8>?
            var size = 0
            if get(i, &p, &size, nil) == noErr, let p { sets.append(Data(bytes: p, count: size)) }
        }
        return sets
    }
}
