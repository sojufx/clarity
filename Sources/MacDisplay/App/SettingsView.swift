import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @EnvironmentObject var context: AppContext

    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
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
