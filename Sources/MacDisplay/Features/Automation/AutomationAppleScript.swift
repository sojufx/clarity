import AppKit
import ClarityAutomationProtocol

/// The scripting dictionary passes a command string, parsed as words without
/// evaluating a shell. The suspended event allows DDC verification off-main.
@objc(ClarityRunCommand)
final class ClarityRunCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        guard let text = directParameter as? String, let feature = AutomationFeature.current else {
            scriptErrorNumber = -1700; scriptErrorString = "Expected a Clarity command string"; return nil
        }
        do {
            let command = try ClarityCommand.parse(Self.words(text))
            suspendExecution()
            feature.run(command, source: "AppleScript") { [self] reply in
                if reply.ok, let result = reply.result, let data = try? JSONEncoder().encode(result), let string = String(data: data, encoding: .utf8) {
                    resumeExecution(withResult: string)
                } else {
                    scriptErrorNumber = -2700; scriptErrorString = reply.error ?? "Command failed"
                    resumeExecution(withResult: nil)
                }
            }
            return nil
        } catch { scriptErrorNumber = -1700; scriptErrorString = error.localizedDescription; return nil }
    }
    static func words(_ text: String) throws -> [String] {
        guard text.utf8.count <= 8192 else { throw CommandError("Command too long") }
        var result: [String] = [], word = "", quote: Character?, escape = false, started = false
        for char in text {
            if escape { word.append(char); escape = false; started = true }
            else if char == "\\", quote != "'" { escape = true; started = true }
            else if let current = quote { if char == current { quote = nil } else { word.append(char) } }
            else if char == "\"" || char == "'" { quote = char; started = true }
            else if char.isWhitespace { if started { result.append(word); word = ""; started = false } }
            else { word.append(char); started = true }
        }
        guard quote == nil, !escape else { throw CommandError("Unterminated quote or escape") }
        if started { result.append(word) }
        return result
    }
}
