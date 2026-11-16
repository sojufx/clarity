import CoreGraphics
import Foundation

/// Serialize WindowServer transactions off-main. State and completions stay on main.
/// Shutdown waits asynchronously, including work enqueued by another completion.
enum DisplayConfiguration {
    private static let queue = DispatchQueue(label: "local.macdisplay.configuration", qos: .userInitiated)
    private static var pending = 0
    private static var waiters: [() -> Void] = []

    static func perform(_ work: @escaping () -> CGError, completion: @escaping (CGError) -> Void) {
        precondition(Thread.isMainThread)
        pending += 1
        queue.async {
            let result = work()
            DispatchQueue.main.async {
                completion(result)
                pending -= 1
                if pending == 0 {
                    let callbacks = waiters
                    waiters.removeAll()
                    callbacks.forEach { $0() }
                }
            }
        }
    }

    /// CGDisplayIsOnline can remain true for a destroyed virtual display on macOS 27.
    /// The current online list reflects removal and is also used by DisplayManager.
    static func isOnline(_ display: CGDirectDisplayID) -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return false }
        return ids.prefix(Int(count)).contains(display)
    }

    static func whenIdle(_ completion: @escaping () -> Void) {
        precondition(Thread.isMainThread)
        if pending == 0 { completion() } else { waiters.append(completion) }
    }
}
