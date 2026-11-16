import AppKit

let app = NSApplication.shared
#if DEBUG
if CommandLine.arguments.contains("--compat-self-test") { CompatibilityChecks.run(); exit(0) }
#endif
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
app.run()
