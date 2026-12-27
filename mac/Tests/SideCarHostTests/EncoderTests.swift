import XCTest
import CoreVideo
import CoreMedia
@testable import SideCarHost

final class EncoderTests: XCTestCase {
    func testKeyFrameIncludesConfiguration() throws {
        var pixel: CVPixelBuffer?
        let result = CVPixelBufferCreate(kCFAllocatorDefault, 320, 240,
            kCVPixelFormatType_32BGRA, nil, &pixel)
        XCTAssertEqual(result, kCVReturnSuccess)
        let image = try XCTUnwrap(pixel)
        let encoded = expectation(description: "H.264 key frame")
        let encoder = VideoEncoder()
        encoder.onPacket = { data in
            let bytes = [UInt8](data)
            guard bytes.count > 14 else {
                XCTFail("Missing encoded data")
                encoded.fulfill()
                return
            }
            XCTAssertEqual(bytes[0], 1)
            let length = bytes[1...4].reduce(0) { ($0 << 8) | Int($1) }
            XCTAssertLessThan(5 + length, bytes.count)
            if 5 + length < bytes.count { XCTAssertEqual(bytes[5 + length], 9) }
            XCTAssertEqual(Array(bytes[5..<9]), [0, 0, 0, 1])
            encoded.fulfill()
        }
        try encoder.start(width: 320, height: 240)
        defer { encoder.stop() }
        encoder.encode(image, time: CMTime(value: 1, timescale: 60))
        wait(for: [encoded], timeout: 10)
    }
}
