import Foundation
import Combine
import Darwin
import USBTransport

@MainActor
final class DirectUSBManager: ObservableObject {
    static let shared = DirectUSBManager()
    struct Device: Identifiable, Equatable {
        let id: UInt64
        let vendor: UInt16
        let product: UInt16
        var name: String {
            let maker = vendor == 0x2a70 ? "OnePlus" : vendor == 0x18d1 ? "Google / accessory" : "Android"
            return "\(maker) · " + String(format: "%04X:%04X", vendor, product)
        }
    }
    @Published private(set) var devices: [Device] = []
    @Published var selected: UInt64?
    @Published private(set) var status = "Select a USB tablet"
    private var session: DirectUSBSession?
    private var monitor: Task<Void, Never>?

    func monitorDevices() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.session == nil {
                    let result = await Task.detached { Self.scan() }.value
                    if self.devices != result { self.devices = result }
                    if result.count == 1 { self.selected = result[0].id }
                    else if !result.contains(where: { $0.id == self.selected }) { self.selected = nil }
                    self.status = result.isEmpty ? "Connect an Android tablet with a USB data cable" : "USB tablet detected"
                }
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            }
        }
    }

    nonisolated private static func scan() -> [Device] {
        var found = [ASCUSBDevice](repeating: ASCUSBDevice(), count: 32)
        let count = found.withUnsafeMutableBufferPointer { asc_usb_scan($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return [] }
        return found.prefix(Int(count)).map { Device(id: $0.location, vendor: $0.vendor, product: $0.product) }
    }

    func stopMonitoring() { monitor?.cancel(); monitor = nil }

    func start() async throws {
        guard session == nil, let selected else { throw HostError.message("Select a USB tablet first.") }
        stopMonitoring()
        status = "Switching tablet to USB accessory mode"
        let result = await Task.detached { () -> (UInt, Int32) in
            var error: Int32 = 0
            let handle = asc_usb_open(selected, &error)
            return (handle.map { UInt(bitPattern: $0) } ?? 0, error)
        }.value
        guard let handle = OpaquePointer(bitPattern: result.0) else {
            let message = String(cString: asc_usb_error(result.1))
            status = "Direct USB failed: \(message)"
            throw HostError.message(status + ". Check the cable and accessory support.")
        }
        let connection = DirectUSBSession(handle: handle)
        session = connection
        status = "Waiting for Android accessory permission"
        connection.onEnd = { [weak self, weak connection] in
            Task { @MainActor in
                guard let self, self.session === connection else { return }
                self.session = nil
                self.status = "Direct USB disconnected"
                self.monitorDevices()
            }
        }
        connection.onReady = { [weak self] in
            Task { @MainActor in self?.status = "Direct USB connected" }
        }
        connection.start()
    }

    func stop() async {
        guard let current = session else { return }
        current.requestStop()
        await current.waitUntilStopped()
        session = nil
        status = "Direct USB stopped"
        monitorDevices()
    }
}

// One accessory connection carries independent video and audio streams. Each
// channel connects to the existing loopback server only when Android opens it.
private final class DirectUSBSession: @unchecked Sendable {
    private let handle: OpaquePointer
    private let lock = NSLock()
    private let writeLock = NSLock()
    private let done = DispatchGroup()
    private let workers = DispatchGroup()
    private var stopped = false
    private var sockets: [UInt8: Int32] = [:]
    private var remotelyClosed: Set<Int32> = []
    var onEnd: (() -> Void)?
    var onReady: (() -> Void)?

    init(handle: OpaquePointer) { self.handle = handle }

    private var active: Bool {
        lock.lock(); defer { lock.unlock() }
        return !stopped
    }

    func requestStop() {
        lock.lock()
        stopped = true
        for fd in sockets.values { shutdown(fd, SHUT_RDWR) }
        lock.unlock()
    }

    func waitUntilStopped() async {
        await withCheckedContinuation { continuation in
            done.notify(queue: .global()) { continuation.resume() }
        }
    }

    func start() {
        done.enter()
        DispatchQueue.global(qos: .userInteractive).async { [self] in
            readUSB()
            requestStop()
            workers.wait()
            asc_usb_close(handle)
            done.leave()
            onEnd?()
        }
    }

    private func readUSB() {
        var scratch = [UInt8](repeating: 0, count: 16384)
        var pending = Data()
        while active {
            let count = asc_usb_read(handle, &scratch, Int32(scratch.count), 250)
            if count < 0 { return }
            if count == 0 { continue }
            pending.append(contentsOf: scratch.prefix(Int(count)))
            while !pending.isEmpty {
                if pending.first == 0 { pending.removeFirst(); continue }
                guard pending.count >= 5 else { break }
                let start = pending.startIndex
                let channel = pending[start]
                let length = pending[(start + 1)..<(start + 5)].reduce(0) { ($0 << 8) | Int($1) }
                guard (1...16376).contains(length), channel <= 3 else { return }
                guard pending.count >= length + 5 else { break }
                let payload = Data(pending[(start + 5)..<(start + 5 + length)])
                pending.removeFirst(5 + length)
                if channel == 3 {
                    guard payload.count == 1, let requested = payload.first else { return }
                    if requested == 1 || requested == 2 { openChannel(requested) }
                    else if requested == 0x81 || requested == 0x82 {
                        lock.lock()
                        if let fd = sockets.removeValue(forKey: requested & 0x7f) {
                            remotelyClosed.insert(fd)
                            shutdown(fd, SHUT_RDWR)
                        }
                        lock.unlock()
                    } else { return }
                } else if channel == 1 || channel == 2 {
                    lock.lock()
                    let fd = sockets[channel]
                    let ok = fd.map { writeAll($0, payload) } ?? false
                    lock.unlock()
                    if !ok { return }
                } else { return }
            }
        }
    }

    private func openChannel(_ channel: UInt8) {
        lock.lock()
        if stopped || sockets[channel] != nil { lock.unlock(); return }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { lock.unlock(); return }
        var noPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, socklen_t(MemoryLayout.size(ofValue: noPipe)))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = (channel == 1 ? UInt16(47821) : UInt16(47824)).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0 else { close(fd); lock.unlock(); return }
        var noDelay: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout.size(ofValue: noDelay)))
        sockets[channel] = fd
        workers.enter()
        lock.unlock()
        if channel == 1 { onReady?() }
        DispatchQueue.global(qos: .userInteractive).async { [self] in
            defer {
                lock.lock()
                let closedByPeer = remotelyClosed.remove(fd) != nil
                if sockets[channel] == fd { sockets.removeValue(forKey: channel) }
                close(fd)
                lock.unlock()
                if !closedByPeer && active { _ = sendFrame(3, Data([channel | 0x80])) }
                workers.leave()
            }
            var buffer = [UInt8](repeating: 0, count: 16376)
            while active {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count <= 0 { return }
                if !sendFrame(channel, Data(buffer.prefix(count))) { requestStop(); return }
            }
        }
    }

    private func sendFrame(_ channel: UInt8, _ payload: Data) -> Bool {
        var frame = Data([channel])
        var size = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &size) { frame.append(contentsOf: $0) }
        frame.append(payload)
        // End transfers with a short USB packet.
        if frame.count % 64 == 0 { frame.append(0) }
        writeLock.lock()
        defer { writeLock.unlock() }
        let sent = frame.withUnsafeBytes { bytes in
            asc_usb_write(handle, bytes.bindMemory(to: UInt8.self).baseAddress, Int32(bytes.count), 1500)
        }
        return Int(sent) == frame.count
    }

    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
    }
}
