import AppKit
import Combine
import CoreGraphics
import SwiftUI

struct PresetDisplay: Codable, Equatable {
    var key: String
    var name: String
    var x: Double
    var y: Double
    var main: Bool
    var width: Int
    var height: Int
    var pixelWidth: Int
    var pixelHeight: Int
    var refresh: Double
    var mirrorKey: String?
    var virtualHiDPI: Bool
    var brightness: Double?
    var extraDim: Double?
    var extraDimEnabled: Bool?
    var xdrEnabled: Bool?
    var xdrBoost: Double?
    // Some macOS versions expose an online Clarity screen without mode APIs.
    // Capture its observable geometry, but never invent a switchable timing.
    var systemManagedMode: Bool?
}

struct DisplayPreset: Codable, Identifiable {
    var id = UUID()
    var name: String
    var displays: [PresetDisplay]
    // Optional additions preserve presets saved by the first implementation.
    var autoApply: Bool?
    var shortcut: PresetShortcut?
    var displayKeys: Set<String> { Set(displays.map(\.key)) }
}

struct ProfileDisplayOverride: Codable, Identifiable, Equatable {
    var key: String
    var name: String
    var brightness: Double?
    var extraDim: Double?
    var extraDimEnabled: Bool?
    var xdrEnabled: Bool?
    var xdrBoost: Double?
    var id: String { key }
}

struct AppDisplayProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var bundleID: String
    var name: String
    var presetID: UUID?
    var revert = true
    var allowResolutionChanges: Bool?
    var overrides: [ProfileDisplayOverride]?
    var appPath: String?
}

private struct PresetRecovery: Codable {
    var displays: [PresetDisplay]
    var virtualConfigurations: [VirtualScreenConfiguration]
}

final class PresetsFeature: ObservableObject, DisplayFeature {
    let id = "presets"
    let title = "Presets"
    let symbolName = "rectangle.stack"
    @Published var presets: [DisplayPreset] = [] {
        didSet { persist(presets, key: "presets.items"); if started { registerShortcuts() } }
    }
    @Published var profiles: [AppDisplayProfile] = [] {
        didSet {
            persist(profiles, key: "presets.profiles")
            if started { scheduleActivation(NSWorkspace.shared.frontmostApplication?.bundleIdentifier) }
        }
    }
    @Published var profilesEnabled = true { didSet { UserDefaults.standard.set(profilesEnabled, forKey: "presets.profilesEnabled") } }
    @Published var activeProfile: String?
    @Published var message: String?
    @Published private(set) var applying = false
    @Published private(set) var displays: [DisplayInfo] = []
    private weak var context: AppContext?
    private var observers = Set<AnyCancellable>()
    private var activation: DispatchWorkItem?
    private var automatic: DispatchWorkItem?
    private var previous: [PresetDisplay] = []
    private var applied: [PresetDisplay] = []
    private var appliedChanges: [String: Date] = [:]
    private var currentProfileID: UUID?
    private var currentProfile: AppDisplayProfile?
    private var profileLayoutSnapshot: [PresetDisplay] = []
    private var activationGeneration = UUID()
    private var revertActiveProfile = false
    private var profileLayout = false
    private var started = false
    private var recovering = false
    private var generation = UUID()
    private var activeToken: UUID?
    private var lastDisplaySet: Set<String> = []
    private var recovery: PresetRecovery?
    private var shortcuts: PresetHotKeys?
    private let log = Log.make("presets")

    func start(context: AppContext) {
        self.context = context
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "presets.items"), let saved = try? JSONDecoder().decode([DisplayPreset].self, from: data) { presets = saved }
        if let data = defaults.data(forKey: "presets.profiles"), let saved = try? JSONDecoder().decode([AppDisplayProfile].self, from: data) { profiles = saved }
        if let data = defaults.data(forKey: "presets.recovery") { recovery = try? JSONDecoder().decode(PresetRecovery.self, from: data) }
        profilesEnabled = defaults.object(forKey: "presets.profilesEnabled") as? Bool ?? true
        started = true
        registerShortcuts()
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.scheduleActivation(app.bundleIdentifier)
            }.store(in: &observers)
        context.displays.didReconfigure.sink { [weak self] in self?.displaysChanged() }.store(in: &observers)
        displaysChanged()
        scheduleActivation(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    func stop() {
        started = false
        activation?.cancel(); automatic?.cancel()
        shortcuts = nil
        if let token = activeToken {
            // Other features stop synchronously after us; restore controls while
            // DDC/XDR are still running, then let the serialized topology undo finish.
            if let recovery { applyControls(recovery.displays) }
            context?.feature(ResolutionFeature.self)?.cancelPresetChange(token)
        }
        if !applying { leaveProfile() }
        observers.removeAll()
    }

    func listPresets() -> [String] { presets.map(\.name) }

    @discardableResult
    func saveCurrentPreset(named name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { message = "Enter a preset name."; return false }
        guard !applying, recovery == nil else { message = "Finish the current display change before saving."; return false }
        let captured = snapshot()
        guard !captured.isEmpty else { message = "No stable displays are available to save."; return false }
        if let index = presets.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            presets[index].displays = captured
        } else { presets.append(DisplayPreset(name: name, displays: captured)) }
        message = "Saved “\(name)”."
        return true
    }

    func updatePreset(_ id: UUID) {
        guard let index = presets.firstIndex(where: { $0.id == id }), !applying, recovery == nil else { return }
        presets[index].displays = snapshot()
    }

    func renamePreset(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !presets.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }),
              let index = presets.firstIndex(where: { $0.id == id }) else { message = "Use a unique preset name."; return }
        presets[index].name = name
    }

    @discardableResult
    func applyPreset(named name: String) -> Bool {
        guard let preset = presets.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { message = "Preset not found."; return false }
        return apply(preset.displays, layout: true)
    }

    func setProfilesEnabled(_ enabled: Bool) {
        activation?.cancel(); activationGeneration = UUID()
        profilesEnabled = enabled
        if !enabled { leaveProfile() }
        else { scheduleActivation(NSWorkspace.shared.frontmostApplication?.bundleIdentifier) }
    }

    private func persist<Value: Encodable>(_ value: Value, key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }

    func snapshot() -> [PresetDisplay] {
        guard let context, context.displays.refresh() else { return [] }
        let all = context.displays.displays
        let ddc = context.feature(DDCFeature.self)
        let xdr = context.feature(XDRFeature.self)
        let virtual = context.feature(VirtualDisplayFeature.self)
        return all.filter { presetEligible($0) }.compactMap { display in
            let state = ddc?.states[display.id]
            let source = virtual?.presetSource(for: display) ?? display.id
            let bounds = CGDisplayBounds(source)
            let mode = CGDisplayCopyDisplayMode(source)
            guard bounds.minX.isFinite, bounds.minY.isFinite,
                  let width = mode?.width ?? Int(exactly: bounds.width.rounded(.towardZero)), width > 0,
                  let height = mode?.height ?? Int(exactly: bounds.height.rounded(.towardZero)), height > 0 else { return nil }
            let mirrorID = CGDisplayMirrorsDisplay(display.id)
            return PresetDisplay(key: display.persistentKey, name: display.name, x: bounds.minX,
                y: bounds.minY, main: CGDisplayIsMain(source) != 0, width: width,
                height: height, pixelWidth: mode?.pixelWidth ?? CGDisplayPixelsWide(source),
                pixelHeight: mode?.pixelHeight ?? CGDisplayPixelsHigh(source), refresh: mode?.refreshRate ?? display.refreshRate,
                mirrorKey: all.first(where: { $0.id == mirrorID && presetEligible($0) })?.persistentKey,
                virtualHiDPI: virtual?.isEnabled(for: display) ?? false,
                brightness: state.flatMap { $0.probing ? nil : ($0.hasHardwareBrightness ? $0.brightness : $0.softwareBrightness) },
                extraDim: state?.extraDim, extraDimEnabled: state?.allowExtraDim,
                xdrEnabled: xdr?.capable(display) == true ? xdr?.enabled(display) : nil,
                xdrBoost: xdr?.capable(display) == true ? xdr?.boost(display) : nil,
                systemManagedMode: mode == nil ? true : nil)
        }
    }

    private func presetEligible(_ display: DisplayInfo) -> Bool {
        display.identityIsStable && (!display.isVirtual || context?.feature(VirtualDisplayFeature.self)?.presetIncludes(display) == true)
    }

    private func display(_ key: String) -> DisplayInfo? {
        let matches = context?.displays.displays.filter { presetEligible($0) && $0.persistentKey == key } ?? []
        return matches.count == 1 ? matches.first : nil
    }

    private func layoutDiffers(_ settings: [PresetDisplay], from baseline: [PresetDisplay]? = nil) -> Bool {
        let now = baseline ?? snapshot()
        return settings.contains { setting in
            guard let current = now.first(where: { $0.key == setting.key }) else { return false }
            return current.x != setting.x || current.y != setting.y || current.main != setting.main ||
                current.width != setting.width || current.height != setting.height || current.pixelWidth != setting.pixelWidth ||
                current.pixelHeight != setting.pixelHeight || (current.refresh * 100).rounded() != (setting.refresh * 100).rounded() ||
                current.mirrorKey != setting.mirrorKey || current.virtualHiDPI != setting.virtualHiDPI
        }
    }

    @discardableResult
    private func apply(_ settings: [PresetDisplay], layout: Bool, profileChange: Bool = false, completion: @escaping (Bool) -> Void = { _ in }) -> Bool {
        guard !applying, recovery == nil, let context else { message = "A display change or recovery is already in progress."; completion(false); return false }
        let skipped = settings.filter { display($0.key) == nil }.map(\.name)
        let present = settings.filter { display($0.key) != nil }
        guard !present.isEmpty else { message = "Skipped: \(skipped.joined(separator: ", ")). No saved displays are present."; completion(false); return false }
        let suffix = skipped.isEmpty ? "" : " Skipped: \(skipped.joined(separator: ", "))."
        guard layout && layoutDiffers(present) else {
            applyControls(present, recordProfileChanges: profileChange)
            if profileChange { profileLayoutSnapshot = snapshot() }
            message = "Applied display controls.\(suffix)"; completion(true); return true
        }
        guard let resolution = context.feature(ResolutionFeature.self) else { message = "Resolution feature unavailable."; completion(false); return false }
        let saved = PresetRecovery(displays: snapshot(), virtualConfigurations: context.feature(VirtualDisplayFeature.self)?.configurations ?? [])
        let savedKeys = Set(saved.displays.map(\.key))
        guard present.allSatisfy({ savedKeys.contains($0.key) }) else {
            message = "Could not capture a recovery layout. Wait for the displays to settle and try again."; completion(false); return false
        }
        guard let token = resolution.beginPresetChange(undo: { [weak self] done in
            guard let self else { done(false); return }
            self.generation = UUID() // Invalidate delayed stages of the forward apply.
            self.restore(saved, completion: done)
        }, completion: { [weak self] kept in
            guard let self else { return }
            self.applying = false; self.activeToken = nil
            if kept { self.clearRecovery(); self.message = "Kept display preset.\(suffix)" }
            else if self.recovery == nil { self.message = "Restored the previous display configuration.\(suffix)" }
            completion(kept)
            if self.started { self.scheduleActivation(NSWorkspace.shared.frontmostApplication?.bundleIdentifier) }
        }) else { message = "Finish the pending resolution change or recovery first."; completion(false); return false }
        recovery = saved
        persist(saved, key: "presets.recovery") // Before virtual screens or WindowServer mutations.
        applying = true; activeToken = token
        let ticket = UUID(); generation = ticket
        configure(present, restoring: false, token: token, ticket: ticket) { [weak self] success in
            guard let self, resolution.presetChangeIsActive(token) else { return }
            if success {
                self.applyControls(present, recordProfileChanges: profileChange)
                if profileChange { self.profileLayoutSnapshot = self.snapshot() }
                self.message = "Review the display preset, then Keep within 15 seconds.\(suffix)"
                resolution.finishPresetChange(token, changed: true)
            } else {
                resolution.cancelPresetChange(token)
            }
        }
        return true
    }

    private func clearRecovery() {
        recovery = nil
        UserDefaults.standard.removeObject(forKey: "presets.recovery")
    }

    private func restore(_ saved: PresetRecovery, completion: @escaping (Bool) -> Void) {
        recovering = true
        let ticket = generation
        configure(saved.displays, restoring: true, token: activeToken, ticket: ticket) { [weak self] success in
            guard let self else { completion(false); return }
            self.applyControls(saved.displays)
            let allPresent = saved.displays.allSatisfy { self.display($0.key) != nil }
            if success && allPresent {
                // Remove only linked configurations introduced by this transaction.
                if let virtual = self.context?.feature(VirtualDisplayFeature.self) {
                    for configuration in virtual.configurations where configuration.physicalDisplayKey != nil &&
                        !saved.virtualConfigurations.contains(where: { $0.id == configuration.id }) && !configuration.enabled {
                        virtual.remove(configuration.id)
                    }
                }
                self.clearRecovery()
            } else { self.message = "Display recovery is pending. Missing displays will be restored when they reconnect." }
            self.recovering = false
            completion(success && allPresent)
        }
    }

    private func configure(_ settings: [PresetDisplay], restoring: Bool, token: UUID?, ticket: UUID,
                           completion: @escaping (Bool) -> Void) {
        guard let context else { completion(false); return }
        // Ordinary mirroring must be detached before a panel can acquire its HiDPI source.
        let detach = settings.compactMap { setting -> (CGDirectDisplayID, CGDirectDisplayID)? in
            guard let display = display(setting.key), setting.virtualHiDPI,
                  context.feature(VirtualDisplayFeature.self)?.isEnabled(for: display) != true,
                  CGDisplayMirrorsDisplay(display.id) != 0 else { return nil }
            return (display.id, 0)
        }
        configureMirrors(detach) { [weak self] success in
            guard let self, self.generation == ticket, success else { completion(false); return }
            for setting in settings {
                guard let display = self.display(setting.key), let virtual = context.feature(VirtualDisplayFeature.self),
                      virtual.isEnabled(for: display) != setting.virtualHiDPI else { continue }
                virtual.clearError()
                virtual.setHiDPI(setting.virtualHiDPI, for: display)
            }
            self.waitForVirtual(settings, ticket: ticket, attempt: 0) { [weak self] ready in
                guard let self, self.generation == ticket, ready else { completion(false); return }
                let mirrors = settings.compactMap { setting -> (CGDirectDisplayID, CGDirectDisplayID)? in
                    guard let display = self.display(setting.key), !setting.virtualHiDPI else { return nil }
                    if let key = setting.mirrorKey {
                        guard let target = self.display(key) else { return nil }
                        return (display.id, context.feature(VirtualDisplayFeature.self)?.presetSource(for: target) ?? target.id)
                    }
                    return (display.id, 0)
                }
                self.configureMirrors(mirrors) { [weak self] mirrored in
                    guard let self, self.generation == ticket, mirrored else { completion(false); return }
                    context.displays.refresh()
                    var requests: [ResolutionFeature.ModeRequest] = []
                    var sources = Set<CGDirectDisplayID>()
                    for setting in settings where setting.mirrorKey == nil {
                        guard let physical = self.display(setting.key) else { continue }
                        let sourceID = context.feature(VirtualDisplayFeature.self)?.presetSource(for: physical) ?? physical.id
                        guard sources.insert(sourceID).inserted, let source = context.displays.display(sourceID) else { continue }
                        if setting.systemManagedMode == true {
                            // This is an unchanged, system-managed virtual timing, not
                            // a modeset. Layout/control changes still share confirmation.
                            let bounds = CGDisplayBounds(sourceID)
                            let virtual = context.feature(VirtualDisplayFeature.self)
                            let owned = virtual?.presetIncludes(source) == true ||
                                (setting.virtualHiDPI && virtual?.presetSource(for: physical) == sourceID)
                            guard source.isVirtual, owned,
                                  Int(bounds.width) == setting.width, Int(bounds.height) == setting.height,
                                  CGDisplayPixelsWide(sourceID) == setting.pixelWidth,
                                  CGDisplayPixelsHigh(sourceID) == setting.pixelHeight else {
                                self.message = "The system-managed virtual mode no longer matches the preset."
                                completion(false); return
                            }
                            continue
                        }
                        requests.append(.init(display: source, width: setting.width, height: setting.height,
                            pixelWidth: setting.pixelWidth, pixelHeight: setting.pixelHeight, refresh: setting.refresh))
                    }
                    guard let resolution = context.feature(ResolutionFeature.self) else { completion(false); return }
                    resolution.applyModes(requests, token: token, restoringPreset: restoring) { [weak self] result in
                        guard let self, self.generation == ticket, result == .success else { completion(false); return }
                        self.arrange(settings, completion: completion)
                    }
                }
            }
        }
    }

    private func waitForVirtual(_ settings: [PresetDisplay], ticket: UUID, attempt: Int, completion: @escaping (Bool) -> Void) {
        guard generation == ticket, let context else { completion(false); return }
        DisplayConfiguration.whenIdle { [weak self] in
            guard let self, self.generation == ticket else { completion(false); return }
            context.displays.refresh()
            let virtual = context.feature(VirtualDisplayFeature.self)
            let ready = settings.allSatisfy { setting in
                guard let physical = self.display(setting.key) else { return true }
                if setting.virtualHiDPI {
                    let source = virtual?.presetSource(for: physical) ?? physical.id
                    return virtual?.isEnabled(for: physical) == true && source != physical.id && DisplayConfiguration.isOnline(source)
                }
                return virtual?.isEnabled(for: physical) != true && !(virtual?.configurations.contains {
                    $0.physicalDisplayKey == setting.key && virtual?.activeIDs[$0.id] != nil
                } ?? false)
            }
            if ready { completion(true) }
            else if attempt < 40 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.waitForVirtual(settings, ticket: ticket, attempt: attempt + 1, completion: completion)
                }
            } else { self.message = virtual?.error ?? "Virtual display setup did not settle."; completion(false) }
        }
    }

    private func configureMirrors(_ requests: [(CGDirectDisplayID, CGDirectDisplayID)], completion: @escaping (Bool) -> Void) {
        let requests = requests.filter { CGDisplayMirrorsDisplay($0.0) != $0.1 }
        guard !requests.isEmpty else { completion(true); return }
        DisplayConfiguration.perform({
            var config: CGDisplayConfigRef?
            let begin = CGBeginDisplayConfiguration(&config)
            guard begin == .success, let config else { return begin == .success ? .failure : begin }
            for (display, source) in requests {
                guard DisplayConfiguration.isOnline(display), source == 0 || DisplayConfiguration.isOnline(source) else {
                    CGCancelDisplayConfiguration(config); return .invalidConnection
                }
                let result = CGConfigureDisplayMirrorOfDisplay(config, display, source)
                if result != .success { CGCancelDisplayConfiguration(config); return result }
            }
            let result = CGCompleteDisplayConfiguration(config, .forSession)
            guard result == .success else { return result }
            return requests.allSatisfy { CGDisplayMirrorsDisplay($0.0) == $0.1 } ? .success : .failure
        }) { completion($0 == .success) }
    }

    private func arrange(_ settings: [PresetDisplay], completion: @escaping (Bool) -> Void) {
        guard let context else { completion(false); return }
        context.displays.refresh()
        var origins: [CGDirectDisplayID: CGPoint] = [:]
        let virtual = context.feature(VirtualDisplayFeature.self)
        for item in context.displays.displays where CGDisplayMirrorsDisplay(item.id) == 0 {
            origins[item.id] = CGDisplayBounds(item.id).origin
        }
        var desired: [CGDirectDisplayID: CGPoint] = [:]
        for setting in settings where setting.mirrorKey == nil {
            guard let physical = display(setting.key) else { continue }
            desired[virtual?.presetSource(for: physical) ?? physical.id] = CGPoint(x: setting.x, y: setting.y)
        }
        let main = settings.first { $0.main && $0.mirrorKey == nil && display($0.key) != nil }
            .flatMap { display($0.key) }.map { virtual?.presetSource(for: $0) ?? $0.id }
        origins = Self.arrangementOrigins(current: origins, desired: desired, main: main)
        guard origins.values.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) < Double(Int32.max) && abs($0.y) < Double(Int32.max) }) else { completion(false); return }
        let changes = origins.filter { CGDisplayBounds($0.key).origin != $0.value }
        guard !changes.isEmpty else { completion(true); return }
        DisplayConfiguration.perform({
            var config: CGDisplayConfigRef?
            let begin = CGBeginDisplayConfiguration(&config)
            guard begin == .success, let config else { return begin == .success ? .failure : begin }
            for (id, origin) in origins {
                guard DisplayConfiguration.isOnline(id) else { CGCancelDisplayConfiguration(config); return .invalidConnection }
                let result = CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y))
                if result != .success { CGCancelDisplayConfiguration(config); return result }
            }
            let result = CGCompleteDisplayConfiguration(config, .forSession)
            guard result == .success else { return result }
            return origins.allSatisfy { CGDisplayBounds($0.key).origin == $0.value } ? .success : .failure
        }) { [weak self] result in self?.context?.displays.refresh(); completion(result == .success) }
    }

    /// Preserve unsaved screens relative to the chosen main, while saved screens
    /// use the preset's coordinate system. A missing saved main keeps the current one.
    static func arrangementOrigins(current: [CGDirectDisplayID: CGPoint], desired: [CGDirectDisplayID: CGPoint],
                                   main: CGDirectDisplayID?) -> [CGDirectDisplayID: CGPoint] {
        let savedShift = main.flatMap { desired[$0] } ?? .zero
        let currentShift = main.flatMap { current[$0] } ?? .zero
        var origins = current.mapValues { CGPoint(x: $0.x - currentShift.x, y: $0.y - currentShift.y) }
        for (id, origin) in desired {
            origins[id] = CGPoint(x: origin.x - savedShift.x, y: origin.y - savedShift.y)
        }
        return origins
    }

    private func applyControls(_ settings: [PresetDisplay], onlyUnchanged: Bool = false, recordProfileChanges: Bool = false) {
        guard let context else { return }
        let ddc = context.feature(DDCFeature.self)
        let xdr = context.feature(XDRFeature.self)
        // Apply the sync master first, then restore each saved external value.
        let ordered = settings.sorted { display($0.key)?.isBuiltin == true && display($1.key)?.isBuiltin != true }
        for setting in ordered {
            guard let display = display(setting.key) else { continue }
            let lastApplied = applied.first { $0.key == setting.key }
            if let state = ddc?.states[display.id], !state.probing {
                if let value = setting.brightness,
                   !onlyUnchanged || (appliedChanges[setting.key] != nil && state.lastBrightnessChange == appliedChanges[setting.key] &&
                       lastApplied?.brightness.map { abs((state.hasHardwareBrightness ? state.brightness : state.softwareBrightness) - $0) < 0.002 } == true) {
                    ddc?.setBrightness(value, state: state)
                    if recordProfileChanges { appliedChanges[setting.key] = state.lastBrightnessChange }
                }
                if let value = setting.extraDimEnabled, !onlyUnchanged || (lastApplied?.extraDimEnabled != nil && state.allowExtraDim == lastApplied?.extraDimEnabled) {
                    ddc?.enableExtraDim(value, state: state)
                }
                if let value = setting.extraDim, !onlyUnchanged || (lastApplied?.extraDim != nil && state.extraDim == lastApplied?.extraDim) {
                    ddc?.setExtraDim(value, state: state)
                }
            }
            if let xdr {
                if let value = setting.xdrBoost, !onlyUnchanged || (lastApplied?.xdrBoost != nil && xdr.boost(display) == lastApplied?.xdrBoost) { xdr.set(display, "boost", value) }
                if let value = setting.xdrEnabled, !onlyUnchanged || (lastApplied?.xdrEnabled != nil && xdr.enabled(display) == lastApplied?.xdrEnabled) { xdr.set(display, "enabled", value) }
            }
        }
    }

    private func displaysChanged() {
        displays = context?.displays.displays.filter { presetEligible($0) } ?? []
        automatic?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.started else { return }
            DisplayConfiguration.whenIdle { [weak self] in self?.settledDisplays() }
        }
        automatic = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func settledDisplays() {
        guard started, !applying, !recovering else { return }
        if let recovery {
            generation = UUID()
            restore(recovery) { _ in }
            return
        }
        let connected = Set(displays.map(\.persistentKey))
        guard connected != lastDisplaySet else { return }
        lastDisplaySet = connected // Consume before applying, including failed/reverted attempts.
        if let preset = presets.first(where: { $0.autoApply == true && $0.displayKeys == connected }) {
            apply(preset.displays, layout: true)
        }
    }

    private func scheduleActivation(_ bundleID: String?) {
        // The confirmation/settings window must not displace the app owning a profile.
        if bundleID == Bundle.main.bundleIdentifier { return }
        activation?.cancel()
        let ticket = UUID(); activationGeneration = ticket
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.activationGeneration == ticket else { return }
            self.activate(bundleID)
        }
        activation = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func activate(_ bundleID: String?) {
        guard started, !applying, !recovering, recovery == nil else { return }
        let profile = profilesEnabled ? profiles.first { $0.bundleID == bundleID } : nil
        if profile == currentProfile { return }
        let ticket = activationGeneration
        leaveProfile { [weak self] in
            guard let self, let profile, self.started, self.profilesEnabled, self.activationGeneration == ticket else { return }
            self.previous = self.snapshot()
            self.currentProfileID = profile.id
            self.currentProfile = profile
            self.revertActiveProfile = profile.revert
            self.activeProfile = profile.name
            let preset = self.presets.first { $0.id == profile.presetID }
            var targets = preset?.displays ?? self.previous.map { item in
                var item = item
                item.brightness = nil; item.extraDim = nil; item.extraDimEnabled = nil; item.xdrEnabled = nil; item.xdrBoost = nil
                return item
            }
            // Overrides may target a connected display omitted from the selected preset.
            for item in self.previous where !targets.contains(where: { $0.key == item.key }) {
                var item = item
                item.brightness = nil; item.extraDim = nil; item.extraDimEnabled = nil; item.xdrEnabled = nil; item.xdrBoost = nil
                targets.append(item)
            }
            for override in profile.overrides ?? [] {
                guard let index = targets.firstIndex(where: { $0.key == override.key }) else { continue }
                if let value = override.brightness { targets[index].brightness = value }
                if let value = override.extraDim { targets[index].extraDim = value }
                if let value = override.extraDimEnabled { targets[index].extraDimEnabled = value }
                if let value = override.xdrEnabled { targets[index].xdrEnabled = value }
                if let value = override.xdrBoost { targets[index].xdrBoost = value }
            }
            self.appliedChanges = [:]
            self.applied = targets
            self.profileLayout = profile.allowResolutionChanges == true && preset != nil
            self.apply(targets, layout: self.profileLayout, profileChange: true) { [weak self] kept in
                guard let self else { return }
                if !kept { self.profileLayout = false }
            }
        }
    }

    private func leaveProfile(completion: @escaping () -> Void = {}) {
        guard currentProfileID != nil else { completion(); return }
        let old = previous
        let restoreLayout = profileLayout && revertActiveProfile && !profileLayoutSnapshot.isEmpty && !layoutDiffers(profileLayoutSnapshot)
        if revertActiveProfile { applyControls(old, onlyUnchanged: true) }
        previous = []; applied = []; appliedChanges = [:]
        currentProfileID = nil; currentProfile = nil; profileLayoutSnapshot = []; revertActiveProfile = false; activeProfile = nil; profileLayout = false
        if restoreLayout && started {
            // The returning layout uses the same confirmation and rollback policy.
            var layoutOnly = old
            for index in layoutOnly.indices {
                layoutOnly[index].brightness = nil; layoutOnly[index].extraDim = nil; layoutOnly[index].extraDimEnabled = nil
                layoutOnly[index].xdrEnabled = nil; layoutOnly[index].xdrBoost = nil
            }
            apply(layoutOnly, layout: true) { _ in completion() }
        } else { completion() }
    }

    func addApp(url: URL) {
        guard let bundleID = Bundle(url: url)?.bundleIdentifier, !profiles.contains(where: { $0.bundleID == bundleID }) else { return }
        profiles.append(AppDisplayProfile(bundleID: bundleID, name: FileManager.default.displayName(atPath: url.path), appPath: url.path))
    }

    private func registerShortcuts() {
        shortcuts = nil // Release Carbon registrations before registering the replacement.
        shortcuts = PresetHotKeys(presets: presets, activate: { [weak self] id in
            guard let self, let preset = self.presets.first(where: { $0.id == id }) else { return }
            self.applyPreset(named: preset.name)
        }, report: { [weak self] in self?.message = $0 })
    }

    func supportsProfileBrightness(_ display: DisplayInfo) -> Bool {
        context?.feature(DDCFeature.self)?.states[display.id] != nil
    }

    func supportsProfileXDR(_ display: DisplayInfo) -> Bool {
        context?.feature(XDRFeature.self)?.capable(display) == true
    }

    func globalMenuSection() -> AnyView? { AnyView(PresetsMenu(feature: self)) }
    func settingsView() -> AnyView? { AnyView(PresetsSettings(feature: self)) }
}
