// Protocol.swift — protocol/protocol.h dosyasının birebir Swift karşılığı.
// KURAL: protocol.h değişirse bu dosya AYNI COMMIT'te değişir; PROTO_VER ikisinde de aynı olmalı.
// Tüm çok baytlı alanlar little-endian.

public enum MDPProtocol {
    public static let version: UInt8 = 2

    public static let serviceUUID = "b3a1f000-6c2e-4d1a-9f3e-2a7c5d0e1b40"
    public static let telemetryUUID = "b3a1f001-6c2e-4d1a-9f3e-2a7c5d0e1b40"
    public static let namePrefix = "MDP-ROBOT-"
    public static let telemetryPeriodMs = 1000

    public static let telemetryLength = 20
    public static let commandLength = 5
    public static let commandMagic: UInt8 = 0xA5
}

public enum PacketType: UInt8, Sendable {
    case periodic = 1
    case chargeEvent = 2
    case modeEvent = 3
}

public enum RobotMode: UInt8, Sendable {
    case boot = 0
    case balance = 1
    case docking = 2
    case docked = 3
    case stopped = 4
}

public enum RobotFault: UInt8, Sendable {
    case none = 0
    case irNotFound = 1
    case batteryLow = 2
    case tiltCutoff = 3
    case gloveLost = 4
}

public enum GloveCommand: UInt8, Sendable {
    case none = 0
    case forward = 1
    case backward = 2
    case left = 3
    case right = 4
    case stop = 5
    case dock = 6
}

public struct TelemetryFlags: OptionSet, Sendable, Equatable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let charging = TelemetryFlags(rawValue: 1 << 0)   // CHG/STAT çıkışı
    public static let motorsOn = TelemetryFlags(rawValue: 1 << 1)
    public static let tipCutoff = TelemetryFlags(rawValue: 1 << 2)
    public static let dock5V = TelemetryFlags(rawValue: 1 << 5)     // istasyondan enerji
    public static let gloveLink = TelemetryFlags(rawValue: 1 << 6)
}

public enum ProtocolError: Error, Equatable {
    case wrongLength(Int)
    case versionMismatch(UInt8)
    case badMagic
    case unknownValue(field: String, value: UInt8)
}

/// Robot -> telefon telemetri paketi (20 bayt).
/// Bilinmeyen tip/mod/arıza/komut değerleri ham olarak saklanır ki ileride eklenen kodlar paketi düşürmesin.
public struct Telemetry: Equatable, Sendable {
    public var typeRaw: UInt8
    public var seq: UInt16
    public var robotTimeMs: UInt32
    public var tiltCdeg: Int16
    public var tiltPeakCdeg: Int16
    public var batteryMv: UInt16
    public var batteryPct: UInt8          // 255 = bilinmiyor
    public var flags: TelemetryFlags
    public var modeRaw: UInt8             // 0...15
    public var faultRaw: UInt8            // 0...15
    public var lastCmdRaw: UInt8
    public var odomCm: Int16              // yalnız rapor çapraz kontrolü, kararda KULLANILMAZ

    public init(type: PacketType = .periodic, seq: UInt16 = 0, robotTimeMs: UInt32 = 0,
                tiltCdeg: Int16 = 0, tiltPeakCdeg: Int16 = 0, batteryMv: UInt16 = 0,
                batteryPct: UInt8 = 255, flags: TelemetryFlags = [], mode: RobotMode = .boot,
                fault: RobotFault = .none, lastCmd: GloveCommand = .none, odomCm: Int16 = 0) {
        self.typeRaw = type.rawValue
        self.seq = seq
        self.robotTimeMs = robotTimeMs
        self.tiltCdeg = tiltCdeg
        self.tiltPeakCdeg = tiltPeakCdeg
        self.batteryMv = batteryMv
        self.batteryPct = batteryPct
        self.flags = flags
        self.modeRaw = mode.rawValue
        self.faultRaw = fault.rawValue
        self.lastCmdRaw = lastCmd.rawValue
        self.odomCm = odomCm
    }

    // Kolay erişim
    public var type: PacketType? { PacketType(rawValue: typeRaw) }
    public var mode: RobotMode? { RobotMode(rawValue: modeRaw) }
    public var fault: RobotFault? { RobotFault(rawValue: faultRaw) }
    public var lastCmd: GloveCommand? { GloveCommand(rawValue: lastCmdRaw) }
    public var tiltDeg: Double { Double(tiltCdeg) / 100 }
    public var tiltPeakDeg: Double { Double(tiltPeakCdeg) / 100 }
    public var batteryPercent: Int? { batteryPct == 255 ? nil : Int(batteryPct) }
    public var isCharging: Bool { flags.contains(.charging) }
    public var isDockPowered: Bool { flags.contains(.dock5V) }

    public static func decode(_ bytes: [UInt8]) throws -> Telemetry {
        guard bytes.count == MDPProtocol.telemetryLength else { throw ProtocolError.wrongLength(bytes.count) }
        guard bytes[0] == MDPProtocol.version else { throw ProtocolError.versionMismatch(bytes[0]) }
        var t = Telemetry()
        t.typeRaw = bytes[1]
        t.seq = LE.u16(bytes, 2)
        t.robotTimeMs = LE.u32(bytes, 4)
        t.tiltCdeg = Int16(bitPattern: LE.u16(bytes, 8))
        t.tiltPeakCdeg = Int16(bitPattern: LE.u16(bytes, 10))
        t.batteryMv = LE.u16(bytes, 12)
        t.batteryPct = bytes[14]
        t.flags = TelemetryFlags(rawValue: bytes[15])
        t.modeRaw = bytes[16] & 0x0F
        t.faultRaw = (bytes[16] >> 4) & 0x0F
        t.lastCmdRaw = bytes[17]
        t.odomCm = Int16(bitPattern: LE.u16(bytes, 18))
        return t
    }

    public func encode() -> [UInt8] {
        var b = [UInt8](repeating: 0, count: MDPProtocol.telemetryLength)
        b[0] = MDPProtocol.version
        b[1] = typeRaw
        LE.put16(&b, 2, seq)
        LE.put32(&b, 4, robotTimeMs)
        LE.put16(&b, 8, UInt16(bitPattern: tiltCdeg))
        LE.put16(&b, 10, UInt16(bitPattern: tiltPeakCdeg))
        LE.put16(&b, 12, batteryMv)
        b[14] = batteryPct
        b[15] = flags.rawValue
        b[16] = (modeRaw & 0x0F) | ((faultRaw & 0x0F) << 4)
        b[17] = lastCmdRaw
        LE.put16(&b, 18, UInt16(bitPattern: odomCm))
        return b
    }
}

/// Eldiven -> robot komut paketi (ESP-NOW, 5 bayt). Uygulama bunu GÖNDERMEZ; yalnız test/mock için.
public struct CommandPacket: Equatable, Sendable {
    public var seq: UInt16
    public var command: GloveCommand

    public init(seq: UInt16, command: GloveCommand) {
        self.seq = seq
        self.command = command
    }

    public static func decode(_ bytes: [UInt8]) throws -> CommandPacket {
        guard bytes.count == MDPProtocol.commandLength else { throw ProtocolError.wrongLength(bytes.count) }
        guard bytes[0] == MDPProtocol.commandMagic, bytes[1] == MDPProtocol.version else { throw ProtocolError.badMagic }
        guard let cmd = GloveCommand(rawValue: bytes[4]) else {
            throw ProtocolError.unknownValue(field: "cmd", value: bytes[4])
        }
        return CommandPacket(seq: LE.u16(bytes, 2), command: cmd)
    }

    public func encode() -> [UInt8] {
        var b: [UInt8] = [MDPProtocol.commandMagic, MDPProtocol.version, 0, 0, command.rawValue]
        LE.put16(&b, 2, seq)
        return b
    }
}

/// Little-endian yardımcıları.
enum LE {
    static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | (UInt16(b[i + 1]) << 8) }
    static func u32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(u16(b, i)) | (UInt32(u16(b, i + 2)) << 16) }
    static func put16(_ b: inout [UInt8], _ i: Int, _ v: UInt16) {
        b[i] = UInt8(truncatingIfNeeded: v)
        b[i + 1] = UInt8(truncatingIfNeeded: v >> 8)
    }
    static func put32(_ b: inout [UInt8], _ i: Int, _ v: UInt32) {
        put16(&b, i, UInt16(truncatingIfNeeded: v))
        put16(&b, i + 2, UInt16(truncatingIfNeeded: v >> 16))
    }
}

/// Hex yardımcıları (test ve log için).
public enum Hex {
    public static func encode(_ bytes: [UInt8]) -> String {
        bytes.map { b in
            let s = String(b, radix: 16)
            return s.count == 1 ? "0" + s : s
        }.joined(separator: " ")
    }

    public static func decode(_ s: String) -> [UInt8]? {
        let parts = s.split(whereSeparator: { $0 == " " })
        var out: [UInt8] = []
        for p in parts {
            guard let v = UInt8(p, radix: 16) else { return nil }
            out.append(v)
        }
        return out
    }
}
