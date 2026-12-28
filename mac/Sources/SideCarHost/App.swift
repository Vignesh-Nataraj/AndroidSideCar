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
    @StateObject private var directUSB = DirectUSBManager.shared
    @State private var autoStarted = false
    @State private var showTouchPrivacy = false
    @State private var showPrivacy = false
    @State private var previousProfile: DisplayProfile = .nativeHighRefresh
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
                if !host.useDirectUSB { HStack {
                    Image(systemName: "cable.connector")
                    Text(usb.status).font(.callout).textSelection(.enabled)
                }
                .foregroundStyle(.secondary) }
                Toggle("Direct USB low latency mode", isOn: $host.useDirectUSB)
                    .disabled(host.running || host.busy)
                    .onChange(of: host.useDirectUSB) { enabled in
                        Task {
                            if enabled {
                                previousProfile = host.profile
                                host.profile = .fast120
                                host.enableWireless = false
                                await usb.shutdown()
                                directUSB.monitorDevices()
                            } else {
                                host.profile = previousProfile
                                directUSB.stopMonitoring()
                                usb.startMonitoring()
                            }
                        }
                    }
                if host.useDirectUSB {
                    Text(directUSB.status).font(.callout).foregroundStyle(.secondary)
                    if !host.running {
                        Picker("USB tablet", selection: $directUSB.selected) {
                            Text("Select a tablet").tag(nil as UInt64?)
                            ForEach(directUSB.devices) { device in
                                Text(device.name).tag(Optional(device.id))
                            }
                        }
                    }
                    Text("Direct USB requires hardware encoding. Approve the accessory on the tablet when prompted.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !host.useDirectUSB && usb.devices.count > 1 {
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
                Toggle("Enable wireless connection", isOn: $host.enableWireless)
                    .disabled(host.running || host.busy || host.useDirectUSB)
                if host.enableWireless {
                    Text("Allows encrypted connections from your tablet on the local network. Share the session code only with your tablet.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Enable tablet touch", isOn: Binding(
                    get: { host.enableTouch },
                    set: { value in
                        if value { showTouchPrivacy = true } else { host.enableTouch = false }
                    }
                ))
                    .disabled(host.running || host.busy)
                Button("Privacy information") { showPrivacy = true }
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
                if host.running {
                    Label(host.latencySummary, systemImage: "speedometer")
                        .font(.callout).textSelection(.enabled)
                }
                if let code = host.wirelessCode {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(host.wirelessStatus).font(.headline)
                        Text("Mac address: " + (host.wirelessAddresses.isEmpty
                            ? "Check Network settings" : host.wirelessAddresses.joined(separator: ", ")))
                            .textSelection(.enabled)
                        Text(code).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        Button("Copy wireless code") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(code, forType: .string)
                        }
                        Text("Enter the address and code in the Android viewer. Copying puts the code on your system clipboard.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Start display") { Task { await host.start() } }
                        .disabled(host.running || host.busy || (host.useDirectUSB && directUSB.selected == nil))
                    Button("Stop") { Task { await host.stop() } }
                        .disabled(!host.running || host.busy)
                }
                Text("USB is configured automatically. For Wi-Fi, enable wireless, start the display, then enter the Mac address and session code in the tablet viewer.")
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
            .alert("Enable tablet touch?", isPresented: $showTouchPrivacy) {
                Button("Enable touch") { host.enableTouch = true }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Touch sends pointer events to your Mac after pairing. macOS control permission can grant broad access to other apps and data. AndroidSideCar uses it to post pointer events and does not save or publish touch events.")
            }
            .alert("Privacy", isPresented: $showPrivacy) {
                Button("Done", role: .cancel) {}
            } message: {
                Text("Screen and optional audio are streamed directly to the tablet. AndroidSideCar does not save or publish screen content, audio, touch events or session codes. Wireless traffic is encrypted on your local network. Keep the session code private.")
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
