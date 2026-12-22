import XCTest
@testable import MDPEngine

/// ROADMAP §3.2 test vektörü. protocol/test/test_protocol.c ile AYNI baytlar.
final class ProtocolTests: XCTestCase {
    static let vectorHex = "02 01 02 01 40 e2 01 00 bb fe 2c 03 18 2e 48 63 03 05 68 00"

    var vector: [UInt8] { Hex.decode(Self.vectorHex)! }

    func testVersionMatchesHeader() {
        XCTAssertEqual(MDPProtocol.version, 2)
    }

    func testDecodeVector() throws {
        let t = try Telemetry.decode(vector)
        XCTAssertEqual(t.type, .periodic)
        XCTAssertEqual(t.seq, 0x0102)
        XCTAssertEqual(t.robotTimeMs, 123_456)
        XCTAssertEqual(t.tiltCdeg, -325)
        XCTAssertEqual(t.tiltDeg, -3.25, accuracy: 1e-9)
        XCTAssertEqual(t.tiltPeakCdeg, 812)
        XCTAssertEqual(t.batteryMv, 11_800)
        XCTAssertEqual(t.batteryPercent, 72)
        XCTAssertEqual(t.flags.rawValue, 0x63)
        XCTAssertTrue(t.flags.isSuperset(of: [.charging, .motorsOn, .dock5V, .gloveLink]))
        XCTAssertFalse(t.flags.contains(.tipCutoff))
        XCTAssertTrue(t.isCharging)
        XCTAssertTrue(t.isDockPowered)
        XCTAssertEqual(t.mode, .docked)
        XCTAssertEqual(t.fault, RobotFault.none)
        XCTAssertEqual(t.lastCmd, .stop)
        XCTAssertEqual(t.odomCm, 104)
    }

    func testEncodeVector() {
        let t = Telemetry(type: .periodic, seq: 0x0102, robotTimeMs: 123_456, tiltCdeg: -325, tiltPeakCdeg: 812,
                          batteryMv: 11_800, batteryPct: 72, flags: TelemetryFlags(rawValue: 0x63),
                          mode: .docked, fault: .none, lastCmd: .stop, odomCm: 104)
        XCTAssertEqual(Hex.encode(t.encode()), Self.vectorHex)
    }

    func testRoundTrip() throws {
        let t = try Telemetry.decode(vector)
        XCTAssertEqual(t.encode(), vector)
    }

    func testWrongLength() {
        XCTAssertThrowsError(try Telemetry.decode(Array(vector.prefix(19)))) { e in
            XCTAssertEqual(e as? ProtocolError, .wrongLength(19))
        }
    }

    func testVersionMismatch() {
        var b = vector
        b[0] = 1
        XCTAssertThrowsError(try Telemetry.decode(b)) { e in
            XCTAssertEqual(e as? ProtocolError, .versionMismatch(1))
        }
    }

    func testModeFaultNibbles() throws {
        var t = try Telemetry.decode(vector)
        t.modeRaw = RobotMode.docking.rawValue
        t.faultRaw = RobotFault.gloveLost.rawValue
        XCTAssertEqual(t.encode()[16], 0x42)
        let back = try Telemetry.decode(t.encode())
        XCTAssertEqual(back.mode, .docking)
        XCTAssertEqual(back.fault, .gloveLost)
    }

    func testUnknownBatteryPercent() throws {
        var b = vector
        b[14] = 255
        XCTAssertNil(try Telemetry.decode(b).batteryPercent)
    }

    func testUnknownModeKeptRaw() throws {
        var b = vector
        b[16] = 0x0E   // mod 14: henüz tanımsız
        let t = try Telemetry.decode(b)
        XCTAssertNil(t.mode)
        XCTAssertEqual(t.modeRaw, 14)
    }

    // Komut paketi — C testindeki beklenen baytlarla aynı
    func testCommandEncode() {
        XCTAssertEqual(CommandPacket(seq: 0xBEEF, command: .left).encode(), [0xA5, 0x02, 0xEF, 0xBE, 0x03])
    }

    func testCommandDecode() throws {
        let c = try CommandPacket.decode([0xA5, 0x02, 0xEF, 0xBE, 0x03])
        XCTAssertEqual(c, CommandPacket(seq: 0xBEEF, command: .left))
        XCTAssertThrowsError(try CommandPacket.decode([0x00, 0x02, 0xEF, 0xBE, 0x03]))
        XCTAssertThrowsError(try CommandPacket.decode([0xA5, 0x02, 0xEF, 0xBE, 0x07]))
    }
}
