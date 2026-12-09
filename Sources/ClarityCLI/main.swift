import Foundation
import AppKit
import Darwin
import ClarityAutomationProtocol

let arguments = Array(CommandLine.arguments.dropFirst())
let wantsJSON = arguments.contains("--json")
func fail(_ message: String, code: Int32) -> Never {
    if wantsJSON, let data = try? JSONEncoder().encode(ClarityReply(error: message)) {
        print(String(decoding: data, as: UTF8.self))
    } else { fputs("clarity: \(message)\n", stderr) }
    exit(code)
}
if arguments == ["--version"] || (arguments.count == 2 && wantsJSON && arguments.contains("--version")) {
    let version = bundledAppURL().flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String } ?? "1.0.0"
    if wantsJSON {
        let data = try JSONEncoder().encode(["version": version])
        print(String(decoding: data, as: UTF8.self))
    } else { print(version) }
    exit(0)
}
if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
    print(ClarityCommand.help); exit(0)
}
let command: ClarityCommand
do { command = try ClarityCommand.parse(arguments) }
catch { fail(error.localizedDescription, code: 2) }

func bundledAppURL() -> URL? {
    // Resolve installed symlinks so an unregistered build can launch its own app,
    // and a newer bundled CLI does not accidentally launch an older installation.
    let binary = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let macOS = binary.deletingLastPathComponent()
    let contents = macOS.deletingLastPathComponent()
    let app = contents.deletingLastPathComponent()
    guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents", app.pathExtension == "app",
          Bundle(url: app)?.bundleIdentifier == "app.clarity.display" else { return nil }
    return app
}

func connectOrLaunch() throws -> Int32 {
    if let fd = try? AutomationSocket.connectToApp() { return fd }
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: "app.clarity.display")
    if running.isEmpty {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = bundledAppURL().map { [$0.path] } ?? ["-b", "app.clarity.display"]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        let launched = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in launched.signal() }
        try process.run()
        guard launched.wait(timeout: .now() + 10) == .success else {
            process.terminate(); throw CommandError("Launching Clarity timed out")
        }
        guard process.terminationStatus == 0 else { throw CommandError("Could not launch Clarity. Install or open Clarity.app once, then retry.") }
    }
    let deadline = Date().addingTimeInterval(12)
    while Date() < deadline {
        if let fd = try? AutomationSocket.connectToApp() { return fd }
        Thread.sleep(forTimeInterval: 0.1)
    }
    throw CommandError("Clarity did not expose its automation socket within 12 seconds. Quit any older app version and open the current one.")
}

do {
    let fd = try connectOrLaunch()
    defer { close(fd) }
    try AutomationSocket.send(command, to: fd)
    let reply = try AutomationSocket.receive(ClarityReply.self, from: fd)
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    if reply.ok, let result = reply.result {
        // JSON is also the readable default, so output never loses fields.
        print(String(decoding: try encoder.encode(result), as: UTF8.self))
    } else {
        fail(reply.error ?? "Command failed", code: 1)
    }
} catch { fail(error.localizedDescription, code: 3) }
