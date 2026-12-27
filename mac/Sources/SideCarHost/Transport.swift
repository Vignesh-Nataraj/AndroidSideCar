import Foundation
import Network

enum Wire {
    // One type byte, four big-endian length bytes, then Annex-B H.264.
    static func packet(type: UInt8, payload: Data) -> Data {
        var size = UInt32(payload.count).bigEndian
        var result = Data([type])
        withUnsafeBytes(of: &size) { result.append(contentsOf: $0) }
        result.append(payload)
        return result
    }
}

/// USB development transport. Video and audio use loopback; input requires pairing.
final class USBServer {
    private let queue = DispatchQueue(label: "sidecar.usb")
    private let portNumber: UInt16
    private let pairingCode: String?
    private var listener: NWListener?
    private var client: NWConnection?
    private var pending = 0
    private var authenticated = false
    private var failedAttempts = 0
    private var waitingForKeyFrame = false
    var onConnection: (() -> Void)?
    var onDisconnect: (() -> Void)?
    var onTouch: ((Data) -> Void)?
    var onKeyFrameRequest: (() -> Void)?
    var onStatus: ((String) -> Void)?

    init(port: UInt16 = 47821, pairingCode: String? = nil) {
        self.portNumber = port
        self.pairingCode = pairingCode
    }

    func start() throws {
        let port = NWEndpoint.Port(rawValue: portNumber)!
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.onStatus?("Waiting for USB viewer")
            case .failed(let error): self?.onStatus?("USB listener failed: \(error)")
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            if self.client != nil { self.onDisconnect?() }
            self.client?.cancel()
            self.client = connection
            self.pending = 0
            self.waitingForKeyFrame = false
            self.authenticated = false
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self, let connection, self.client === connection else { return }
                switch state {
                case .ready:
                    self.onStatus?("USB viewer connected")
                    self.onConnection?()
                    self.receiveHeader(from: connection)
                case .failed, .cancelled:
                    self.disconnect(connection, status: "Viewer disconnected")
                default: break
                }
            }
            connection.start(queue: self.queue)
        }
        listener.start(queue: queue)
    }

    private func disconnect(_ connection: NWConnection, status: String) {
        guard client === connection else { return }
        client = nil
        authenticated = false
        pending = 0
        onDisconnect?()
        connection.cancel()
        onStatus?(status)
    }

    private func receiveHeader(from connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { [weak self, weak connection] data, _, _, _ in
            guard let self, let connection, self.client === connection else { return }
            guard let data, data.count == 5 else {
                self.disconnect(connection, status: "Viewer disconnected")
                return
            }
            let bytes = [UInt8](data)
            let length = bytes[1...4].reduce(0) { ($0 << 8) | Int($1) }
            guard (1...64).contains(length), bytes[0] == 4 || bytes[0] == 5 || bytes[0] == 11 else {
                self.disconnect(connection, status: "Invalid viewer input")
                return
            }
            self.receiveBody(length: length, type: bytes[0], from: connection)
        }
    }

    private func receiveBody(length: Int, type: UInt8, from connection: NWConnection) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self, weak connection] data, _, _, _ in
            guard let self, let connection, self.client === connection else { return }
            guard let data, data.count == length else {
                self.disconnect(connection, status: "Viewer disconnected")
                return
            }
            if type == 5 {
                let valid = self.failedAttempts < 5 && self.pairingCode != nil &&
                    String(data: data, encoding: .utf8) == self.pairingCode
                if !valid && self.failedAttempts < 5 { self.failedAttempts += 1 }
                self.authenticated = valid
                if !valid { self.onDisconnect?() }
                connection.send(content: Wire.packet(type: 6, payload: Data([valid ? 1 : 0])),
                                completion: .contentProcessed { _ in })
            } else if type == 11 {
                self.onKeyFrameRequest?()
            } else if self.authenticated {
                self.onTouch?(data)
            }
            self.receiveHeader(from: connection)
        }
    }

    func send(_ data: Data) {
        queue.async { [weak self] in
            guard let self, let client = self.client else { return }
            let keyFrame = data.first == 1 || data.first == 7
            let video = keyFrame || data.first == 9
            if video {
                if self.pending >= 4 {
                    if !self.waitingForKeyFrame || keyFrame { self.onKeyFrameRequest?() }
                    self.waitingForKeyFrame = true
                    return
                }
                if self.waitingForKeyFrame {
                    guard keyFrame else { return }
                    self.waitingForKeyFrame = false
                }
            }
            guard self.pending < 64 else {
                self.disconnect(client, status: "Connection too slow. Reconnect the viewer.")
                return
            }
            self.pending += 1
            client.send(content: data, completion: .contentProcessed { [weak self, weak client] error in
                guard let self, let client, self.client === client else { return }
                self.pending = max(0, self.pending - 1)
                if let error { self.disconnect(client, status: "USB send failed: \(error)") }
            })
        }
    }

    func stop() {
        queue.async { [self] in
            if let client { disconnect(client, status: "Stopped") }
            listener?.cancel()
            listener = nil
        }
    }
}
