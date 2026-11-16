import AppKit
import CoreGraphics
import Combine

/// Tracks online displays and publishes changes.
final class DisplayManager: ObservableObject {
    @Published private(set) var displays: [DisplayInfo] = []
    /// Fires after any reconfiguration (connect, disconnect, mode change, mirroring...).
    let didReconfigure = PassthroughSubject<Void, Never>()

    /// Display IDs that should be reported as virtual (registered by VirtualDisplay feature).
    var knownVirtualDisplayIDs: Set<CGDirectDisplayID> = [] { didSet { refresh() } }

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

        let new = ids.prefix(Int(count)).map { id -> DisplayInfo in
            let mode = CGDisplayCopyDisplayMode(id)
            let name = screensByID[id]?.localizedName
                ?? (CGDisplayIsBuiltin(id) != 0 ? "Built-in Display" : "Display \(id)")
            return DisplayInfo(
                id: id,
                name: name,
                vendorID: CGDisplayVendorNumber(id),
                modelID: CGDisplayModelNumber(id),
                serialNumber: CGDisplaySerialNumber(id),
                isBuiltin: CGDisplayIsBuiltin(id) != 0,
                isVirtual: knownVirtualDisplayIDs.contains(id),
                isMain: CGDisplayIsMain(id) != 0,
                isMirrored: CGDisplayIsInMirrorSet(id) != 0,
                bounds: CGDisplayBounds(id),
                pixelWidth: mode?.pixelWidth ?? CGDisplayPixelsWide(id),
                pixelHeight: mode?.pixelHeight ?? CGDisplayPixelsHigh(id),
                refreshRate: mode?.refreshRate ?? 0
            )
        }
        .sorted { ($0.isMain ? 0 : 1, $0.bounds.minX) < ($1.isMain ? 0 : 1, $1.bounds.minX) }

        if new != displays { displays = new }
    }

    func display(_ id: CGDirectDisplayID) -> DisplayInfo? { displays.first { $0.id == id } }
}
