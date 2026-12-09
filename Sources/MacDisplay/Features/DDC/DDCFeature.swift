import SwiftUI
import Combine
import ApplicationServices
import CPrivate

final class DDCDisplayState: ObservableObject, Identifiable {
    let id: CGDirectDisplayID
    var display: DisplayInfo
    @Published var controls: [DDCControl: DDCReading] = [:]
    @Published var vcpStatus: [DDCControl: String] = [:]
    var writeTokens: [DDCControl: UUID] = [:]
    @Published var nativeBrightness = false
    @Published var brightness: Double = 1
    @Published var contrast: Double = 0.5
    @Published var volume: Double = 0.5
    @Published var muted = false
    @Published var softwareBrightness: Double
    @Published var extraDim: Double
    @Published var allowExtraDim: Bool
    @Published var probing = true
    @Published var route = "Checking capabilities…"
    @Published var error: String?
    var lastBrightnessChange = Date.distantPast
    let preferenceKey: String
    var hasHardwareBrightness: Bool { nativeBrightness || controls[.brightness] != nil }

    init(display: DisplayInfo, preferenceKey: String, defaults: UserDefaults) {
        id = display.id; self.display = display; self.preferenceKey = preferenceKey
        softwareBrightness = defaults.object(forKey: preferenceKey + ".softwareBrightness") as? Double ?? 1
        extraDim = defaults.double(forKey: preferenceKey + ".extraDim")
        allowExtraDim = defaults.bool(forKey: preferenceKey + ".allowExtraDim")
        softwareBrightness = min(1, max(0, softwareBrightness))
        extraDim = min(0.9, max(0, extraDim))
    }
}

final class DDCFeature: ObservableObject, DisplayFeature {
    let id = "ddc"
    let title = "Brightness & Audio"
    let symbolName = "sun.max"
    @Published private(set) var states: [CGDirectDisplayID: DDCDisplayState] = [:]
    @Published private(set) var accessibilityGranted = AXIsProcessTrusted()
    @Published private(set) var keyStatus = "Disabled"
    @Published var handleMediaKeys: Bool {
        didSet { defaults.set(handleMediaKeys, forKey: "ddc.handleMediaKeys"); updateKeyHandling() }
    }
    @Published var syncBrightness: Bool {
        didSet {
            defaults.set(syncBrightness, forKey: "ddc.syncBrightness")
            lastBuiltinBrightness = nil
            if syncBrightness { poll() }
        }
    }
    private let defaults: UserDefaults
    private let transport = DDCTransport()
    private let overlays = DDCDimmingWindows()
    private let hud = DDCOnScreenDisplay()
    private let mediaKeys = DDCMediaKeys()
    private let log = Log.make("ddc")
    private weak var context: AppContext?
    private var subscription: AnyCancellable?
    private var timer: Timer?
    private var workspaceObservers = Set<AnyCancellable>()
    private var sleeping = false
    private var running = false
    private var probeGeneration = 0
    private var lastBuiltinBrightness: Double?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        handleMediaKeys = defaults.bool(forKey: "ddc.handleMediaKeys")
        syncBrightness = defaults.bool(forKey: "ddc.syncBrightness")
    }

    func start(context: AppContext) {
        self.context = context
        running = true
        transport.writeVerified = { [weak self] display, control, reading, reason in
            guard let self, self.running, let state = self.states[display] else { return }
            if let reason {
                state.controls.removeValue(forKey: control)
                state.vcpStatus[control] = reason + " · control hidden; Re-probe to retry"
                if reason.hasPrefix("Write ignored") {
                    self.defaults.set(reason, forKey: state.preferenceKey + ".vcp.\(control.rawValue).readonly")
                }
                state.error = "\(control.label): \(reason)."
                self.applyOverlay(state)
            } else if let reading {
                state.controls[control] = reading
                state.vcpStatus[control] = "Writable · verified \(reading.current)/\(reading.maximum)"
                if control == .brightness { state.brightness = reading.fraction }
                if control == .contrast { state.contrast = reading.fraction }
                if control == .volume { state.volume = reading.fraction }
                if control == .mute { state.muted = reading.current == 1 }
            }
        }
        mediaKeys.canHandle = { [weak self] action in self?.mediaTarget(action) != nil }
        mediaKeys.adjust = { [weak self] action, step in self?.adjustMediaKey(action, step: step) }
        subscription = context.displays.didReconfigure.sink { [weak self] in self?.reprobe() }
        let notifications = NSWorkspace.shared.notificationCenter
        notifications.publisher(for: NSWorkspace.willSleepNotification)
            .merge(with: notifications.publisher(for: NSWorkspace.screensDidSleepNotification))
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self else { return }
                self.sleeping = true
                self.probeGeneration += 1
                self.transport.invalidate()
                self.overlays.removeAll(); self.hud.stop(); self.mediaKeys.stop()
            }.store(in: &workspaceObservers)
        notifications.publisher(for: NSWorkspace.didWakeNotification)
            .merge(with: notifications.publisher(for: NSWorkspace.screensDidWakeNotification))
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self else { return }
                self.sleeping = false
                self.context?.displays.refresh()
                self.reprobe(); self.updateKeyHandling()
            }.store(in: &workspaceObservers)
        reprobe()
        updateKeyHandling()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
    }

    func stop() {
        running = false; probeGeneration += 1
        timer?.invalidate(); timer = nil; subscription = nil; workspaceObservers.removeAll()
        mediaKeys.stop(); hud.stop(); overlays.removeAll(); transport.stop()
        log.info("DDC stopped; dimming overlays and media key tap removed")
    }

    func reprobe(retryWrites: Bool = false) {
        if retryWrites {
            for state in states.values {
                for control in DDCControl.allCases { defaults.removeObject(forKey: state.preferenceKey + ".vcp.\(control.rawValue).readonly") }
            }
        }
        guard running, !sleeping, let displays = context?.displays.displays else { return }
        probeGeneration += 1
        let generation = probeGeneration
        let live = Set(displays.map(\.id))
        for id in states.keys where !live.contains(id) { overlays.remove(id) }
        var updated: [CGDirectDisplayID: DDCDisplayState] = [:]
        // Preserve live collision slots across hotplug. A disconnected first monitor
        // must not cause a newly attached monitor to reuse the survivor's settings.
        var usedKeys = Set(displays.compactMap { display -> String? in
            guard let existing = states[display.id], existing.display.persistentKey == display.persistentKey else { return nil }
            return existing.preferenceKey
        })
        for display in displays.sorted(by: { $0.id < $1.id }) {
            let state: DDCDisplayState
            if let existing = states[display.id], existing.display.persistentKey == display.persistentKey {
                state = existing
            } else {
                let base = "ddc.\(display.persistentKey)"
                var key = base, occurrence = 0
                while usedKeys.contains(key) { occurrence += 1; key = base + ".duplicate\(occurrence)" }
                usedKeys.insert(key)
                state = DDCDisplayState(display: display, preferenceKey: key, defaults: defaults)
            }
            state.display = display; state.probing = true; state.error = nil
            state.controls = [:]
            state.writeTokens.removeAll()
            state.nativeBrightness = false
            state.vcpStatus = Dictionary(uniqueKeysWithValues: DDCControl.allCases.map { ($0, display.supportsDDC ? "Probing" : "Not routed for \(display.displayClass.rawValue)") })
            if !display.isVirtual {
                var brightness: Float = 0
                if MDDisplayGetBrightness(display.id, &brightness), brightness.isFinite, (0...1).contains(brightness) {
                    state.nativeBrightness = true
                    state.brightness = min(1, max(0, Double(brightness)))
                    defaults.set(state.brightness, forKey: state.preferenceKey + ".brightness")
                    state.route = "Native brightness · DisplayServices"
                    state.vcpStatus = Dictionary(uniqueKeysWithValues: DDCControl.allCases.map { ($0, "Hidden: native brightness route; no DDC") })
                    log.info("Built-in display \(display.id): brightness \(brightness)")
                } else { state.route = "Native brightness unavailable · software dimming" }
                state.probing = display.supportsDDC && !state.nativeBrightness
            } else if display.isVirtual { state.route = "Virtual display · software dimming"; state.probing = false }
            updated[display.id] = state
            if !state.probing { applyOverlay(state) }
        }
        states = updated
        transport.probe(displays, excludingNative: Set(updated.values.filter(\.nativeBrightness).map(\.id))) { [weak self] results in
            guard let self, self.running, self.probeGeneration == generation else { return }
            for (id, probe) in results {
                guard let state = self.states[id] else { continue }
                state.controls = probe.controls
                for control in DDCControl.allCases {
                    if let reading = probe.controls[control] {
                        state.vcpStatus[control] = "Readable \(reading.current)/\(reading.maximum) · write not yet verified"
                    } else { state.vcpStatus[control] = "Unsupported or no valid reply" }
                    if let reason = self.defaults.string(forKey: state.preferenceKey + ".vcp.\(control.rawValue).readonly") {
                        state.controls.removeValue(forKey: control)
                        state.vcpStatus[control] = reason + " · hidden (saved read-back failure)"
                    }
                }
                state.route = probe.route; state.probing = false
                if let value = probe.controls[.brightness] { state.brightness = value.fraction }
                if let value = probe.controls[.contrast] { state.contrast = value.fraction }
                if let value = probe.controls[.volume] { state.volume = value.fraction }
                if let value = probe.controls[.mute] { state.muted = value.current == 1 }
                for (control, reading) in probe.controls {
                    let key = state.preferenceKey + ".\(control.label.lowercased())"
                    if control == .mute { self.defaults.set(state.muted, forKey: state.preferenceKey + ".muted") }
                    else { self.defaults.set(reading.fraction, forKey: key) }
                }
                self.applyOverlay(state)
            }
            self.lastBuiltinBrightness = nil
            self.poll()
        }
    }

    func setBrightness(_ value: Double, state: DDCDisplayState) {
        guard running, !sleeping, states[state.id] === state, DisplayConfiguration.isOnline(state.id) else { return }
        let value = min(1, max(0, value))
        state.lastBrightnessChange = Date()
        state.error = nil
        if state.nativeBrightness {
            guard MDDisplaySetBrightness(state.id, Float(value)) else {
                state.nativeBrightness = false
                state.route = "DisplayServices write failed · software dimming"
                state.error = "Native brightness failed; software dimming is available."
                applyOverlay(state)
                return
            }
            state.brightness = value
        } else if state.controls[.brightness] != nil {
            state.brightness = value
            write(.brightness, fraction: value, state: state)
        } else {
            state.softwareBrightness = value
            defaults.set(value, forKey: state.preferenceKey + ".softwareBrightness")
            applyOverlay(state)
        }
        defaults.set(value, forKey: state.preferenceKey + ".brightness")
        if state.display.isBuiltin, syncBrightness {
            lastBuiltinBrightness = value
            syncExternals(to: value)
        }
    }

    func setControl(_ control: DDCControl, fraction: Double, state: DDCDisplayState) {
        guard running, !sleeping, states[state.id] === state, DisplayConfiguration.isOnline(state.id) else { return }
        let value = min(1, max(0, fraction))
        if control == .contrast { state.contrast = value }
        if control == .volume { state.volume = value }
        state.error = nil
        write(control, fraction: value, state: state)
        defaults.set(value, forKey: state.preferenceKey + ".\(control.label.lowercased())")
    }

    func setMuted(_ muted: Bool, state: DDCDisplayState) {
        guard running, !sleeping, states[state.id] === state, DisplayConfiguration.isOnline(state.id) else { return }
        guard state.controls[.mute] != nil else { return }
        state.muted = muted; state.error = nil
        // MCCS audio mute uses 1 = mute, 2 = unmute (not a continuous range).
        submitWrite(.mute, value: muted ? 1 : 2, state: state)
        defaults.set(muted, forKey: state.preferenceKey + ".muted")
    }

    private func write(_ control: DDCControl, fraction: Double, state: DDCDisplayState) {
        guard let capability = state.controls[control] else { return }
        submitWrite(control, value: UInt16((Double(capability.maximum) * fraction).rounded()), state: state)
    }

    private func submitWrite(_ control: DDCControl, value: UInt16, state: DDCDisplayState) {
        state.writeTokens[control] = UUID()
        state.vcpStatus[control] = "Write pending"
        transport.set(control, value: value, display: state.id)
    }

    func setExtraDim(_ value: Double, state: DDCDisplayState) {
        guard running, !sleeping, states[state.id] === state, DisplayConfiguration.isOnline(state.id) else { return }
        state.extraDim = min(0.9, max(0, value))
        defaults.set(state.extraDim, forKey: state.preferenceKey + ".extraDim")
        applyOverlay(state)
    }

    func enableExtraDim(_ enabled: Bool, state: DDCDisplayState) {
        guard running, !sleeping, states[state.id] === state, DisplayConfiguration.isOnline(state.id) else { return }
        state.allowExtraDim = enabled
        defaults.set(enabled, forKey: state.preferenceKey + ".allowExtraDim")
        applyOverlay(state)
    }

    private func applyOverlay(_ state: DDCDisplayState) {
        let alpha = state.hasHardwareBrightness ? (state.allowExtraDim ? state.extraDim : 0) : (1 - state.softwareBrightness) * 0.9
        // A mirrored physical panel has no independent compositing surface.
        // Hardware controls still work; software dimming belongs to the mirror source.
        overlays.set(alpha: sleeping || CGDisplayMirrorsDisplay(state.id) != kCGNullDirectDisplay ? 0 : alpha, display: state.display)
    }

    private func poll() {
        guard running, !sleeping else { return }
        let granted = AXIsProcessTrusted()
        if granted != accessibilityGranted || (handleMediaKeys && granted && !mediaKeys.isRunning) { updateKeyHandling() }
        for state in states.values where state.nativeBrightness {
            guard Date().timeIntervalSince(state.lastBrightnessChange) > 0.8 else { continue }
            var value: Float = 0
            guard MDDisplayGetBrightness(state.id, &value), value.isFinite else { continue }
            let brightness = min(1, max(0, Double(value)))
            if abs(state.brightness - brightness) > 0.002 {
                state.brightness = brightness
                defaults.set(brightness, forKey: state.preferenceKey + ".brightness")
            }
            if state.display.isBuiltin, syncBrightness, lastBuiltinBrightness == nil || abs((lastBuiltinBrightness ?? brightness) - brightness) > 0.002 {
                lastBuiltinBrightness = brightness
                syncExternals(to: brightness)
            }
        }
    }

    private func syncExternals(to value: Double) {
        for state in states.values where !state.display.isBuiltin && !state.display.isVirtual && !state.probing {
            setBrightness(value, state: state)
        }
    }

    private func updateKeyHandling() {
        accessibilityGranted = AXIsProcessTrusted()
        log.info("Accessibility permission: AXIsProcessTrusted=\(self.accessibilityGranted); \(ClarityPermissionDiagnostics.summary, privacy: .public); pid=\(ProcessInfo.processInfo.processIdentifier)")
        guard running, !sleeping, handleMediaKeys else { mediaKeys.stop(); keyStatus = "Disabled"; return }
        guard accessibilityGranted else {
            mediaKeys.stop(); keyStatus = "Allow Clarity in Accessibility to use display keys."; return
        }
        keyStatus = mediaKeys.start() ? "Active · targets the external display under the pointer" : "Could not install key tap. Check Accessibility and Input Monitoring, then retry."
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        updateKeyHandling()
    }
    func retryMediaKeys() { mediaKeys.stop(); updateKeyHandling() }
    func relaunchForAccessibility() { ClarityRelaunch.perform() }

    private func mediaTarget(_ action: DDCMediaKeys.Action) -> DDCDisplayState? {
        let point = NSEvent.mouseLocation
        guard let state = states.values.first(where: { $0.display.nsScreen?.frame.contains(point) == true }),
              !state.display.isBuiltin, !state.display.isVirtual else { return nil }
        let control: DDCControl
        switch action {
        case .brightness: control = .brightness
        case .volume: control = .volume
        case .mute: control = .mute
        }
        if control == .brightness {
            return state.hasHardwareBrightness || (state.display.nsScreen != nil && CGDisplayMirrorsDisplay(state.id) == 0) ? state : nil
        }
        return state.controls[control] != nil ? state : nil
    }

    private func adjustMediaKey(_ action: DDCMediaKeys.Action, step: Double) {
        guard let state = mediaTarget(action), let screen = state.display.nsScreen else { return }
        switch action {
        case .brightness:
            setBrightness((state.hasHardwareBrightness ? state.brightness : state.softwareBrightness) + step, state: state)
            let level = state.hasHardwareBrightness ? state.brightness : state.softwareBrightness
            hud.show(symbol: "sun.max.fill", label: "Brightness \(Int(level * 100))%", fraction: level, screen: screen)
        case .volume:
            setControl(.volume, fraction: state.volume + step, state: state)
            if state.muted, state.controls[.mute] != nil { setMuted(false, state: state) }
            hud.show(symbol: "speaker.wave.2.fill", label: "Volume \(Int(state.volume * 100))%", fraction: state.volume, screen: screen)
        case .mute:
            setMuted(!state.muted, state: state)
            hud.show(symbol: state.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", label: state.muted ? "Muted" : "Volume", fraction: state.muted ? 0 : state.volume, screen: screen)
        }
    }

    func menuSection(for display: DisplayInfo) -> AnyView? {
        guard let state = states[display.id],
              state.hasHardwareBrightness || !state.controls.isEmpty ||
                (display.nsScreen != nil && CGDisplayMirrorsDisplay(display.id) == kCGNullDirectDisplay) else { return nil }
        return AnyView(DDCMenuSection(feature: self, state: state))
    }
    func diagnostics(for display: DisplayInfo) -> String {
        guard let state = states[display.id] else { return "Waiting for probe" }
        let dim = display.nsScreen == nil ? "hidden: no compositing surface" : (CGDisplayMirrorsDisplay(display.id) == 0 ? "available (whole mirror group for mirror sources)" : "hidden: use mirror source")
        let controls = DDCControl.allCases.map { String(format: "VCP 0x%02X", $0.rawValue) + " \($0.label): " + (state.vcpStatus[$0] ?? "Not probed") }.joined(separator: "; ")
        return "\(state.route); software dim \(dim); \(controls)"
    }
    func settingsView() -> AnyView? { AnyView(DDCSettingsView(feature: self)) }
}
