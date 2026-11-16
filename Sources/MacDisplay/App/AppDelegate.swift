import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var context: AppContext!
    private var statusItem: StatusItemController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        context = AppContext()
        FeatureRegistry.registerAll(into: context)
        context.features.forEach { $0.start(context: context) }
        statusItem = StatusItemController(context: context)
    }

    func applicationWillTerminate(_ notification: Notification) {
        context.features.forEach { $0.stop() }
    }
}
