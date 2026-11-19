import CoreGraphics

extension VirtualDisplayFeature {
    /// Logical desktop source for a physical panel's Clarity HiDPI link.
    func presetSource(for display: DisplayInfo) -> CGDirectDisplayID {
        guard let configuration = configurations.first(where: { $0.physicalDisplayKey == display.persistentKey && $0.enabled }),
              let source = activeIDs[configuration.id], CGDisplayMirrorsDisplay(display.id) == source else { return display.id }
        return source
    }
}
