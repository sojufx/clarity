import CoreGraphics

extension VirtualDisplayFeature {
    /// Standalone Clarity screens participate; linked sources are represented by their panel.
    func presetIncludes(_ display: DisplayInfo) -> Bool {
        configurations.contains { $0.physicalDisplayKey == nil && activeIDs[$0.id] == display.id }
    }

    /// Logical desktop source for a physical panel's Clarity HiDPI link.
    func presetSource(for display: DisplayInfo) -> CGDirectDisplayID {
        guard let configuration = configurations.first(where: { $0.physicalDisplayKey == display.persistentKey && $0.enabled }),
              let source = activeIDs[configuration.id], CGDisplayMirrorsDisplay(display.id) == source else { return display.id }
        return source
    }
}
