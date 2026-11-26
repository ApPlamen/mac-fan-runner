import Testing
import Foundation
@testable import fan_run

// End-to-end tests that talk to the real AppleSMC on this machine.
//
// Two tiers:
//   * Readback tier — opens the SMC and reads real keys. No root, no writes,
//     no fan movement. Runs during a normal `swift test`.
//   * Write tier — actually sets a manual fan speed and restores auto. This
//     spins the fans and requires root, so it is gated behind BOTH the
//     FANRUN_E2E=1 environment variable AND geteuid()==0. Run it with:
//
//         sudo FANRUN_E2E=1 swift test --filter E2EWrite
//
//     (You must have an elevated/admin session for sudo to work.)

private var writeE2EEnabled: Bool {
    ProcessInfo.processInfo.environment["FANRUN_E2E"] == "1" && isRoot()
}

// Locate the fan-run binary that belongs to the SAME build as this test. Several
// stale .build* dirs may exist from earlier builds, so we must not grab an
// arbitrary one — that would test the wrong binary.
func fanRunBinaryURL() -> URL? {
    let fm = FileManager.default

    func usable(_ url: URL) -> Bool {
        fm.isExecutableFile(atPath: url.path) && !url.path.contains(".xctest")
    }

    // Strategy 1: walk up from the running executable's directory. When the test
    // runs from an .xctest bundle in the products dir, fan-run is a sibling a few
    // levels up. This ties us to the current build.
    var dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    for _ in 0..<8 {
        let candidate = dir.appendingPathComponent("fan-run")
        if usable(candidate) { return candidate }
        let parent = dir.deletingLastPathComponent()
        if parent == dir { break }
        dir = parent
    }

    // Strategy 2: find which .build* directory arguments[0] lives under and look
    // only inside it. Pins us to the current build even when arguments[0] is a
    // helper path rather than the xctest bundle.
    let argParts = URL(fileURLWithPath: CommandLine.arguments[0]).pathComponents
    if let idx = argParts.lastIndex(where: { $0.hasPrefix(".build") }) {
        let root = URL(fileURLWithPath: "/" + argParts[1...idx].joined(separator: "/"))
        for sub in ["out/Products/Debug/fan-run", "debug/fan-run", "release/fan-run"] {
            let candidate = root.appendingPathComponent(sub)
            if usable(candidate) { return candidate }
        }
    }

    // Strategy 3 (last resort): scan build output under the working directory and
    // pick the MOST RECENTLY BUILT fan-run — the freshest binary matches the test
    // code currently running.
    let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
    var newest: (url: URL, mtime: Date)?
    if let items = try? fm.contentsOfDirectory(atPath: cwd.path) {
        for name in items where name.hasPrefix(".build") {
            let base = cwd.appendingPathComponent(name)
            for sub in ["out/Products/Debug/fan-run", "debug/fan-run", "release/fan-run"] {
                let candidate = base.appendingPathComponent(sub)
                guard usable(candidate),
                      let attrs = try? fm.attributesOfItem(atPath: candidate.path),
                      let mtime = attrs[.modificationDate] as? Date else { continue }
                if newest == nil || mtime > newest!.mtime {
                    newest = (candidate, mtime)
                }
            }
        }
    }
    return newest?.url
}

// Run the fan-run binary and capture combined stdout/stderr + exit status.
@discardableResult
func runFanRun(_ binary: URL, _ args: [String]) -> (status: Int32, out: String) {
    let proc = Process()
    proc.executableURL = binary
    proc.arguments = args
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = pipe
    do { try proc.run() } catch { return (-1, "failed to launch: \(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

// The SMC mode key for a fan: its discovered mdKey, or the conventional FNMd
// fallback. Centralized so tests don't hand-build the same string repeatedly.
func modeKey(_ fan: Fan) -> String {
    fan.mdKey ?? fanKey(fan.index, "Md")
}

@Suite struct E2EReadbackTests {
    @Test func opensSMCConnection() throws {
        _ = try SMC()
    }

    @Test func discoversAtLeastOneFan() throws {
        let smc = try SMC()
        let fans = try Fan.discover(smc)
        #expect(!fans.isEmpty, "this Mac should report controllable fans")
    }

    @Test func fansHaveSaneRanges() throws {
        let smc = try SMC()
        for fan in try Fan.discover(smc) {
            #expect(fan.min >= 0)
            #expect(fan.max > fan.min)
            // Scaling the real range must stay within [min, max].
            #expect(fan.percentToRPM(0) == fan.min)
            #expect(fan.percentToRPM(100) == fan.max)
        }
    }

    @Test func fanCountKeyReadsAsInteger() throws {
        let smc = try SMC()
        let count = try smc.read("FNum").asUInt32
        #expect(count != nil)
        #expect((count ?? 0) >= 1)
    }

    @Test func actualRPMIsReadableAndFinite() throws {
        let smc = try SMC()
        for fan in try Fan.discover(smc) {
            // actual is populated by discover()'s refresh; just sanity-check it.
            #expect(fan.actual >= 0)
            #expect(fan.actual.isFinite)
        }
    }
}

// CLI status output format — runs the real binary's read-only `status` command,
// which needs no root, so this suite is NOT gated.
@Suite struct E2EStatusFormatTests {
    @Test func statusListsEveryFanWithRanges() throws {
        let binary = try #require(fanRunBinaryURL(), "fan-run binary not found next to tests")
        let smc = try SMC()
        let fans = try Fan.discover(smc)
        try #require(!fans.isEmpty)

        let result = runFanRun(binary, ["status"])
        #expect(result.status == 0, "status should exit 0: \(result.out)")

        let lines = result.out.split(separator: "\n").filter { !$0.isEmpty }
        #expect(lines.count == fans.count,
                "status should print one line per fan (\(fans.count)): \(result.out)")

        for fan in fans {
            #expect(result.out.contains(fan.name),
                    "status should name \(fan.name): \(result.out)")
        }
        // Each line carries an "RPM" unit and a bracketed mode token.
        for line in lines {
            #expect(line.contains("RPM"), "status line should show RPM: \(line)")
            #expect(line.contains("[") && line.contains("]"),
                    "status line should show a [mode]: \(line)")
        }
    }

    @Test func helpExitsZeroAndDescribesUsage() throws {
        let binary = try #require(fanRunBinaryURL(), "fan-run binary not found next to tests")
        let result = runFanRun(binary, ["--help"])
        #expect(result.status == 0)
        #expect(result.out.contains("USAGE"))
        #expect(result.out.contains("--fan"))
    }

    @Test func noArgsPrintsUsageAndExitsZero() throws {
        let binary = try #require(fanRunBinaryURL(), "fan-run binary not found next to tests")
        let result = runFanRun(binary, [])
        #expect(result.status == 0)
        #expect(result.out.contains("USAGE"))
    }

    @Test func badArgExitsNonZero() throws {
        let binary = try #require(fanRunBinaryURL(), "fan-run binary not found next to tests")
        let result = runFanRun(binary, ["banana"])
        #expect(result.status != 0)
        #expect(result.out.lowercased().contains("not a percentage or command"))
    }
}

// All hardware-WRITING suites live inside this one serialized parent so they
// never run concurrently with each other — otherwise two suites writing to the
// same fan interleave (e.g. a 100% spin-up test racing a 35% set test on fan 0).
// Gated behind sudo + FANRUN_E2E=1.
@Suite(.enabled(if: writeE2EEnabled,
                "set sudo + FANRUN_E2E=1 to run the fan-spinning e2e tests"),
       .serialized)
struct E2EHardwareWrites {

@Suite(.serialized)
struct E2EWriteTests {
    // Restore every fan to automatic control. Called in defer so the fans are
    // never left pinned, even if an expectation fails or the test throws.
    private func restoreAuto(_ smc: SMC, _ fans: [Fan]) {
        for fan in fans {
            try? fan.writeMode(smc, manual: false)
        }
        Fan.releaseUnlock(smc)
    }

    // Poll a key until predicate holds or the timeout elapses; thermalmonitord
    // can take a moment to apply a write, so exact-equality-right-away is flaky.
    private func eventually(_ smc: SMC, _ key: String, timeout: TimeInterval = 3,
                            _ predicate: (SMCValue) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let v = try? smc.read(key), predicate(v) { return true }
            usleep(100_000)
        }
        return false
    }

    @Test func setManualThenRestoreAuto() throws {
        let smc = try SMC()
        let fans = try Fan.discover(smc)
        try #require(!fans.isEmpty)
        defer { restoreAuto(smc, fans) }

        let fan = fans[0]
        // Use a modest 30% so we are above the hardware floor but not full blast.
        let target = fan.percentToRPM(30)

        try fan.engageManual(smc)
        try fan.setTarget(smc, rpm: target)

        // Mode should report manual. thermalmonitord can lag a beat, so poll.
        let becameManual = eventually(smc, modeKey(fan), timeout: 5) {
            $0.asUInt32 == 1
        }
        #expect(becameManual, "fan should enter manual mode after writeMode(true)")

        // Target RPM should land near what we asked for (within 2%).
        let tgKey = fanKey(fan.index, "Tg")
        let hitTarget = eventually(smc, tgKey) { v in
            guard let rpm = v.asFloat else { return false }
            return abs(rpm - target) <= max(50, target * 0.02)
        }
        #expect(hitTarget, "target RPM should reflect the ~\(Int(target)) we set")
    }

    // On M1/M2 the firmware accepts a direct mode write, so engageManual should
    // succeed WITHOUT applying the Ftst unlock (returns false). On M3/M4 this
    // would return true; we can only assert the M1/M2 path on this hardware.
    @Test func engageManualUsesDirectPathWhenFirmwareAllows() throws {
        let smc = try SMC()
        let fans = try Fan.discover(smc)
        try #require(!fans.isEmpty)
        defer { restoreAuto(smc, fans) }

        let fan = fans[0]
        // Ensure we start from auto so engageManual actually performs the write.
        try? fan.writeMode(smc, manual: false)
        _ = eventually(smc, modeKey(fan)) { $0.asUInt32 != 1 }

        let usedUnlock = try fan.engageManual(smc)
        let nowManual = eventually(smc, modeKey(fan), timeout: 5) { $0.asUInt32 == 1 }
        #expect(nowManual, "engageManual should put the fan into manual mode")
        // This machine (M2 Pro) takes the direct path; if a future run is on
        // M3/M4 this expectation documents the difference rather than failing.
        if smc.exists("Ftst") == false {
            #expect(usedUnlock == false, "no Ftst key → must not have used the unlock")
        }
    }

    @Test func restoreReturnsToAuto() throws {
        let smc = try SMC()
        let fans = try Fan.discover(smc)
        try #require(!fans.isEmpty)
        defer { restoreAuto(smc, fans) }

        let fan = fans[0]
        try fan.engageManual(smc)
        try fan.setTarget(smc, rpm: fan.percentToRPM(30))

        // Now explicitly restore and confirm the mode leaves manual.
        try fan.writeMode(smc, manual: false)
        let leftManual = eventually(smc, modeKey(fan)) {
            $0.asUInt32 != 1
        }
        #expect(leftManual, "fan should leave manual mode after writeMode(false)")
    }

    // Live actual-RPM read (Fan.actual is only sampled at discovery time).
    private func actualRPM(_ smc: SMC, _ fan: Fan) -> Float? {
        try? smc.read(fanKey(fan.index, "Ac")).asFloat
    }

    // Set 100% and hold it long enough for the fan to physically spin up, then
    // assert the ACTUAL measured RPM climbed well above idle. This verifies real
    // airflow — the fan responding — not just that the SMC accepted a target.
    // Runs once PER fan index so each fan (Left and Right) is proven to spin up
    // independently; an index with no matching fan is skipped. You should hear
    // each fan ramp in turn during this test.
    @Test(arguments: [UInt32(0), UInt32(1)])
    func fanPhysicallySpinsUpAtFullBlast(index: UInt32) throws {
        let smc = try SMC()
        let fans = try Fan.discover(smc)
        guard let fan = fans.first(where: { $0.index == index }) else {
            // This machine has no fan with this index; nothing to verify.
            return
        }
        defer { try? fan.writeMode(smc, manual: false) }

        let idle = actualRPM(smc, fan) ?? 0

        try fan.engageManual(smc)
        try fan.setTarget(smc, rpm: fan.percentToRPM(100))

        // Poll actual RPM for up to 10s; pass as soon as it clears a clear
        // spin-up threshold (well above idle and above the fan's own minimum).
        let spinUpTarget = max(idle + 1000, fan.min + 500)
        let spunUp = eventually(smc, fanKey(fan.index, "Ac"), timeout: 10) { v in
            guard let rpm = v.asFloat else { return false }
            return rpm >= spinUpTarget
        }

        let observed = actualRPM(smc, fan) ?? 0
        let detail = "\(fan.name) should physically spin up near max "
            + "(idle \(Int(idle)) RPM, needed ≥ \(Int(spinUpTarget)), "
            + "observed \(Int(observed)))"
        #expect(spunUp, Comment(rawValue: detail))
    }

    // Per-fan targeting must affect ONLY the selected fan. Engage fan 0 in
    // manual mode and confirm fan 1 stays out of manual. Requires ≥2 fans.
    @Test func targetingOneFanLeavesOthersUntouched() throws {
        let smc = try SMC()
        let fans = try Fan.discover(smc)
        try #require(fans.count >= 2, "needs at least two fans to test isolation")
        defer { restoreAuto(smc, fans) }

        let target = fans[0]
        let other = fans[1]

        // Ensure a clean starting point: both on auto.
        try? target.writeMode(smc, manual: false)
        try? other.writeMode(smc, manual: false)
        _ = eventually(smc, modeKey(other)) { $0.asUInt32 != 1 }

        // Engage only fan 0.
        try target.engageManual(smc)
        try target.setTarget(smc, rpm: target.percentToRPM(30))

        let targetManual = eventually(smc, modeKey(target), timeout: 5) {
            $0.asUInt32 == 1
        }
        #expect(targetManual, "targeted fan 0 should enter manual mode")

        // Fan 1 must NOT have been switched to manual by the fan-0 operation.
        let otherStillNotManual = (try? smc.read(modeKey(other)))?.asUInt32 != 1
        #expect(otherStillNotManual, "non-targeted fan 1 should remain out of manual mode")
    }
}

// CLI-level e2e: drive the actual built `fan-run` binary with `--fan`, exercising
// the full parse -> selectFans -> SMC write path, then restore via the binary.
@Suite(.serialized)
struct E2ECLITests {
    @Test func cliSetSingleFanThenAuto() throws {
        let binary = try #require(fanRunBinaryURL(), "fan-run binary not found next to tests")
        let smc = try SMC()
        let fans = try Fan.discover(smc)
        try #require(fans.count >= 2, "needs ≥2 fans to prove single-fan targeting")
        // Always hand control back, even if an expectation fails.
        defer { runFanRun(binary, ["auto"]) }

        // Set fan 0 to 30% via the real CLI.
        let set = runFanRun(binary, ["30", "--fan", "0"])
        #expect(set.status == 0, "CLI set should exit 0, got \(set.status): \(set.out)")
        #expect(set.out.contains(fans[0].name),
                "CLI output should name the targeted fan 0 [\(binary.path)]: \(set.out)")
        // Crucially, it must NOT have touched fan 1 — proves per-fan isolation
        // through the real CLI, not just that *some* fan was set.
        #expect(!set.out.contains(fans[1].name),
                "CLI `--fan 0` must not affect fan 1 [\(binary.path)]: \(set.out)")

        // Confirm fan 0 actually went manual.
        let f0 = fans[0]
        let becameManual = (0..<50).contains { _ in
            if (try? smc.read(modeKey(f0)))?.asUInt32 == 1 { return true }
            usleep(100_000)
            return false
        }
        #expect(becameManual, "fan 0 should be manual after CLI `30 --fan 0`")

        // Restore via the CLI and confirm it leaves manual.
        let auto = runFanRun(binary, ["auto", "--fan", "0"])
        #expect(auto.status == 0, "CLI auto should exit 0, got \(auto.status): \(auto.out)")
    }

    @Test func cliRejectsBadFanIndex() throws {
        let binary = try #require(fanRunBinaryURL(), "fan-run binary not found next to tests")
        let smc = try SMC()
        let count = try Fan.discover(smc).count
        // An index one past the last valid fan must be rejected (non-zero exit).
        let result = runFanRun(binary, ["30", "--fan", String(count)])
        // defer restore in case a buggy binary actually set fans.
        defer { runFanRun(binary, ["auto"]) }
        #expect(result.status != 0,
                "out-of-range fan index should fail [\(binary.path)]: \(result.out)")
        #expect(result.out.lowercased().contains("no fan with index"),
                "error should explain the bad index [\(binary.path)]: \(result.out)")
    }

    // After setting a fan via the CLI, `status` should report that fan in manual
    // mode and the SMC target should converge to what we asked for — a full
    // round-trip through the binary.
    @Test func cliSetThenStatusShowsManualTarget() throws {
        let binary = try #require(fanRunBinaryURL(), "fan-run binary not found next to tests")
        let smc = try SMC()
        let fans = try Fan.discover(smc)
        try #require(!fans.isEmpty)
        defer { runFanRun(binary, ["auto"]) }

        // Start clean: a prior test may have left fan 0 at a high target in
        // auto mode. Reset and let the firmware settle before we measure.
        runFanRun(binary, ["auto", "--fan", "0"])
        usleep(500_000)

        let want = fans[0].percentToRPM(35)
        let set = runFanRun(binary, ["35", "--fan", "0"])
        #expect(set.status == 0, "set should succeed: \(set.out)")

        // status must report a fan in manual mode.
        var sawManual = false
        for _ in 0..<50 {
            if runFanRun(binary, ["status"]).out.lowercased().contains("manual") {
                sawManual = true; break
            }
            usleep(100_000)
        }
        #expect(sawManual, "status should report a fan in manual mode after a CLI set")

        // Poll the SMC target until it converges to our requested RPM. In manual
        // mode F0Tg reflects our write; it can take a moment to apply.
        let tgKey = fanKey(fans[0].index, "Tg")
        var tg: Float = 0
        var converged = false
        for _ in 0..<50 {
            tg = (try? smc.read(tgKey))?.asFloat ?? 0
            if abs(tg - want) <= max(50, want * 0.02) { converged = true; break }
            usleep(100_000)
        }
        #expect(converged, "target should converge to ~\(Int(want)); SMC reports \(Int(tg))")
    }
}

} // end E2EHardwareWrites


