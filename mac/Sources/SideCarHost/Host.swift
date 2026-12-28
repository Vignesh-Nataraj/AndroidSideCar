import AppKit
import ApplicationServices
import ScreenCaptureKit
import DisplayBridge

enum HostError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

final class CaptureOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    let encoder = VideoEncoder()
    let queue = DispatchQueue(label: "sidecar.capture")
    private var lastImage: CVImageBuffer?
    var canEncode: (() -> Bool)?
    private var needsLatestFrame = false
    let audioQueue = DispatchQueue(label: "sidecar.audio")
    let audio = AudioCapture()

    // Called on the capture queue when a viewer connects, even if the desktop is idle.
    func sendInitialFrame() {
        encoder.requestKeyFrame()
        if let lastImage {
            needsLatestFrame = !encoder.encode(lastImage, time: CMClockGetTime(CMClockGetHostTimeClock()))
        }
    }

    // Called on the capture queue when the viewer frees a slot. This also
    // delivers the final change if the desktop became idle while we were busy.
    func sendLatestIfNeeded() {
        guard needsLatestFrame, let lastImage, canEncode?() != false else { return }
        needsLatestFrame = !encoder.encode(lastImage, time: CMClockGetTime(CMClockGetHostTimeClock()))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        if type == .audio {
            audio.consume(sampleBuffer)
            return
        }
        guard type == .screen, sampleBuffer.isValid,
              let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastImage = image
        guard canEncode?() != false else {
            needsLatestFrame = true
            return
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let age = pts.isValid && pts.isNumeric ? CMTimeGetSeconds(CMTimeSubtract(now, pts)) : .infinity
        let time = age.isFinite && age >= 0 && age < 1 ? pts : now
        needsLatestFrame = !encoder.encode(image, time: time)
    }
}

@MainActor
final class Host: ObservableObject {
    static let shared = Host()
    @Published var status = "Stopped"
    @Published var running = false
    @Published var busy = false
    @Published var profile: DisplayProfile = .nativeHighRefresh
    @Published var enableAudio = true
    @Published var enableTouch = false
    @Published var enableWireless = false
    @Published var useDirectUSB = false
    @Published private(set) var latencySummary = "Waiting for viewer measurements"
    @Published var touchCode: String?
    @Published private(set) var wirelessCode: String?
    @Published private(set) var wirelessAddresses: [String] = []
    @Published private(set) var wirelessStatus = ""
    @Published private(set) var touchPermissionGranted = CGPreflightPostEventAccess()

    var controlSettingsName: String {
        let split = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(split)
            ? "System & App Protection Override" : "Accessibility"
    }

    func refreshPermission() { touchPermissionGranted = CGPreflightPostEventAccess() }

    func openControlSettings() {
        _ = CGRequestPostEventAccess()
        refreshPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
    private var display: ASCVirtualDisplay?
    private var stream: SCStream?
    private var output: CaptureOutput?
    private var server: USBServer?
    private var audioServer: AudioServer?
    private var wirelessServer: WirelessServer?
    private let width = 1400
    private let height = 990

    func start() async {
        guard !busy, !running else { return }
        busy = true
        defer { busy = false }
        do {
            guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                throw HostError.message("Allow Screen Recording in System Settings, then restart the app.")
            }
            refreshPermission()
            guard !enableTouch || touchPermissionGranted else {
                throw HostError.message("Allow control in \(controlSettingsName), or turn tablet touch off.")
            }
            status = "Creating virtual display"
            let selected = profile
            if useDirectUSB { await USBManager.shared.shutdown() }
            let display = try ASCVirtualDisplay(width: UInt(width), height: UInt(height),
                scale: UInt(selected.scale), refreshRate: Double(selected.refresh), serialNumber: selected.serial)
            self.display = display
            var modeReady = false
            for _ in 0..<25 {
                if display.selectWidth(UInt(width), height: UInt(height), scale: UInt(selected.scale), refreshRate: Double(selected.refresh)) {
                    modeReady = true
                    break
                }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            guard modeReady else { throw HostError.message("macOS could not activate the requested backing resolution.") }
            var target: SCDisplay?
            for _ in 0..<30 {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                target = content.displays.first { $0.displayID == display.displayID }
                if target != nil { break }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            guard let target else { throw HostError.message("The virtual display did not appear in ScreenCaptureKit.") }
            let output = CaptureOutput()
            try output.encoder.start(width: width * selected.scale, height: height * selected.scale,
                fps: selected.fps, hevc: selected.hevc, bitrate: selected.bitrate, requireHardware: useDirectUSB)
            self.output = output
            let code = enableTouch ? String(Int.random(in: 10_000_000...99_999_999)) : nil
            touchCode = code
            let server = USBServer(pairingCode: code, lowLatency: useDirectUSB)
            server.onMetrics = { [weak self, weak server] summary in
                Task { @MainActor in
                    guard let self, self.server === server else { return }
                    self.latencySummary = summary
                }
            }
            if enableTouch {
                let touch = TouchInput(display: display.displayID)
                server.onTouch = { touch.handle($0) }
                server.onDisconnect = { touch.release() }
            }
            self.server = server
            output.canEncode = { [weak server] in server?.canCaptureFrame() ?? false }
            server.onCapacityAvailable = { [weak output] in
                guard let output else { return }
                output.queue.async { output.sendLatestIfNeeded() }
            }
            server.onKeyFrameRequest = { [weak output] in
                guard let output else { return }
                output.queue.async { output.encoder.requestKeyFrame() }
            }
            output.encoder.onPacket = { [weak server] data in server?.send(data) }
            output.encoder.onFrameComplete = { [weak output] in
                guard let output else { return }
                output.queue.async { output.sendLatestIfNeeded() }
            }
            if enableAudio {
                let audioServer = AudioServer()
                self.audioServer = audioServer
                output.audio.onPacket = { [weak audioServer] data in audioServer?.send(data) }
                try audioServer.start()
            }
            let metadata = selected.metadata(audioPort: enableAudio ? 47824 : 0, metrics: useDirectUSB)
            server.onConnection = { [weak output, weak server] in
                server?.send(metadata)
                guard let output else { return }
                output.queue.async { output.sendInitialFrame() }
            }
            server.onStatus = { [weak self, weak server] message in
                Task { @MainActor in
                    guard let self, self.server === server else { return }
                    self.status = message
                }
            }
            try server.start()
            if enableWireless {
                let wireless = WirelessServer()
                self.wirelessServer = wireless
                wirelessCode = wireless.code
                wirelessAddresses = WirelessServer.addresses()
                wirelessStatus = "Starting wireless listener"
                wireless.onStatus = { [weak self, weak wireless] status in
                    Task { @MainActor in
                        guard let self, self.wirelessServer === wireless else { return }
                        self.wirelessStatus = status
                    }
                }
                try wireless.start()
            }
            let config = SCStreamConfiguration()
            config.width = width * selected.scale
            config.height = height * selected.scale
            config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(selected.fps))
            config.queueDepth = useDirectUSB ? 2 : 3
            config.showsCursor = true
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.capturesAudio = enableAudio
            config.sampleRate = 48_000
            config.channelCount = 2
            config.excludesCurrentProcessAudio = true
            let stream = SCStream(filter: SCContentFilter(display: target, excludingWindows: []),
                                  configuration: config, delegate: nil)
            self.stream = stream
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            if enableAudio {
                try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.audioQueue)
            }
            try await stream.startCapture()
            if useDirectUSB { try await DirectUSBManager.shared.start() }
            running = true
        } catch {
            await cleanUp()
            status = error.localizedDescription
        }
    }

    func stop() async {
        guard !busy else { return }
        busy = true
        await cleanUp()
        status = "Stopped"
        busy = false
    }

    private func cleanUp() async {
        await DirectUSBManager.shared.stop()
        if let stream { try? await stream.stopCapture() }
        stream = nil
        if let output {
            output.queue.sync { output.encoder.stop() }
            output.audioQueue.sync {}
        }
        output = nil
        server?.stop()
        server = nil
        audioServer?.stop()
        audioServer = nil
        wirelessServer?.stop()
        wirelessServer = nil
        wirelessCode = nil
        wirelessAddresses = []
        wirelessStatus = ""
        latencySummary = "Waiting for viewer measurements"
        if !useDirectUSB { USBManager.shared.startMonitoring() }
        display = nil
        running = false
        touchCode = nil
    }
}
