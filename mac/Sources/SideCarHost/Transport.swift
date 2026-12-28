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
    private let lowLatency: Bool
    private var listener: NWListener?
    private var client: NWConnection?
    private var pending = 0
    private var authenticated = false
    private var failedAttempts = 0
    private var waitingForKeyFrame = false
    private var viewerPacesFrames = false
    private var outstanding: Set<UInt64> = []
    private var oldestUnacknowledged: UInt64?
    var onConnection: (() -> Void)?
    var onDisconnect: (() -> Void)?
    var onTouch: ((Data) -> Void)?
    var onKeyFrameRequest: (() -> Void)?
    var onCapacityAvailable: (() -> Void)?
    var onStatus: ((String) -> Void)?
    var onMetrics: ((String) -> Void)?

    init(port: UInt16 = 47821, pairingCode: String? = nil, lowLatency: Bool = false) {
        self.portNumber = port
        self.pairingCode = pairingCode
        self.lowLatency = lowLatency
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
            self.viewerPacesFrames = false
            self.outstanding.removeAll()
            self.oldestUnacknowledged = nil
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
            guard (1...64).contains(length), [4, 5, 11, 12, 13, 15].contains(bytes[0]) else {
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
            } else if type == 13 {
                guard data.count == 8 else {
                    self.disconnect(connection, status: "Invalid clock request"); return
                }
                var now = DispatchTime.now().uptimeNanoseconds.bigEndian
                var reply = data
                withUnsafeBytes(of: &now) { reply.append(contentsOf: $0) }
                connection.send(content: Wire.packet(type: 14, payload: reply), completion: .contentProcessed { _ in })
            } else if type == 15 {
                guard data.count == 16 else {
                    self.disconnect(connection, status: "Invalid latency report"); return
                }
                let values = stride(from: 0, to: 16, by: 4).map { i in
                    data[i..<(i + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                }
                guard values[0] <= 5000, values[1] <= 5000, values[2] <= 1200 else {
                    self.receiveHeader(from: connection); return
                }
                self.onMetrics?("Capture → surface ~\(values[1]) ms · USB RTT \(values[0]) ms · \(Double(values[2]) / 10) fps · dropped \(values[3])")
            } else if type == 12 {
                guard data.count == 8 else {
                    self.disconnect(connection, status: "Invalid video acknowledgement")
                    return
                }
                let stamp = data.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                if stamp == 0 {
                    self.viewerPacesFrames = true
                } else if self.viewerPacesFrames {
                    let previousCount = self.outstanding.count
                    self.outstanding = self.outstanding.filter { $0 > stamp }
                    self.oldestUnacknowledged = self.outstanding.isEmpty ? nil : DispatchTime.now().uptimeNanoseconds
                    if self.outstanding.count < previousCount { self.onCapacityAvailable?() }
                }
            } else if type == 11 {
                self.onKeyFrameRequest?()
            } else if self.authenticated {
                self.onTouch?(data)
            }
            self.receiveHeader(from: connection)
        }
    }

    // Called from the capture queue before encoding, so skipped frames never
    // become dependencies of frames already sent to the decoder.
    func canCaptureFrame() -> Bool {
        queue.sync {
            guard client != nil else { return false }
            guard viewerPacesFrames else { return true }
            let now = DispatchTime.now().uptimeNanoseconds
            if let since = oldestUnacknowledged, now - since > 500_000_000 {
                outstanding.removeAll()
                oldestUnacknowledged = nil
                waitingForKeyFrame = true
                onKeyFrameRequest?()
            }
            return outstanding.count < (lowLatency ? 2 : 3)
        }
    }

    // Extract the microsecond presentation timestamp from a timed video packet.
    private func videoStamp(_ data: Data) -> UInt64? {
        let bytes = [UInt8](data.prefix(32))
        guard bytes.count >= 13 else { return nil }
        var start = 0
        if bytes[0] == 1 || bytes[0] == 7 {
            let size = bytes[1...4].reduce(0) { ($0 << 8) | Int($1) }
            start = 5 + size
        }
        // The keyframe configuration can be larger than the prefix.
        let header: Data
        if start == 0 { header = data.prefix(13) }
        else if start + 13 <= data.count { header = data.subdata(in: start..<(start + 13)) }
        else { return nil }
        guard header.count == 13, header.first == 9 else { return nil }
        return header.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } / 1000
    }

    func send(_ data: Data) {
        queue.async { [weak self] in
            guard let self, let client = self.client else { return }
            let keyFrame = data.first == 1 || data.first == 7
            let video = keyFrame || data.first == 9
            if video {
                if self.pending >= (self.lowLatency ? 2 : 4) {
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
            if video && self.viewerPacesFrames, let stamp = self.videoStamp(data) {
                self.outstanding.insert(stamp)
                if self.oldestUnacknowledged == nil {
                    self.oldestUnacknowledged = DispatchTime.now().uptimeNanoseconds
                }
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
