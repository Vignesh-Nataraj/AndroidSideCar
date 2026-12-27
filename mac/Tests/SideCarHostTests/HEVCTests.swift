import XCTest
import CoreVideo
import CoreMedia
@testable import SideCarHost

final class HEVCTests: XCTestCase {
    func testNativeHEVCKeyFrame() throws {
        var pixel: CVPixelBuffer?
        let result = CVPixelBufferCreate(kCFAllocatorDefault, 2800, 1980,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &pixel)
        XCTAssertEqual(result, kCVReturnSuccess)
        let image = try XCTUnwrap(pixel)
        let encoded = expectation(description: "Native HEVC key frame")
        let encoder = VideoEncoder()
        encoder.onPacket = { data in
            let bytes = [UInt8](data)
            XCTAssertGreaterThan(bytes.count, 14)
            if !bytes.isEmpty { XCTAssertEqual(bytes[0], 7) }
            encoded.fulfill()
        }
        try encoder.start(width: 2800, height: 1980, fps: 120, hevc: true, bitrate: 80_000_000)
        defer { encoder.stop() }
        encoder.encode(image, time: CMTime(value: 1, timescale: 120))
        wait(for: [encoded], timeout: 15)
    }
}
