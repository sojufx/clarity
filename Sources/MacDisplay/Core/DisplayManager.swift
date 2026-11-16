import AppKit
import CoreGraphics
import Combine
import CPrivate

/// Tracks online displays and publishes changes.
final class DisplayManager: ObservableObject {
    @Published private(set) var displays: [DisplayInfo] = []
    /// Fires after any reconfiguration (connect, disconnect, mode change, mirroring...).
    let didReconfigure = PassthroughSubject<Void, Never>()

    /// Display IDs that should be reported as virtual (registered by VirtualDisplay feature).
    var knownVirtualDisplayIDs: Set<CGDirectDisplayID> = [] { didSet { refresh() } }

    // Once a collision is seen, retain disambiguation after one peer disconnects.
    private var collisionBases = Set(UserDefaults.standard.stringArray(forKey: "display.identityCollisions") ?? [])
    private var portBoundBases = Set(UserDefaults.standard.stringArray(forKey: "display.portBoundIdentities") ?? [])
    private let sessionIdentity = UUID().uuidString
    private var pendingRefresh = false

    private let callback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
        let manager = Unmanaged<DisplayManager>.fromOpaque(userInfo).takeUnretainedValue()
        // CoreGraphics may call back off-main. Coalescing and NSScreen are main-only.
        DispatchQueue.main.async { [weak manager] in manager?.scheduleRefresh() }
    }

    init() {
        refresh()
        CGDisplayRegisterReconfigurationCallback(callback, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        CGDisplayRemoveReconfigurationCallback(callback, Unmanaged.passUnretained(self).toOpaque())
    }

    private func scheduleRefresh() {
        guard !pendingRefresh else { return }
        pendingRefresh = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.pendingRefresh = false
            self.refresh()
            self.didReconfigure.send()
        }
    }

    func refresh() {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)

        let screensByID = Dictionary(uniqueKeysWithValues: NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, NSScreen)? in
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return (n.uint32Value, screen)
        })

        var new = ids.prefix(Int(count)).map { id -> DisplayInfo in
            let mode = CGDisplayCopyDisplayMode(id)
            let metadata = MDDisplayMetadata(id) ?? [:]
            let productNames = metadata["DisplayProductName"] as? [String: String] ?? [:]
            let name = screensByID[id]?.localizedName ?? productNames["en_US"] ?? productNames.values.sorted().first
                ?? (CGDisplayIsBuiltin(id) != 0 ? "Built-in Display" : "Display \(id)")
            let kind = DisplayClass.classify(builtin: CGDisplayIsBuiltin(id) != 0,
                own: knownVirtualDisplayIDs.contains(id), vendor: CGDisplayVendorNumber(id), name: name, metadata: metadata)
            var info = DisplayInfo(
                id: id,
                name: name,
                vendorID: CGDisplayVendorNumber(id),
                modelID: CGDisplayModelNumber(id),
                serialNumber: CGDisplaySerialNumber(id),
                isBuiltin: CGDisplayIsBuiltin(id) != 0,
                isVirtual: [.clarity, .driver, .airplay, .sidecar].contains(kind),
                isMain: CGDisplayIsMain(id) != 0,
                isMirrored: CGDisplayIsInMirrorSet(id) != 0,
                bounds: CGDisplayBounds(id),
                pixelWidth: mode?.pixelWidth ?? CGDisplayPixelsWide(id),
                pixelHeight: mode?.pixelHeight ?? CGDisplayPixelsHigh(id),
                refreshRate: mode?.refreshRate ?? 0
            )
            info.logicalWidth = mode?.width ?? 0
            info.logicalHeight = mode?.height ?? 0
            info.displayClass = kind
            info.edrPotential = Double(screensByID[id]?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1)
            info.edrCurrent = Double(screensByID[id]?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
            info.rotation = CGDisplayRotation(id)
            info.displayUUID = metadata["kCGDisplayUUID"] as? String ?? ""
            info.registryPath = metadata["IODisplayLocation"] as? String ?? ""
            if info.isBuiltin { info.connection = "Internal" }
            else if info.isVirtual { info.connection = kind.rawValue }
            else if let transport = metadata["kDisplayTransportType"] as? NSNumber {
                // The private numeric enum is not stable across OS releases. Do not label
                // an HDMI-capable EDID as an HDMI cable (USB-C/DP can expose the same EDID).
                info.connection = "Driver transport \(transport) · connector unknown (USB-C/DP/HDMI/Thunderbolt)"
            }
            return info
        }
        .sorted { ($0.isMain ? 0 : 1, $0.bounds.minX) < ($1.isMain ? 0 : 1, $1.bounds.minX) }

        DisplayIdentity.resolve(&new, collisions: &collisionBases, portBound: &portBoundBases, session: sessionIdentity)
        UserDefaults.standard.set(Array(portBoundBases).sorted(), forKey: "display.portBoundIdentities")
        UserDefaults.standard.set(Array(collisionBases).sorted(), forKey: "display.identityCollisions")
        if new != displays { displays = new }
    }

    func display(_ id: CGDirectDisplayID) -> DisplayInfo? { displays.first { $0.id == id } }
}
