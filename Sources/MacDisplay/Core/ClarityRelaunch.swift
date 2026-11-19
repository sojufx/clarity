import AppKit

/// Wait for normal feature cleanup and process exit before reopening the exact bundle.
enum ClarityRelaunch {
    static func perform() {
        precondition(Thread.isMainThread)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Pass paths as positional arguments, never interpolate them into shell code.
        process.arguments = ["-c", """
            for attempt in $(/usr/bin/seq 1 300); do
                if ! kill -0 "$1" 2>/dev/null; then
                    exec /usr/bin/open -n "$2"
                fi
                /bin/sleep 0.1
            done
            """, "clarity-relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not relaunch Clarity"
            alert.informativeText = "Quit and reopen Clarity from \(Bundle.main.bundlePath). \(error.localizedDescription)"
            alert.runModal()
        }
    }
}
