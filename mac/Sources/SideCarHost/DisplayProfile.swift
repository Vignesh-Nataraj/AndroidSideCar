import Foundation

enum DisplayProfile: String, CaseIterable, Identifiable {
    case nativeHighRefresh = "2.8K · 40 fps · 120 Hz panel (HEVC)"
    case native48 = "2.8K · 48 fps · 48 Hz panel (HEVC)"
    case fast120 = "1400 × 990 · 120 fps · 120 Hz panel (H.264)"
    case compatible60 = "1400 × 990 · 60 fps (H.264)"

    var id: String { rawValue }
    var scale: Int { self == .nativeHighRefresh || self == .native48 ? 2 : 1 }
    var fps: Int {
        switch self {
        case .nativeHighRefresh: return 40
        case .native48: return 48
        case .fast120: return 120
        case .compatible60: return 60
        }
    }
    var refresh: Int { self == .nativeHighRefresh ? 120 : fps }
    var hevc: Bool { scale == 2 }
    var bitrate: Int {
        switch self {
        case .nativeHighRefresh, .native48: return 40_000_000
        case .fast120: return 24_000_000
        case .compatible60: return 12_000_000
        }
    }
    var serial: UInt32 {
        switch self {
        case .nativeHighRefresh: return 0xA5C020
        case .native48: return 0xA5C021
        case .fast120: return 0xA5C022
        case .compatible60: return 0xA5C023
        }
    }
    func metadata(audioPort: Int, metrics: Bool = false) -> Data {
        var payload = Data()
        var values = [1400 * scale, 990 * scale, fps, hevc ? 1 : 0, refresh, audioPort, 1]
        if metrics { values.append(1) }
        for value in values {
            var number = UInt32(value).bigEndian
            withUnsafeBytes(of: &number) { payload.append(contentsOf: $0) }
        }
        return Wire.packet(type: 8, payload: payload)
    }
}
