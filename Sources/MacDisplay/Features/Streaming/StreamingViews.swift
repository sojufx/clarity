import SwiftUI

struct StreamingDisplayRow: View {
    @ObservedObject var feature: StreamingFeature
    @ObservedObject var displays: DisplayManager
    let display: DisplayInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button { feature.startPiP(sourceKey: display.persistentKey) } label: {
                    Label("Picture in Picture", systemImage: "pip")
                }
                .help("Watch this display in a floating window")
                Spacer(minLength: 4)
                Menu {
                    ForEach(displays.displays.filter { $0.persistentKey != display.persistentKey && $0.nsScreen != nil }) { destination in
                        Button(destination.name) {
                            feature.startStream(sourceKey: display.persistentKey, destinationKey: destination.persistentKey)
                        }
                    }
                    if displays.displays.count < 2 { Text("Connect another display") }
                } label: { Text("Stream to") }
                .fixedSize()
            }
            .buttonStyle(.borderless)
            ForEach(feature.sessions.filter { $0.sourceKey == display.persistentKey }) { session in
                StreamingSessionSummary(feature: feature, session: session, compact: true)
            }
            if !feature.permissionGranted {
                if feature.permissionRequested {
                    Text("Already enabled? Check that it is this copy of Clarity. Remove and re-add it in System Settings, then relaunch.")
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text(feature.permissionRequested ? "Screen Recording not allowed" : "Screen Recording required")
                        .font(.caption2).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Open System Settings") { feature.openScreenRecordingSettings() }
                        .font(.caption2).buttonStyle(.link)
                    if feature.permissionRequested {
                        Button("Relaunch") { feature.relaunch() }.font(.caption2).buttonStyle(.link)
                    }
                }
            }
            if let error = feature.error {
                Text(error).font(.caption2).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct StreamingActiveSessions: View {
    @ObservedObject var feature: StreamingFeature
    var compact: Bool
    var body: some View {
        if !feature.sessions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("ACTIVE CAPTURES").font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Button("Stop All") { feature.stopAll() }.buttonStyle(.borderless)
                }
                ForEach(feature.sessions) { session in
                    if compact {
                        StreamingSessionSummary(feature: feature, session: session, compact: true)
                    } else {
                        StreamingSessionControls(feature: feature, session: session)
                    }
                }
                Text("Escape stops all captures while Clarity is focused. Global Escape also works when macOS allows keyboard monitoring.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct StreamingSessionSummary: View {
    @ObservedObject var feature: StreamingFeature
    @ObservedObject var session: StreamingSession
    var compact: Bool
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: session.isPiP ? "pip" : "arrow.right.square")
            VStack(alignment: .leading, spacing: 1) {
                Text(session.isPiP ? session.sourceName : "\(session.sourceName) → \(session.destinationName ?? "Display")")
                    .lineLimit(1)
                Text(session.status).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Menu {
                StreamingOptions(session: session)
            } label: { Image(systemName: "slider.horizontal.3") }
                .menuStyle(.borderlessButton).fixedSize().help("Capture options")
            Button { session.bringForward() } label: { Image(systemName: "macwindow") }
                .help("Show capture window")
            Button("Stop") { feature.stopSession(session.id) }
        }
        .font(compact ? .caption : .body)
        .buttonStyle(.borderless)
    }
}

struct StreamingFPSPicker: View {
    @Binding var selection: Int
    var body: some View {
        Picker("Frame rate", selection: $selection) {
            Text("15 fps").tag(15)
            Text("30 fps").tag(30)
            Text("60 fps").tag(60)
            Text("Native").tag(0)
        }
    }
}

struct StreamingOptions: View {
    @ObservedObject var session: StreamingSession
    var body: some View {
        StreamingFPSPicker(selection: $session.fps)
        Toggle("Show cursor", isOn: $session.showsCursor)
        Picker("Scaling", selection: $session.scaling) {
            ForEach(StreamingScale.allCases) { mode in Text(mode.rawValue).tag(mode) }
        }
        if session.isPiP {
            Divider()
            Toggle("Always on top", isOn: $session.alwaysOnTop)
            Toggle("Click through", isOn: $session.clickThrough)
            Toggle("Hide title bar", isOn: $session.hideTitleBar)
            Toggle("Keep aspect ratio", isOn: $session.keepAspect)
            Menu("Opacity") {
                ForEach([1.0, 0.85, 0.65, 0.4], id: \.self) { value in
                    Button("\(Int(value * 100))%") { session.opacity = value }
                }
            }
            Menu("Snap to corner") {
                Button("Top left") { session.snap(0) }
                Button("Top right") { session.snap(1) }
                Button("Bottom left") { session.snap(2) }
                Button("Bottom right") { session.snap(3) }
            }
        }
        Divider()
        Button("Show window") { session.bringForward() }
    }
}

struct StreamingSessionControls: View {
    @ObservedObject var feature: StreamingFeature
    @ObservedObject var session: StreamingSession
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StreamingSessionSummary(feature: feature, session: session, compact: false)
            HStack {
                StreamingFPSPicker(selection: $session.fps)
                Toggle("Cursor", isOn: $session.showsCursor)
                Picker("Scaling", selection: $session.scaling) {
                    ForEach(StreamingScale.allCases) { mode in Text(mode.rawValue).tag(mode) }
                }
            }
            if session.isPiP {
                HStack {
                    Toggle("Always on top", isOn: $session.alwaysOnTop)
                    Toggle("Click through", isOn: $session.clickThrough)
                    Toggle("Hide title bar", isOn: $session.hideTitleBar)
                    Toggle("Keep aspect", isOn: $session.keepAspect)
                }.font(.caption)
                HStack {
                    Text("Opacity").frame(width: 80, alignment: .leading)
                    Slider(value: $session.opacity, in: 0.15...1)
                    Text("\(Int(session.opacity * 100))%").monospacedDigit().frame(width: 40)
                }
            }
            HStack {
                Text("Crop sides").frame(width: 80, alignment: .leading)
                Slider(value: $session.cropX, in: 0...0.45, step: 0.01)
                Text("\(Int(session.cropX * 100))%").monospacedDigit().frame(width: 40)
            }
            HStack {
                Text("Crop top/bottom").frame(width: 100, alignment: .leading)
                Slider(value: $session.cropY, in: 0...0.45, step: 0.01)
                Text("\(Int(session.cropY * 100))%").monospacedDigit().frame(width: 40)
                Button("Reset crop") { session.cropX = 0; session.cropY = 0 }
            }
            .font(.caption)
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct StreamingSettings: View {
    @ObservedObject var feature: StreamingFeature
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Screen Recording") {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(feature.permissionGranted ? "Screen Recording allowed" : (feature.permissionRequested ? "Screen Recording not allowed" : "Screen Recording permission required"),
                              systemImage: feature.permissionGranted ? "checkmark.shield" : "lock.shield")
                        Text("Clarity captures display video only. Its own windows are excluded to prevent recursive pictures. Allow macOS alerts about direct screen access instead of the system picker. macOS may require reopening Clarity after you allow access.")
                            .font(.caption).foregroundStyle(.secondary)
                        if !feature.permissionGranted {
                            Text(StreamingFeature.permissionGuidance).font(.caption).foregroundStyle(.secondary)
                            Text(ClarityPermissionDiagnostics.duplicateGuidance).font(.caption).foregroundStyle(.secondary)
                            Text("Running app:").font(.caption2).foregroundStyle(.secondary)
                            Text(Bundle.main.bundlePath).font(.caption2).textSelection(.enabled)
                        }
                        HStack {
                            if !feature.permissionGranted { Button("Request Access") { feature.requestPermission() } }
                            Button("Open System Settings") { feature.openScreenRecordingSettings() }
                            Button("Check Again") { feature.refreshPermission() }
                            if !feature.permissionGranted { Button("Relaunch") { feature.relaunch() } }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
                }
                if let error = feature.error { Text(error).font(.caption).foregroundStyle(.red) }
                GroupBox("Defaults for new captures") {
                    HStack {
                        StreamingFPSPicker(selection: $feature.defaultFPS).frame(maxWidth: 190)
                        Toggle("Show cursor", isOn: $feature.defaultCursor)
                        Toggle("PiP always on top", isOn: $feature.defaultOnTop)
                    }.padding(4)
                }
                Text("Hidden, minimized, or fully covered windows pause capture. Low Power Mode caps capture at 30 fps. Integer scale uses whole-pixel enlargement or reciprocal-integer reduction. Crop percentages trim each opposing edge.")
                    .font(.caption).foregroundStyle(.secondary)
                if feature.sessions.isEmpty {
                    Text("Start Picture in Picture or Stream to from a display’s menu bar card.").foregroundStyle(.secondary)
                }
                StreamingActiveSessions(feature: feature, compact: false)
            }
        }
        .onAppear { feature.refreshPermission() }
    }
}
