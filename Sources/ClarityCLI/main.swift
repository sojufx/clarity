import Foundation
import AppKit
import Darwin
import ClarityAutomationProtocol

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
    print(ClarityCommand.help); exit(0)
}
let command: ClarityCommand
do { command = try ClarityCommand.parse(arguments) }
catch { fputs("clarity: \(error.localizedDescription)\n", stderr); exit(2) }

func connectOrLaunch() throws -> Int32 {
    if let fd = try? AutomationSocket.connectToApp() { return fd }
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: "app.clarity.display")
    if running.isEmpty {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-b", "app.clarity.display"]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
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
        if arguments.contains("--json") { print(String(decoding: try encoder.encode(reply), as: UTF8.self)) }
        else { fputs("clarity: \(reply.error ?? "Command failed")\n", stderr) }
        exit(1)
    }
} catch { fputs("clarity: \(error.localizedDescription)\n", stderr); exit(3) }
