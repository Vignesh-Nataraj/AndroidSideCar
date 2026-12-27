import Foundation
import Network

/// Separate loopback connection so video congestion cannot queue behind audio.
final class AudioServer {
    private let queue = DispatchQueue(label: "sidecar.audio.usb")
    private var listener: NWListener?
    private var client: NWConnection?
    private var ready = false
    private var pending = 0
    private let portNumber: UInt16

    init(port: UInt16 = 47824) { portNumber = port }

    func start() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: portNumber)!)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.client?.cancel()
            self.client = connection
            self.ready = false
            self.pending = 0
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self, let connection, self.client === connection else { return }
                switch state {
                case .ready: self.handshake(connection)
                case .failed, .cancelled: self.client = nil; self.ready = false
                default: break
                }
            }
            connection.start(queue: self.queue)
        }
        listener.start(queue: queue)
    }

    private func handshake(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self, weak connection] data, _, _, _ in
            guard let self, let connection, self.client === connection else { return }
            guard data == Data([0]) else { connection.cancel(); return }
            // Android estimates the clock offset from the round-trip time.
            var now = DispatchTime.now().uptimeNanoseconds.bigEndian
            let reply = withUnsafeBytes(of: &now) { Data($0) }
            connection.send(content: reply, completion: .contentProcessed { [weak self, weak connection] error in
                guard let self, let connection, self.client === connection else { return }
                if error != nil { connection.cancel() } else { self.ready = true }
            })
        }
    }

    func send(_ packet: Data) {
        queue.async { [weak self] in
            guard let self, self.ready, let client = self.client, self.pending < 2 else { return }
            self.pending += 1
            client.send(content: packet, completion: .contentProcessed { [weak self, weak client] error in
                guard let self, let client, self.client === client else { return }
                self.pending = max(0, self.pending - 1)
                if error != nil { self.ready = false; client.cancel() }
            })
        }
    }

    func stop() {
        queue.async { [self] in
            ready = false
            client?.cancel()
            client = nil
            listener?.cancel()
            listener = nil
        }
    }
}
