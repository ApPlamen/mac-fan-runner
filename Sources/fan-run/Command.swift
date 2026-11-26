import Foundation

// Parsed representation of the command line, separated from execution so it can
// be unit-tested without touching hardware.
enum Command: Equatable {
    case status
    case help
    case auto(fan: UInt32?)
    case set(percent: Double, fan: UInt32?)
}

enum ParseError: Error, Equatable, CustomStringConvertible {
    case empty
    case unknown(String)
    case missingFanValue
    case badFanValue(String)
    case missingPercent
    case badPercent(String)
    case percentOutOfRange(String)
    case unexpectedArgument(String)

    var description: String {
        switch self {
        case .empty: return "no command given"
        case .unknown(let a): return "not a percentage or command: '\(a)'"
        case .missingFanValue: return "--fan requires a fan index (e.g. --fan 1)"
        case .badFanValue(let v): return "invalid fan index: '\(v)'"
        case .missingPercent: return "expected a percentage (0–100)"
        case .badPercent(let v): return "not a percentage or command: '\(v)'"
        case .percentOutOfRange(let v): return "percent must be between 0 and 100 (got \(v))"
        case .unexpectedArgument(let a): return "unexpected argument: '\(a)'"
        }
    }
}

// Parse argv (already stripped of the program name). The `--fan N` flag may
// appear before or after the percent/`auto` token; when absent the command
// applies to all fans.
func parseCommand(_ args: [String]) throws -> Command {
    guard !args.isEmpty else { throw ParseError.empty }

    var fan: UInt32?
    var positional: [String] = []
    var i = 0
    while i < args.count {
        let a = args[i]
        switch a {
        case "--fan", "-f":
            guard i + 1 < args.count else { throw ParseError.missingFanValue }
            guard let n = UInt32(args[i + 1]) else { throw ParseError.badFanValue(args[i + 1]) }
            fan = n
            i += 2
        default:
            if a.hasPrefix("--fan=") {
                let v = String(a.dropFirst("--fan=".count))
                guard let n = UInt32(v) else { throw ParseError.badFanValue(v) }
                fan = n
            } else {
                positional.append(a)
            }
            i += 1
        }
    }

    guard let first = positional.first else {
        // Only a --fan flag with no action.
        throw ParseError.missingPercent
    }
    // Each command takes exactly one positional token (the action or percent);
    // anything extra is almost certainly a mistake, so reject it.
    if positional.count > 1 {
        throw ParseError.unexpectedArgument(positional[1])
    }

    switch first.lowercased() {
    case "status":
        return .status
    case "-h", "--help", "help":
        return .help
    case "auto":
        return .auto(fan: fan)
    default:
        guard let pct = Double(first) else { throw ParseError.badPercent(first) }
        guard pct >= 0, pct <= 100 else { throw ParseError.percentOutOfRange(first) }
        return .set(percent: pct, fan: fan)
    }
}
