import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var context: AppContext!
    private var statusItem: StatusItemController!
    private var signals: [DispatchSourceSignal] = []
    private var stopped = false
    private var terminating = false
    private var terminationReady = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        context = AppContext()
        FeatureRegistry.registerAll(into: context)
        context.features.forEach { $0.start(context: context) }
        statusItem = StatusItemController(context: context)
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationReady { return .terminateNow }
        guard !terminating else { return .terminateCancel }
        terminating = true
        let virtualIDs = context.displays.knownVirtualDisplayIDs
        stopFeatures()
        // terminateLater spins a nested AppKit loop, which can starve main-queue
        // completions when Quit came from a dispatch handler (including SIGTERM).
        DisplayConfiguration.whenIdle { [weak self] in
            self?.finishShutdown(sender, virtualIDs: virtualIDs, attempt: 0)
        }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { stopFeatures() }

    private func finishShutdown(_ sender: NSApplication, virtualIDs: Set<CGDirectDisplayID>, attempt: Int) {
        if attempt == 0 || (attempt < 60 && virtualIDs.contains(where: { DisplayConfiguration.isOnline($0) })) {
            let timer = Timer(timeInterval: 0.05, repeats: false) { [weak self] _ in
                self?.finishShutdown(sender, virtualIDs: virtualIDs, attempt: attempt + 1)
            }
            RunLoop.main.add(timer, forMode: .common)
            return
        }
        context.feature(ResolutionFeature.self)?.stop()
        DisplayConfiguration.whenIdle { [weak self] in
            self?.terminationReady = true
            RunLoop.main.perform(inModes: [.common]) { sender.terminate(nil) }
        }
    }

    private func stopFeatures() {
        guard !stopped else { return }
        stopped = true
        context.feature(ResolutionFeature.self)?.prepareForShutdown()
        // Virtual teardown can reset physical modes. Restore a pending resolution
        // only after WindowServer has removed those virtual sources.
        context.features.reversed().filter { !($0 is ResolutionFeature) }.forEach { $0.stop() }
        signals.forEach { $0.cancel() }
        signals.removeAll()
    }
}
