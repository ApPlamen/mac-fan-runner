import Foundation

let usage = """
fan-run — set Mac fan speed by percentage

USAGE:
  fan-run <percent>   Set all fans to <percent>% (0–100). Requires sudo.
  fan-run auto        Return all fans to automatic control. Requires sudo.
  fan-run status      Show per-fan mode, min/max, actual and target RPM.

EXAMPLES:
  sudo fan-run 100    Full blast
  sudo fan-run 80     80% of the fan's RPM range
  sudo fan-run auto    Hand control back to macOS
  fan-run status      (no sudo needed)
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func openSMC() -> SMC {
    do {
        return try SMC()
    } catch {
        fail("fan-run: \(error)")
    }
}

func requireFans(_ smc: SMC) -> [Fan] {
    let fans: [Fan]
    do {
        fans = try Fan.discover(smc)
    } catch {
        fail("fan-run: \(error)")
    }
    if fans.isEmpty {
        fail("fan-run: no controllable fans found (fanless Mac?)")
    }
    return fans
}

func cmdStatus() {
    let smc = openSMC()
    let fans = requireFans(smc)
    for fan in fans {
        print(String(
            format: "%@  [%@]  %4.0f–%4.0f RPM   actual %4.0f   target %4.0f",
            fan.name, fan.mode.rawValue, fan.min, fan.max, fan.actual, fan.target))
    }
}

func cmdAuto() {
    guard isRoot() else { fail("fan-run: setting fan control requires sudo — try: sudo fan-run auto") }
    let smc = openSMC()
    let fans = requireFans(smc)
    for fan in fans {
        do {
            try fan.writeMode(smc, manual: false)
        } catch {
            fail("fan-run: \(fan.name): \(error)")
        }
    }
    print("All fans returned to automatic control.")
}

func cmdSet(_ pct: Double) {
    guard isRoot() else { fail("fan-run: setting fan speed requires sudo — try: sudo fan-run \(Int(pct))") }
    let smc = openSMC()
    let fans = requireFans(smc)
    for fan in fans {
        let rpm = fan.percentToRPM(pct)
        do {
            try fan.writeMode(smc, manual: true)
            try fan.setTarget(smc, rpm: rpm)
        } catch {
            fail("fan-run: \(fan.name): \(error)")
        }
        print(String(format: "%@ → %.0f%%  (%.0f RPM)", fan.name, pct, rpm))
    }
    print("Run `sudo fan-run auto` to hand control back to macOS.")
}

// Entry point.
let args = Array(CommandLine.arguments.dropFirst())
guard let arg = args.first else {
    print(usage)
    exit(0)
}

switch arg.lowercased() {
case "status":
    cmdStatus()
case "auto":
    cmdAuto()
case "-h", "--help", "help":
    print(usage)
default:
    guard let pct = Double(arg) else {
        fail("fan-run: not a percentage or command: '\(arg)'\n\n\(usage)")
    }
    guard pct >= 0, pct <= 100 else {
        fail("fan-run: percent must be between 0 and 100 (got \(arg))")
    }
    cmdSet(pct)
}
