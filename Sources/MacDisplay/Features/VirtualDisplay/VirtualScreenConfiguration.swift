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
        if !(400...16384).contains(width) || !(400...16384).contains(height) {
            return "Backing dimensions must be between 400 × 400 and 16384 × 16384 pixels."
        }
        if width % 2 != 0 || height % 2 != 0 { return "Use even backing dimensions for HiDPI scaling." }
        if !refreshRate.isFinite || !(1...1000).contains(refreshRate) { return "Refresh rate must be between 1 and 1000 Hz." }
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
        // Scale both axes together, including portrait and unusual aspect ratios.
        // Integer multiples of the reduced ratio avoid stretching a 32:9 or 3:2 panel.
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let common = gcd(maximumWidth, maximumHeight)
        let unitW = maximumWidth / common, unitH = maximumHeight / common
        var sizes = [(maximumWidth, maximumHeight)]
        let longest = max(maximumWidth, maximumHeight)
        for candidate in [7680, 6400, 6016, 5120, 3840, 3440, 3200, 3008, 2880, 2560, 2304, 2048, 1920, 1728, 1680, 1600, 1440, 1280, 1024, 960, 800] where candidate < longest {
            let multiple = Int((Double(candidate) / Double(max(unitW, unitH))).rounded(.down))
            let w = unitW * multiple, h = unitH * multiple
            if min(w, h) >= 400, w <= maximumWidth, h <= maximumHeight,
               !sizes.contains(where: { $0 == (w, h) }) { sizes.append((w, h)) }
        }
        return sizes.map { ["width": NSNumber(value: $0.0), "height": NSNumber(value: $0.1)] }
    }

    static func orientedSize(width: Int, height: Int, rotation: Double, bounds: CGSize) -> (Int, Int) {
        guard Int(rotation.rounded()) % 180 == 90, bounds.width > 0, bounds.height > 0 else { return (width, height) }
        // Most drivers expose unrotated mode dimensions; a few already rotate them.
        let ratio = Double(width) / Double(height), visible = Double(bounds.width / bounds.height)
        return abs(log((1 / ratio) / visible)) < abs(log(ratio / visible)) ? (height, width) : (width, height)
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
