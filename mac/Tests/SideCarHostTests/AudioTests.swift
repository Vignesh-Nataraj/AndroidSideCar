import XCTest
import AVFoundation
@testable import SideCarHost

final class AudioTests: XCTestCase {
    func testFloatStereoConvertsToPCM16Packet() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        input.frameLength = 480
        let channels = try XCTUnwrap(input.floatChannelData)
        for frame in 0..<480 {
            channels[0][frame] = 0.25
            channels[1][frame] = -0.25
        }
        let capture = AudioCapture()
        var packet: Data?
        capture.onPacket = { packet = $0 }
        capture.convert(input, format: format)
        let bytes = [UInt8](try XCTUnwrap(packet))
        XCTAssertEqual(bytes[0], 3)
        let length = bytes[1...4].reduce(0) { ($0 << 8) | Int($1) }
        XCTAssertEqual(length, 8 + 480 * 4)
        XCTAssertEqual(bytes.count, length + 5)
    }
}
