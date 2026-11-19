import SwiftUI
import CoreGraphics

struct DDCMenuSection: View {
    @ObservedObject var feature: DDCFeature
    @ObservedObject var state: DDCDisplayState

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if state.hasHardwareBrightness || (CGDisplayMirrorsDisplay(state.id) == kCGNullDirectDisplay && state.display.nsScreen != nil) {
                DDCSliderRow(title: state.hasHardwareBrightness ? "Brightness" : "Brightness · software", lowSymbol: "sun.min", highSymbol: "sun.max.fill",
                             value: Binding(get: { state.hasHardwareBrightness ? state.brightness : state.softwareBrightness },
                                            set: { feature.setBrightness($0, state: state) }))
            }
            if state.controls[.contrast] != nil {
                DDCSliderRow(title: "Contrast", lowSymbol: "circle.lefthalf.filled", highSymbol: "circle.righthalf.filled",
                             value: Binding(get: { state.contrast }, set: { feature.setControl(.contrast, fraction: $0, state: state) }))
            }
            if state.controls[.volume] != nil {
                DDCSliderRow(title: "Volume", lowSymbol: "speaker", highSymbol: "speaker.wave.3.fill",
                             value: Binding(get: { state.volume }, set: { feature.setControl(.volume, fraction: $0, state: state) }))
            }
            if state.controls[.mute] != nil {
                Toggle(isOn: Binding(get: { state.muted }, set: { feature.setMuted($0, state: state) })) {
                    Label("Mute", systemImage: state.muted ? "speaker.slash" : "speaker.wave.2")
                }.toggleStyle(.switch).controlSize(.mini)
            }
            if state.hasHardwareBrightness, state.allowExtraDim, state.display.nsScreen != nil, CGDisplayMirrorsDisplay(state.id) == 0 {
                DDCSliderRow(title: "Extra dimming", lowSymbol: "sun.max", highSymbol: "moon.fill",
                             value: Binding(get: { state.extraDim / 0.9 }, set: { feature.setExtraDim($0 * 0.9, state: state) }))
            }
            if state.probing { Text("Checking DDC controls…").font(.caption2).foregroundStyle(.secondary) }
            if let error = state.error { Text(error).font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

private struct DDCSliderRow: View {
    let title: String
    let lowSymbol: String
    let highSymbol: String
    @Binding var value: Double
    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int((value * 100).rounded()))%")
                    .monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 7) {
                Image(systemName: lowSymbol).frame(width: 15)
                Slider(value: $value, in: 0...1).accessibilityLabel(title)
                Image(systemName: highSymbol).frame(width: 15)
            }.font(.caption).controlSize(.small)
        }
    }
}

struct DDCSettingsView: View {
    @ObservedObject var feature: DDCFeature
    var body: some View {
        Form {
            Section {
                Toggle("Use brightness and volume keys for the external display under the pointer", isOn: $feature.handleMediaKeys)
                Text("Built-in display keys keep their system behavior. Hold Shift–Option for smaller steps.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Label(feature.accessibilityGranted ? "Accessibility allowed" : "Accessibility permission needed",
                          systemImage: feature.accessibilityGranted ? "checkmark.circle.fill" : "lock.shield")
                    Spacer()
                    if !feature.accessibilityGranted { Button("Allow Accessibility…") { feature.requestAccessibility() } }
                    else { Button("Retry key handling") { feature.retryMediaKeys() } }
                }
                Text(feature.keyStatus).font(.caption).foregroundStyle(.secondary)
                if !feature.accessibilityGranted {
                    Text("If Clarity is already enabled in System Settings → Privacy & Security → Accessibility, remove and re-add Clarity from its current location, turn access on, then click Relaunch.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(ClarityPermissionDiagnostics.duplicateGuidance).font(.caption).foregroundStyle(.secondary)
                    Text("Running app:").font(.caption2).foregroundStyle(.secondary)
                    Text(Bundle.main.bundlePath).font(.caption2).textSelection(.enabled)
                    HStack {
                        Button("Check Again") { feature.retryMediaKeys() }
                        Button("Relaunch") { feature.relaunchForAccessibility() }
                    }
                }
            } header: { Text("Keyboard") }
            Section {
                Toggle("Sync external brightness with the built-in display", isOn: $feature.syncBrightness)
                Text("Follows built-in brightness changes, including system keys and automatic brightness.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Brightness") }
            Section {
                ForEach(feature.states.values.sorted { $0.id < $1.id }) { state in
                    DDCCapabilityRow(feature: feature, state: state)
                }
                Button("Re-probe") { feature.reprobe(retryWrites: true) }
            } header: { Text("Display capabilities") }
        }.formStyle(.grouped)
    }
}

private struct DDCCapabilityRow: View {
    @ObservedObject var feature: DDCFeature
    @ObservedObject var state: DDCDisplayState
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(state.display.name).font(.headline)
            Text(state.probing ? "Checking DDC…" : state.route).font(.caption).foregroundStyle(.secondary)
            if !state.probing {
                let names = DDCControl.allCases.filter { state.controls[$0] != nil }.map(\.label)
                if !names.isEmpty { Text(names.joined(separator: " · ")).font(.caption) }
                if !state.hasHardwareBrightness { Text(CGDisplayMirrorsDisplay(state.id) == 0 && state.display.nsScreen != nil ? "Software dimming available" : "Software dimming belongs to the mirror source").font(.caption).foregroundStyle(.secondary) }
                ForEach(DDCControl.allCases, id: \.self) { control in
                    Text(String(format: "VCP 0x%02X · ", control.rawValue) + control.label + ": " + (state.vcpStatus[control] ?? "Unknown"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if state.hasHardwareBrightness && state.display.nsScreen != nil && CGDisplayMirrorsDisplay(state.id) == 0 {
                    Toggle("Allow extra software dimming below hardware minimum",
                           isOn: Binding(get: { state.allowExtraDim }, set: { feature.enableExtraDim($0, state: state) }))
                        .font(.caption)
                }
            }
        }.padding(.vertical, 3)
    }
}
