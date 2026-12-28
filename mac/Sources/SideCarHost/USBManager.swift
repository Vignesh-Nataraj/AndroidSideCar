import Foundation
import Combine

/// Manages only the two reverse sockets used by this app on an attached USB device.
@MainActor
final class USBManager: ObservableObject {
    static let shared = USBManager()

    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
    }

    @Published private(set) var status = "Checking USB devices"
    @Published private(set) var devices: [Device] = []
    @Published var selectedID: String?

    private var monitor: Task<Void, Never>?
    private var owned: [String: Set<String>] = [:]
    private var launchedDevice: String?
    private var lastDevice: String?
    private let ports = ["tcp:47821", "tcp:47824"]

    nonisolated private static func adbPath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let env = ProcessInfo.processInfo.environment
        let directories = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        let sdk = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"]].compactMap { $0 }
        let candidates = directories.map { $0 + "/adb" }
            + sdk.map { $0 + "/platform-tools/adb" }
            + ["\(home)/Library/Android/sdk/platform-tools/adb",
               "/opt/homebrew/bin/adb", "/usr/local/bin/adb",
               "/opt/homebrew/share/android-commandlinetools/platform-tools/adb"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated private static func run(_ executable: String, _ arguments: [String]) -> (Int32, String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func startMonitoring() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            }
        }
    }

    private func refresh() async {
        guard let adb = Self.adbPath() else {
            status = "Android platform-tools (adb) not found"
            devices = []
            return
        }
        let listing = await Task.detached { Self.run(adb, ["devices", "-l"]) }.value
        guard !Task.isCancelled else { return }
        guard listing.0 == 0 else {
            status = "Could not communicate with ADB"
            devices = []
            return
        }
        let lines = listing.1.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        let usbLines = lines.filter { $0.count >= 2 && $0.contains(where: { $0.hasPrefix("usb:") }) }
        let available = usbLines.filter { $0[1] == "device" }.map { fields in
            let model = fields.first(where: { $0.hasPrefix("model:") })?
                .dropFirst(6).replacingOccurrences(of: "_", with: " ") ?? "Android device"
            return Device(id: fields[0], name: model)
        }
        if devices != available { devices = available }
        let chosen: String?
        if let selectedID, available.contains(where: { $0.id == selectedID }) {
            chosen = selectedID
        } else if available.count == 1 {
            chosen = available[0].id
            selectedID = chosen
        } else {
            chosen = nil
            selectedID = nil
        }
        if chosen != lastDevice {
            if let previous = lastDevice { await release(adb, device: previous) }
            lastDevice = chosen
            launchedDevice = nil
        }
        guard let chosen else {
            if available.count > 1 { status = "Select a USB device" }
            else if usbLines.contains(where: { $0[1] == "unauthorized" }) ||
                        lines.contains(where: { $0.count >= 2 && $0[1] == "unauthorized" }) {
                status = "Authorize USB debugging on the tablet"
            } else { status = "Connect a tablet with a USB data cable" }
            return
        }
        let requestedPorts = ports
        let result = await Task.detached { Self.configure(adb, device: chosen, ports: requestedPorts) }.value
        owned[chosen, default: []].formUnion(result.created)
        guard !Task.isCancelled else { return }
        guard result.error == nil else {
            status = result.error ?? "USB forwarding failed"
            return
        }
        status = "USB forwarding ready"
        if launchedDevice != chosen {
            let launch = await Task.detached {
                Self.run(adb, ["-s", chosen, "shell", "am", "start", "-n",
                               "dev.androidsidecar.viewer/.ViewerActivity"])
            }.value
            guard !Task.isCancelled else { return }
            launchedDevice = chosen
            if launch.0 != 0 || launch.1.contains("Error:") {
                status = "USB ready. Install or open the AndroidSideCar viewer"
            }
        }
    }

    private struct SetupResult {
        var created: Set<String> = []
        var error: String?
    }

    nonisolated private static func configure(_ adb: String, device: String, ports: [String]) -> SetupResult {
        var result = SetupResult()
        let prefix = ["-s", device, "reverse"]
        let listing = run(adb, prefix + ["--list"])
        guard listing.0 == 0 else {
            result.error = "Could not read USB forwarding"
            return result
        }
        let mappings = listing.1.split(separator: "\n").compactMap { line -> (String, String)? in
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 2 else { return nil }
            return (fields[fields.count - 2], fields[fields.count - 1])
        }
        for port in ports {
            if let existing = mappings.first(where: { $0.0 == port }) {
                if existing.1 != port {
                    result.error = "USB port \(port) is already mapped elsewhere"
                    return result
                }
                continue
            }
            let created = run(adb, prefix + ["--no-rebind", port, port])
            guard created.0 == 0 else {
                result.error = "Could not forward USB port \(port)"
                return result
            }
            result.created.insert(port)
        }
        return result
    }

    private func release(_ adb: String, device: String) async {
        guard let ports = owned.removeValue(forKey: device), !ports.isEmpty else { return }
        await Task.detached {
            let prefix = ["-s", device, "reverse"]
            let listing = Self.run(adb, prefix + ["--list"])
            guard listing.0 == 0 else { return }
            let lines = listing.1.split(separator: "\n")
            for port in ports where lines.contains(where: {
                let fields = $0.split(whereSeparator: \.isWhitespace).map(String.init)
                return fields.count >= 2 && fields.suffix(2).allSatisfy { $0 == port }
            }) {
                _ = Self.run(adb, prefix + ["--remove", port])
            }
        }.value
    }

    func shutdown() async {
        monitor?.cancel()
        await monitor?.value
        monitor = nil
        if let adb = Self.adbPath() {
            for device in Array(owned.keys) { await release(adb, device: device) }
        }
    }
}
