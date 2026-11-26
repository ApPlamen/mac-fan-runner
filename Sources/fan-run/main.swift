import Foundation

let usage = """
fan-run — set Mac fan speed by percentage

USAGE:
  fan-run <percent> [--fan N]   Set fan(s) to <percent>% (0–100). Requires sudo.
  fan-run auto [--fan N]        Return fan(s) to automatic control. Requires sudo.
  fan-run status                Show per-fan mode, min/max, actual and target RPM.
  fan-run --help                Show this help.

OPTIONS:
  --fan N, -f N   Target only fan N (0-indexed). Omit to apply to all fans.

EXAMPLES:
  sudo fan-run 100            Full blast, all fans
  sudo fan-run 80             80% of the RPM range, all fans
  sudo fan-run 100 --fan 0    Full blast on fan 0 only
  sudo fan-run auto --fan 1   Return fan 1 to automatic control
  sudo fan-run auto           Hand all fans back to macOS
  fan-run status              Inspect fans (no sudo needed)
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

// Resolve an optional --fan index to the fans to act on, validating the index.
func selectFans(_ all: [Fan], index: UInt32?) -> [Fan] {
    guard let index else { return all }
    guard let fan = all.first(where: { $0.index == index }) else {
        let valid = all.map { String($0.index) }.joined(separator: ", ")
        fail("fan-run: no fan with index \(index) (valid: \(valid))")
    }
    return [fan]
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

func cmdAuto(fanIndex: UInt32?) {
    guard isRoot() else { fail("fan-run: setting fan control requires sudo — try: sudo fan-run auto") }
    let smc = openSMC()
    let all = requireFans(smc)
    let fans = selectFans(all, index: fanIndex)
    for fan in fans {
        do {
            try fan.writeMode(smc, manual: false)
        } catch {
            fail("fan-run: \(fan.name): \(error)")
        }
    }
    // Release the M3/M4 diagnostic unlock only once no fan is left in manual
    // mode — otherwise a still-manual fan would lose control.
    let anyStillManual = all.contains { $0.readMode(smc) == .manual }
    if !anyStillManual { Fan.releaseUnlock(smc) }

    let scope = fanIndex == nil ? "All fans" : fans[0].name
    print("\(scope) returned to automatic control.")
}

func cmdSet(_ pct: Double, fanIndex: UInt32?) {
    guard isRoot() else { fail("fan-run: setting fan speed requires sudo — try: sudo fan-run \(Int(pct))") }
    let smc = openSMC()
    let fans = selectFans(requireFans(smc), index: fanIndex)
    for fan in fans {
        let rpm = fan.percentToRPM(pct)
        do {
            // engageManual applies the M3/M4 Ftst unlock if the firmware needs
            // it; on M1/M2 it is a plain mode write.
            try fan.engageManual(smc)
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
let command: Command
do {
    command = try parseCommand(args)
} catch ParseError.empty {
    print(usage)
    exit(0)
} catch {
    fail("fan-run: \(error)\n\n\(usage)")
}

switch command {
case .status:
    cmdStatus()
case .help:
    print(usage)
case .auto(let fan):
    cmdAuto(fanIndex: fan)
case .set(let pct, let fan):
    cmdSet(pct, fanIndex: fan)
}
