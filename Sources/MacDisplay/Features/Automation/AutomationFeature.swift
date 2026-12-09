import AppKit
import SwiftUI
import ClarityAutomationProtocol

final class AutomationFeature: NSObject, ObservableObject, DisplayFeature {
    let id = "automation"
    let title = "Automation"
    let symbolName = "terminal"
    @Published var urlsEnabled = UserDefaults.standard.object(forKey: "automation.urlsEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(urlsEnabled, forKey: "automation.urlsEnabled") }
    }
    @Published private(set) var status = "Starting…"
    @Published private(set) var commandLog: [String] = []
    @Published private(set) var installStatus = ""
    private var executor: ClarityCommandExecutor?
    private var server: AutomationServer?
    private var stopping = false
    static weak var current: AutomationFeature?

    func start(context: AppContext) {
        Self.current = self
        executor = ClarityCommandExecutor(context: context)
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:withReplyEvent:)), forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        let server = AutomationServer()
        do {
            try server.start { [weak self] command, completion in
                guard let self else { completion(ClarityReply(error: "App stopping")); return }
                self.run(command, source: "CLI", completion: completion)
            }
            self.server = server; status = "CLI ready · AppleScript / Shortcuts available"
        } catch { status = error.localizedDescription }
    }
    func stop() {
        stopping = true
        server?.stop(); server = nil
        executor = nil
        NSAppleEventManager.shared().removeEventHandler(forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        Self.current = nil
    }
    func run(_ command: ClarityCommand, source: String, completion: @escaping (ClarityReply) -> Void) {
        guard !stopping, let executor else { completion(ClarityReply(error: "App stopping")); return }
        executor.execute(command) { [weak self] reply in
            self?.record("\(source): \(command.action.rawValue) \(command.verb ?? "") — \(reply.ok ? "OK" : reply.error ?? "failed")")
            completion(reply)
        }
    }
    private func record(_ message: String) {
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        commandLog.insert("\(time)  \(message.prefix(220))", at: 0)
        commandLog = Array(commandLog.prefix(30))
        Log.make("automation").info("\(message, privacy: .public)")
    }
    @objc private func handleURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard urlsEnabled else { record("URL rejected: URL automation is disabled"); return }
        do {
            guard let value = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue else { throw CommandError("Missing URL") }
            let command = try Self.command(from: value)
            if command.changesLayout {
                let alert = NSAlert()
                alert.messageText = "Allow display automation?"
                alert.informativeText = "A URL requested \(command.action.rawValue) for \(command.display). Display layout or resolution may change. Resolution changes still require Keep within 15 seconds."
                alert.addButton(withTitle: "Cancel"); alert.addButton(withTitle: "Allow")
                NSApp.activate(ignoringOtherApps: true)
                guard alert.runModal() == .alertSecondButtonReturn else { record("URL cancelled: \(command.action.rawValue)"); return }
            }
            run(command, source: "URL") { [weak self] result in
                if !result.ok { let alert = NSAlert(); alert.messageText = "Clarity automation failed"; alert.informativeText = result.error ?? "Unknown error"; alert.runModal(); self?.record("URL failure shown") }
            }
        } catch { record("URL rejected: \(error.localizedDescription)") }
    }
    static func command(from string: String) throws -> ClarityCommand {
        guard string.utf8.count <= 8192, let url = URLComponents(string: string), url.scheme?.lowercased() == "clarity", let host = url.host,
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil else { throw CommandError("Invalid clarity URL") }
        var query: [String: String] = [:]
        for item in url.queryItems ?? [] {
            guard let value = item.value, query[item.name] == nil, ["display", "value", "name", "width", "height", "refresh", "hidpi", "destination"].contains(item.name) else { throw CommandError("Unknown or duplicate URL parameter") }
            query[item.name] = value
        }
        guard let action = ClarityCommand.Action(rawValue: host.lowercased()) else { throw CommandError("Unknown URL command") }
        let path = url.path.split(separator: "/").map(String.init)
        guard path.count <= 1 else { throw CommandError("Invalid URL path") }
        let display = query.removeValue(forKey: "display") ?? "main"
        let value = query.removeValue(forKey: "value") ?? ((action == .preset || (action == .virtual && path.first == "remove")) ? query.removeValue(forKey: "name") : nil)
        if let hidpi = query["hidpi"] {
            guard ["true", "false", "on", "off", "1", "0"].contains(hidpi.lowercased()) else { throw CommandError("Invalid hidpi parameter") }
            if ["true", "on", "1"].contains(hidpi.lowercased()) { query["hidpi"] = "true" } else { query.removeValue(forKey: "hidpi") }
        }
        // no-confirm is intentionally unavailable from URLs, including forged URLs.
        let command = ClarityCommand(action: action, display: display, verb: path.first, value: value, options: query)
        try command.validate(); return command
    }
    func installCLI(local: Bool) {
        guard let bundled = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("clarity-cli"), FileManager.default.isExecutableFile(atPath: bundled.path) else { installStatus = "Bundled CLI missing; rebuild Clarity."; return }
        let destination = local ? NSHomeDirectory() + "/.local/bin/clarity" : "/usr/local/bin/clarity"
        if local {
            do {
                try FileManager.default.createDirectory(atPath: (destination as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                // Do not overwrite an unrelated file or an existing installation.
                try FileManager.default.createSymbolicLink(atPath: destination, withDestinationPath: bundled.path)
                installStatus = "Installed ~/.local/bin/clarity. Add ~/.local/bin to PATH."
            } catch { installStatus = error.localizedDescription }
        } else {
            // Run only from the explicit Settings button, never during launch or CLI use.
            // ln without -f refuses to replace existing tools.
            let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            let shell = "/bin/mkdir -p /usr/local/bin && /bin/ln -s " + quote(bundled.path) + " " + quote(destination)
            let appleString = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", "do shell script \"\(appleString)\" with administrator privileges"]
                let errors = Pipe(); process.standardError = errors
                do { try process.run(); process.waitUntilExit()
                    let text = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Installation failed"
                    DispatchQueue.main.async { self?.installStatus = process.terminationStatus == 0 ? "Installed /usr/local/bin/clarity" : text }
                } catch { DispatchQueue.main.async { self?.installStatus = error.localizedDescription } }
            }
        }
    }
    func settingsView() -> AnyView? { AnyView(AutomationSettings(feature: self)) }
}

private struct AutomationSettings: View {
    @ObservedObject var feature: AutomationFeature
    var body: some View {
        Form {
            Section("Command-line tool") {
                Text(feature.status).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Install command-line tool") { feature.installCLI(local: false) }
                    Button("Install in ~/.local/bin") { feature.installCLI(local: true) }
                }
                Text("System installation asks for administrator access. Existing files are preserved.").font(.caption).foregroundStyle(.secondary)
                if !feature.installStatus.isEmpty { Text(feature.installStatus).font(.caption).textSelection(.enabled) }
            }
            Section("URLs and Shortcuts") {
                Toggle("Enable clarity:// URLs", isOn: $feature.urlsEnabled)
                Text("AppleScript enabled. Use Shortcuts’ Run AppleScript or Run Shell Script. App Intents metadata processors are unavailable in the Command Line Tools.").font(.caption).foregroundStyle(.secondary)
                Text("tell application \"Clarity\" to run clarity command \"list --json\"").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
            Section("Recent commands") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        if feature.commandLog.isEmpty { Text("No automation commands yet.").foregroundStyle(.secondary) }
                        ForEach(Array(feature.commandLog.enumerated()), id: \.offset) { _, entry in Text(entry).frame(maxWidth: .infinity, alignment: .leading) }
                    }.font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }.frame(height: 140)
            }
        }.formStyle(.grouped)
    }
}
