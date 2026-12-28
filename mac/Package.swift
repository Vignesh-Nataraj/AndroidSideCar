// swift-tools-version: 5.9
import PackageDescription
import Foundation

let libusbRoots = [ProcessInfo.processInfo.environment["ASC_LIBUSB_ROOT"],
                   "/opt/homebrew/opt/libusb", "/usr/local/opt/libusb"].compactMap { $0 }
let libusbRoot = libusbRoots.first {
    FileManager.default.fileExists(atPath: $0 + "/include/libusb-1.0/libusb.h")
} ?? libusbRoots[0]

let package = Package(
    name: "AndroidSideCar",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SideCarHost", targets: ["SideCarHost"])],
    targets: [
        .target(name: "USBTransport", publicHeadersPath: "include",
                cSettings: [.unsafeFlags(["-I", libusbRoot + "/include/libusb-1.0"])],
                linkerSettings: [.unsafeFlags(["-L", libusbRoot + "/lib"]), .linkedLibrary("usb-1.0")]),
        .target(name: "DisplayBridge", publicHeadersPath: "include",
                cSettings: [.unsafeFlags(["-fobjc-arc"])],
                linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("Foundation")]),
        .executableTarget(name: "DisplayProbe", dependencies: ["DisplayBridge"]),
        .executableTarget(name: "SideCarHost", dependencies: ["DisplayBridge", "USBTransport"],
            linkerSettings: [.linkedFramework("ScreenCaptureKit"), .linkedFramework("VideoToolbox"), .linkedFramework("Network")]),
        .testTarget(name: "SideCarHostTests", dependencies: ["SideCarHost"])
    ]
)
