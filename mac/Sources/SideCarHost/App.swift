import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { @MainActor in
            await Host.shared.stop()
            await USBManager.shared.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct AndroidSideCarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var host = Host.shared
    @StateObject private var usb = USBManager.shared
    @State private var autoStarted = false
    var body: some Scene {
        WindowGroup("AndroidSideCar") {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().interpolation(.high)
                        .frame(width: 58, height: 58)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("AndroidSideCar").font(.largeTitle.bold())
                        Text("Extend your Mac desktop to an Android tablet.")
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
                HStack {
                    Circle().fill(host.running ? Color.green : Color.gray).frame(width: 10, height: 10)
                    Text(host.status).textSelection(.enabled)
                }
                HStack {
                    Image(systemName: "cable.connector")
                    Text(usb.status).font(.callout).textSelection(.enabled)
                }
                .foregroundStyle(.secondary)
                if usb.devices.count > 1 {
                    Picker("USB tablet", selection: $usb.selectedID) {
                        Text("Select a tablet").tag(nil as String?)
                        ForEach(usb.devices) { device in
                            Text("\(device.name) · \(device.id.suffix(4))").tag(Optional(device.id))
                        }
                    }
                }
                Picker("Display quality", selection: $host.profile) {
                    ForEach(DisplayProfile.allCases) { profile in
                        Text(profile.rawValue).tag(profile)
                    }
                }
                .disabled(host.running || host.busy)
                Text("2.8K uses a 1400 × 990 HiDPI desktop. Panel refresh and streamed frames per second are separate.")
                    .font(.callout).foregroundStyle(.secondary)
                Toggle("Stream Mac audio to tablet", isOn: $host.enableAudio)
                    .disabled(host.running || host.busy)
                Toggle("Enable tablet touch", isOn: $host.enableTouch)
                    .disabled(host.running || host.busy)
                if host.enableTouch && !host.touchPermissionGranted {
                    HStack {
                        Button("Open control settings") { host.openControlSettings() }
                        Button("Show this app in Finder") { host.revealApp() }
                    }
                    Text("In System Settings → Privacy & Security → \(host.controlSettingsName), use + to add this copy of AndroidSideCar and allow control. macOS may ask you to authenticate.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if host.enableTouch && host.touchPermissionGranted {
                    Label("Touch control permission granted", systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(.green)
                }
                if let code = host.touchCode {
                    Text("Tablet touch pairing code: \(code)")
                        .font(.headline.monospacedDigit()).textSelection(.enabled)
                }
                HStack {
                    Button("Start display") { Task { await host.start() } }
                        .disabled(host.running || host.busy)
                    Button("Stop") { Task { await host.stop() } }
                        .disabled(!host.running || host.busy)
                }
                Text("Connect a tablet with USB debugging enabled. AndroidSideCar configures USB forwarding and opens the installed viewer automatically.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Arrange the tablet in System Settings → Displays after starting.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .task {
                usb.startMonitoring()
                if !autoStarted && ProcessInfo.processInfo.arguments.contains("--start") {
                    autoStarted = true
                    await host.start()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                host.refreshPermission()
            }
            .task {
                while !Task.isCancelled {
                    host.refreshPermission()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
            .padding(24)
            .frame(width: 480, alignment: .leading)
        }
        .windowResizability(.contentSize)
    }
}
