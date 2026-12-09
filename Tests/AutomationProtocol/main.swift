import Foundation
import Darwin

var checks = 0
func check(_ condition: @autoclosure () throws -> Bool, _ label: String) rethrows {
    let passed = try condition()
    precondition(passed, label)
    checks += 1
}
func rejects(_ label: String, _ body: () throws -> Void) {
    do { try body(); fatalError("Accepted \(label)") } catch { checks += 1 }
}

for args in [
    ["list", "--json"], ["brightness", "get", "--display", "builtin"],
    ["brightness", "set", "+5"], ["contrast", "-5"], ["volume", "50"], ["mute", "off"],
    ["resolution", "1470x956", "--hidpi", "--refresh=60", "--no-confirm"], ["hidpi", "on"],
    ["virtual", "create", "--name", "Test Screen", "--width", "1920", "--height", "1080"],
    ["virtual", "list"], ["virtual", "remove", UUID().uuidString], ["xdr", "1.5"], ["dim", "20"], ["main"],
    ["preset", "save", "Desk"], ["preset", "apply", "Desk"], ["preset", "list"], ["profiles", "on"],
    ["pip", "start"], ["pip", "stop"], ["stream", "start", "--destination", "HP"], ["stream", "stop"]
] {
    let parsed = try ClarityCommand.parse(args)
    let decoded = try JSONDecoder().decode(ClarityCommand.self, from: JSONEncoder().encode(parsed))
    check(parsed.action == decoded.action && parsed.display == decoded.display && parsed.verb == decoded.verb && parsed.value == decoded.value && parsed.options == decoded.options, "command round-trip \(args)")
}
for args in [
    [], ["--"], ["--=x"], ["list", "--json=true"], ["list", "--unknown"], ["list", "--display"],
    ["list", "--display="], ["list", "--display", "main", "--display", "builtin"], ["list", "extra"],
    ["brightness", "get", "5"], ["brightness", "set"], ["brightness", "50", "extra"],
    ["resolution", "0x900"], ["resolution", "x1440x900"], ["resolution", "1440x900x"],
    ["resolution", "1x-2"], ["resolution", "aXb"], ["resolution", "999999999999999999999x900"],
    ["preset", "save", ""], ["preset", "apply"], ["pip", "start", "junk"],
    ["stream", "start"], ["stream", "stop", "--destination", "main"], ["virtual", "list", "--width", "1920"],
    ["hidpi"], ["profiles"], ["brightness", String(repeating: "1", count: 513)],
    ["brightness", "nan"], ["contrast", "101"], ["dim", "91"], ["mute", "maybe"], ["xdr", "0.5"],
    ["resolution", "1440x900", "--refresh", "inf"], ["virtual", "create", "--width", "401"],
    ["virtual", "create", "--refresh", "0"], ["virtual", "remove", "not-a-uuid"]
] { rejects("arguments \(args)") { _ = try ClarityCommand.parse(args) } }
rejects("forged IPC verb") { try ClarityCommand(action: .list, verb: "set").validate() }
rejects("forged IPC no-confirm") { try ClarityCommand(action: .resolution, value: "1440x900", options: ["no-confirm": "false"]).validate() }
rejects("forged IPC options") { try ClarityCommand(action: .brightness, value: "50", options: ["no-confirm": "true"]).validate() }
for command in [ClarityCommand(action: .resolution, value: "1470x956"), ClarityCommand(action: .profiles, value: "off"),
                ClarityCommand(action: .virtual, verb: "create"), ClarityCommand(action: .preset, verb: "apply", value: "Desk")] {
    check(command.changesLayout, "URL approval for \(command.action)")
}
for command in [ClarityCommand(action: .list), ClarityCommand(action: .virtual, verb: "list"),
                ClarityCommand(action: .preset, verb: "list"), ClarityCommand(action: .preset, verb: "save", value: "Desk")] {
    check(!command.changesLayout, "no URL approval for \(command.action) \(command.verb ?? "")")
}

func pair() throws -> [Int32] {
    var fds: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw AutomationSocket.systemError("socketpair") }
    fds.forEach { AutomationSocket.configure($0) }
    return fds
}
do {
    let fds = try pair()
    defer { fds.forEach { close($0) } }
    _ = fcntl(fds[0], F_SETFL, O_NONBLOCK)
    AutomationSocket.configure(fds[0])
    check(fcntl(fds[0], F_GETFL) & O_NONBLOCK == 0, "accepted socket is blocking")
    try AutomationSocket.verifyPeer(fds[0])
    checks += 1
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.03) {
        try! AutomationSocket.send(ClarityCommand(action: .brightness, value: "+5"), to: fds[1])
    }
    let command = try AutomationSocket.receive(ClarityCommand.self, from: fds[0])
    check(command.action == .brightness && command.value == "+5", "delayed client does not disconnect")
    let reply = ClarityReply(result: .string("✓ fragmented JSON"))
    let payload = try JSONEncoder().encode(reply)
    var length = UInt32(payload.count).bigEndian
    var frame = withUnsafeBytes(of: &length) { Data($0) }; frame.append(payload)
    let bytes = Array(frame)
    DispatchQueue.global().async {
        for var byte in bytes {
            precondition(Darwin.write(fds[0], &byte, 1) == 1)
            Thread.sleep(forTimeInterval: 0.001)
        }
    }
    try check(AutomationSocket.receive(ClarityReply.self, from: fds[1]).ok, "fragmented frame decodes")
}
for size: UInt32 in [0, UInt32(AutomationSocket.maximumFrame + 1), .max] {
    let fds = try pair()
    defer { fds.forEach { close($0) } }
    var header = size.bigEndian
    precondition(Darwin.write(fds[0], &header, 4) == 4)
    rejects("frame size \(size)") { _ = try AutomationSocket.receive(ClarityCommand.self, from: fds[1]) }
}
do {
    let fds = try pair()
    defer { close(fds[1]) }
    close(fds[0])
    rejects("truncated frame") { _ = try AutomationSocket.receive(ClarityReply.self, from: fds[1]) }
    rejects("oversized outgoing frame") { try AutomationSocket.send(String(repeating: "a", count: AutomationSocket.maximumFrame), to: fds[1]) }
}
print("\(checks) automation protocol checks passed; no hardware writes")
