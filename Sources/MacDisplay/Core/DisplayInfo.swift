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

    var displayClass = DisplayClass.external
    var connection = "Unknown (driver did not report connector)"
    var identityKey: String? = nil
    var identityIsStable = true
    var logicalWidth = 0
    var logicalHeight = 0
    var edrPotential = 1.0
    var edrCurrent = 1.0
    var rotation: Double = 0
    var displayUUID = ""
    var registryPath = ""

    var supportsDDC: Bool { displayClass == .external && !isBuiltin && !isVirtual }
    var supportsVirtualHiDPI: Bool { displayClass == .external && identityIsStable }

    /// Stable key that survives reconnects/reboots, for persisting per-display settings.
    var persistentKey: String { identityKey ?? "\(vendorID)-\(modelID)-\(serialNumber)" + (isBuiltin ? "-builtin" : "") }

    var isHiDPI: Bool {
        if logicalWidth > 0 && logicalHeight > 0 { return pixelWidth > logicalWidth || pixelHeight > logicalHeight }
        let orientedWidth = Int(rotation.rounded()) % 180 == 90 ? pixelHeight : pixelWidth
        return orientedWidth > Int(bounds.width)
    }

    var currentModeDescription: String {
        let hz = refreshRate > 0 ? String(format: " @%gHz", (refreshRate * 100).rounded() / 100) : " · variable/system Hz"
        return "\(Int(bounds.width))×\(Int(bounds.height))\(isHiDPI ? " HiDPI" : "")\(hz)"
    }

    var nsScreen: NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }
}

/// Classify conservatively; transport metadata is optional and names are only a fallback.
enum DisplayClass: String {
    case builtin = "Built-in panel"
    case apple = "Apple / UltraFine native brightness"
    case external = "External monitor / TV"
    case clarity = "Clarity virtual screen"
    case airplay = "AirPlay"
    case sidecar = "Sidecar"
    case driver = "DisplayLink / virtual driver"

    static func classify(builtin: Bool, own: Bool, vendor: UInt32, name: String, metadata: [String: Any]) -> Self {
        let hint = (name + " " + (metadata["IODisplayLocation"] as? String ?? "")).lowercased()
        if own { return .clarity }
        if builtin { return .builtin }
        if ((metadata["kCGDisplayIsSidecar"] ?? metadata["kCGDisplayIsSidecarDisplay"]) as? NSNumber)?.boolValue == true || hint.contains("sidecar") || hint.contains("ipad") { return .sidecar }
        if (metadata["kCGDisplayIsAirPlay"] as? NSNumber)?.boolValue == true || hint.contains("airplay") { return .airplay }
        if (metadata["kCGDisplayIsVirtualDevice"] as? NSNumber)?.boolValue == true || hint.contains("displaylink") || hint.contains("virtual") { return .driver }
        if vendor == 0x610 || hint.contains("ultrafine") || hint.contains("studio display") || hint.contains("pro display xdr") { return .apple }
        return .external
    }
}

/// UUID fallback survives display-ID changes. Identical EDIDs use a connector-bound
/// identity; without a unique UUID or registry path, settings remain session-only.
enum DisplayIdentity {
    static func resolve(_ displays: inout [DisplayInfo], collisions: inout Set<String>, portBound: inout Set<String>, session: String) {
        var new = displays
        let grouped = Dictionary(grouping: new, by: \.persistentKey)
        collisions.formUnion(grouped.filter { $0.value.count > 1 }.keys)
        for (base, peers) in grouped {
            let uuids = peers.map(\.displayUUID)
            if peers.count > 1 && Set(uuids).count < peers.count { portBound.insert(base) }
        }
        for index in new.indices {
            let base = new[index].persistentKey
            if new[index].serialNumber == 0 || collisions.contains(base) {
                let peers = grouped[base] ?? []
                let uuid = new[index].displayUUID
                let path = new[index].registryPath
                let uniqueUUID = !portBound.contains(base) && !uuid.isEmpty && peers.filter { $0.displayUUID == uuid }.count == 1
                let uniquePath = !path.isEmpty && peers.filter { $0.registryPath == path }.count == 1
                if uniqueUUID { new[index].identityKey = base + ".uuid-" + uuid }
                else if uniquePath { new[index].identityKey = base + ".port-" + path }
                else {
                    new[index].identityKey = base + ".session-\(session)-\(new[index].id)"
                    new[index].identityIsStable = false
                }
            }
        }
        displays = new
    }
}
