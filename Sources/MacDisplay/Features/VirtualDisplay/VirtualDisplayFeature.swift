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
    private var ambiguousConnections: Set<String> = []
    private var mirrorAttempts: [UUID: Int] = [:]
    private var destroying = Set<UUID>()
    private var failedCreations = Set<UUID>()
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
                var serials = Set<UInt32>()
                configurations = saved.filter { screen in
                    guard screen.validationError == nil, identifiers.insert(screen.id).inserted, serials.insert(screen.serial).inserted else { return false }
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
        for identifier in Array(live.keys) { destroy(identifier) }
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
        if let reason = configuration.validationError { report(reason); return }
        guard running else { return }
        destroy(configuration.id) { [weak self] success in
            guard let self, success, self.running else { return }
            if let existing = self.configurations.firstIndex(where: { $0.id == configuration.id }) {
                self.configurations[existing] = configuration
            } else { self.configurations.append(configuration) }
            self.failedCreations.remove(configuration.id)
            self.persist()
            self.error = nil
            if configuration.physicalDisplayKey == nil && configuration.enabled {
                _ = self.create(configuration)
            } else {
                if let key = configuration.physicalDisplayKey { self.failedConnections.remove(key) }
                self.reconcile()
            }
        }
    }

    func remove(_ identifier: UUID) {
        destroy(identifier) { [weak self] success in
            guard let self, success else { return }
            self.configurations.removeAll { $0.id == identifier }
            self.failedCreations.remove(identifier)
            self.persist()
        }
    }

    func setActive(_ enabled: Bool, configuration: VirtualScreenConfiguration) {
        guard running, let index = configurations.firstIndex(where: { $0.id == configuration.id }) else { return }
        if enabled {
            failedCreations.remove(configuration.id)
            guard create(configuration) else { return }
            configurations[index].enabled = true
            persist()
        } else {
            destroy(configuration.id) { [weak self] success in
                guard let self, success, let index = self.configurations.firstIndex(where: { $0.id == configuration.id }) else { return }
                self.configurations[index].enabled = false
                self.persist()
            }
        }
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
        guard context?.displays.displays.filter({ !$0.isVirtual && $0.persistentKey == display.persistentKey }).count == 1 else {
            report("This monitor has no unique hardware identity. Disconnect its identical peer before linking a HiDPI screen.")
            return
        }
        if let index = configurations.firstIndex(where: { $0.physicalDisplayKey == display.persistentKey }) {
            if !enabled {
                let identifier = configurations[index].id
                destroy(identifier) { [weak self] success in
                    guard let self, success, let index = self.configurations.firstIndex(where: { $0.id == identifier }) else { return }
                    self.configurations[index].enabled = false
                    self.persist()
                }
                return
            }
            configurations[index].enabled = enabled
            failedCreations.remove(configurations[index].id)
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
        guard !destroying.contains(configuration.id), !failedCreations.contains(configuration.id) else { return false }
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
            failedCreations.insert(configuration.id)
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
        let ambiguous = Set(Dictionary(grouping: physical, by: \.persistentKey).filter { $0.value.count > 1 }.keys)
        failedConnections.subtract(ambiguousConnections.subtracting(ambiguous))
        ambiguousConnections = ambiguous
        for configuration in configurations {
            if let key = configuration.physicalDisplayKey {
                guard configuration.enabled, let display = physical.first(where: { $0.persistentKey == key }) else {
                    destroy(configuration.id)
                    continue
                }
                guard !failedConnections.contains(key) else { continue }
                guard physical.filter({ $0.persistentKey == key }).count == 1 else {
                    failedConnections.insert(key)
                    destroy(configuration.id)
                    report("The linked monitor is ambiguous because another connected monitor has the same hardware identity.")
                    continue
                }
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
        guard DisplayConfiguration.isOnline(physicalID) else {
            mirrorAttempts.removeValue(forKey: identifier)
            destroy(identifier)
            return
        }
        let displayID = instance.displayID
        // Display creation is asynchronous in WindowServer. Wait for a usable mode before mirroring.
        if !DisplayConfiguration.isOnline(displayID) || CGDisplayCopyDisplayMode(displayID) == nil {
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
        DisplayConfiguration.perform({
            guard DisplayConfiguration.isOnline(physicalID), DisplayConfiguration.isOnline(displayID) else { return .invalidConnection }
            return Self.configureMirror(physicalID, source: displayID)
        }) { [weak self] result in
            guard let self, self.running, !self.destroying.contains(identifier),
                  self.live[identifier]?.displayID == displayID else { return }
            self.mirrorAttempts.removeValue(forKey: identifier)
            if result == .success {
                self.live[identifier]?.physicalID = physicalID
                self.objectWillChange.send()
                self.context?.displays.refresh()
            } else { self.mirrorFailed(identifier, key: key, reason: "Mirroring failed (CoreGraphics \(result.rawValue)).") }
        }
    }

    private func mirrorFailed(_ identifier: UUID, key: String, reason: String) {
        failedConnections.insert(key)
        mirrorAttempts.removeValue(forKey: identifier)
        // A failure must also undo any partially established mirror group before release.
        destroy(identifier)
        if let index = configurations.firstIndex(where: { $0.id == identifier }) {
            configurations[index].enabled = false
            persist()
        }
        report(reason)
    }

    private static func configureMirror(_ physicalID: CGDirectDisplayID, source: CGDirectDisplayID) -> CGError {
        var configuration: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&configuration)
        guard begin == .success, let configuration else { return begin == .success ? .failure : begin }
        let result = CGConfigureDisplayMirrorOfDisplay(configuration, physicalID, source)
        guard result == .success else { CGCancelDisplayConfiguration(configuration); return result }
        // Session-only configuration avoids leaving a persistent mirror setting after a crash.
        return CGCompleteDisplayConfiguration(configuration, .forSession)
    }

    private func destroy(_ identifier: UUID, completion: @escaping (Bool) -> Void = { _ in }) {
        mirrorAttempts.removeValue(forKey: identifier)
        guard let instance = live[identifier] else { completion(true); return }
        guard destroying.insert(identifier).inserted else { completion(false); return }
        // Keep display ownership on main; queued blocks need only its ID.
        let displayID = instance.displayID
        DisplayConfiguration.perform({
            // Query on the transaction queue, after any in-flight mirror operation.
            var count: UInt32 = 0
            let listed = CGGetOnlineDisplayList(0, nil, &count)
            guard listed == .success else { return listed }
            var online = [CGDirectDisplayID](repeating: 0, count: Int(count))
            let filled = CGGetOnlineDisplayList(count, &online, &count)
            guard filled == .success else { return filled }
            for follower in online.prefix(Int(count)) where CGDisplayMirrorsDisplay(follower) == displayID {
                let result = Self.configureMirror(follower, source: kCGNullDirectDisplay)
                if result != .success { return result }
            }
            return .success
        }) { [weak self] result in
            guard let self else { completion(false); return }
            self.destroying.remove(identifier)
            guard result == .success else {
                self.report("Could not stop mirroring (CoreGraphics \(result.rawValue)). The virtual screen was kept active; try again.")
                completion(false)
                return
            }
            self.live.removeValue(forKey: identifier)
            self.activeIDs.removeValue(forKey: identifier)
            self.context?.displays.knownVirtualDisplayIDs.remove(displayID)
            // The live dictionary owns the source until followers are detached.
            self.logger.info("Removed virtual display \(displayID)")
            completion(true)
        }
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
