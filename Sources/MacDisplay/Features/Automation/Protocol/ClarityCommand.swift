import Foundation

public struct ClarityCommand: Codable {
    public enum Action: String, Codable {
        case list, brightness, contrast, volume, mute, resolution, hidpi, virtual, xdr, dim, main, preset, profiles, pip, stream
    }
    public var action: Action
    public var display: String
    public var verb: String?
    public var value: String?
    public var options: [String: String]
    public init(action: Action, display: String = "main", verb: String? = nil, value: String? = nil, options: [String: String] = [:]) {
        self.action = action; self.display = display; self.verb = verb; self.value = value; self.options = options
    }
    public var changesLayout: Bool {
        // Profiles can apply or restore a layout indirectly. Read-only lists and
        // saving a preset do not need URL approval.
        [.resolution, .hidpi, .main, .profiles].contains(action) ||
            (action == .virtual && verb != "list") || (action == .preset && verb == "apply")
    }

    public static func parse(_ arguments: [String]) throws -> Self {
        var words = arguments, options: [String: String] = [:], positional: [String] = []
        while !words.isEmpty {
            let word = words.removeFirst()
            if word.hasPrefix("--") {
                let parts = word.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                let name = parts[0]
                guard ["display", "name", "width", "height", "refresh", "destination", "hidpi", "no-confirm", "json"].contains(name), options[name] == nil else {
                    throw CommandError("Unknown or duplicate option: --\(name)")
                }
                if ["hidpi", "no-confirm", "json"].contains(name) {
                    guard parts.count == 1 else { throw CommandError("--\(name) does not take a value") }
                    options[name] = "true"
                } else if parts.count == 2 { options[name] = parts[1] }
                else {
                    guard !words.isEmpty, !words[0].hasPrefix("--") else { throw CommandError("Missing value for --\(name)") }
                    options[name] = words.removeFirst()
                }
            } else { positional.append(word) }
        }
        guard !positional.isEmpty, let action = Action(rawValue: positional.removeFirst().lowercased()) else { throw CommandError("Expected a command. Run clarity --help.") }
        var verb: String?
        if [.preset, .virtual, .pip, .stream].contains(action) {
            guard !positional.isEmpty else { throw CommandError("Missing subcommand for \(action.rawValue)") }
            verb = positional.removeFirst().lowercased()
        } else if positional.first == "get" || positional.first == "set" { verb = positional.removeFirst() }
        guard positional.count <= 1 else { throw CommandError("Unexpected arguments: \(positional.joined(separator: " "))") }
        let value = positional.first
        let display = options.removeValue(forKey: "display") ?? "main"
        options.removeValue(forKey: "json")
        let command = Self(action: action, display: display, verb: verb, value: value, options: options)
        try command.validate()
        return command
    }

    /// Validate on the app as well: IPC callers are not required to use our CLI parser.
    public func validate() throws {
        guard !display.isEmpty, display.utf8.count <= 512 else { throw CommandError("Invalid display selector") }
        guard value.map({ !$0.isEmpty && $0.utf8.count <= 512 }) ?? true else { throw CommandError("Invalid command value") }
        let allowed: Set<String>
        switch action {
        case .resolution: allowed = ["hidpi", "refresh", "no-confirm"]
        case .virtual: allowed = ["name", "width", "height", "refresh", "hidpi"]
        case .stream: allowed = ["destination"]
        default: allowed = []
        }
        guard options["hidpi"] == nil || options["hidpi"] == "true", options["no-confirm"] == nil || options["no-confirm"] == "true" else { throw CommandError("Invalid boolean option") }
        guard Set(options.keys).isSubset(of: allowed), options.values.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 }) else { throw CommandError("Invalid options for \(action.rawValue)") }
        switch action {
        case .list, .main:
            guard verb == nil, value == nil else { throw CommandError("\(action.rawValue) takes no value") }
        case .preset:
            guard ["list", "apply", "save"].contains(verb ?? ""), (verb == "list" ? value == nil : value?.isEmpty == false) else { throw CommandError("Use preset list|apply NAME|save NAME") }
        case .virtual:
            guard ["create", "remove", "list"].contains(verb ?? ""), (verb == "remove" ? value != nil : value == nil) else { throw CommandError("Use virtual list|create --name NAME --width W --height H|remove UUID") }
            guard verb == "create" || options.isEmpty else { throw CommandError("Virtual-screen options require create") }
            if let value, UUID(uuidString: value) == nil { throw CommandError("Expected a virtual-screen UUID") }
            for axis in ["width", "height"] {
                if let raw = options[axis] {
                    guard let dimension = Int(raw), (400...16384).contains(dimension), dimension.isMultiple(of: 2) else {
                        throw CommandError("Virtual-screen \(axis) must be an even number from 400 to 16384")
                    }
                }
            }
            try validateRefresh(minimum: 1)
        case .pip, .stream:
            guard ["start", "stop"].contains(verb ?? ""), value == nil else { throw CommandError("Use \(action.rawValue) start|stop") }
            if action == .stream && verb == "start" && options["destination"] == nil { throw CommandError("Stream requires --destination DISPLAY") }
            guard verb == "start" || options.isEmpty else { throw CommandError("Stop takes no destination") }
        case .resolution:
            let dimensions = value?.split(separator: "x", omittingEmptySubsequences: false) ?? []
            guard verb == nil, dimensions.count == 2, dimensions.allSatisfy({ Int($0).map { $0 > 0 } ?? false }) else { throw CommandError("Use resolution WIDTHxHEIGHT [--hidpi] [--refresh HZ] [--no-confirm]") }
            try validateRefresh(minimum: 0)
        default:
            guard verb == nil || verb == "get" || verb == "set", !(verb == "get" && value != nil), !(verb == "set" && value == nil) else { throw CommandError("Use \(action.rawValue) [get|set VALUE]") }
            if [.hidpi, .profiles].contains(action) && value == nil { throw CommandError("Use \(action.rawValue) on|off") }
            guard let value else { return }
            switch action {
            case .mute, .hidpi, .profiles:
                guard ["on", "off", "true", "false", "1", "0"].contains(value.lowercased()) else { throw CommandError("Expected on or off") }
            case .brightness, .contrast, .volume, .dim:
                let maximum = action == .dim ? 90.0 : 100.0
                guard let amount = Double(value), amount.isFinite else { throw CommandError("Expected a finite number") }
                guard value.hasPrefix("+") || value.hasPrefix("-") || (0...maximum).contains(amount) else {
                    throw CommandError("Value must be 0...\(Int(maximum))")
                }
            case .xdr:
                guard ["on", "off"].contains(value.lowercased()) || (Double(value).map { $0.isFinite && $0 >= 1 } ?? false) else {
                    throw CommandError("Expected on, off, or a finite XDR level of at least 1")
                }
            default: break
            }
        }
    }

    private func validateRefresh(minimum: Int) throws {
        if let raw = options["refresh"] {
            guard let refresh = Double(raw), (Double(minimum)...1000).contains(refresh), refresh.isFinite else {
                throw CommandError("Refresh rate must be \(minimum)...1000 Hz")
            }
        }
    }

    public static let help = """
    Usage: clarity COMMAND [--display SELECTOR] [--json]
      --version                       Print the CLI version without launching Clarity
      list                            Online displays and capabilities
      brightness [get|set] [0...100|+STEP|-STEP]
      contrast [get|set] [0...100|+STEP|-STEP]
      volume [get|set] [0...100|+STEP|-STEP]
      mute [on|off]                   Get or set monitor audio mute
      resolution WIDTHxHEIGHT [--hidpi] [--refresh HZ] [--no-confirm]
      hidpi on|off                    Linked virtual HiDPI (supported externals)
      virtual list|create --name NAME --width W --height H [--hidpi] [--refresh HZ]
      virtual remove UUID             Remove a saved virtual screen
      xdr [on|off|LEVEL]               Get/set XDR boost (1 = normal)
      dim [0...90]                    Software dim amount, percent
      main                            Make selected display the main display
      preset list|apply NAME|save NAME
      profiles on|off                 Automatic per-app profiles
      pip start|stop                  Picture in picture / stop all captures
      stream start --destination DISPLAY|stop
    SELECTOR: ID, persistentKey, unique name substring, main, builtin, external, cursor.
    Ambiguous selectors fail. Percent steps clamp to 0...100; absolute values must be in range.
    Resolution defaults to a 15-second Keep/Revert prompt. --no-confirm explicitly keeps
    a verified safe mode; quarantine and safe-mode checks always apply.
    Exit: 0 success, 1 command failed, 2 usage, 3 app/transport unavailable.
    """
}

public struct CommandError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum JSONValue: Codable {
    case object([String: JSONValue]), array([JSONValue]), string(String), number(Double), bool(Bool), null
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let x = try? c.decode(Bool.self) { self = .bool(x) }
        else if let x = try? c.decode(Double.self) { self = .number(x) }
        else if let x = try? c.decode(String.self) { self = .string(x) }
        else if let x = try? c.decode([JSONValue].self) { self = .array(x) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let x): try c.encode(x)
        case .array(let x): try c.encode(x)
        case .string(let x): try c.encode(x)
        case .number(let x): try c.encode(x)
        case .bool(let x): try c.encode(x)
        case .null: try c.encodeNil()
        }
    }
    public static func from(_ value: Any) throws -> Self {
        try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]))
    }
}

public struct ClarityReply: Codable {
    public let ok: Bool
    public let result: JSONValue?
    public let error: String?
    public init(result: JSONValue) { ok = true; self.result = result; error = nil }
    public init(error: String) { ok = false; result = nil; self.error = error }
}
