import XCTest
import Network
@testable import SideCarHost

final class PairingTests: XCTestCase {
    func testInputRequiresPairing() throws {
        let ready = expectation(description: "Listener ready")
        let delivered = expectation(description: "Only paired input delivered")
        let server = USBServer(port: 47823, pairingCode: "12345678")
        let payload = Data([0, 1, 2])
        var count = 0
        server.onStatus = { if $0 == "Waiting for USB viewer" { ready.fulfill() } }
        server.onTouch = { data in
            count += 1
            XCTAssertEqual(data, payload)
            delivered.fulfill()
        }
        try server.start()
        defer { server.stop() }
        wait(for: [ready], timeout: 5)
        let client = NWConnection(host: "127.0.0.1", port: 47823, using: .tcp)
        defer { client.cancel() }
        client.stateUpdateHandler = { state in
            if case .ready = state {
                var messages = Wire.packet(type: 4, payload: payload)
                messages.append(Wire.packet(type: 5, payload: Data("12345678".utf8)))
                messages.append(Wire.packet(type: 4, payload: payload))
                client.send(content: messages, completion: .contentProcessed { _ in })
            }
        }
        client.start(queue: DispatchQueue(label: "sidecar.pairing.test"))
        wait(for: [delivered], timeout: 5)
        XCTAssertEqual(count, 1)
    }
}
