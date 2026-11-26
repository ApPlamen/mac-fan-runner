import Testing
@testable import fan_run

@Suite struct ScaleRPMTests {
    // Using the M2 Pro's real fan range as a representative case.
    let fanMin: Float = 1350
    let fanMax: Float = 5349

    @Test func hundredPercentIsMax() {
        #expect(scaleRPM(percent: 100, min: fanMin, max: fanMax) == fanMax)
    }

    @Test func zeroPercentIsMin() {
        #expect(scaleRPM(percent: 0, min: fanMin, max: fanMax) == fanMin)
    }

    @Test func fiftyPercentIsMidpoint() {
        let expected = fanMin + 0.5 * (fanMax - fanMin)
        #expect(abs(scaleRPM(percent: 50, min: fanMin, max: fanMax) - expected) < 0.001)
    }

    @Test func fortyPercentMatchesObservedHardware() {
        // Verified against real hardware: 40% -> ~2950 RPM on the left fan.
        let rpm = scaleRPM(percent: 40, min: fanMin, max: fanMax)
        #expect(abs(rpm - 2949.6) < 1.0)
    }

    @Test func aboveHundredClampsToMax() {
        #expect(scaleRPM(percent: 150, min: fanMin, max: fanMax) == fanMax)
    }

    @Test func belowZeroClampsToMin() {
        #expect(scaleRPM(percent: -20, min: fanMin, max: fanMax) == fanMin)
    }

    @Test func fractionalPercent() {
        let rpm = scaleRPM(percent: 12.5, min: 0, max: 8000)
        #expect(abs(rpm - 1000) < 0.001)
    }

    @Test func equalMinMaxAlwaysReturnsThatValue() {
        #expect(scaleRPM(percent: 73, min: 3000, max: 3000) == 3000)
    }

    @Test func highMinLowMaxYieldsDescendingRange() {
        // Defensive: if min > max somehow, the linear formula still interpolates.
        // 0% -> min, 100% -> max (even if max < min).
        #expect(scaleRPM(percent: 0, min: 5000, max: 1000) == 5000)
        #expect(scaleRPM(percent: 100, min: 5000, max: 1000) == 1000)
    }

    @Test func oneAndNinetyNinePercent() {
        let min: Float = 1000, max: Float = 6000
        #expect(scaleRPM(percent: 1, min: min, max: max) == min + 0.01 * (max - min))
        #expect(scaleRPM(percent: 99, min: min, max: max) == min + 0.99 * (max - min))
    }
}

@Suite struct FanKeyTests {
    @Test func keyFormatting() {
        #expect(fanKey(0, "Tg") == "F0Tg")
        #expect(fanKey(1, "Mn") == "F1Mn")
        #expect(fanKey(0, "Md") == "F0Md")
        #expect(fanKey(2, "Ac") == "F2Ac")
    }
}

@Suite struct DefaultFanNameTests {
    @Test func twoFansAreLeftAndRight() {
        #expect(defaultFanName(index: 0, count: 2) == "Left Fan")
        #expect(defaultFanName(index: 1, count: 2) == "Right Fan")
    }

    @Test func singleFanIsNumbered() {
        #expect(defaultFanName(index: 0, count: 1) == "Fan 1")
    }

    @Test func threeFansAreNumberedOneBased() {
        #expect(defaultFanName(index: 0, count: 3) == "Fan 1")
        #expect(defaultFanName(index: 2, count: 3) == "Fan 3")
    }
}

@Suite struct DecodeFanNameTests {
    // FNID payload: name starts at byte 4, NUL-terminated, ASCII.
    private func payload(_ name: String) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 16)
        for (i, b) in Array(name.utf8).enumerated() where 4 + i < 16 {
            bytes[4 + i] = b
        }
        return bytes
    }

    @Test func decodesSimpleName() {
        #expect(decodeFanName(payload("Left")) == "Left")
    }

    @Test func stopsAtNulTerminator() {
        var bytes = payload("Fan")
        bytes[8] = 0        // terminate after "Fan"
        bytes[9] = 0x58     // stray byte after NUL should be ignored
        #expect(decodeFanName(bytes) == "Fan")
    }

    @Test func trimsWhitespace() {
        #expect(decodeFanName(payload("Fan ")) == "Fan")
    }

    @Test func emptyNameReturnsNil() {
        #expect(decodeFanName(payload("")) == nil)
    }

    @Test func tooShortReturnsNil() {
        #expect(decodeFanName([0, 1, 2, 3]) == nil)
    }

    @Test func filtersNonAlphanumeric() {
        // Control bytes are dropped; letters and spaces survive.
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes[4] = 0x46  // F
        bytes[5] = 0x01  // control char, filtered out
        bytes[6] = 0x61  // a
        bytes[7] = 0x6E  // n
        #expect(decodeFanName(bytes) == "Fan")
    }
}

@Suite struct FourCCTests {
    @Test func roundTrip() {
        for key in ["F0Tg", "FNum", "F0Md", "FS! ", "#KEY", "TC0P"] {
            #expect(fourCCString(fourCC(key)) == key)
        }
    }

    @Test func knownEncoding() {
        // 'F' 0x46, '0' 0x30, 'T' 0x54, 'g' 0x67
        #expect(fourCC("F0Tg") == 0x4630_5467)
    }

    @Test func decodeKnownValue() {
        #expect(fourCCString(0x464E_756D) == "FNum")
    }
}

@Suite struct SMCValueTests {
    @Test func ui8() {
        let v = SMCValue(dataType: fourCC("ui8 "), size: 1, bytes: [2])
        #expect(v.asUInt32 == 2)
        #expect(v.asFloat == 2.0)
    }

    @Test func ui16BigEndian() {
        let v = SMCValue(dataType: fourCC("ui16"), size: 2, bytes: [0x01, 0x00])
        #expect(v.asUInt32 == 256)
        #expect(v.asFloat == 256.0)
    }

    @Test func ui32BigEndian() {
        let v = SMCValue(dataType: fourCC("ui32"), size: 4, bytes: [0, 0, 0x09, 0x3A])
        #expect(v.asUInt32 == 2362)
        #expect(v.asFloat == 2362.0)
    }

    @Test func floatLittleEndian() {
        // 1350.0f == 0x44A8C000, little-endian on the wire: 00 C0 A8 44
        let v = SMCValue(dataType: fourCC("flt "), size: 4, bytes: [0x00, 0xC0, 0xA8, 0x44])
        #expect(v.asFloat == 1350.0)
        #expect(v.asUInt32 == nil)  // flt has no integer interpretation
    }

    @Test func fpe2() {
        // fpe2 is a big-endian u16 divided by 4.
        let v = SMCValue(dataType: fourCC("fpe2"), size: 2, bytes: [0x10, 0x00])
        #expect(v.asFloat == Float(0x1000) / 4.0)
    }

    @Test func floatTooShortReturnsNil() {
        let v = SMCValue(dataType: fourCC("flt "), size: 2, bytes: [0x00, 0xC0])
        #expect(v.asFloat == nil)
    }

    @Test func typeString() {
        let v = SMCValue(dataType: fourCC("flt "), size: 4, bytes: [0, 0, 0, 0])
        #expect(v.typeString == "flt ")
    }

    @Test func ui32MaxValue() {
        let v = SMCValue(dataType: fourCC("ui32"), size: 4, bytes: [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(v.asUInt32 == 4_294_967_295)
    }

    @Test func ui32TooShortReturnsNil() {
        let v = SMCValue(dataType: fourCC("ui32"), size: 3, bytes: [0, 0, 0x09])
        #expect(v.asUInt32 == nil)
    }

    @Test func ui16TooShortReturnsNil() {
        let v = SMCValue(dataType: fourCC("ui16"), size: 1, bytes: [0x01])
        #expect(v.asUInt32 == nil)
        #expect(v.asFloat == nil)
    }

    @Test func fpe2Zero() {
        let v = SMCValue(dataType: fourCC("fpe2"), size: 2, bytes: [0x00, 0x00])
        #expect(v.asFloat == 0.0)
    }

    @Test func fpe2TooShortReturnsNil() {
        let v = SMCValue(dataType: fourCC("fpe2"), size: 1, bytes: [0x10])
        #expect(v.asFloat == nil)
    }

    @Test func floatZero() {
        let v = SMCValue(dataType: fourCC("flt "), size: 4, bytes: [0, 0, 0, 0])
        #expect(v.asFloat == 0.0)
    }

    @Test func unknownTypeReturnsNil() {
        // An unrecognized type has no numeric interpretation.
        let v = SMCValue(dataType: fourCC("xxxx"), size: 4, bytes: [0, 0, 0, 0x05])
        #expect(v.asFloat == nil)
        #expect(v.asUInt32 == nil)
    }
}

@Suite struct EncodeRPMTests {
    @Test func floatEncodingIsLittleEndian() throws {
        // 1350.0f == 0x44A8C000 -> little-endian bytes 00 C0 A8 44
        let bytes = try encodeRPMBytes(dataType: "flt ", rpm: 1350)
        #expect(bytes == [0x00, 0xC0, 0xA8, 0x44])
    }

    @Test func floatRoundTripsThroughSMCValue() throws {
        let bytes = try encodeRPMBytes(dataType: "flt ", rpm: 3186)
        let v = SMCValue(dataType: fourCC("flt "), size: 4, bytes: bytes)
        #expect(v.asFloat == 3186)
    }

    @Test func fpe2Encoding() throws {
        // fpe2: value * 4, big-endian u16.
        let bytes = try encodeRPMBytes(dataType: "fpe2", rpm: 1000)
        #expect(bytes == [UInt8((4000 >> 8) & 0xff), UInt8(4000 & 0xff)])
    }

    @Test func fpe2ClampsHighValues() throws {
        let bytes = try encodeRPMBytes(dataType: "fpe2", rpm: 999_999)
        // Clamped to 16383 * 4 = 65532 == 0xFFFC
        #expect(bytes == [0xFF, 0xFC])
    }

    @Test func unknownTypeThrows() {
        #expect(throws: (any Error).self) {
            try encodeRPMBytes(dataType: "ui8 ", rpm: 1000)
        }
    }

    @Test func fpe2EncodesZero() throws {
        let bytes = try encodeRPMBytes(dataType: "fpe2", rpm: 0)
        #expect(bytes == [0x00, 0x00])
    }

    @Test func floatEncodesZero() throws {
        let bytes = try encodeRPMBytes(dataType: "flt ", rpm: 0)
        let v = SMCValue(dataType: fourCC("flt "), size: 4, bytes: bytes)
        #expect(v.asFloat == 0)
    }

    @Test func fpe2NegativeClampsToZero() throws {
        // Negative RPM makes no sense; the encoder clamps to 0.
        let bytes = try encodeRPMBytes(dataType: "fpe2", rpm: -500)
        #expect(bytes == [0x00, 0x00])
    }
}

@Suite struct FanTests {
    private func makeFan(min: Float, max: Float) -> Fan {
        Fan(index: 0, name: "Test Fan", min: min, max: max,
            actual: 0, target: 0, mode: .auto, mdKey: "F0Md")
    }

    @Test func percentToRPMUsesFanRange() {
        let fan = makeFan(min: 1458, max: 5777)
        #expect(fan.percentToRPM(100) == 5777)
        #expect(fan.percentToRPM(0) == 1458)
        #expect(fan.percentToRPM(40) == scaleRPM(percent: 40, min: 1458, max: 5777))
    }

    @Test func percentToRPMClamps() {
        let fan = makeFan(min: 1000, max: 6000)
        #expect(fan.percentToRPM(200) == 6000)
        #expect(fan.percentToRPM(-5) == 1000)
    }
}

@Suite struct FanModeTests {
    @Test func rawValuesMatchDisplayStrings() {
        #expect(FanMode.auto.rawValue == "auto")
        #expect(FanMode.manual.rawValue == "manual")
        #expect(FanMode.system.rawValue == "system")
    }
}

@Suite struct ParseCommandTests {
    @Test func emptyThrows() {
        #expect(throws: ParseError.empty) { try parseCommand([]) }
    }

    @Test func status() throws {
        #expect(try parseCommand(["status"]) == .status)
    }

    @Test func helpVariants() throws {
        #expect(try parseCommand(["--help"]) == .help)
        #expect(try parseCommand(["-h"]) == .help)
        #expect(try parseCommand(["help"]) == .help)
    }

    @Test func setAllFans() throws {
        #expect(try parseCommand(["80"]) == .set(percent: 80, fan: nil))
        #expect(try parseCommand(["0"]) == .set(percent: 0, fan: nil))
        #expect(try parseCommand(["100"]) == .set(percent: 100, fan: nil))
    }

    @Test func autoAllFans() throws {
        #expect(try parseCommand(["auto"]) == .auto(fan: nil))
    }

    @Test func fanFlagBeforePercent() throws {
        #expect(try parseCommand(["--fan", "1", "80"]) == .set(percent: 80, fan: 1))
    }

    @Test func fanFlagAfterPercent() throws {
        #expect(try parseCommand(["80", "--fan", "1"]) == .set(percent: 80, fan: 1))
    }

    @Test func shortFanFlag() throws {
        #expect(try parseCommand(["-f", "0", "50"]) == .set(percent: 50, fan: 0))
    }

    @Test func fanFlagEquals() throws {
        #expect(try parseCommand(["--fan=1", "50"]) == .set(percent: 50, fan: 1))
    }

    @Test func autoWithFan() throws {
        #expect(try parseCommand(["auto", "--fan", "0"]) == .auto(fan: 0))
        #expect(try parseCommand(["--fan", "1", "auto"]) == .auto(fan: 1))
    }

    @Test func caseInsensitiveAction() throws {
        #expect(try parseCommand(["AUTO"]) == .auto(fan: nil))
        #expect(try parseCommand(["Status"]) == .status)
    }

    @Test func missingFanValueThrows() {
        #expect(throws: ParseError.missingFanValue) { try parseCommand(["80", "--fan"]) }
    }

    @Test func badFanValueThrows() {
        #expect(throws: ParseError.badFanValue("x")) { try parseCommand(["80", "--fan", "x"]) }
        #expect(throws: ParseError.badFanValue("-1")) { try parseCommand(["80", "--fan", "-1"]) }
    }

    @Test func fanFlagOnlyThrows() {
        // A --fan with no action is not a complete command.
        #expect(throws: ParseError.missingPercent) { try parseCommand(["--fan", "1"]) }
    }

    @Test func badPercentThrows() {
        #expect(throws: ParseError.badPercent("banana")) { try parseCommand(["banana"]) }
    }

    @Test func outOfRangePercentThrows() {
        #expect(throws: ParseError.percentOutOfRange("150")) { try parseCommand(["150"]) }
        #expect(throws: ParseError.percentOutOfRange("-5")) { try parseCommand(["-5"]) }
    }

    @Test func fractionalPercentAccepted() throws {
        #expect(try parseCommand(["33.5"]) == .set(percent: 33.5, fan: nil))
    }

    // --- Edge cases ---

    @Test func extraPositionalRejected() {
        #expect(throws: ParseError.unexpectedArgument("90")) {
            try parseCommand(["80", "90"])
        }
        #expect(throws: ParseError.unexpectedArgument("extra")) {
            try parseCommand(["auto", "extra"])
        }
        #expect(throws: ParseError.unexpectedArgument("junk")) {
            try parseCommand(["status", "junk"])
        }
    }

    @Test func extraPositionalRejectedEvenWithFanFlag() {
        // The --fan flag is consumed, but a second bare token is still extra.
        #expect(throws: ParseError.unexpectedArgument("90")) {
            try parseCommand(["80", "--fan", "0", "90"])
        }
    }

    @Test func repeatedFanFlagLastWins() throws {
        #expect(try parseCommand(["--fan", "0", "--fan", "1", "80"])
                == .set(percent: 80, fan: 1))
    }

    @Test func emptyFanEqualsThrows() {
        #expect(throws: ParseError.badFanValue("")) { try parseCommand(["--fan=", "80"]) }
    }

    @Test func helpWinsOverFanFlag() throws {
        // --help is an action token; a stray --fan is consumed but ignored.
        #expect(try parseCommand(["--fan", "0", "--help"]) == .help)
    }

    @Test func boundaryPercentsAccepted() throws {
        #expect(try parseCommand(["0"]) == .set(percent: 0, fan: nil))
        #expect(try parseCommand(["100"]) == .set(percent: 100, fan: nil))
    }

    @Test func justOverHundredRejected() {
        #expect(throws: ParseError.percentOutOfRange("100.0001")) {
            try parseCommand(["100.0001"])
        }
    }

    @Test func nanPercentRejected() {
        // Double("nan") parses, but must not slip through the range check.
        #expect(throws: ParseError.percentOutOfRange("nan")) { try parseCommand(["nan"]) }
    }

    @Test func infinityPercentRejected() {
        #expect(throws: ParseError.percentOutOfRange("inf")) { try parseCommand(["inf"]) }
    }

    @Test func largeFanIndexParses() throws {
        // Parsing does not know how many fans exist; large indices are accepted
        // here and rejected later at selection time.
        #expect(try parseCommand(["50", "--fan", "99"]) == .set(percent: 50, fan: 99))
    }
}

