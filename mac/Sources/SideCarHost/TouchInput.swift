import AppKit
import ApplicationServices

/// Lives on the USB server queue. Coordinates are normalized to the virtual display.
final class TouchInput {
    private let display: CGDirectDisplayID
    private var pressed = false
    private var lastPoint = CGPoint.zero

    init(display: CGDirectDisplayID) { self.display = display }

    func handle(_ data: Data) {
        guard data.count == 17 else { return }
        let bytes = [UInt8](data)
        func number(_ offset: Int) -> Float {
            let bits = bytes[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            return Float(bitPattern: bits)
        }
        let x = number(1), y = number(5), dx = number(9), dy = number(13)
        guard x.isFinite, y.isFinite, dx.isFinite, dy.isFinite,
              (0...1).contains(x), (0...1).contains(y) else { return }
        let bounds = CGDisplayBounds(display)
        let point = CGPoint(x: bounds.minX + CGFloat(x) * max(0, bounds.width - 1),
                            y: bounds.minY + CGFloat(y) * max(0, bounds.height - 1))
        lastPoint = point
        switch bytes[0] {
        case 0:
            if pressed { release() }
            pressed = true
            mouse(.leftMouseDown, at: point)
        case 1:
            if pressed { mouse(.leftMouseDragged, at: point) }
        case 2:
            if pressed { mouse(.leftMouseUp, at: point); pressed = false }
        case 3:
            guard !pressed else { return }
            let vertical = Int32(max(-200, min(200, dy)))
            let horizontal = Int32(max(-200, min(200, dx)))
            if let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                   wheel1: vertical, wheel2: horizontal, wheel3: 0) {
                event.location = point
                event.post(tap: .cghidEventTap)
            }
        case 4: release()
        default: break
        }
    }

    func release() {
        if pressed {
            mouse(.leftMouseUp, at: lastPoint)
            pressed = false
        }
    }

    private func mouse(_ type: CGEventType, at point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                mouseButton: .left)?.post(tap: .cghidEventTap)
    }
}
