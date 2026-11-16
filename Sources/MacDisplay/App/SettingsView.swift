import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @EnvironmentObject var context: AppContext

    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            DisplayDiagnosticsView()
                .tabItem { Label("Diagnostics", systemImage: "stethoscope") }
            ForEach(context.features, id: \.id) { feature in
                if let view = feature.settingsView() {
                    view
                        .padding()
                        .tabItem { Label(feature.title, systemImage: feature.symbolName) }
                }
            }
        }
        .frame(minWidth: 620, minHeight: 440)
    }
}

final class GeneralSettingsModel: ObservableObject {
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled {
        didSet {
            guard launchAtLogin != oldValue else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                error = nil
            } catch let e {
                error = e.localizedDescription
            }
        }
    }
    @Published var error: String?
}

struct GeneralSettingsView: View {
    // NOTE: no @State / @Observable / #Preview — the Command Line Tools toolchain lacks the SwiftUI macro plugin.
    @StateObject private var model = GeneralSettingsModel()

    var body: some View {
        Form {
            Toggle("Launch at login", isOn: $model.launchAtLogin)
            if let error = model.error { Text(error).foregroundStyle(.red).font(.caption) }
        }
        .padding()
    }
}

struct DisplayDiagnosticsView: View {
    @EnvironmentObject var context: AppContext
    @EnvironmentObject var displays: DisplayManager

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Display diagnostics").font(.headline)
                    Spacer()
                    Button("Copy diagnostics") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(context.displayDiagnostics(), forType: .string)
                    }
                }
                ScrollView {
                    Text(context.displayDiagnostics()).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding()
        }
    }
}

extension AppContext {
    func displayDiagnostics() -> String {
        var lines = ["Clarity display diagnostics", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)", "Captured \(ISO8601DateFormatter().string(from: Date()))"]
        for display in displays.displays {
            lines += ["", "\(display.name) · ID \(display.id)", "Class: \(display.displayClass.rawValue)",
                "Connection: \(display.connection)", "Identity: \(display.persistentKey) · stable=\(display.identityIsStable)",
                "UUID: \(display.displayUUID) · registry: \(display.registryPath)",
                "Mode: \(display.currentModeDescription) · backing \(display.pixelWidth)×\(display.pixelHeight)",
                "Origin: \(display.bounds.minX),\(display.bounds.minY) · rotation \(display.rotation)° · mirror source \(CGDisplayMirrorsDisplay(display.id)) · asleep \(CGDisplayIsAsleep(display.id) != 0)"]
            for feature in features { lines.append("\(feature.title): \(feature.diagnostics(for: display))") }
        }
        return lines.joined(separator: "\n")
    }
}
