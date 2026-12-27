import XCTest
import Network
@testable import SideCarHost

final class AudioServerTests: XCTestCase {
    func testClockHandshakeAndAudioDelivery() throws {
        let server = AudioServer(port: 47825)
        try server.start()
        defer { server.stop() }
        let received = expectation(description: "Clock and audio")
        let client = NWConnection(host: "127.0.0.1", port: 47825, using: .tcp)
        defer { client.cancel() }
        let packet = Wire.packet(type: 3, payload: Data(repeating: 1, count: 16))
        client.stateUpdateHandler = { state in
            if case .ready = state {
                client.send(content: Data([0]), completion: .contentProcessed { _ in })
                client.receive(minimumIncompleteLength: 8, maximumLength: 8) { data, _, _, _ in
                    XCTAssertEqual(data?.count, 8)
                    // The server enables delivery after its handshake send completes.
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
                        server.send(packet)
                    }
                    client.receive(minimumIncompleteLength: packet.count, maximumLength: packet.count) { data, _, _, _ in
                        XCTAssertEqual(data, packet)
                        received.fulfill()
                    }
                }
            }
        }
        client.start(queue: DispatchQueue(label: "sidecar.audio.test"))
        wait(for: [received], timeout: 5)
    }
}
