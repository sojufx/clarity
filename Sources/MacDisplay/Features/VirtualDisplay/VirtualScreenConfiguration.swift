import Foundation
import CoreGraphics

struct VirtualScreenConfiguration: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = "Virtual Screen"
    /// Maximum backing pixel dimensions; HiDPI modes use half these dimensions in points.
    var width = 3840
    var height = 2160
    var refreshRate = 60.0
    var hiDPI = true
    var millimetersWide = 600.0
    var millimetersHigh = 337.5
    var serial = UInt32.random(in: 1...UInt32.max)
    var autoCreate = true
    var physicalDisplayKey: String?
    var enabled = true

    var validationError: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a screen name." }
        if !(640...16384).contains(width) || !(400...16384).contains(height) {
            return "Backing dimensions must be between 640 × 400 and 16384 × 16384 pixels."
        }
        if width % 2 != 0 || height % 2 != 0 { return "Use even backing dimensions for HiDPI scaling." }
        if !refreshRate.isFinite || !(24...240).contains(refreshRate) { return "Refresh rate must be between 24 and 240 Hz." }
        if !millimetersWide.isFinite || !millimetersHigh.isFinite || !(10...5000).contains(millimetersWide) || !(10...5000).contains(millimetersHigh) {
            return "Physical dimensions must be between 10 and 5000 mm."
        }
        if serial == 0 { return "Serial number must be greater than zero." }
        return nil
    }

    /// CGVirtualDisplay interprets the mode dimensions as points when hiDPI is enabled.
    /// Keep every 2× backing surface within the descriptor's maximum pixel dimensions.
    var modes: [[String: NSNumber]] {
        let divisor = hiDPI ? 2 : 1
        let maximumWidth = width / divisor
        let maximumHeight = height / divisor
        let ratio = Double(width) / Double(height)
        var sizes = [(maximumWidth, maximumHeight)]
        for candidate in [3200, 3008, 2880, 2560, 2304, 2048, 1920, 1728, 1680, 1600, 1440, 1280, 1024, 960, 800] where candidate < maximumWidth {
            let h = Int((Double(candidate) / ratio / 2).rounded()) * 2
            if h >= 400 && h <= maximumHeight { sizes.append((candidate, h)) }
        }
        return sizes.map { ["width": NSNumber(value: $0.0), "height": NSNumber(value: $0.1)] }
    }

    static let presets: [(String, Int, Int)] = [
        ("16:9 · 4K", 3840, 2160), ("16:9 · 5K", 5120, 2880),
        ("16:10", 3840, 2400), ("21:9 · Ultrawide", 5120, 2160),
        ("32:9 · Super ultrawide", 7680, 2160)
    ]

    static func preset(_ index: Int) -> Self {
        let preset = presets[index]
        var screen = Self()
        screen.name = "Virtual \(preset.0)"
        screen.width = preset.1
        screen.height = preset.2
        screen.millimetersHigh = screen.millimetersWide * Double(screen.height) / Double(screen.width)
        return screen
    }
}
