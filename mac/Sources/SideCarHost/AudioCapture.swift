import AVFoundation
import CoreMedia

/// Converts ScreenCaptureKit audio to 48 kHz stereo signed 16-bit PCM.
final class AudioCapture {
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                       channels: 2, interleaved: true)!
    private var converter: AVAudioConverter?
    private var source: AVAudioFormat?
    var onPacket: ((Data) -> Void)?

    // Called on the audio capture queue. The sample owns the input until we return.
    func consume(_ sample: CMSampleBuffer) {
        let now = DispatchTime.now().uptimeNanoseconds
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        let hostTime = CMClockGetTime(CMClockGetHostTimeClock())
        let elapsed = CMTimeGetSeconds(CMTimeSubtract(hostTime, pts))
        // ScreenCaptureKit normally timestamps samples on the host clock.
        let capturedAt: UInt64
        if elapsed.isFinite && elapsed >= 0 && elapsed < 30 {
            capturedAt = now - min(now, UInt64(elapsed * 1_000_000_000))
        } else {
            capturedAt = now
        }
        guard let description = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: asbd),
              format.sampleRate > 0, format.channelCount > 0, format.channelCount <= 2 else { return }
        let size = MemoryLayout<AudioBufferList>.size + MemoryLayout<AudioBuffer>.stride
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        let list = storage.bindMemory(to: AudioBufferList.self, capacity: 1)
        var retained: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample,
            bufferListSizeNeededOut: nil, bufferListOut: list,
            bufferListSize: size, blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &retained) == noErr,
              let input = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: UnsafePointer(list)) else { return }
        convert(input, format: format, capturedAt: capturedAt)
        withExtendedLifetime(retained) {}
    }

    func convert(_ input: AVAudioPCMBuffer, format: AVAudioFormat,
                 capturedAt: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        if source != format {
            converter = AVAudioConverter(from: format, to: target)
            source = format
        }
        guard let converter,
              let output = AVAudioPCMBuffer(pcmFormat: target,
                frameCapacity: AVAudioFrameCount(Double(input.frameLength) * 48_000 / format.sampleRate) + 32) else { return }
        var supplied = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, state in
            if supplied {
                state.pointee = .noDataNow
                return nil
            }
            supplied = true
            state.pointee = .haveData
            return input
        }
        guard result != .error, output.frameLength > 0,
              let data = output.audioBufferList.pointee.mBuffers.mData else { return }
        let count = Int(output.audioBufferList.pointee.mBuffers.mDataByteSize)
        guard count > 0 else { return }
        var stamp = capturedAt.bigEndian
        var payload = withUnsafeBytes(of: &stamp) { Data($0) }
        payload.append(Data(bytes: data, count: count))
        onPacket?(Wire.packet(type: 3, payload: payload))
    }
}
