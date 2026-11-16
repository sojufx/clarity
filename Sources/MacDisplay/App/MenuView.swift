import SwiftUI

/// Popover content: one card per display, each feature contributes a section.
struct MenuView: View {
    @EnvironmentObject var context: AppContext
    @EnvironmentObject var displays: DisplayManager
    var openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(displays.displays) { display in
                        DisplayCard(display: display)
                    }
                    ForEach(context.features, id: \.id) { feature in
                        if let global = feature.globalMenuSection() {
                            global
                        }
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: 640)
            Divider()
            HStack {
                Button("Settings…", action: openSettings)
                Spacer()
                Button("About Clarity") {
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.orderFrontStandardAboutPanel(nil)
                }
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: 340)
    }
}

struct DisplayCard: View {
    @EnvironmentObject var context: AppContext
    let display: DisplayInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: display.isBuiltin ? "laptopcomputer" : (display.isVirtual ? "rectangle.dashed" : "display"))
                Text(display.name).font(.headline).lineLimit(1)
                if display.isMain { Text("Main").font(.caption2).padding(.horizontal, 4).background(.quaternary, in: Capsule()) }
                Spacer()
                Text(display.currentModeDescription).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(context.features, id: \.id) { feature in
                if let section = feature.menuSection(for: display) {
                    section
                }
            }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}
