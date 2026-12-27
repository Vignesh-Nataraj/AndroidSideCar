import XCTest
import Network
@testable import SideCarHost

final class TransportTests: XCTestCase {
    func testPacketHeader() {
        XCTAssertEqual(Wire.packet(type: 2, payload: Data([8, 9])),
                       Data([2, 0, 0, 0, 2, 8, 9]))
    }

    func testLoopbackStream() throws {
        let ready = expectation(description: "Listener ready")
        let received = expectation(description: "Packet received")
        let server = USBServer(port: 47822)
        let queue = DispatchQueue(label: "sidecar.test")
        server.onStatus = { if $0 == "Waiting for USB viewer" { ready.fulfill() } }
        let packet = Wire.packet(type: 2, payload: Data([1, 2, 3]))
        server.onConnection = { server.send(packet) }
        try server.start()
        defer { server.stop() }
        wait(for: [ready], timeout: 5)
        let client = NWConnection(host: "127.0.0.1", port: 47822, using: .tcp)
        defer { client.cancel() }
        client.stateUpdateHandler = { state in
            if case .ready = state {
                client.receive(minimumIncompleteLength: packet.count, maximumLength: packet.count) { data, _, _, _ in
                    XCTAssertEqual(data, packet)
                    received.fulfill()
                }
            }
        }
        client.start(queue: queue)
        wait(for: [received], timeout: 5)
    }
}
