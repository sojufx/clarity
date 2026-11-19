import Foundation
import ClarityAutomationProtocol

/// Adapters stay in our folder so the concurrently developed features are untouched.
/// The underlying APIs enqueue work; start/apply replies therefore say "requested".
struct AutomationPresetsAdapter {
    let feature: PresetsFeature
    func automationListPresets() throws -> JSONValue { try JSONValue.from(feature.listPresets()) }
    func automationApplyPreset(named name: String) throws {
        guard feature.listPresets().contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { throw CommandError("Preset not found: \(name)") }
        guard feature.applyPreset(named: name) else { throw CommandError(feature.message ?? "Preset could not be applied") }
    }
    func automationSaveCurrentPreset(named name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CommandError("Preset name cannot be empty") }
        guard feature.saveCurrentPreset(named: name) else { throw CommandError(feature.message ?? "Preset could not be saved") }
    }
    func automationSetProfilesEnabled(_ enabled: Bool) throws { feature.setProfilesEnabled(enabled) }
}
struct AutomationStreamingAdapter {
    let feature: StreamingFeature
    func automationStartPiP(sourceKey: String) throws {
        let previous = Set(feature.sessions.map(\.id))
        feature.startPiP(sourceKey: sourceKey)
        guard feature.sessions.contains(where: { !previous.contains($0.id) && $0.sourceKey == sourceKey && $0.destinationKey == nil }) else { throw CommandError(feature.error ?? "PiP could not start") }
    }
    func automationStartStream(sourceKey: String, destinationKey: String) throws {
        let previous = Set(feature.sessions.map(\.id))
        feature.startStream(sourceKey: sourceKey, destinationKey: destinationKey)
        guard feature.sessions.contains(where: { !previous.contains($0.id) && $0.sourceKey == sourceKey && $0.destinationKey == destinationKey }) else { throw CommandError(feature.error ?? "Stream could not start") }
    }
    func automationStopAll() throws { feature.stopAll() }
}
