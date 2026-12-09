import AppKit
import CoreGraphics
import ClarityAutomationProtocol

/// Every surface arrives here on the main thread. Feature APIs remain the sole
/// owners of DDC, gamma, virtual screens, presets and capture state.
final class ClarityCommandExecutor {
    let context: AppContext
    private var writing = Set<CGDirectDisplayID>()
    init(context: AppContext) { self.context = context }

    func resolve(_ selector: String) throws -> DisplayInfo {
        let displays = context.displays.displays
        let lower = selector.lowercased()
        let matches: [DisplayInfo]
        // Prefer an exact key/ID/name before reserved selectors or substring matching.
        let exact = displays.filter { $0.persistentKey == selector || String($0.id) == selector || $0.name.lowercased() == lower }
        if !exact.isEmpty { matches = exact }
        else {
            switch lower {
            case "main": matches = displays.filter(\.isMain)
            case "builtin": matches = displays.filter(\.isBuiltin)
            case "external": matches = displays.filter { !$0.isBuiltin && !$0.isVirtual }
            case "cursor":
                let point = CGEvent(source: nil)?.location ?? .zero
                matches = displays.filter { $0.bounds.contains(point) }
            default: matches = displays.filter { $0.name.range(of: selector, options: .caseInsensitive) != nil }
            }
        }
        guard matches.count == 1, let display = matches.first else { throw CommandError(matches.isEmpty ? "Display not found: \(selector)" : "Ambiguous display selector: \(selector). Use a persistentKey or ID.") }
        return display
    }

    func execute(_ command: ClarityCommand, completion: @escaping (ClarityReply) -> Void) {
        precondition(Thread.isMainThread)
        func success(_ value: Any) { do { completion(ClarityReply(result: try JSONValue.from(value))) } catch { completion(ClarityReply(error: error.localizedDescription)) } }
        func failure(_ error: Error) { completion(ClarityReply(error: error.localizedDescription)) }
        do {
            try command.validate()
            // DisplayManager coalesces WindowServer events for 300 ms. Scripts
            // often read immediately after a write; refresh without broadcasting
            // a reconfiguration so they see the actual current topology/mode.
            guard context.displays.refresh() else { throw CommandError("Display topology is changing; retry shortly") }
            switch command.action {
            case .list: success(context.displays.displays.map(snapshot)); return
            case .preset, .profiles:
                guard let presets = context.feature(PresetsFeature.self) else { throw CommandError("Presets feature unavailable") }
                let feature = AutomationPresetsAdapter(feature: presets)
                if command.action == .profiles { try feature.automationSetProfilesEnabled(try boolean(command.value)); success(["status": "applied"]); return }
                switch command.verb {
                case "list": completion(ClarityReply(result: try feature.automationListPresets()))
                case "apply": try feature.automationApplyPreset(named: command.value!); success(["status": "requested", "preset": command.value!])
                default: try feature.automationSaveCurrentPreset(named: command.value!); success(["status": "saved", "preset": command.value!])
                }
                return
            case .pip, .stream:
                guard let streaming = context.feature(StreamingFeature.self) else { throw CommandError("Streaming feature unavailable") }
                let feature = AutomationStreamingAdapter(feature: streaming)
                if command.verb == "stop" { try feature.automationStopAll() }
                else {
                    let source = try resolve(command.display)
                    if command.action == .pip { try feature.automationStartPiP(sourceKey: source.persistentKey) }
                    else { try feature.automationStartStream(sourceKey: source.persistentKey, destinationKey: resolve(command.options["destination"]!).persistentKey) }
                }
                success(["status": "requested"]); return
            case .virtual:
                guard let feature = context.feature(VirtualDisplayFeature.self) else { throw CommandError("Virtual screens unavailable") }
                switch command.verb {
                case "list": success(feature.configurations.map { ["id": $0.id.uuidString, "name": $0.name, "enabled": $0.enabled] as [String: Any] })
                case "remove":
                    guard let id = UUID(uuidString: command.value!), feature.configurations.contains(where: { $0.id == id }) else { throw CommandError("Unknown virtual-screen UUID") }
                    feature.remove(id); success(["status": "requested", "id": id.uuidString])
                default:
                    guard feature.unavailableReason == nil else { throw CommandError(feature.unavailableReason!) }
                    var config = VirtualScreenConfiguration()
                    config.name = command.options["name"] ?? "Automation Virtual Screen"
                    if let width = command.options["width"] { guard let n = Int(width) else { throw CommandError("Invalid width") }; config.width = n }
                    if let height = command.options["height"] { guard let n = Int(height) else { throw CommandError("Invalid height") }; config.height = n }
                    if let hz = command.options["refresh"] { config.refreshRate = try number(hz) }
                    config.hiDPI = command.options["hidpi"] == "true"
                    if let error = config.validationError { throw CommandError(error) }
                    feature.save(config)
                    if let error = feature.error { throw CommandError(error) }
                    success(["status": "requested", "id": config.id.uuidString])
                }
                return
            default: break
            }
            let display = try resolve(command.display)
            switch command.action {
            case .brightness, .contrast, .volume, .mute, .dim:
                guard let feature = context.feature(DDCFeature.self), let state = feature.states[display.id], !state.probing else { throw CommandError("Display controls are still probing; retry shortly") }
                guard !writing.contains(display.id) else { throw CommandError("A display write is awaiting verification; retry shortly") }
                let control: DDCControl = command.action == .contrast ? .contrast : command.action == .volume ? .volume : command.action == .mute ? .mute : .brightness
                if command.action == .dim {
                    guard display.nsScreen != nil, CGDisplayMirrorsDisplay(display.id) == 0 else { throw CommandError("Software dimming unavailable on this display") }
                    let currentDim = state.hasHardwareBrightness ? (state.allowExtraDim ? state.extraDim : 0) : (1 - state.softwareBrightness) * 0.9
                    if let value = command.value {
                        let dim = try percent(value, current: currentDim, maximum: 90)
                        if state.hasHardwareBrightness {
                            feature.setExtraDim(dim, state: state); feature.enableExtraDim(dim > 0, state: state)
                        } else {
                            // The software-only brightness route maps its full
                            // slider range to an overlay opacity of 0...90%.
                            feature.setBrightness(1 - dim / 0.9, state: state)
                        }
                    }
                    let applied = state.hasHardwareBrightness ? (state.allowExtraDim ? state.extraDim : 0) : (1 - state.softwareBrightness) * 0.9
                    success(["display": display.persistentKey, "dim": applied * 100]); return
                }
                if command.action != .brightness && state.controls[control] == nil { throw CommandError("\(control.label) is unsupported or read-only: \(state.vcpStatus[control] ?? "no capability")") }
                let current = command.action == .brightness ? (state.hasHardwareBrightness ? state.brightness : state.softwareBrightness) : command.action == .contrast ? state.contrast : state.volume
                if let value = command.value {
                    let native = command.action == .brightness && state.nativeBrightness
                    let previousToken = state.writeTokens[control]
                    if control == .mute {
                        feature.setMuted(try boolean(value), state: state)
                    } else {
                        let fraction = try percent(value, current: current)
                        if control == .brightness { feature.setBrightness(fraction, state: state) }
                        else { feature.setControl(control, fraction: fraction, state: state) }
                    }
                    if let error = state.error { throw CommandError(error) }
                    if !native && state.controls[control] != nil {
                        guard let token = state.writeTokens[control], token != previousToken else { throw CommandError("Display write was not queued") }
                        writing.insert(display.id)
                        waitForWrite(state, control: control, token: token, deadline: .now() + 8) { [weak self] result in
                            self?.writing.remove(display.id)
                            switch result { case .success: success(self?.controlSnapshot(state, command.action) ?? [:]); case .failure(let error): failure(error) }
                        }
                        return
                    }
                }
                success(controlSnapshot(state, command.action))
            case .resolution:
                let size = command.value!.split(separator: "x")
                guard let width = Int(size[0]), let height = Int(size[1]), width > 0, height > 0, let feature = context.feature(ResolutionFeature.self) else { throw CommandError("Invalid resolution") }
                let refresh = try command.options["refresh"].map(number)
                if let refresh, refresh < 0 || refresh > 1000 { throw CommandError("Refresh rate must be 0...1000 Hz (0 = variable/system)") }
                feature.automationSetResolution(display, width: width, height: height, hiDPI: command.options["hidpi"] == "true", refresh: refresh,
                    noConfirm: command.options["no-confirm"] == "true") { result in
                        switch result { case .success(let value): success(value); case .failure(let error): failure(error) }
                    }
            case .hidpi:
                guard let feature = context.feature(VirtualDisplayFeature.self), display.supportsVirtualHiDPI || feature.isEnabled(for: display) else { throw CommandError("Linked HiDPI is unavailable for this display") }
                feature.clearError(); feature.setHiDPI(try boolean(command.value), for: display)
                if let error = feature.error { throw CommandError(error) }
                success(["status": "requested", "enabled": feature.isEnabled(for: display)])
            case .xdr:
                guard let feature = context.feature(XDRFeature.self), feature.capable(display) else { throw CommandError("Display has no XDR headroom") }
                if let value = command.value {
                    if ["on", "off"].contains(value.lowercased()) { feature.set(display, "enabled", try boolean(value)) }
                    else {
                        let boost = try number(value)
                        guard (1...feature.limit(display)).contains(boost) else { throw CommandError("XDR level must be 1...\(feature.limit(display)) under current cap") }
                        feature.set(display, "boost", boost); feature.set(display, "enabled", boost > 1)
                    }
                }
                if let error = feature.errors[display.id] { throw CommandError(error) }
                success(["enabled": feature.enabled(display), "level": feature.boost(display), "limit": feature.limit(display)])
            case .main:
                guard !display.isMirrored else { throw CommandError("A mirrored display cannot be made main independently") }
                let displays = context.displays.displays
                DisplayConfiguration.perform({
                    var config: CGDisplayConfigRef?
                    let begin = CGBeginDisplayConfiguration(&config)
                    guard begin == .success, let config else { return begin }
                    for item in displays where CGDisplayMirrorsDisplay(item.id) == 0 {
                        let result = CGConfigureDisplayOrigin(config, item.id, Int32(item.bounds.minX - display.bounds.minX), Int32(item.bounds.minY - display.bounds.minY))
                        if result != .success { CGCancelDisplayConfiguration(config); return result }
                    }
                    return CGCompleteDisplayConfiguration(config, .permanently)
                }) { result in
                    if result == .success { success(["main": display.persistentKey]) } else { failure(CommandError("Main-display change failed (\(result.rawValue))")) }
                }
            default: throw CommandError("Unsupported command")
            }
        } catch { failure(error) }
    }
    private func number(_ string: String) throws -> Double {
        guard let value = Double(string), value.isFinite else { throw CommandError("Expected a finite number") }; return value
    }
    private func percent(_ string: String, current: Double, maximum: Double = 100) throws -> Double {
        let n = try number(string)
        if string.hasPrefix("+") || string.hasPrefix("-") { return min(maximum / 100, max(0, current + n / 100)) }
        guard (0...maximum).contains(n) else { throw CommandError("Value must be 0...\(maximum)") }; return n / 100
    }
    private func boolean(_ value: String?) throws -> Bool {
        switch value?.lowercased() { case "on", "true", "1": return true; case "off", "false", "0": return false; default: throw CommandError("Expected on or off") }
    }
    private func waitForWrite(_ state: DDCDisplayState, control: DDCControl, token: UUID, deadline: DispatchTime, completion: @escaping (Result<Void, Error>) -> Void) {
        guard context.feature(DDCFeature.self)?.states[state.id] === state, !state.probing, DisplayConfiguration.isOnline(state.id) else { completion(.failure(CommandError("Display reconfigured during write"))); return }
        guard state.writeTokens[control] == token else { completion(.failure(CommandError("Display write was superseded or cancelled"))); return }
        if state.controls[control] == nil { completion(.failure(CommandError(state.vcpStatus[control] ?? "Display write failed"))); return }
        if state.vcpStatus[control]?.hasPrefix("Writable · verified") == true { completion(.success(())); return }
        if DispatchTime.now() >= deadline { completion(.failure(CommandError("Display write verification timed out"))); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { completion(.failure(CommandError("App stopping"))); return }
            self.waitForWrite(state, control: control, token: token, deadline: deadline, completion: completion)
        }
    }
    private func controlSnapshot(_ state: DDCDisplayState, _ action: ClarityCommand.Action) -> [String: Any] {
        let value: Any = action == .mute ? state.muted : (action == .contrast ? state.contrast : action == .volume ? state.volume : state.hasHardwareBrightness ? state.brightness : state.softwareBrightness) * 100
        return ["display": state.display.persistentKey, action.rawValue: value, "route": state.route]
    }
    private func snapshot(_ display: DisplayInfo) -> [String: Any] {
        let state = context.feature(DDCFeature.self)?.states[display.id]
        var capabilities: [String: Any] = ["resolution": context.feature(ResolutionFeature.self)?.menuSection(for: display) != nil,
            "hidpiVirtual": display.supportsVirtualHiDPI, "xdr": context.feature(XDRFeature.self)?.capable(display) ?? false,
            "softwareDim": display.nsScreen != nil && CGDisplayMirrorsDisplay(display.id) == 0]
        if let state {
            capabilities["probing"] = state.probing
            capabilities["brightness"] = state.hasHardwareBrightness ? "hardware" : "software"
            for control in [DDCControl.contrast, .volume, .mute] { capabilities[control.label.lowercased()] = state.controls[control] != nil }
            capabilities["evidence"] = Dictionary(uniqueKeysWithValues: state.vcpStatus.map { ($0.key.label.lowercased(), $0.value) })
        }
        return ["name": display.name, "persistentKey": display.persistentKey, "id": display.id, "builtin": display.isBuiltin, "main": display.isMain,
                "mode": ["width": display.logicalWidth, "height": display.logicalHeight, "pixelWidth": display.pixelWidth, "pixelHeight": display.pixelHeight, "refresh": display.refreshRate],
                "HiDPI": display.isHiDPI, "brightness": state.map { ($0.hasHardwareBrightness ? $0.brightness : $0.softwareBrightness) * 100 } as Any? ?? NSNull(), "capabilities": capabilities]
    }
}
