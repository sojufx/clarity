import SwiftUI

struct VirtualHiDPIRow: View {
    @ObservedObject var feature: VirtualDisplayFeature
    let display: DisplayInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle("HiDPI", isOn: Binding(get: { feature.isEnabled(for: display) }, set: { feature.setHiDPI($0, for: display) }))
                .toggleStyle(.switch).controlSize(.small)
            if let name = feature.mirrorName(for: display) {
                Text("Mirrors \(name)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            } else if feature.isEnabled(for: display) {
                Text("Preparing HiDPI screen…").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct VirtualScreenRemoveRow: View {
    @ObservedObject var feature: VirtualDisplayFeature
    let identifier: UUID
    var body: some View {
        Button(role: .destructive) { feature.remove(identifier) } label: {
            Label("Remove virtual screen", systemImage: "minus.circle")
        }.buttonStyle(.borderless).font(.caption)
    }
}

struct VirtualScreenPresetMenu: View {
    @ObservedObject var feature: VirtualDisplayFeature
    var body: some View {
        Menu {
            ForEach(VirtualScreenConfiguration.presets.indices, id: \.self) { index in
                Button(VirtualScreenConfiguration.presets[index].0) { feature.addPreset(index) }
            }
        } label: { Label("New virtual screen", systemImage: "plus") }
        .disabled(feature.unavailableReason != nil)
    }
}

struct VirtualScreenMenu: View {
    @ObservedObject var feature: VirtualDisplayFeature
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("Virtual Screens", systemImage: "rectangle.on.rectangle")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                VirtualScreenPresetMenu(feature: feature).menuStyle(.borderlessButton).fixedSize()
            }
            if let error = feature.error ?? feature.unavailableReason {
                Text(error).font(.caption2).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private final class VirtualScreenSettingsState: ObservableObject {
    @Published var draft: VirtualScreenConfiguration?
}

struct VirtualScreenSettings: View {
    @ObservedObject var feature: VirtualDisplayFeature
    @StateObject private var state = VirtualScreenSettingsState()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Virtual Screens").font(.headline)
                Spacer()
                VirtualScreenPresetMenu(feature: feature)
                Button("Custom…") { state.draft = VirtualScreenConfiguration() }
                    .disabled(feature.unavailableReason != nil)
            }
            Text("Standalone screens work with screen sharing and streaming. Enable HiDPI on an external monitor from its menu bar card.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = feature.error ?? feature.unavailableReason {
                HStack(alignment: .top) {
                    Text(error).font(.caption).foregroundStyle(.red)
                    Spacer()
                    if feature.error != nil { Button("Dismiss") { feature.clearError() }.font(.caption) }
                }
            }
            if feature.configurations.isEmpty {
                Spacer()
                Label("No virtual screens configured", systemImage: "rectangle.dashed").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List {
                    ForEach(feature.configurations) { screen in
                        HStack(spacing: 10) {
                            Image(systemName: screen.physicalDisplayKey == nil ? "rectangle.dashed" : "display")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(screen.name).font(.headline)
                                Text("\(screen.width) × \(screen.height) · \(screen.refreshRate, specifier: "%.0f") Hz\(screen.hiDPI ? " · HiDPI" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                                if screen.physicalDisplayKey != nil {
                                    Text("Linked external monitor\(feature.activeIDs[screen.id] == nil ? " · Waiting or disabled" : "")")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if screen.physicalDisplayKey == nil {
                                Toggle("Active", isOn: Binding(get: { feature.activeIDs[screen.id] != nil }, set: { feature.setActive($0, configuration: screen) }))
                                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                                    .help("Create or stop this virtual screen")
                            }
                            Button("Edit…") { state.draft = screen }
                            Button(role: .destructive) { feature.remove(screen.id) } label: { Image(systemName: "trash") }
                                .help("Remove virtual screen")
                        }.padding(.vertical, 5)
                    }
                }.listStyle(.inset)
            }
        }
        .sheet(item: $state.draft) { screen in
            VirtualScreenEditor(feature: feature, configuration: screen)
        }
    }
}

private final class VirtualScreenEditorModel: ObservableObject {
    @Published var screen: VirtualScreenConfiguration
    @Published var aspect = "Custom"
    init(_ configuration: VirtualScreenConfiguration) { screen = configuration }
    func applyAspect(_ value: String) {
        aspect = value
        let ratios: [String: Double] = ["16:9": 16.0 / 9, "16:10": 1.6, "21:9": 21.0 / 9, "32:9": 32.0 / 9, "3:2": 1.5, "Portrait 10:16": 10.0 / 16]
        guard let ratio = ratios[value] else { return }
        screen.height = Int((Double(screen.width) / ratio / 2).rounded()) * 2
        screen.millimetersHigh = screen.millimetersWide / ratio
    }
}

private struct VirtualScreenEditor: View {
    @ObservedObject var feature: VirtualDisplayFeature
    @StateObject private var model: VirtualScreenEditorModel
    @Environment(\.dismiss) private var dismiss
    init(feature: VirtualDisplayFeature, configuration: VirtualScreenConfiguration) {
        self.feature = feature
        _model = StateObject(wrappedValue: VirtualScreenEditorModel(configuration))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Virtual Screen").font(.headline)
            Form {
                TextField("Name", text: $model.screen.name)
                Picker("Aspect ratio", selection: Binding(get: { model.aspect }, set: { model.applyAspect($0) })) {
                    ForEach(["Custom", "16:9", "16:10", "21:9", "32:9", "3:2", "Portrait 10:16"], id: \.self) { Text($0) }
                }
                HStack {
                    TextField("Backing width", value: $model.screen.width, format: .number.grouping(.never))
                    Text("×")
                    TextField("Height", value: $model.screen.height, format: .number.grouping(.never))
                    Text("px").foregroundStyle(.secondary)
                }
                TextField("Refresh rate (Hz)", value: $model.screen.refreshRate, format: .number.grouping(.never))
                HStack {
                    TextField("Width (mm)", value: $model.screen.millimetersWide, format: .number.grouping(.never))
                    TextField("Height (mm)", value: $model.screen.millimetersHigh, format: .number.grouping(.never))
                }
                TextField("Serial number", value: $model.screen.serial, format: .number.grouping(.never))
                Toggle("HiDPI (2× backing)", isOn: $model.screen.hiDPI)
                if model.screen.physicalDisplayKey == nil {
                    Toggle("Create on launch", isOn: $model.screen.autoCreate)
                } else {
                    Toggle("Enable for linked monitor", isOn: $model.screen.enabled)
                }
            }
            Text(model.screen.hiDPI ? "Maximum workspace: \(model.screen.width / 2) × \(model.screen.height / 2) points. Smaller scaled modes appear in Resolution." : "Resolution controls are available in the display’s Resolution menu.")
                .font(.caption).foregroundStyle(.secondary)
            if let message = model.screen.validationError ?? feature.error {
                Text(message).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    feature.clearError()
                    feature.save(model.screen)
                    if feature.error == nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.screen.validationError != nil)
            }
        }.padding(20).frame(width: 470)
            .onChange(of: model.screen.width) { _, _ in model.applyAspect(model.aspect) }
    }
}
