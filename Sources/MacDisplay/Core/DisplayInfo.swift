import CoreGraphics
import AppKit

/// Snapshot of one online display.
struct DisplayInfo: Identifiable, Hashable {
    let id: CGDirectDisplayID
    let name: String
    let vendorID: UInt32
    let modelID: UInt32
    let serialNumber: UInt32
    let isBuiltin: Bool
    /// True for displays created by our VirtualDisplay feature (or other virtual displays).
    let isVirtual: Bool
    let isMain: Bool
    let isMirrored: Bool
    /// Logical (points) bounds in global display space.
    let bounds: CGRect
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double

    /// Stable key that survives reconnects/reboots, for persisting per-display settings.
    var persistentKey: String { "\(vendorID)-\(modelID)-\(serialNumber)" + (isBuiltin ? "-builtin" : "") }

    var isHiDPI: Bool { pixelWidth > Int(bounds.width) }

    var currentModeDescription: String {
        let hz = refreshRate > 0 ? " @\(Int(refreshRate.rounded()))Hz" : ""
        return "\(Int(bounds.width))×\(Int(bounds.height))\(isHiDPI ? " HiDPI" : "")\(hz)"
    }

    var nsScreen: NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }
}
