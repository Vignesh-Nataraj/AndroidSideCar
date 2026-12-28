import Foundation
import Network
import CryptoKit
import Darwin

// Session keys and media stay in memory. The listener is created only for an
// explicitly enabled display session.
final class WirelessServer {
    static let port: UInt16 = 47825
    private let queue = DispatchQueue(label: "sidecar.wireless")
    private let secret = SymmetricKey(size: .bits256)
    private var listener: NWListener?
    private var sessions: [UUID: WirelessSession] = [:]
    private var services: [UInt8: UUID] = [:]
    var onStatus: ((String) -> Void)?

    var code: String {
        secret.withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func addresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var result: [String] = []
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current {
            let item = entry.pointee
            if let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
               String(cString: item.ifa_name).hasPrefix("en"),
               (item.ifa_flags & UInt32(IFF_UP)) != 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host,
                               socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    result.append(String(cString: host))
                }
            }
            current = item.ifa_next
        }
        return Array(Set(result)).sorted()
    }

    func start() throws {
        let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.port)!)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.onStatus?("Wireless listener ready")
            case .failed(let error): self?.onStatus?("Wireless listener failed: \(error)")
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, Self.isLocal(connection.endpoint), self.sessions.count < 8 else {
                connection.cancel()
                return
            }
            let id = UUID()
            let session = WirelessSession(connection: connection, secret: self.secret, queue: self.queue)
            session.claim = { [weak self] service in
                guard let self, self.services[service] == nil else { return false }
                self.services[service] = id
                return true
            }
            session.finished = { [weak self] in
                guard let self else { return }
                self.sessions.removeValue(forKey: id)
                self.services = self.services.filter { $0.value != id }
            }
            self.sessions[id] = session
            session.start()
        }
        listener.start(queue: queue)
    }

    private static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address):
            let bytes = [UInt8](address.rawValue)
            guard bytes.count == 4 else { return false }
            return bytes[0] == 10 || bytes[0] == 127 ||
                (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
                (bytes[0] == 192 && bytes[1] == 168) ||
                (bytes[0] == 169 && bytes[1] == 254)
        case .ipv6(let address):
            let bytes = [UInt8](address.rawValue)
            guard bytes.count == 16 else { return false }
            return (bytes[0] & 0xfe) == 0xfc ||
                (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) ||
                (bytes.dropLast().allSatisfy { $0 == 0 } && bytes[15] == 1)
        default:
            return false
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            for session in Array(sessions.values) { session.close() }
            sessions.removeAll()
            services.removeAll()
        }
    }
}

private final class WirelessSession {
    private let remote: NWConnection
    private let secret: SymmetricKey
    private let queue: DispatchQueue
    private var local: NWConnection?
    private var closed = false
    private var incoming: SymmetricKey?
    private var outgoing: SymmetricKey?
    private var readCounter: UInt64 = 0
    private var writeCounter: UInt64 = 0
    var claim: ((UInt8) -> Bool)?
    var finished: (() -> Void)?

    init(connection: NWConnection, secret: SymmetricKey, queue: DispatchQueue) {
        remote = connection
        self.secret = secret
        self.queue = queue
    }

    private func mac(_ data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: secret))
    }

    private func valid(_ tag: Data, _ data: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: data, using: secret)
    }

    private func read(_ count: Int, _ completion: @escaping (Data) -> Void) {
        remote.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, error in
            guard let self, !self.closed else { return }
            guard error == nil, let data, data.count == count else { self.close(); return }
            completion(data)
        }
    }

    private func send(_ data: Data, then: @escaping () -> Void) {
        remote.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, !self.closed else { return }
            if error != nil { self.close() } else { then() }
        })
    }

    func start() {
        remote.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready: self.hello()
            case .failed, .cancelled: self.close()
            default: break
            }
        }
        remote.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.local == nil else { return }
            self.close()
        }
    }

    private func hello() {
        read(69) { [weak self] hello in
            guard let self else { return }
            let prefix = Data(hello.prefix(37))
            let service = hello[4]
            guard prefix.prefix(4) == Data("ASC1".utf8), service == 1 || service == 2,
                  self.valid(Data(hello.suffix(32)), prefix) else { self.close(); return }
            let clientNonce = Data(hello[5..<37])
            let serverNonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            let transcript = prefix + serverNonce
            self.send(serverNonce + self.mac(transcript)) { [weak self] in
                guard let self else { return }
                self.read(32) { [weak self] finish in
                    guard let self else { return }
                    guard self.valid(finish, Data("finish".utf8) + transcript),
                          self.claim?(service) == true else { self.close(); return }
                    let salt = clientNonce + serverNonce
                    let keys = HKDF<SHA256>.deriveKey(inputKeyMaterial: self.secret, salt: salt,
                        info: Data("AndroidSideCar wireless v1".utf8) + Data([service]), outputByteCount: 64)
                        .withUnsafeBytes { Data($0) }
                    self.incoming = SymmetricKey(data: keys.prefix(32))
                    self.outgoing = SymmetricKey(data: keys.suffix(32))
                    self.connectLocal(service: service)
                }
            }
        }
    }

    private func connectLocal(service: UInt8) {
        let port: UInt16 = service == 1 ? 47821 : 47824
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        local = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                self.readRecord()
                self.readLocal()
            case .failed, .cancelled: self.close()
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        var value = counter.bigEndian
        return try AES.GCM.Nonce(data: Data(repeating: 0, count: 4) + withUnsafeBytes(of: &value) { Data($0) })
    }

    private func readRecord() {
        read(4) { [weak self] header in
            guard let self else { return }
            let size = header.reduce(0) { ($0 << 8) | Int($1) }
            guard (17...32784).contains(size) else { self.close(); return }
            self.read(size) { [weak self] record in
                guard let self, let key = self.incoming, let local = self.local else { return }
                do {
                    let box = try AES.GCM.SealedBox(nonce: self.nonce(self.readCounter),
                        ciphertext: record.dropLast(16), tag: record.suffix(16))
                    let plain = try AES.GCM.open(box, using: key)
                    self.readCounter += 1
                    local.send(content: plain, completion: .contentProcessed { [weak self] error in
                        guard let self, !self.closed else { return }
                        if error != nil { self.close() } else { self.readRecord() }
                    })
                } catch { self.close() }
            }
        }
    }

    private func readLocal() {
        guard let local else { close(); return }
        local.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            guard error == nil, let data, !data.isEmpty, let key = self.outgoing else { self.close(); return }
            do {
                let box = try AES.GCM.seal(data, using: key, nonce: self.nonce(self.writeCounter))
                self.writeCounter += 1
                let body = box.ciphertext + box.tag
                var size = UInt32(body.count).bigEndian
                let packet = withUnsafeBytes(of: &size) { Data($0) } + body
                self.send(packet) { [weak self] in
                    guard let self else { return }
                    if complete { self.close() } else { self.readLocal() }
                }
            } catch { self.close() }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        remote.cancel()
        local?.cancel()
        finished?()
    }
}
