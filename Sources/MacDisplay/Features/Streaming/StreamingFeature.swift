import AppKit
import Combine
import CoreGraphics
import ScreenCaptureKit
import SwiftUI

/// Session and window ownership is main-thread only; capture callbacks never own windows.
final class StreamingFeature: DisplayFeature, ObservableObject {
    let id = "streaming"
    let title = "Streaming"
    let symbolName = "pip"
    @Published private(set) var sessions: [StreamingSession] = []
    @Published private(set) var permissionGranted = false
    @Published private(set) var permissionRequested = false
    @Published private(set) var error: String?
    @Published var defaultFPS: Int { didSet { defaults.set(defaultFPS, forKey: "streaming.fps") } }
    @Published var defaultCursor: Bool { didSet { defaults.set(defaultCursor, forKey: "streaming.cursor") } }
    @Published var defaultOnTop: Bool { didSet { defaults.set(defaultOnTop, forKey: "streaming.onTop") } }
    private(set) weak var context: AppContext?
    private let defaults: UserDefaults
    private var subscriptions = Set<AnyCancellable>()
    private var localEscape: Any?
    private var globalEscape: Any?
    private var running = false
    private var permissionTask: Task<Bool, Never>?
    private let logger = Log.make("streaming")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let fps = defaults.object(forKey: "streaming.fps") as? Int ?? 30
        defaultFPS = [0, 15, 30, 60].contains(fps) ? fps : 30
        defaultCursor = defaults.object(forKey: "streaming.cursor") as? Bool ?? true
        defaultOnTop = defaults.object(forKey: "streaming.onTop") as? Bool ?? true
        permissionRequested = defaults.bool(forKey: "streaming.permissionRequested")
    }

    func start(context: AppContext) {
        guard !running else { return }
        self.context = context
        running = true
        refreshPermission()
        context.displays.didReconfigure.receive(on: DispatchQueue.main).sink { [weak self] in
            self?.reconfigureDisplays()
        }.store(in: &subscriptions)
        let center = NotificationCenter.default
        center.publisher(for: NSApplication.didBecomeActiveNotification).sink { [weak self] _ in
            self?.refreshPermission()
        }.store(in: &subscriptions)
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                     Notification.Name.NSProcessInfoPowerStateDidChange] {
            center.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.sessions.forEach { $0.refreshCapture() }
            }.store(in: &subscriptions)
        }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            NSWorkspace.shared.notificationCenter.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.sessions.forEach { $0.sleeping = true }
            }.store(in: &subscriptions)
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            NSWorkspace.shared.notificationCenter.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.sessions.forEach { $0.sleeping = false }
            }.store(in: &subscriptions)
        }
    }

    func stop() {
        running = false; stopAll(); subscriptions.removeAll()
        permissionTask?.cancel(); permissionTask = nil
    }
    func refreshPermission() {
        Task { @MainActor [weak self] in _ = await self?.checkPermission() }
    }

    /// Preflight is diagnostic only. ScreenCaptureKit can succeed even when it is false.
    @MainActor private func checkPermission() async -> Bool {
        guard running else { return false }
        if let permissionTask { return await permissionTask.value }
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            let preflight = CGPreflightScreenCaptureAccess()
            self.logger.info("Permission identity: \(ClarityPermissionDiagnostics.summary, privacy: .public)")
            do {
                let content = try await SCShareableContent.current
                guard !Task.isCancelled, self.running else { return false }
                self.permissionGranted = true
                if self.error == Self.permissionGuidance { self.error = nil }
                self.logger.info("Capture permission: CGPreflight=\(preflight); SCShareableContent.current=success; displays=\(content.displays.count); bundle=\(Bundle.main.bundlePath, privacy: .public); pid=\(ProcessInfo.processInfo.processIdentifier)")
                return true
            } catch {
                guard !Task.isCancelled, self.running else { return false }
                // Enumeration failures other than user denial need not revoke a valid grant.
                let denied = Self.isPermissionDenial(error)
                self.permissionGranted = denied ? false : preflight
                let nsError = error as NSError
                self.logger.error("Capture permission: CGPreflight=\(preflight); SCShareableContent.current=failed; error=\(nsError.domain, privacy: .public)/\(nsError.code): \(nsError.localizedDescription, privacy: .public)")
                return self.permissionGranted
            }
        }
        permissionTask = task
        let granted = await task.value
        permissionTask = nil
        return granted
    }

    static let permissionGuidance = "Allow Clarity in System Settings → Privacy & Security → Screen & System Audio Recording. If it is already on, remove and re-add Clarity from its current location, turn access on, then click Relaunch."

    static func isPermissionDenial(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == SCStreamErrorDomain && error.code == SCStreamError.Code.userDeclined.rawValue
    }

    func requestPermission() {
        permissionRequested = true
        defaults.set(true, forKey: "streaming.permissionRequested")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await self.checkPermission()
            guard self.running else { return }
            self.error = granted ? nil : Self.permissionGuidance
        }
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
    }

    func relaunch() { ClarityRelaunch.perform() }

    // Small internal API for Automation; marshal calls from non-UI clients to main.
    func startPiP(sourceKey: String) {
        if !Thread.isMainThread { DispatchQueue.main.async { [weak self] in self?.startPiP(sourceKey: sourceKey) }; return }
        createSession(sourceKey: sourceKey, destinationKey: nil)
    }
    func startStream(sourceKey: String, destinationKey: String) {
        if !Thread.isMainThread { DispatchQueue.main.async { [weak self] in self?.startStream(sourceKey: sourceKey, destinationKey: destinationKey) }; return }
        createSession(sourceKey: sourceKey, destinationKey: destinationKey)
    }
    func stopAll() {
        if !Thread.isMainThread { DispatchQueue.main.async { [weak self] in self?.stopAll() }; return }
        let old = sessions
        sessions.removeAll()
        old.forEach { $0.close() }
        removeEscapeMonitors()
    }
    func stopSession(_ identifier: UUID) {
        guard let session = sessions.first(where: { $0.id == identifier }) else { return }
        sessions.removeAll { $0.id == identifier }
        session.close()
        if sessions.isEmpty { removeEscapeMonitors() }
    }

    private func createSession(sourceKey: String, destinationKey: String?) {
        guard running, let displays = context?.displays.displays else { return }
        guard let source = displays.first(where: { $0.persistentKey == sourceKey }) else {
            report("The source display is no longer connected."); return
        }
        var destination: DisplayInfo?
        if let destinationKey {
            guard destinationKey != sourceKey else { report("Choose a different destination display."); return }
            guard let found = displays.first(where: { $0.persistentKey == destinationKey }), found.nsScreen != nil else {
                report("The destination display is no longer available."); return
            }
            destination = found
        }
        // The asynchronous SCShareableContent call in the session is authoritative.
        // A destination window remains hidden until a complete video frame arrives.
        permissionRequested = true
        defaults.set(true, forKey: "streaming.permissionRequested")
        if let destinationKey {
            let peers = sessions.filter { $0.destinationKey != nil && $0.destinationKey != destinationKey }
            var frontier = [destinationKey]
            var visited = Set<String>()
            while let key = frontier.popLast() {
                guard visited.insert(key).inserted else { continue }
                if key == sourceKey { report("This stream would create a display feedback loop. Stop the other stream first."); return }
                frontier += peers.filter { $0.sourceKey == key }.compactMap(\.destinationKey)
            }
            for old in sessions.filter({ $0.destinationKey == destinationKey }) { stopSession(old.id) }
        }
        error = nil
        let session = StreamingSession(source: source, destination: destination, fps: defaultFPS,
            cursor: defaultCursor, onTop: defaultOnTop, defaults: defaults)
        session.onClose = { [weak self] id in self?.stopSession(id) }
        session.onPermissionResult = { [weak self] granted in self?.permissionGranted = granted }
        session.onFailure = { [weak self] id, message in self?.report(message); self?.stopSession(id) }
        sessions.append(session)
        installEscapeMonitors()
        session.show()
        logger.info("Started \(destination == nil ? "PiP" : "stream", privacy: .public) from display \(source.id)")
    }

    private func reconfigureDisplays() {
        guard let displays = context?.displays.displays else { return }
        for session in sessions {
            guard let source = displays.first(where: { $0.persistentKey == session.sourceKey }) else {
                report("\(session.sourceName) disconnected. Its capture was stopped; reopen it after reconnecting.")
                stopSession(session.id); continue
            }
            var destination: DisplayInfo?
            if let key = session.destinationKey {
                guard let found = displays.first(where: { $0.persistentKey == key }), found.nsScreen != nil else { stopSession(session.id); continue }
                destination = found
            }
            session.reconfigure(source: source, destination: destination)
        }
    }

    private func installEscapeMonitors() {
        guard localEscape == nil else { return }
        localEscape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, self?.sessions.isEmpty == false else { return event }
            self?.stopAll(); return nil
        }
        // Global keys may require Accessibility. Focused-window Escape and Stop never do.
        globalEscape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { DispatchQueue.main.async { self?.stopAll() } }
        }
    }
    private func removeEscapeMonitors() {
        if let localEscape { NSEvent.removeMonitor(localEscape) }
        if let globalEscape { NSEvent.removeMonitor(globalEscape) }
        localEscape = nil; globalEscape = nil
    }
    private func report(_ message: String) { error = message; logger.error("\(message, privacy: .public)") }

    func menuSection(for display: DisplayInfo) -> AnyView? {
        guard display.pixelWidth > 0, display.pixelHeight > 0, let context else { return nil }
        return AnyView(StreamingDisplayRow(feature: self, displays: context.displays, display: display))
    }
    func globalMenuSection() -> AnyView? { AnyView(StreamingActiveSessions(feature: self, compact: true)) }
    func settingsView() -> AnyView? { AnyView(StreamingSettings(feature: self)) }
    func diagnostics(for display: DisplayInfo) -> String {
        let active = sessions.filter { $0.sourceKey == display.persistentKey || $0.destinationKey == display.persistentKey }
        return "Screen Recording \(permissionGranted ? "allowed for this running copy" : "required for this running copy"); \(active.count) sessions; ScreenCaptureKit → accelerated CALayer; own app excluded; \(ClarityPermissionDiagnostics.summary)"
    }
}
