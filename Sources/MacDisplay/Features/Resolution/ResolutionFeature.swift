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
    var verified = false
    var privateIndex: Int32?
    var hiDPI: Bool { pixelWidth > width || pixelHeight > height }
    var id: String { "\(width)x\(height)-\(pixelWidth)x\(pixelHeight)-\(Int((refresh * 100).rounded()))" }
    var sizeLabel: String { "\(width) × \(height)" }
    var rateLabel: String { refresh > 0 ? String(format: "%g Hz", refresh) : "Variable / system refresh" }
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
    @Published fileprivate var showUnsafe = UserDefaults.standard.bool(forKey: "resolution.showUnsafe") {
        didSet { UserDefaults.standard.set(showUnsafe, forKey: "resolution.showUnsafe") }
    }
    @Published fileprivate var message: String?
    private struct Recovery: Codable {
        let modeID: String
        let x: Int32
        let y: Int32
    }
    private var recoveries: [String: Recovery] = [:]
    private var restoring = Set<String>()
    private var failedModes: [String: [String]] = [:]
    private var pendingDisplayKey: String?
    private var pendingModeID: String?
    private let log = Log.make("resolution")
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
        failedModes = UserDefaults.standard.dictionary(forKey: "resolution.failedModes") as? [String: [String]] ?? [:]
        if let data = UserDefaults.standard.data(forKey: "resolution.recoveries"),
           let saved = try? JSONDecoder().decode([String: Recovery].self, from: data) { recoveries = saved }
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
            let publicModes = CGDisplayCopyAllDisplayModes(display.id, options) as? [CGDisplayMode] ?? []
            let flaggedNative = publicModes.filter { $0.ioFlags & UInt32(kDisplayModeNativeFlag) != 0 }
            let current = CGDisplayCopyDisplayMode(display.id)
            // Some TV/driver EDIDs omit the native flag. Keep the current working
            // backing size as the conservative anchor instead of hiding every mode.
            let native = flaggedNative.isEmpty ? publicModes.filter {
                $0.pixelWidth == current?.pixelWidth && $0.pixelHeight == current?.pixelHeight
            } : flaggedNative
            for mode in publicModes {
                let external = !display.isBuiltin && !display.isVirtual
                // Driver-safe flags alone did not protect the HP's 1680×1050
                // timing. Default to scaling modes that retain a native backing
                // size (all published refresh rates remain distinct); changing physical timings requires opt-in.
                let nativeTiming = native.contains {
                    $0.pixelWidth == mode.pixelWidth && $0.pixelHeight == mode.pixelHeight
                }
                let verified = mode.isUsableForDesktopGUI() && (!external ||
                    (mode.ioFlags & UInt32(kDisplayModeSafeFlag) != 0 &&
                     mode.ioFlags & UInt32(kDisplayModeInterlacedFlag) == 0 && nativeTiming))
                var item = ResolutionMode(width: mode.width, height: mode.height, pixelWidth: mode.pixelWidth,
                    pixelHeight: mode.pixelHeight, refresh: mode.refreshRate, native: mode.ioFlags & UInt32(kDisplayModeNativeFlag) != 0,
                    usable: mode.isUsableForDesktopGUI(), publicMode: mode, privateIndex: nil)
                item.verified = verified
                unique[item.id] = item
            }
            for index in 0..<MDPrivateModeCount(display.id) {
                var mode = MDPrivateDisplayMode()
                guard MDPrivateModeDescription(display.id, index, &mode) else { continue }
                let scale = Double(mode.density)
                let item = ResolutionMode(width: Int(mode.width), height: Int(mode.height),
                    pixelWidth: Int((Double(mode.width) * scale).rounded()), pixelHeight: Int((Double(mode.height) * scale).rounded()),
                    refresh: Double(mode.frequency), native: mode.flags & UInt32(kDisplayModeNativeFlag) != 0,
                    usable: mode.flags & UInt32(kDisplayModeValidFlag | kDisplayModeSafeFlag) == UInt32(kDisplayModeValidFlag | kDisplayModeSafeFlag),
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
        if let key = pendingDisplayKey, !context.displays.displays.contains(where: { $0.persistentKey == key }) {
            if let mode = pendingModeID {
                var failed = failedModes[key] ?? []
                if !failed.contains(mode) { failed.append(mode) }
                failedModes[key] = failed
                UserDefaults.standard.set(failedModes, forKey: "resolution.failedModes")
            }
            revert()
            message = "The display disconnected. This mode has been blocked; the previous resolution will be restored when it reconnects."
        }
        if pendingDisplayKey == nil { restorePending() }
    }

    fileprivate func selectable(_ mode: ResolutionMode, display: DisplayInfo) -> Bool {
        guard mode.usable, !(failedModes[display.persistentKey] ?? []).contains(mode.id) else { return false }
        return display.isBuiltin || display.isVirtual || mode.verified || showUnsafe
    }

    fileprivate func visible(_ mode: ResolutionMode, display: DisplayInfo) -> Bool {
        display.isBuiltin || display.isVirtual || showUnsafe || mode.verified
    }

    private func persistRecoveries() {
        if let data = try? JSONEncoder().encode(recoveries) {
            UserDefaults.standard.set(data, forKey: "resolution.recoveries")
        }
    }

    private func restorePending() {
        guard let context else { return }
        for (key, saved) in recoveries where !restoring.contains(key) {
            // Never guess between identical panels, or restore a mirrored follower.
            let matches = context.displays.displays.filter { $0.persistentKey == key }
            guard matches.count == 1, let display = matches.first,
                  CGDisplayMirrorsDisplay(display.id) == kCGNullDirectDisplay,
                  let mode = modes[display.id]?.first(where: { $0.id == saved.modeID && $0.publicMode != nil }) else { continue }
            restoring.insert(key)
            let privateIndex = display.isBuiltin || display.isVirtual ? mode.privateIndex : nil
            DisplayConfiguration.perform({
                guard DisplayConfiguration.isOnline(display.id) else { return .invalidConnection }
                return Self.apply(display.id, publicMode: mode.publicMode, privateIndex: privateIndex,
                                  origin: CGPoint(x: Int(saved.x), y: Int(saved.y)))
            }) { [weak self] result in
                guard let self else { return }
                self.restoring.remove(key)
                if result == .success {
                    self.recoveries.removeValue(forKey: key)
                    self.persistRecoveries()
                    self.log.info("Restored display \(display.id) by persistent key \(key, privacy: .public)")
                } else {
                    self.message = "Previous resolution is awaiting display recovery (\(result.rawValue))."
                }
            }
        }
    }

    fileprivate func toggleFavorite(_ mode: ResolutionMode, display: DisplayInfo) {
        var values = favorites[display.persistentKey] ?? []
        if values.contains(mode.id) { values.removeAll { $0 == mode.id } } else { values.append(mode.id) }
        favorites[display.persistentKey] = values
        UserDefaults.standard.set(favorites, forKey: "resolution.favorites")
    }

    fileprivate func switchMode(_ mode: ResolutionMode, display: DisplayInfo) {
        guard running, rollback == nil, recoveries[display.persistentKey] == nil, selectable(mode, display: display),
              DisplayConfiguration.isOnline(display.id),
              CGDisplayMirrorsDisplay(display.id) == kCGNullDirectDisplay else { return }
        guard let previous = CGDisplayCopyDisplayMode(display.id) else { message = "Unable to save the current mode."; return }
        let key = display.persistentKey
        let previousID = "\(previous.width)x\(previous.height)-\(previous.pixelWidth)x\(previous.pixelHeight)-\(Int((previous.refreshRate * 100).rounded()))"
        recoveries[key] = Recovery(modeID: previousID,
                                   x: Int32(display.bounds.minX), y: Int32(display.bounds.minY))
        persistRecoveries()
        pendingDisplayKey = key
        pendingModeID = mode.id
        let token = UUID()
        changeToken = token
        rollback = { [weak self] in self?.restorePending() }
        // Physical external displays never use an automatic private CGS fallback.
        let privateIndex = display.isBuiltin || display.isVirtual || (showUnsafe && mode.publicMode == nil) ? mode.privateIndex : nil
        commit = { [weak self] in
            guard let self else { return }
            // Reconfiguration callbacks during Keep must not race its commit
            // by scheduling the saved rollback before the commit completes.
            self.restoring.insert(key)
            DisplayConfiguration.perform({
                guard DisplayConfiguration.isOnline(display.id) else { return .invalidConnection }
                return Self.apply(display.id, publicMode: mode.publicMode, privateIndex: privateIndex, permanently: true)
            }) { [weak self] result in
                guard let self else { return }
                self.restoring.remove(key)
                if result == .success { self.recoveries.removeValue(forKey: key); self.persistRecoveries() }
                else { self.message = "Unable to save this resolution (\(result.rawValue))."; self.restorePending() }
                self.refresh()
            }
        }
        // Arm recovery before submitting the transaction, including failed/slow modesets.
        let timer = Timer(timeInterval: 15, repeats: false) { [weak self] _ in self?.revert() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        log.info("Switch display \(display.id) to \(mode.id, privacy: .public), private fallback \(privateIndex != nil)")
        DisplayConfiguration.perform({
            Self.apply(display.id, publicMode: mode.publicMode, privateIndex: privateIndex)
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

    private static func apply(_ display: CGDirectDisplayID, publicMode: CGDisplayMode?, privateIndex: Int32?, permanently: Bool = false, origin: CGPoint? = nil) -> CGError {
        func transaction(usePrivate: Bool) -> CGError {
            var configuration: CGDisplayConfigRef?
            let begin = CGBeginDisplayConfiguration(&configuration)
            guard begin == .success, let configuration else { return begin == .success ? .failure : begin }
            let result: CGError
            if usePrivate, let index = privateIndex { result = MDPrivateConfigureMode(configuration, display, index) }
            else if let mode = publicMode { result = CGConfigureDisplayWithDisplayMode(configuration, display, mode, nil) }
            else { CGCancelDisplayConfiguration(configuration); return .failure }
            guard result == .success else { CGCancelDisplayConfiguration(configuration); return result }
            if let origin {
                let moved = CGConfigureDisplayOrigin(configuration, display, Int32(origin.x), Int32(origin.y))
                guard moved == .success else { CGCancelDisplayConfiguration(configuration); return moved }
            }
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
    }

    fileprivate func keep() {
        timer?.invalidate(); timer = nil
        let action = commit
        commit = nil; rollback = nil; changeToken = nil
        pendingDisplayKey = nil; pendingModeID = nil
        panel?.close(); panel = nil
        action?()
    }

    fileprivate func revert() {
        timer?.invalidate(); timer = nil
        let action = rollback
        rollback = nil; commit = nil; changeToken = nil
        pendingDisplayKey = nil; pendingModeID = nil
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
        guard CGDisplayMirrorsDisplay(display.id) == kCGNullDirectDisplay, (modes[display.id] ?? []).contains(where: { selectable($0, display: display) }) else { return nil }
        return AnyView(ResolutionMenu(feature: self, display: display))
    }
    func diagnostics(for display: DisplayInfo) -> String {
        if CGDisplayMirrorsDisplay(display.id) != 0 { return "Hidden: mirrored follower; change the mirror source" }
        let all = modes[display.id] ?? []
        let usable = all.filter { selectable($0, display: display) }
        return "\(all.count) merged modes; \(all.filter { $0.publicMode != nil }.count) public; \(usable.count) selectable; \(all.filter(\.hiDPI).count) HiDPI; \(Set(all.map(\.rateLabel)).sorted().joined(separator: ", ")); " +
            (usable.isEmpty ? "hidden: driver exposes no safe desktop modes" : "unverified physical timings hidden by default")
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
        let all = (feature.modes[display.id] ?? []).filter { feature.visible($0, display: display) }
        let favoriteIDs = feature.favorites[display.persistentKey] ?? []
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Resolution").foregroundStyle(.secondary)
                Spacer()
                Menu(display.currentModeDescription) {
                    ForEach([true, false], id: \.self) { high in
                        if high || feature.showLow || !all.contains(where: { $0.hiDPI && feature.selectable($0, display: display) }) {
                            let group = all.filter { $0.hiDPI == high && feature.selectable($0, display: display) }
                            if !group.isEmpty {
                                Menu(high ? "HiDPI" : "Low resolution") {
                                    ForEach(Array(Set(group.map(\.sizeLabel))).sorted { left, right in
                                        (group.first { $0.sizeLabel == left }?.width ?? 0) > (group.first { $0.sizeLabel == right }?.width ?? 0)
                                    }, id: \.self) { size in
                                        Menu(size) {
                                            ForEach(group.filter { $0.sizeLabel == size }) { mode in
                                                Button(mode.rateLabel + (mode.native ? " · Native" : "")) { feature.switchMode(mode, display: display) }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }.fixedSize()
            }
            if !favoriteIDs.isEmpty {
                ScrollView(.horizontal) {
                    HStack { Image(systemName: "star.fill").foregroundStyle(.secondary); ForEach(all.filter { favoriteIDs.contains($0.id) && feature.selectable($0, display: display) }) { mode in Button("\(mode.sizeLabel) · \(mode.rateLabel)") { feature.switchMode(mode, display: display) }.controlSize(.small) } }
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
            Toggle("Show unverified external display modes", isOn: $feature.showUnsafe)
            if feature.showUnsafe {
                Text("Unverified modes can interrupt the monitor signal and may require reconnecting its cable.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField("Filter modes", text: $filter.text)
            if let context = feature.context {
                ScrollView {
                    ForEach(context.displays.displays) { display in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack { Text(display.name).font(.headline); Spacer(); Button("Set as main display") { feature.setMain(display) }.disabled(display.isMain || display.isMirrored) }
                            ForEach((feature.modes[display.id] ?? []).filter { feature.visible($0, display: display) && (filter.text.isEmpty || $0.label.localizedCaseInsensitiveContains(filter.text)) }) { mode in
                                HStack {
                                    Button { feature.toggleFavorite(mode, display: display) } label: { Image(systemName: (feature.favorites[display.persistentKey] ?? []).contains(mode.id) ? "star.fill" : "star") }.buttonStyle(.plain)
                                    Text(mode.label); Text(mode.hiDPI ? "HiDPI" : "Low resolution").foregroundStyle(.secondary)
                                    if !mode.usable { Text("Unavailable for desktop").foregroundStyle(.secondary) }
                                    Spacer()
                                    Button("Use") { feature.switchMode(mode, display: display) }.disabled(!feature.selectable(mode, display: display))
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

#if DEBUG
extension ResolutionFeature {
    static func compatibilityChecks(_ check: (Bool, String) -> Void) {
        let feature = ResolutionFeature()
        let display = DisplayInfo(id: 999, name: "Fixture", vendorID: 123, modelID: 456, serialNumber: 789,
            isBuiltin: false, isVirtual: false, isMain: false, isMirrored: false, bounds: .zero,
            pixelWidth: 1920, pixelHeight: 1200, refreshRate: 60)
        let previous = feature.showUnsafe
        feature.showUnsafe = false
        defer { feature.showUnsafe = previous }
        for rate in [0.0, 59.94, 60, 120, 144, 165, 240] {
            var mode = ResolutionMode(width: 1920, height: 1200, pixelWidth: 1920, pixelHeight: 1200,
                refresh: rate, native: true, usable: true, publicMode: nil)
            check(!feature.selectable(mode, display: display), "unverified physical timing hidden @\(rate)")
            mode.verified = true
            check(feature.selectable(mode, display: display), "native backing selectable @\(rate)")
            feature.failedModes[display.persistentKey] = [mode.id]
            check(!feature.selectable(mode, display: display), "quarantined timing blocked @\(rate)")
            feature.failedModes = [:]
        }
        let ids = [0.0, 59.94, 60, 120, 144, 165, 240].map { rate in
            ResolutionMode(width: 1920, height: 1200, pixelWidth: 1920, pixelHeight: 1200,
                refresh: rate, native: true, usable: true, publicMode: nil).id
        }
        check(Set(ids).count == ids.count, "VRR/fractional/high refresh modes stay distinct")
    }
}
#endif
