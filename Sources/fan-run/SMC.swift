import Foundation
import IOKit

// Minimal AppleSMC accessor over IOKit. Reads/writes 4-char SMC keys through
// IOConnectCallStructMethod using the classic 80-byte SMCKeyData layout.

enum SMCError: Error, CustomStringConvertible {
    case serviceNotFound
    case openFailed(Int32)
    case callFailed(Int32)
    case keyNotFound(String)
    case notPrivileged
    case badData

    var description: String {
        switch self {
        case .serviceNotFound: return "AppleSMC service not found"
        case .openFailed(let kr): return String(format: "failed to open AppleSMC (kern 0x%08x)", kr)
        case .callFailed(let kr): return String(format: "SMC call failed (kern 0x%08x)", kr)
        case .keyNotFound(let k): return "SMC key not found: \(k)"
        case .notPrivileged: return "permission denied — run with sudo"
        case .badData: return "unexpected SMC data"
        }
    }
}

// kern return for a privilege failure from IOConnectCallStructMethod.
private let kIOReturnNotPrivileged: Int32 = Int32(bitPattern: 0xE00002C1)

private let kSMCHandleYPCEvent: UInt32 = 2
private let cmdReadBytes: UInt8 = 5
private let cmdWriteBytes: UInt8 = 6
private let cmdReadKeyInfo: UInt8 = 9

// The AppleSMC kernel struct (SMCParamStruct) is 80 bytes. The critical detail,
// confirmed against working Apple Silicon implementations, is the explicit
// `padding: UInt16` between `keyInfo` and `result` — without it the struct is
// 76 bytes and the kernel rejects the call with kIOReturnBadArgument.
private struct SMCVersion {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

private struct SMCPLimitData {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

private struct SMCKeyInfoData {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
}

private struct SMCParamStruct {
    var key: UInt32 = 0
    var vers = SMCVersion()
    var pLimitData = SMCPLimitData()
    var keyInfo = SMCKeyInfoData()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
        (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
         0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}

struct SMCValue {
    let dataType: UInt32
    let size: UInt32
    let bytes: [UInt8]

    var typeString: String { fourCCString(dataType) }

    var asFloat: Float? {
        switch typeString {
        case "flt ":
            guard size >= 4 else { return nil }
            return Float(bitPattern: UInt32(bytes[0]) | UInt32(bytes[1]) << 8
                | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24)
        case "fpe2":
            guard size >= 2 else { return nil }
            return Float(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4.0
        case "ui8 ":
            return Float(bytes[0])
        case "ui16":
            guard size >= 2 else { return nil }
            return Float(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        default:
            return asUInt32.map { Float($0) }
        }
    }

    var asUInt32: UInt32? {
        switch typeString {
        case "ui8 ": return UInt32(bytes[0])
        case "ui16":
            guard size >= 2 else { return nil }
            return UInt32(bytes[0]) << 8 | UInt32(bytes[1])
        case "ui32":
            guard size >= 4 else { return nil }
            return UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16
                | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        default: return nil
        }
    }
}

func fourCC(_ s: String) -> UInt32 {
    let b = Array(s.utf8)
    precondition(b.count == 4, "SMC key must be 4 chars: \(s)")
    return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
}

func fourCCString(_ v: UInt32) -> String {
    let b: [UInt8] = [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff),
                      UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]
    return String(bytes: b, encoding: .ascii) ?? ""
}

func isRoot() -> Bool { geteuid() == 0 }

final class SMC {
    private var conn: io_connect_t = 0

    init() throws {
        let matching = IOServiceMatching("AppleSMC")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { throw SMCError.serviceNotFound }
        defer { IOObjectRelease(service) }
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard kr == kIOReturnSuccess else { throw SMCError.openFailed(kr) }
    }

    deinit {
        if conn != 0 { IOServiceClose(conn) }
    }

    // One struct call: send and receive an SMCParamStruct.
    private func call(_ input: inout SMCParamStruct) throws -> SMCParamStruct {
        var output = SMCParamStruct()
        var outSize = MemoryLayout<SMCParamStruct>.stride
        let inSize = MemoryLayout<SMCParamStruct>.stride
        let kr = IOConnectCallStructMethod(conn, kSMCHandleYPCEvent,
                                           &input, inSize, &output, &outSize)
        if kr == kIOReturnNotPrivileged { throw SMCError.notPrivileged }
        guard kr == kIOReturnSuccess else { throw SMCError.callFailed(kr) }
        return output
    }

    private struct KeyInfo {
        let dataSize: UInt32
        let dataType: UInt32
    }

    private func keyInfo(_ key: UInt32) throws -> KeyInfo {
        var input = SMCParamStruct()
        input.key = key
        input.data8 = cmdReadKeyInfo
        let out = try call(&input)
        if out.result == 0x84 { throw SMCError.keyNotFound(fourCCString(key)) }
        guard out.result == 0 else { throw SMCError.badData }
        return KeyInfo(dataSize: out.keyInfo.dataSize, dataType: out.keyInfo.dataType)
    }

    func exists(_ key: String) -> Bool {
        (try? keyInfo(fourCC(key))) != nil
    }

    func read(_ key: String) throws -> SMCValue {
        let k = fourCC(key)
        let info = try keyInfo(k)
        var input = SMCParamStruct()
        input.key = k
        input.keyInfo.dataSize = info.dataSize
        input.data8 = cmdReadBytes
        let out = try call(&input)
        if out.result == 0x84 { throw SMCError.keyNotFound(key) }
        guard out.result == 0 else { throw SMCError.badData }
        let all = tupleToArray(out.bytes)
        let n = Int(min(info.dataSize, 32))
        return SMCValue(dataType: info.dataType, size: info.dataSize,
                        bytes: Array(all.prefix(n)))
    }

    func write(_ key: String, _ data: [UInt8]) throws {
        let k = fourCC(key)
        let info = try keyInfo(k)
        var input = SMCParamStruct()
        input.key = k
        input.keyInfo.dataSize = info.dataSize
        input.keyInfo.dataType = info.dataType
        input.data8 = cmdWriteBytes
        var buf = data
        if buf.count < 32 { buf.append(contentsOf: repeatElement(0, count: 32 - buf.count)) }
        input.bytes = arrayToTuple(buf)
        let out = try call(&input)
        guard out.result == 0 else { throw SMCError.badData }
    }

    // Encode an RPM target according to the key's native SMC type.
    func encodeRPM(_ key: String, _ rpm: Float) throws -> [UInt8] {
        let info = try keyInfo(fourCC(key))
        return try encodeRPMBytes(dataType: fourCCString(info.dataType), rpm: rpm)
    }
}

// Pure RPM encoder, split out from SMC so it can be unit-tested without hardware.
func encodeRPMBytes(dataType: String, rpm: Float) throws -> [UInt8] {
    switch dataType {
    case "flt ":
        let bits = rpm.bitPattern
        return [UInt8(bits & 0xff), UInt8(bits >> 8 & 0xff),
                UInt8(bits >> 16 & 0xff), UInt8(bits >> 24 & 0xff)]
    case "fpe2":
        let v = UInt16((max(0, min(rpm, 16383)) * 4).rounded())
        return [UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]
    default:
        throw SMCError.badData
    }
}

private func tupleToArray(
    _ t: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
          UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
          UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
          UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
) -> [UInt8] {
    [t.0, t.1, t.2, t.3, t.4, t.5, t.6, t.7,
     t.8, t.9, t.10, t.11, t.12, t.13, t.14, t.15,
     t.16, t.17, t.18, t.19, t.20, t.21, t.22, t.23,
     t.24, t.25, t.26, t.27, t.28, t.29, t.30, t.31]
}

private func arrayToTuple(
    _ a: [UInt8]
) -> (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
      UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
      UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
      UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) {
    (a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7],
     a[8], a[9], a[10], a[11], a[12], a[13], a[14], a[15],
     a[16], a[17], a[18], a[19], a[20], a[21], a[22], a[23],
     a[24], a[25], a[26], a[27], a[28], a[29], a[30], a[31])
}

