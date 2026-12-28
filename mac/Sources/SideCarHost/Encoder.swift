import Foundation
import CoreMedia
import VideoToolbox

/// Encodes captured pixel buffers without frame reordering.
final class VideoEncoder {
    private var session: VTCompressionSession?
    private var forceKeyFrame = true
    private var hevc = false
    private var lastPresentationTime = CMTime.invalid
    private let flightLock = NSLock()
    private var inFlight = 0

    private func finishFrame() {
        flightLock.lock()
        inFlight = max(0, inFlight - 1)
        flightLock.unlock()
    }
    var onPacket: ((Data) -> Void)?
    var onFrameComplete: (() -> Void)?

    func start(width: Int, height: Int, fps: Int = 60, hevc: Bool = false, bitrate: Int = 12_000_000,
               requireHardware: Bool = false) throws {
        self.hevc = hevc
        var created: VTCompressionSession?
        func create(_ specification: CFDictionary?) -> OSStatus {
            VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height),
            codecType: hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264, encoderSpecification: specification,
            imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: { ref, _, status, _, sample in
                guard let ref else { return }
                let encoder = Unmanaged<VideoEncoder>.fromOpaque(ref).takeUnretainedValue()
                encoder.finishFrame()
                defer { encoder.onFrameComplete?() }
                guard status == noErr, let sample, CMSampleBufferDataIsReady(sample) else { return }
                encoder.handle(sample)
            },
            refcon: Unmanaged.passUnretained(self).toOpaque(), compressionSessionOut: &created)
        }
        var options: [String: Any] = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl as String: true]
        if requireHardware { options[kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String] = true }
        let lowLatency = options as CFDictionary
        let hardwareOnly = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true] as CFDictionary
        var status = create(hevc ? (requireHardware ? hardwareOnly : nil) : lowLatency)
        if status != noErr && !hevc && !requireHardware {
            created = nil
            status = create(nil)
        }
        guard status == noErr, let created else {
            throw HostError.message("VideoToolbox could not create an encoder (\(status)).")
        }
        session = created
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 0))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrate))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
        let prepared = VTCompressionSessionPrepareToEncodeFrames(created)
        guard prepared == noErr else {
            stop()
            throw HostError.message("VideoToolbox preparation failed (\(prepared)).")
        }
    }

    // Called on the capture queue.
    func requestKeyFrame() { forceKeyFrame = true }

    @discardableResult
    func encode(_ image: CVImageBuffer, time: CMTime) -> Bool {
        guard let session else { return false }
        if lastPresentationTime.isValid && CMTimeCompare(time, lastPresentationTime) <= 0 { return false }
        flightLock.lock()
        guard inFlight < 2 else { flightLock.unlock(); return false }
        inFlight += 1
        flightLock.unlock()
        let properties: CFDictionary? = forceKeyFrame
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: image,
            presentationTimeStamp: time, duration: .invalid, frameProperties: properties,
            sourceFrameRefcon: nil, infoFlagsOut: nil)
        if status == noErr {
            forceKeyFrame = false
            lastPresentationTime = time
            return true
        } else {
            finishFrame()
            return false
        }
    }

    func stop() {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        session = nil
        lastPresentationTime = .invalid
        forceKeyFrame = true
    }

    private func getParameterSet(_ format: CMFormatDescription, index: Int,
                                 pointer: UnsafeMutablePointer<UnsafePointer<UInt8>?>?,
                                 size: UnsafeMutablePointer<Int>?, count: UnsafeMutablePointer<Int>?,
                                 header: UnsafeMutablePointer<Int32>?) -> OSStatus {
        if hevc {
            return CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: index,
                parameterSetPointerOut: pointer, parameterSetSizeOut: size, parameterSetCountOut: count,
                nalUnitHeaderLengthOut: header)
        }
        return CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
            parameterSetPointerOut: pointer, parameterSetSizeOut: size, parameterSetCountOut: count,
            nalUnitHeaderLengthOut: header)
    }

    private func handle(_ sample: CMSampleBuffer) {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]]
        let key = (attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool) != true
        var headerLength: Int32 = 0
        var count = 0
        guard getParameterSet(format, index: 0, pointer: nil, size: nil,
            count: &count, header: &headerLength) == noErr,
            headerLength > 0, headerLength <= 4 else { return }
        var packets = Data()
        if key {
            var config = Data()
            for index in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                guard getParameterSet(format, index: index, pointer: &pointer, size: &size,
                    count: nil, header: nil) == noErr, let pointer else { return }
                config.append(contentsOf: [0, 0, 0, 1])
                config.append(pointer, count: size)
            }
            packets.append(Wire.packet(type: hevc ? 7 : 1, payload: config))
        }
        let length = CMBlockBufferGetDataLength(block)
        var bytes = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes) == noErr else { return }
        var offset = 0
        var frame = Data()
        let header = Int(headerLength)
        while offset + header <= bytes.count {
            var size = 0
            for i in 0..<header { size = (size << 8) | Int(bytes[offset + i]) }
            offset += header
            guard size > 0, size <= bytes.count - offset else { return }
            frame.append(contentsOf: [0, 0, 0, 1])
            frame.append(contentsOf: bytes[offset..<(offset + size)])
            offset += size
        }
        guard offset == bytes.count, !frame.isEmpty else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        let nanos = CMTimeConvertScale(pts, timescale: 1_000_000_000, method: .default).value
        guard nanos > 0 else { return }
        var stamp = UInt64(nanos).bigEndian
        var timed = withUnsafeBytes(of: &stamp) { Data($0) }
        timed.append(frame)
        packets.append(Wire.packet(type: 9, payload: timed))
        onPacket?(packets)
    }
}
