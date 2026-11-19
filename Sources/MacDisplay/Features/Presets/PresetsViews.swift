import AppKit
import SwiftUI

struct PresetsMenu: View {
    @ObservedObject var feature: PresetsFeature
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Presets", systemImage: "rectangle.stack")
                Spacer()
                Menu(feature.applying ? "Review Change…" : "Choose") {
                    ForEach(feature.presets) { preset in
                        Button(preset.name + (preset.shortcut.map { "  \($0.label)" } ?? "")) { feature.applyPreset(named: preset.name) }
                    }
                    Divider()
                    Button("Save Current as…") { PresetPrompts.save(feature) }
                }.disabled(feature.applying)
            }
            if let profile = feature.activeProfile {
                Label("App profile: \(profile)", systemImage: "app.badge").font(.caption).foregroundStyle(.secondary)
            }
            if let message = feature.message { Text(message).font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

enum PresetPrompts {
    static func save(_ feature: PresetsFeature) {
        if let name = name(title: "Save Current Preset", value: "") { feature.saveCurrentPreset(named: name) }
    }
    static func name(title: String, value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = value; field.placeholderString = "Preset name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
}

struct PresetsSettings: View {
    @ObservedObject var feature: PresetsFeature
    var body: some View {
        Form {
            Section("Presets") {
                Text("Save layout, main display, mirroring, Clarity HiDPI, resolution, brightness, software dim and XDR. Display changes require Keep within 15 seconds.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(feature.presets) { preset in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(preset.name).font(.headline)
                            Spacer()
                            Button("Apply") { feature.applyPreset(named: preset.name) }.disabled(feature.applying)
                            Menu {
                                Button("Rename…") {
                                    if let name = PresetPrompts.name(title: "Rename Preset", value: preset.name) { feature.renamePreset(preset.id, to: name) }
                                }
                                Button("Update from Current") { feature.updatePreset(preset.id) }
                                Button("Delete", role: .destructive) { feature.presets.removeAll { $0.id == preset.id } }
                            } label: { Image(systemName: "ellipsis.circle") }
                        }
                        ForEach(preset.displays, id: \.key) { display in
                            Text(description(display)).font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            PresetShortcutRecorder(shortcut: presetBinding(preset, \.shortcut)).frame(width: 190)
                            if preset.shortcut != nil { Button("Clear") { setPreset(preset.id) { $0.shortcut = nil } } }
                        }
                        Toggle("Apply when exactly these displays connect", isOn: Binding(
                            get: { feature.presets.first { $0.id == preset.id }?.autoApply == true },
                            set: { value in setPreset(preset.id) { $0.autoApply = value } }))
                            .font(.caption)
                    }.padding(.vertical, 4)
                }
                Button("Save Current as…") { PresetPrompts.save(feature) }.disabled(feature.applying)
            }
            Section("App Profiles") {
                Toggle("Enable profiles", isOn: Binding(get: { feature.profilesEnabled }, set: { feature.setProfilesEnabled($0) }))
                Text("Profiles apply after an app becomes frontmost. Controls you change manually are respected when reverting.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(feature.profiles) { profile in ProfileEditor(feature: feature, profileID: profile.id) }
                HStack {
                    Button("Add App…") { addApp() }
                    Menu("Add Running App") {
                        ForEach(runningApps, id: \.bundleIdentifier) { app in
                            if let url = app.bundleURL {
                                Button { feature.addApp(url: url) } label: {
                                    if let icon = app.icon { Image(nsImage: icon) }
                                    Text(app.localizedName ?? url.lastPathComponent)
                                }
                            }
                        }
                    }
                }
            }
            if let message = feature.message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
    }
    private var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }
    private func setPreset(_ id: UUID, _ update: (inout DisplayPreset) -> Void) {
        guard let index = feature.presets.firstIndex(where: { $0.id == id }) else { return }
        update(&feature.presets[index])
    }
    private func presetBinding<T>(_ preset: DisplayPreset, _ key: WritableKeyPath<DisplayPreset, T>) -> Binding<T> {
        Binding(get: { feature.presets.first { $0.id == preset.id }?[keyPath: key] ?? preset[keyPath: key] },
                set: { value in setPreset(preset.id) { $0[keyPath: key] = value } })
    }
    private func description(_ item: PresetDisplay) -> String {
        var parts = ["\(item.name): \(item.width)×\(item.height)\(item.pixelWidth > item.width ? " HiDPI" : "")"]
        if item.systemManagedMode == true { parts.append("System-managed mode") }
        if item.refresh > 0 { parts.append(String(format: "%g Hz", item.refresh)) }
        parts.append("(\(Int(item.x)), \(Int(item.y)))" + (item.main ? " · Main" : ""))
        if item.virtualHiDPI { parts.append("Clarity HiDPI") }
        if item.mirrorKey != nil { parts.append("Mirrored") }
        if let brightness = item.brightness { parts.append("Brightness \(Int(brightness * 100))%") }
        if item.extraDimEnabled == true { parts.append("Dim \(Int((item.extraDim ?? 0) * 100))%") }
        if item.xdrEnabled == true { parts.append(String(format: "XDR %.2f×", item.xdrBoost ?? 1)) }
        return parts.joined(separator: " · ")
    }
    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { feature.addApp(url: url) }
    }
}

private struct ProfileEditor: View {
    @ObservedObject var feature: PresetsFeature
    var profileID: UUID
    private var profile: AppDisplayProfile? { feature.profiles.first { $0.id == profileID } }
    var body: some View {
        if let profile {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if let path = profile.appPath { Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 22, height: 22) }
                    Text(profile.name).font(.headline)
                    Spacer()
                    Button("Delete", role: .destructive) { feature.profiles.removeAll { $0.id == profileID } }
                }
                Picker("Preset", selection: binding(profile, \.presetID)) {
                    Text("Controls only").tag(UUID?.none)
                    ForEach(feature.presets) { preset in Text(preset.name).tag(Optional(preset.id)) }
                }
                Toggle("Allow resolution and layout changes", isOn: Binding(get: { self.profile?.allowResolutionChanges == true },
                    set: { value in update { $0.allowResolutionChanges = value } }))
                Picker("When leaving app", selection: binding(profile, \.revert)) {
                    Text("Revert unchanged controls and layout").tag(true)
                    Text("Keep changes").tag(false)
                }
                ForEach(feature.displays.filter { feature.supportsProfileBrightness($0) || feature.supportsProfileXDR($0) }) { display in
                    ProfileDisplayEditor(feature: feature, profileID: profileID, display: display)
                }
            }.padding(.vertical, 4)
        }
    }
    private func update(_ action: (inout AppDisplayProfile) -> Void) {
        guard let index = feature.profiles.firstIndex(where: { $0.id == profileID }) else { return }
        action(&feature.profiles[index])
    }
    private func binding<T>(_ profile: AppDisplayProfile, _ key: WritableKeyPath<AppDisplayProfile, T>) -> Binding<T> {
        Binding(get: { self.profile?[keyPath: key] ?? profile[keyPath: key] }, set: { value in update { $0[keyPath: key] = value } })
    }
}

private struct ProfileDisplayEditor: View {
    @ObservedObject var feature: PresetsFeature
    var profileID: UUID
    var display: DisplayInfo
    private var override: ProfileDisplayOverride {
        feature.profiles.first { $0.id == profileID }?.overrides?.first { $0.key == display.persistentKey }
            ?? ProfileDisplayOverride(key: display.persistentKey, name: display.name)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(display.name).font(.subheadline)
            if feature.supportsProfileBrightness(display) {
                control("Brightness", key: \.brightness, initial: 0.65, range: 0...1)
                Toggle("Override software dim", isOn: optionalEnabled(\.extraDimEnabled, initial: false))
                if override.extraDimEnabled != nil {
                    Toggle("Enable software dim", isOn: Binding(get: { override.extraDimEnabled ?? false }, set: { value in update { $0.extraDimEnabled = value } }))
                    Slider(value: Binding(get: { override.extraDim ?? 0 }, set: { value in update { $0.extraDim = value } }), in: 0...0.9)
                }
            }
            if feature.supportsProfileXDR(display) {
                Toggle("Override XDR", isOn: optionalEnabled(\.xdrEnabled, initial: false))
                if override.xdrEnabled != nil {
                    Toggle("Enable XDR boost", isOn: Binding(get: { override.xdrEnabled ?? false }, set: { value in update { $0.xdrEnabled = value } }))
                    control("XDR level", key: \.xdrBoost, initial: 1, range: 1...max(1.01, display.edrPotential))
                }
            }
        }.padding(.leading, 10)
    }
    private func update(_ action: (inout ProfileDisplayOverride) -> Void) {
        guard let index = feature.profiles.firstIndex(where: { $0.id == profileID }) else { return }
        var overrides = feature.profiles[index].overrides ?? []
        var value = override; action(&value)
        if let existing = overrides.firstIndex(where: { $0.key == value.key }) { overrides[existing] = value }
        else { overrides.append(value) }
        feature.profiles[index].overrides = overrides
    }
    private func optionalEnabled(_ key: WritableKeyPath<ProfileDisplayOverride, Bool?>, initial: Bool) -> Binding<Bool> {
        Binding(get: { override[keyPath: key] != nil }, set: { value in
            update {
                $0[keyPath: key] = value ? initial : nil
                if !value, key == \.extraDimEnabled { $0.extraDim = nil }
                if !value, key == \.xdrEnabled { $0.xdrBoost = nil }
            }
        })
    }
    private func control(_ title: String, key: WritableKeyPath<ProfileDisplayOverride, Double?>, initial: Double, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Override \(title.lowercased())", isOn: Binding(get: { override[keyPath: key] != nil },
                set: { value in update { $0[keyPath: key] = value ? initial : nil } }))
            if let value = override[keyPath: key] {
                HStack {
                    Text(title).font(.caption)
                    Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, override[keyPath: key] ?? initial)) },
                        set: { value in update { $0[keyPath: key] = value } }), in: range)
                    Text("\(Int(value * 100))%").font(.caption).monospacedDigit()
                }
            }
        }
    }
}
