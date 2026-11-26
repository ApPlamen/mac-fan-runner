import Foundation

enum FanMode: String {
    case auto = "auto"
    case manual = "manual"
    case system = "system"
}

// Pure helpers, split out from Fan so they can be unit-tested without hardware.

func fanKey(_ index: UInt32, _ suffix: String) -> String {
    "F\(index)\(suffix)"
}

// Linear map of a 0–100 percentage onto [min, max] RPM, clamped.
func scaleRPM(percent: Double, min: Float, max: Float) -> Float {
    let clamped = Swift.max(0, Swift.min(percent, 100))
    return min + Float(clamped / 100.0) * (max - min)
}

// Default fan name when the SMC provides no readable FNID string.
func defaultFanName(index: UInt32, count: UInt32) -> String {
    if count == 2 {
        return index == 0 ? "Left Fan" : "Right Fan"
    }
    return "Fan \(index + 1)"
}

// Decode the printable name out of an FNID payload (bytes 4..<16, ASCII,
// NUL-terminated, alphanumerics and spaces only). Returns nil if empty.
func decodeFanName(_ bytes: [UInt8]) -> String? {
    guard bytes.count >= 16 else { return nil }
    let raw = bytes[4..<16]
    let chars = raw.prefix { $0 != 0 }
        .map { Character(UnicodeScalar($0)) }
        .filter { $0.isLetter || $0.isNumber || $0 == " " }
    let name = String(chars).trimmingCharacters(in: .whitespaces)
    return name.isEmpty ? nil : name
}

struct Fan {
    let index: UInt32
    let name: String
    let min: Float
    let max: Float
    var actual: Float
    var target: Float
    var mode: FanMode
    let mdKey: String?

    private static func readRPM(_ smc: SMC, _ key: String) -> Float? {
        guard let v = try? smc.read(key), let r = v.asFloat, r.isFinite else { return nil }
        return r
    }

    private static func fanName(_ smc: SMC, _ index: UInt32, _ count: UInt32) -> String {
        if let v = try? smc.read(fanKey(index, "ID")), let name = decodeFanName(v.bytes) {
            return name
        }
        return defaultFanName(index: index, count: count)
    }

    private static func probeMdKey(_ smc: SMC, _ index: UInt32) -> String? {
        for k in [fanKey(index, "Md"), fanKey(index, "md")] where smc.exists(k) {
            return k
        }
        return nil
    }

    static func discover(_ smc: SMC) throws -> [Fan] {
        let count = (try? smc.read("FNum"))?.asUInt32 ?? 0
        var fans: [Fan] = []
        for index in 0..<count {
            var minRPM = readRPM(smc, fanKey(index, "Mn")) ?? 0
            var maxRPM = readRPM(smc, fanKey(index, "Mx")) ?? 6000
            if !(minRPM >= 0 && minRPM < maxRPM) {
                minRPM = 0
                maxRPM = 6000
            }
            var fan = Fan(
                index: index,
                name: fanName(smc, index, count),
                min: minRPM,
                max: maxRPM,
                actual: 0,
                target: 0,
                mode: .auto,
                mdKey: probeMdKey(smc, index)
            )
            fan.refresh(smc)
            fans.append(fan)
        }
        return fans
    }

    mutating func refresh(_ smc: SMC) {
        if let a = Fan.readRPM(smc, fanKey(index, "Ac")) { actual = a }
        if let t = Fan.readRPM(smc, fanKey(index, "Tg")) { target = t }
        mode = readMode(smc)
    }

    func readMode(_ smc: SMC) -> FanMode {
        if let md = mdKey {
            switch (try? smc.read(md))?.asUInt32 {
            case 1: return .manual
            case 0, nil: return .auto
            default: return .system
            }
        }
        if let bits = Fan.forceBits(smc), bits & (1 << index) != 0 {
            return .manual
        }
        return .auto
    }

    func writeMode(_ smc: SMC, manual: Bool) throws {
        if let md = mdKey {
            try smc.write(md, [manual ? 1 : 0])
        } else {
            try Fan.setForceBit(smc, index, on: manual)
        }
    }

    // Put the fan into manual mode. On M1/M2 a direct mode write works. On M3/M4
    // firmware, thermalmonitord holds the fans in "System Mode" and rejects the
    // write until a diagnostic unlock (`Ftst`) is applied; we then wait for the
    // firmware to hand over control and retry. Returns true if the Ftst unlock
    // was engaged (so the caller knows to release it when restoring auto).
    @discardableResult
    func engageManual(_ smc: SMC) throws -> Bool {
        if readMode(smc) == .manual { return false }
        // Direct path (M1/M2, and M3/M4 once already unlocked).
        do {
            try writeMode(smc, manual: true)
            return false
        } catch SMCError.notPrivileged {
            throw SMCError.notPrivileged
        } catch {
            // Firmware rejected the mode write. If this machine exposes the
            // diagnostic unlock key, apply it and retry; otherwise give up.
            guard smc.exists("Ftst") else { throw error }
            try smc.write("Ftst", [1])
            // Firmware takes a few seconds to release the fans after unlock.
            for attempt in 0..<60 {
                usleep(100_000)
                if (try? writeMode(smc, manual: true)) != nil,
                   readMode(smc) == .manual {
                    return true
                }
                if attempt == 59 { try writeMode(smc, manual: true) }
            }
            return true
        }
    }

    // Release the M3/M4 diagnostic unlock, handing thermal control back to the
    // firmware. Safe to call unconditionally; no-op if the key is absent.
    static func releaseUnlock(_ smc: SMC) {
        if smc.exists("Ftst") { try? smc.write("Ftst", [0]) }
    }

    func setTarget(_ smc: SMC, rpm: Float) throws {
        let key = fanKey(index, "Tg")
        let data = try smc.encodeRPM(key, rpm)
        try smc.write(key, data)
    }

    func percentToRPM(_ pct: Double) -> Float {
        scaleRPM(percent: pct, min: min, max: max)
    }

    private static func forceBits(_ smc: SMC) -> UInt16? {
        guard let v = try? smc.read("FS! "), v.size >= 2 else { return nil }
        return UInt16(v.bytes[0]) << 8 | UInt16(v.bytes[1])
    }

    private static func setForceBit(_ smc: SMC, _ index: UInt32, on: Bool) throws {
        let bits = forceBits(smc) ?? 0
        let new = on ? (bits | (1 << index)) : (bits & ~(1 << index))
        try smc.write("FS! ", [UInt8(new >> 8 & 0xff), UInt8(new & 0xff)])
    }
}
