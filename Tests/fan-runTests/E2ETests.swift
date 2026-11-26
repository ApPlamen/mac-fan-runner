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

@Suite(.enabled(if: writeE2EEnabled,
                "set sudo + FANRUN_E2E=1 to run the fan-spinning e2e tests"),
       .serialized)
struct E2EWriteTests {
    // Restore every fan to automatic control. Called in defer so the fans are
    // never left pinned, even if an expectation fails or the test throws.
    private func restoreAuto(_ smc: SMC, _ fans: [Fan]) {
        for fan in fans {
            try? fan.writeMode(smc, manual: false)
        }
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

        try fan.writeMode(smc, manual: true)
        try fan.setTarget(smc, rpm: target)

        // Mode should report manual. thermalmonitord can lag a beat, so poll.
        let becameManual = eventually(smc, fan.mdKey ?? "F\(fan.index)Md", timeout: 5) {
            $0.asUInt32 == 1
        }
        #expect(becameManual, "fan should enter manual mode after writeMode(true)")

        // Target RPM should land near what we asked for (within 2%).
        let tgKey = "F\(fan.index)Tg"
        let hitTarget = eventually(smc, tgKey) { v in
            guard let rpm = v.asFloat else { return false }
            return abs(rpm - target) <= max(50, target * 0.02)
        }
        #expect(hitTarget, "target RPM should reflect the ~\(Int(target)) we set")
    }

    @Test func restoreReturnsToAuto() throws {
        let smc = try SMC()
        let fans = try Fan.discover(smc)
        try #require(!fans.isEmpty)
        defer { restoreAuto(smc, fans) }

        let fan = fans[0]
        try fan.writeMode(smc, manual: true)
        try fan.setTarget(smc, rpm: fan.percentToRPM(30))

        // Now explicitly restore and confirm the mode leaves manual.
        try fan.writeMode(smc, manual: false)
        let leftManual = eventually(smc, fan.mdKey ?? "F\(fan.index)Md") {
            $0.asUInt32 != 1
        }
        #expect(leftManual, "fan should leave manual mode after writeMode(false)")
    }

    // Live actual-RPM read (Fan.actual is only sampled at discovery time).
    private func actualRPM(_ smc: SMC, _ fan: Fan) -> Float? {
        try? smc.read("F\(fan.index)Ac").asFloat
    }

    // Set 100% and hold it long enough for the fan to physically spin up, then
    // assert the ACTUAL measured RPM climbed well above idle. This verifies real
    // airflow — the fan responding — not just that the SMC accepted a target.
    // You should hear the fan ramp during this test.
    @Test func fanPhysicallySpinsUpAtFullBlast() throws {
        let smc = try SMC()
        let fans = try Fan.discover(smc)
        try #require(!fans.isEmpty)
        defer { restoreAuto(smc, fans) }

        let fan = fans[0]
        let idle = actualRPM(smc, fan) ?? 0

        try fan.writeMode(smc, manual: true)
        try fan.setTarget(smc, rpm: fan.percentToRPM(100))

        // Poll actual RPM for up to 10s; pass as soon as it clears a clear
        // spin-up threshold (well above idle and above the fan's own minimum).
        let spinUpTarget = max(idle + 1000, fan.min + 500)
        let spunUp = eventually(smc, "F\(fan.index)Ac", timeout: 10) { v in
            guard let rpm = v.asFloat else { return false }
            return rpm >= spinUpTarget
        }

        let observed = actualRPM(smc, fan) ?? 0
        let detail = "fan should physically spin up near max "
            + "(idle \(Int(idle)) RPM, needed ≥ \(Int(spinUpTarget)), "
            + "observed \(Int(observed)))"
        #expect(spunUp, Comment(rawValue: detail))
    }
}

