import AppKit
import SwiftUI
import Combine
import CoreGraphics
import CPrivate
import IOKit.graphics

final class VirtualDisplayFeature: DisplayFeature, ObservableObject {
    let id = "virtualdisplay"
    let title = "Virtual Screens"
    let symbolName = "rectangle.on.rectangle"
    @Published private(set) var configurations: [VirtualScreenConfiguration] = []
    @Published private(set) var activeIDs: [UUID: CGDirectDisplayID] = [:]
    @Published private(set) var error: String?
    @Published private(set) var unavailableReason: String?

    private struct LiveScreen {
        let object: NSObject // The last strong reference owns the screen's lifetime.
        let displayID: CGDirectDisplayID
        var physicalID: CGDirectDisplayID?
    }
    private var live: [UUID: LiveScreen] = [:]
    private weak var context: AppContext?
    private var subscription: AnyCancellable?
    private var running = false
    private var reconciling = false
    private var failedConnections: Set<String> = []
    private var mirrorAttempts: [UUID: Int] = [:]
    private let logger = Log.make("virtualdisplay")
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func start(context: AppContext) {
        guard !running else { return }
        self.context = context
        running = true
        unavailableReason = MDVirtualDisplayUnavailableReason()
        if let data = defaults.data(forKey: "\(id).screens") {
            do {
                let saved = try JSONDecoder().decode([VirtualScreenConfiguration].self, from: data)
                var identifiers = Set<UUID>()
                var physicalKeys = Set<String>()
                configurations = saved.filter { screen in
                    guard identifiers.insert(screen.id).inserted else { return false }
                    if let key = screen.physicalDisplayKey { return physicalKeys.insert(key).inserted }
                    return true
                }
            } catch { report("Could not read saved virtual screens: \(error.localizedDescription)") }
        }
        subscription = context.displays.didReconfigure.receive(on: DispatchQueue.main).sink { [weak self] in
            self?.reconcile()
        }
        reconcile()
    }

    func stop() {
        running = false
        subscription = nil
        mirrorAttempts.removeAll()
        // Never release a mirror source until its physical followers have been detached.
        for identifier in Array(live.keys) { _ = destroy(identifier) }
    }

    private func persist() {
        do { defaults.set(try JSONEncoder().encode(configurations), forKey: "\(id).screens") }
        catch { report("Could not save virtual screens: \(error.localizedDescription)") }
    }

    private func report(_ message: String) {
        error = message
        logger.error("\(message, privacy: .public)")
    }

    func clearError() { error = nil }

    func addPreset(_ index: Int) { save(VirtualScreenConfiguration.preset(index)) }

    func save(_ configuration: VirtualScreenConfiguration) {
        guard !configurations.contains(where: { $0.id != configuration.id && $0.serial == configuration.serial }) else {
            report("Another virtual screen already uses this serial number.")
            return
        }
        guard let reason = configuration.validationError else {
            if let existing = configurations.firstIndex(where: { $0.id == configuration.id }) {
                let previous = configurations[existing]
                guard previous != configuration else { return }
                guard destroy(configuration.id) else { return }
                configurations[existing] = configuration
            } else { configurations.append(configuration) }
            persist()
            error = nil
            if configuration.physicalDisplayKey == nil && configuration.enabled {
                _ = create(configuration)
            } else {
                if let key = configuration.physicalDisplayKey { failedConnections.remove(key) }
                reconcile()
            }
            return
        }
        report(reason)
    }

    func remove(_ identifier: UUID) {
        guard destroy(identifier) else { return }
        configurations.removeAll { $0.id == identifier }
        persist()
    }

    func setActive(_ enabled: Bool, configuration: VirtualScreenConfiguration) {
        guard let index = configurations.firstIndex(where: { $0.id == configuration.id }) else { return }
        if enabled {
            guard create(configuration) else { return }
        } else {
            guard destroy(configuration.id) else { return }
        }
        configurations[index].enabled = enabled
        persist()
    }

    func isEnabled(for display: DisplayInfo) -> Bool {
        configurations.contains { $0.physicalDisplayKey == display.persistentKey && $0.enabled }
    }

    func mirrorName(for display: DisplayInfo) -> String? {
        guard let screen = configurations.first(where: { $0.physicalDisplayKey == display.persistentKey }),
              live[screen.id]?.physicalID != nil else { return nil }
        return screen.name
    }

    func setHiDPI(_ enabled: Bool, for display: DisplayInfo) {
        guard !display.isBuiltin, !display.isVirtual, running else { return }
        if let index = configurations.firstIndex(where: { $0.physicalDisplayKey == display.persistentKey }) {
            if !enabled && !destroy(configurations[index].id) { return }
            configurations[index].enabled = enabled
        } else if enabled {
            guard CGDisplayIsInMirrorSet(display.id) == 0 else {
                report("Stop this display’s existing mirroring before enabling HiDPI.")
                return
            }
            let native = nativeSize(for: display)
            var screen = VirtualScreenConfiguration()
            screen.name = "\(display.name) HiDPI"
            screen.width = native.0 * 2
            screen.height = native.1 * 2
            let mm = CGDisplayScreenSize(display.id)
            if mm.width > 0 && mm.height > 0 {
                screen.millimetersWide = mm.width
                screen.millimetersHigh = mm.height
            }
            screen.refreshRate = display.refreshRate > 0 ? min(240, max(24, display.refreshRate)) : 60
            screen.physicalDisplayKey = display.persistentKey
            if let reason = screen.validationError { report(reason); return }
            configurations.append(screen)
        }
        failedConnections.remove(display.persistentKey)
        error = nil
        persist()
        reconcile()
    }

    private func nativeSize(for display: DisplayInfo) -> (Int, Int) {
        let modes = (CGDisplayCopyAllDisplayModes(display.id, nil) as? [CGDisplayMode]) ?? []
        let flagged = modes.filter { $0.ioFlags & UInt32(kDisplayModeNativeFlag) != 0 }
        // Prefer the hardware-native flag; older drivers may only expose unscaled surfaces.
        let candidates = flagged.isEmpty
            ? modes.filter { $0.width == $0.pixelWidth && $0.height == $0.pixelHeight }
            : flagged
        let native = candidates.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
        let size = (native?.pixelWidth ?? display.pixelWidth, native?.pixelHeight ?? display.pixelHeight)
        let rotation = Int(CGDisplayRotation(display.id).rounded()) % 180
        return rotation == 90 ? (size.1, size.0) : size
    }

    @discardableResult
    private func create(_ configuration: VirtualScreenConfiguration) -> Bool {
        guard live[configuration.id] == nil else { return true }
        guard running, unavailableReason == nil else {
            report(unavailableReason ?? "Virtual screens are stopped.")
            return false
        }
        if let reason = configuration.validationError { report(reason); return false }
        var displayID: UInt32 = 0
        var apiError: NSString?
        guard let object = MDCreateVirtualDisplay(configuration.name, UInt32(configuration.width), UInt32(configuration.height),
            configuration.refreshRate, configuration.hiDPI,
            CGSize(width: configuration.millimetersWide, height: configuration.millimetersHigh), configuration.serial,
            configuration.modes, &displayID, &apiError) else {
            report(apiError as String? ?? "Could not create virtual screen.")
            return false
        }
        live[configuration.id] = LiveScreen(object: object, displayID: displayID)
        activeIDs[configuration.id] = displayID
        context?.displays.knownVirtualDisplayIDs.insert(displayID)
        logger.info("Created virtual display \(displayID): \(configuration.name, privacy: .public)")
        return true
    }

    private func reconcile() {
        guard running, !reconciling, unavailableReason == nil, let context else { return }
        reconciling = true
        defer { reconciling = false }
        let physical = context.displays.displays.filter { !$0.isBuiltin && !$0.isVirtual }
        let connected = Set(physical.map(\.persistentKey))
        failedConnections.formIntersection(connected)
        for configuration in configurations {
            if let key = configuration.physicalDisplayKey {
                guard configuration.enabled, let display = physical.first(where: { $0.persistentKey == key }) else {
                    _ = destroy(configuration.id)
                    continue
                }
                guard !failedConnections.contains(key) else { continue }
                if let instance = live[configuration.id], instance.physicalID == display.id,
                   CGDisplayMirrorsDisplay(display.id) == instance.displayID { continue }
                guard CGDisplayIsInMirrorSet(display.id) == 0 || live[configuration.id]?.physicalID == display.id else {
                    failedConnections.insert(key)
                    report("\(display.name) is already in another mirror group. Stop that mirroring first.")
                    continue
                }
                guard create(configuration) else { failedConnections.insert(key); continue }
                if mirrorAttempts[configuration.id] == nil {
                    mirrorAttempts[configuration.id] = 0
                    attemptMirror(configuration.id, physicalID: display.id, key: key)
                }
            } else if configuration.autoCreate && configuration.enabled && live[configuration.id] == nil {
                _ = create(configuration)
            }
        }
    }

    private func attemptMirror(_ identifier: UUID, physicalID: CGDirectDisplayID, key: String) {
        guard running, let instance = live[identifier], let attempt = mirrorAttempts[identifier] else { return }
        guard CGDisplayIsOnline(physicalID) != 0 else {
            mirrorAttempts.removeValue(forKey: identifier)
            _ = destroy(identifier)
            return
        }
        // Display creation is asynchronous in WindowServer. Wait for a usable mode before mirroring.
        if CGDisplayIsOnline(instance.displayID) == 0 || CGDisplayCopyDisplayMode(instance.displayID) == nil {
            if attempt < 20 {
                mirrorAttempts[identifier] = attempt + 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.attemptMirror(identifier, physicalID: physicalID, key: key)
                }
                return
            }
            mirrorFailed(identifier, key: key, reason: "The virtual screen did not become ready.")
            return
        }
        let result = configureMirror(physicalID, source: instance.displayID)
        mirrorAttempts.removeValue(forKey: identifier)
        if result == .success {
            live[identifier]?.physicalID = physicalID
            objectWillChange.send()
            context?.displays.refresh()
        } else { mirrorFailed(identifier, key: key, reason: "Mirroring failed (CoreGraphics \(result.rawValue)).") }
    }

    private func mirrorFailed(_ identifier: UUID, key: String, reason: String) {
        failedConnections.insert(key)
        mirrorAttempts.removeValue(forKey: identifier)
        // A failure must also undo any partially established mirror group before release.
        _ = destroy(identifier)
        if let index = configurations.firstIndex(where: { $0.id == identifier }) {
            configurations[index].enabled = false
            persist()
        }
        report(reason)
    }

    private func configureMirror(_ physicalID: CGDirectDisplayID, source: CGDirectDisplayID) -> CGError {
        var configuration: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&configuration)
        guard begin == .success, let configuration else { return begin == .success ? .failure : begin }
        let result = CGConfigureDisplayMirrorOfDisplay(configuration, physicalID, source)
        guard result == .success else { CGCancelDisplayConfiguration(configuration); return result }
        // Session-only configuration avoids leaving a persistent mirror setting after a crash.
        return CGCompleteDisplayConfiguration(configuration, .forSession)
    }

    @discardableResult
    private func destroy(_ identifier: UUID) -> Bool {
        mirrorAttempts.removeValue(forKey: identifier)
        guard let instance = live[identifier] else { return true }
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var online = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &online, &count)
        // Include followers established outside our UI, not just the tracked physical monitor.
        var followers = Set(online.prefix(Int(count)).filter { CGDisplayMirrorsDisplay($0) == instance.displayID })
        if let physical = instance.physicalID, CGDisplayIsOnline(physical) != 0,
           CGDisplayMirrorsDisplay(physical) == instance.displayID { followers.insert(physical) }
        for follower in followers {
            let result = configureMirror(follower, source: kCGNullDirectDisplay)
            guard result == .success else {
                report("Could not stop mirroring (CoreGraphics \(result.rawValue)). The virtual screen was kept active; try again.")
                return false
            }
        }
        live.removeValue(forKey: identifier)
        activeIDs.removeValue(forKey: identifier)
        context?.displays.knownVirtualDisplayIDs.remove(instance.displayID)
        // instance remains strongly retained through the end of this method, after unmirroring.
        logger.info("Removed virtual display \(instance.displayID)")
        return true
    }

    func menuSection(for display: DisplayInfo) -> AnyView? {
        if let configuration = configurations.first(where: { activeIDs[$0.id] == display.id }) {
            return AnyView(VirtualScreenRemoveRow(feature: self, identifier: configuration.id))
        }
        guard !display.isBuiltin, !display.isVirtual, unavailableReason == nil else { return nil }
        return AnyView(VirtualHiDPIRow(feature: self, display: display))
    }

    func globalMenuSection() -> AnyView? { AnyView(VirtualScreenMenu(feature: self)) }
    func settingsView() -> AnyView? { AnyView(VirtualScreenSettings(feature: self)) }
}
