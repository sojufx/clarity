import AppKit
import Combine
import CoreGraphics
import CPrivate
import IOKit.graphics
import SwiftUI

private struct ResolutionMode: Identifiable {
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refresh: Double
    let native: Bool
    let usable: Bool
    let publicMode: CGDisplayMode?
    var privateIndex: Int32?
    var hiDPI: Bool { pixelWidth > width || pixelHeight > height }
    var id: String { "\(width)x\(height)-\(pixelWidth)x\(pixelHeight)-\(Int((refresh * 100).rounded()))" }
    var sizeLabel: String { "\(width) × \(height)" }
    var rateLabel: String { refresh > 0 ? String(format: "%g Hz", refresh) : "Default refresh" }
    var label: String { "\(sizeLabel) · \(rateLabel)\(native ? " · Native" : "")" }
}

final class ResolutionFeature: ObservableObject, DisplayFeature {
    let id = "resolution"
    let title = "Resolution"
    let symbolName = "display"
    @Published fileprivate var modes: [CGDirectDisplayID: [ResolutionMode]] = [:]
    @Published fileprivate var favorites: [String: [String]] = [:]
    @Published fileprivate var showLow = UserDefaults.standard.bool(forKey: "resolution.showLow") {
        didSet { UserDefaults.standard.set(showLow, forKey: "resolution.showLow") }
    }
    @Published fileprivate var message: String?
    fileprivate weak var context: AppContext?
    private var subscription: AnyCancellable?
    private var panel: NSPanel?
    private var timer: Timer?
    private var rollback: (() -> Void)?
    private var commit: (() -> Void)?
    private var changeToken: UUID?
    private var running = false
    private var sleepObserver: AnyCancellable?

    func start(context: AppContext) {
        self.context = context
        running = true
        favorites = UserDefaults.standard.dictionary(forKey: "resolution.favorites") as? [String: [String]] ?? [:]
        refresh()
        subscription = context.displays.didReconfigure.sink { [weak self] in self?.refresh() }
        sleepObserver = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.revert() }
    }

    func prepareForShutdown() {
        running = false
        timer?.invalidate(); timer = nil
        panel?.close(); panel = nil
        subscription?.cancel()
        sleepObserver = nil
    }

    func stop() {
        prepareForShutdown()
        revert()
    }

    private func refresh() {
        guard let context else { return }
        var updated: [CGDirectDisplayID: [ResolutionMode]] = [:]
        for display in context.displays.displays where CGDisplayMirrorsDisplay(display.id) == kCGNullDirectDisplay {
            var unique: [String: ResolutionMode] = [:]
            let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
            for mode in (CGDisplayCopyAllDisplayModes(display.id, options) as? [CGDisplayMode] ?? []) {
                let item = ResolutionMode(width: mode.width, height: mode.height, pixelWidth: mode.pixelWidth,
                    pixelHeight: mode.pixelHeight, refresh: mode.refreshRate, native: mode.ioFlags & UInt32(kDisplayModeNativeFlag) != 0,
                    usable: mode.isUsableForDesktopGUI(), publicMode: mode, privateIndex: nil)
                unique[item.id] = item
            }
            for index in 0..<MDPrivateModeCount(display.id) {
                var mode = MDPrivateDisplayMode()
                guard MDPrivateModeDescription(display.id, index, &mode) else { continue }
                let scale = Double(mode.density)
                let item = ResolutionMode(width: Int(mode.width), height: Int(mode.height),
                    pixelWidth: Int((Double(mode.width) * scale).rounded()), pixelHeight: Int((Double(mode.height) * scale).rounded()),
                    refresh: Double(mode.frequency), native: mode.flags & UInt32(kDisplayModeNativeFlag) != 0, usable: mode.flags & 1 != 0,
                    publicMode: nil, privateIndex: Int32(bitPattern: mode.modeNumber))
                if unique[item.id] == nil { unique[item.id] = item }
                else { unique[item.id]?.privateIndex = item.privateIndex }
            }
            updated[display.id] = unique.values.sorted {
                if $0.width != $1.width { return $0.width > $1.width }
                if $0.height != $1.height { return $0.height > $1.height }
                return $0.refresh > $1.refresh
            }
        }
        modes = updated
    }

    fileprivate func toggleFavorite(_ mode: ResolutionMode, display: DisplayInfo) {
        var values = favorites[display.persistentKey] ?? []
        if values.contains(mode.id) { values.removeAll { $0 == mode.id } } else { values.append(mode.id) }
        favorites[display.persistentKey] = values
        UserDefaults.standard.set(favorites, forKey: "resolution.favorites")
    }

    fileprivate func switchMode(_ mode: ResolutionMode, display: DisplayInfo) {
        guard running, rollback == nil, DisplayConfiguration.isOnline(display.id),
              CGDisplayMirrorsDisplay(display.id) == kCGNullDirectDisplay else { return }
        guard let previous = CGDisplayCopyDisplayMode(display.id) else { message = "Unable to save the current mode."; return }
        let previousPrivate = MDPrivateCurrentMode(display.id)
        let token = UUID()
        changeToken = token
        rollback = { [weak self] in
            DisplayConfiguration.perform({
                guard DisplayConfiguration.isOnline(display.id) else { return .success }
                // Preserve the exact WindowServer mode when that API is available.
                // Some drivers report success for a public mode without restoring it.
                return Self.apply(display.id, publicMode: previous, privateIndex: previousPrivate >= 0 ? previousPrivate : nil)
            }) { result in
                if result != .success { self?.message = "Unable to restore the previous resolution (\(result.rawValue))." }
                self?.refresh()
            }
        }
        commit = { [weak self] in
            DisplayConfiguration.perform({
                Self.apply(display.id, publicMode: mode.publicMode, privateIndex: mode.privateIndex, permanently: true)
            }) { result in
                if result != .success { self?.message = "Unable to save this resolution (\(result.rawValue))." }
                self?.refresh()
            }
        }
        DisplayConfiguration.perform({
            Self.apply(display.id, publicMode: mode.publicMode, privateIndex: mode.privateIndex)
        }) { [weak self] result in
            guard let self, self.running, self.changeToken == token else { return }
            guard result == .success else {
                self.revert()
                self.message = "Unable to set this display mode (\(result.rawValue))."
                return
            }
            self.message = nil
            self.showConfirmation(display: display)
        }
    }

    private static func apply(_ display: CGDirectDisplayID, publicMode: CGDisplayMode?, privateIndex: Int32?, permanently: Bool = false) -> CGError {
        func transaction(usePrivate: Bool) -> CGError {
            var configuration: CGDisplayConfigRef?
            let begin = CGBeginDisplayConfiguration(&configuration)
            guard begin == .success, let configuration else { return begin == .success ? .failure : begin }
            let result: CGError
            if usePrivate, let index = privateIndex { result = MDPrivateConfigureMode(configuration, display, index) }
            else if let mode = publicMode { result = CGConfigureDisplayWithDisplayMode(configuration, display, mode, nil) }
            else { CGCancelDisplayConfiguration(configuration); return .failure }
            guard result == .success else { CGCancelDisplayConfiguration(configuration); return result }
            let completed = CGCompleteDisplayConfiguration(configuration, permanently ? .permanently : .forSession)
            return completed
        }
        // Public APIs are preferred; verify their result rather than trusting success.
        // The optional private mode is a fallback for drivers that silently ignore them.
        if publicMode != nil {
            let result = transaction(usePrivate: false)
            if result == .success, let target = publicMode, let actual = CGDisplayCopyDisplayMode(display),
               actual.width == target.width, actual.height == target.height,
               actual.pixelWidth == target.pixelWidth, actual.pixelHeight == target.pixelHeight,
               abs(actual.refreshRate - target.refreshRate) < 0.1 { return .success }
            if privateIndex == nil { return result == .success ? .failure : result }
        }
        let result = transaction(usePrivate: true)
        guard result == .success else { return result }
        return MDPrivateCurrentMode(display) == privateIndex ? .success : .failure
    }

    private func showConfirmation(display: DisplayInfo) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 310, height: 120), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = "Confirm Resolution"
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: ConfirmationView(feature: self))
        let screen = display.nsScreen ?? NSScreen.main
        if let frame = screen?.visibleFrame { panel.setFrameOrigin(NSPoint(x: frame.midX - 155, y: frame.midY - 60)) }
        self.panel = panel
        panel.orderFrontRegardless()
        let timer = Timer(timeInterval: 15, repeats: false) { [weak self] _ in self?.revert() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    fileprivate func keep() {
        timer?.invalidate(); timer = nil
        let action = commit
        commit = nil; rollback = nil; changeToken = nil
        panel?.close(); panel = nil
        action?()
    }

    fileprivate func revert() {
        timer?.invalidate(); timer = nil
        let action = rollback
        rollback = nil; commit = nil; changeToken = nil
        panel?.close(); panel = nil
        action?()
    }

    fileprivate func setMain(_ display: DisplayInfo) {
        guard running, !display.isMirrored, let displays = context?.displays.displays else { return }
        DisplayConfiguration.perform({
            var configuration: CGDisplayConfigRef?
            let begin = CGBeginDisplayConfiguration(&configuration)
            guard begin == .success, let configuration else { return begin == .success ? .failure : begin }
            for item in displays where CGDisplayMirrorsDisplay(item.id) == kCGNullDirectDisplay {
                let result = CGConfigureDisplayOrigin(configuration, item.id, Int32(item.bounds.origin.x - display.bounds.origin.x), Int32(item.bounds.origin.y - display.bounds.origin.y))
                if result != .success { CGCancelDisplayConfiguration(configuration); return result }
            }
            return CGCompleteDisplayConfiguration(configuration, .permanently)
        }) { [weak self] result in
            if result != .success { self?.message = "Unable to change the main display." }
        }
    }

    func menuSection(for display: DisplayInfo) -> AnyView? {
        guard CGDisplayMirrorsDisplay(display.id) == kCGNullDirectDisplay, (modes[display.id] ?? []).contains(where: { $0.usable }) else { return nil }
        return AnyView(ResolutionMenu(feature: self, display: display))
    }
    func settingsView() -> AnyView? { AnyView(ResolutionSettings(feature: self)) }
}

private struct ConfirmationView: View {
    @ObservedObject var feature: ResolutionFeature
    var body: some View {
        VStack(spacing: 12) {
            Text("Keep this resolution? Reverting in 15s")
            HStack { Button("Revert") { feature.revert() }; Button("Keep") { feature.keep() }.keyboardShortcut(.defaultAction) }
        }.padding()
    }
}

private struct ResolutionMenu: View {
    @ObservedObject var feature: ResolutionFeature
    let display: DisplayInfo
    var body: some View {
        let all = feature.modes[display.id] ?? []
        let favoriteIDs = feature.favorites[display.persistentKey] ?? []
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Resolution").foregroundStyle(.secondary)
                Spacer()
                Menu(display.currentModeDescription) {
                    ForEach([true, false], id: \.self) { high in
                        if high || feature.showLow || !all.contains(where: { $0.hiDPI && $0.usable }) {
                            let group = all.filter { $0.hiDPI == high && $0.usable }
                            if !group.isEmpty {
                                Menu(high ? "HiDPI" : "Low resolution") {
                                    ForEach(group) { mode in Button(mode.label) { feature.switchMode(mode, display: display) } }
                                }
                            }
                        }
                    }
                }.fixedSize()
            }
            if !favoriteIDs.isEmpty {
                ScrollView(.horizontal) {
                    HStack { Image(systemName: "star.fill").foregroundStyle(.secondary); ForEach(all.filter { favoriteIDs.contains($0.id) && $0.usable }) { mode in Button(mode.sizeLabel) { feature.switchMode(mode, display: display) }.controlSize(.small) } }
                }.fixedSize(horizontal: false, vertical: true)
            }
            if let message = feature.message { Text(message).font(.caption).foregroundStyle(.red) }
        }
    }
}

private struct ResolutionSettings: View {
    @ObservedObject var feature: ResolutionFeature
    @StateObject private var filter = ResolutionFilter()
    var body: some View {
        VStack(alignment: .leading) {
            Toggle("Show low-resolution modes", isOn: $feature.showLow)
            TextField("Filter modes", text: $filter.text)
            if let context = feature.context {
                ScrollView {
                    ForEach(context.displays.displays) { display in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack { Text(display.name).font(.headline); Spacer(); Button("Set as main display") { feature.setMain(display) }.disabled(display.isMain || display.isMirrored) }
                            ForEach((feature.modes[display.id] ?? []).filter { filter.text.isEmpty || $0.label.localizedCaseInsensitiveContains(filter.text) }) { mode in
                                HStack {
                                    Button { feature.toggleFavorite(mode, display: display) } label: { Image(systemName: (feature.favorites[display.persistentKey] ?? []).contains(mode.id) ? "star.fill" : "star") }.buttonStyle(.plain)
                                    Text(mode.label); Text(mode.hiDPI ? "HiDPI" : "Low resolution").foregroundStyle(.secondary)
                                    if !mode.usable { Text("Unavailable for desktop").foregroundStyle(.secondary) }
                                    Spacer()
                                    Button("Use") { feature.switchMode(mode, display: display) }.disabled(!mode.usable)
                                }.font(.caption)
                            }
                        }.padding(.vertical, 8)
                    }
                }
            }
            if let message = feature.message { Text(message).foregroundStyle(.red) }
        }.padding()
    }
}

private final class ResolutionFilter: ObservableObject { @Published var text = "" }
