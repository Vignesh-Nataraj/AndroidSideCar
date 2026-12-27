// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AndroidSideCar",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SideCarHost", targets: ["SideCarHost"])],
    targets: [
        .target(name: "DisplayBridge", publicHeadersPath: "include",
                cSettings: [.unsafeFlags(["-fobjc-arc"])],
                linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("Foundation")]),
        .executableTarget(name: "DisplayProbe", dependencies: ["DisplayBridge"]),
        .executableTarget(name: "SideCarHost", dependencies: ["DisplayBridge"],
            linkerSettings: [.linkedFramework("ScreenCaptureKit"), .linkedFramework("VideoToolbox"), .linkedFramework("Network")]),
        .testTarget(name: "SideCarHostTests", dependencies: ["SideCarHost"])
    ]
)
