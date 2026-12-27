import Foundation
import CoreGraphics
import DisplayBridge

let rate = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]) ?? 120 : 120
let scale = CommandLine.arguments.count > 2 ? UInt(CommandLine.arguments[2]) ?? 2 : 2
do {
    try autoreleasepool {
        let display = try ASCVirtualDisplay(width: 1400, height: 990, scale: scale,
                                            refreshRate: rate, serialNumber: 0xA5C099)
        let id = display.displayID
        print("Virtual display ID: \(id)")
        print("Active: \(CGDisplayIsActive(id) != 0), mirroring: \(CGDisplayIsInMirrorSet(id) != 0)")
        if let mode = CGDisplayCopyDisplayMode(id) {
            print("Logical: \(mode.width)x\(mode.height), pixels: \(mode.pixelWidth)x\(mode.pixelHeight), Hz: \(mode.refreshRate)")
        }
        Thread.sleep(forTimeInterval: 1)
        withExtendedLifetime(display) {}
    }
} catch {
    fputs("Display probe failed: \(error.localizedDescription)\n", stderr)
    exit(1)
}
