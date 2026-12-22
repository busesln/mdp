// FakeRobot.swift — Robot olmadan sentetik telemetri üretir (ROADMAP §3.4, "FakeSource").
// Deterministiktir: aynı senaryo + aynı seed -> aynı paketler. Böylece testler tekrarlanabilir.
// Uygulama katmanı bunu bir zamanlayıcıyla sürer; BLE kaynağıyla aynı paket akışını verir.

import Foundation

/// Robotun belirli bir andaki "fiziksel" durumu. nil dönen senaryo anı = robot susuyor (paket yok).
public struct FakeRobotState: Equatable, Sendable {
    public var tiltDeg: Double
    public var flags: TelemetryFlags
    public var mode: RobotMode
    public var fault: RobotFault
    public var batteryMv: UInt16
    public var batteryPct: UInt8
    public var lastCmd: GloveCommand
    public var odomCm: Int16

    public init(tiltDeg: Double = 0, flags: TelemetryFlags = [.motorsOn, .gloveLink], mode: RobotMode = .balance,
                fault: RobotFault = .none, batteryMv: UInt16 = 11_800, batteryPct: UInt8 = 72,
                lastCmd: GloveCommand = .none, odomCm: Int16 = 0) {
        self.tiltDeg = tiltDeg
        self.flags = flags
        self.mode = mode
        self.fault = fault
        self.batteryMv = batteryMv
        self.batteryPct = batteryPct
        self.lastCmd = lastCmd
        self.odomCm = odomCm
    }
}

public enum FakeScenario: String, CaseIterable, Sendable {
    /// Dengede bekler; ±0.5° küçük salınım.
    case staticBalance
    /// 10 s denge, sonra +10° itme ve toparlanma (recovery).
    case pushRecovery
    /// 5 s sonra devrilir: eğim kesmesi, motorlar kapanır.
    case tipOver
    /// Glove ile ~1 m ileri (odometri artar), dur.
    case guidance
    /// Yerleşme -> t=8 s dock_5v -> t=10 s chg (≤5 s kuralını geçer).
    case dockAndCharge
    /// İstasyonda şarj; t=10 s çekilir (chg+dock düşer), t=16 s geri konur.
    case pullAway
    /// Dengede; t=5..8 s arası 3 s susar (bağlantı kopması testi).
    case silence3s

    /// Senaryonun t saniyesindeki durumu. nil = paket yok.
    func state(at t: Double, noise: Double) -> FakeRobotState? {
        var s = FakeRobotState()
        s.tiltDeg = noise * 0.5
        switch self {
        case .staticBalance:
            return s

        case .pushRecovery:
            if t >= 10 && t < 14 {
                // 10° itme, ~3 s içinde üstel sönüm
                let dt = t - 10
                s.tiltDeg = 10 * expDecay(dt, tau: 0.8) + noise * 0.3
            }
            return s

        case .tipOver:
            if t >= 5 {
                let dt = t - 5
                s.tiltDeg = min(80, 5 + dt * 60)
                if s.tiltDeg >= 30 {
                    s.flags = [.tipCutoff, .gloveLink]
                    s.mode = .stopped
                    s.fault = .tiltCutoff
                }
            }
            return s

        case .guidance:
            // 2..6 s: ileri ~25 cm/s, öne ~3° eğik; sonra dur.
            if t < 2 {
                s.lastCmd = .none
            } else if t < 6 {
                s.lastCmd = .forward
                s.tiltDeg = 3 + noise * 0.4
                s.odomCm = Int16(((t - 2) * 25).rounded())
            } else {
                s.lastCmd = .stop
                s.odomCm = 100
            }
            return s

        case .dockAndCharge:
            s.mode = t < 8 ? .docking : .docked
            s.lastCmd = .dock
            if t >= 8 {
                s.flags.insert(.dock5V)
                s.tiltDeg = 4 + noise * 0.1        // istasyona yaslanma
            }
            if t >= 10 {
                s.flags.insert(.charging)
                s.flags.remove(.motorsOn)          // şartname: stabil olunca motorlar durur
            }
            return s

        case .pullAway:
            let docked = t < 10 || t >= 16
            if docked {
                s.mode = .docked
                s.flags = [.dock5V, .charging, .gloveLink]
                s.tiltDeg = 4 + noise * 0.1
            } else {
                s.mode = .balance
            }
            return s

        case .silence3s:
            return (t >= 5 && t < 8) ? nil : s
        }
    }
}

/// Senaryoyu zamanla ilerleten sahte robot. `advance(to:)` çağrıldıkça, o ana kadar
/// gönderilmiş olması gereken paketleri (periyodik + olay) sırayla döndürür.
public struct FakeRobot: Sendable {
    public let scenario: FakeScenario
    public private(set) var now: Double = 0

    private var seq: UInt16 = 0
    private var nextPeriodic: Double = 0
    private var lastFlags: TelemetryFlags?
    private var lastModeFault: UInt8?
    private var peakAbsCdeg: Int16 = 0
    private var rng: SplitMix64
    /// Olay tespiti için örnekleme adımı (gerçek firmware'de kesme/döngü hızı gibi).
    private let step = 0.05

    public init(scenario: FakeScenario, seed: UInt64 = 1) {
        self.scenario = scenario
        self.rng = SplitMix64(seed: seed)
    }

    public mutating func advance(to t: Double) -> [Telemetry] {
        var out: [Telemetry] = []
        while now + step <= t + 1e-9 {
            now += step
            let n = rng.nextSignedUnit()
            guard let st = scenario.state(at: now, noise: n) else {
                // susma: periyodik zamanlayıcı ilerler ama paket çıkmaz
                if now >= nextPeriodic { nextPeriodic += Double(MDPProtocol.telemetryPeriodMs) / 1000 }
                continue
            }
            let tilt = Int16((st.tiltDeg * 100).rounded())
            if abs(Int(tilt)) > abs(Int(peakAbsCdeg)) { peakAbsCdeg = tilt }

            let modeFault = (st.mode.rawValue & 0x0F) | ((st.fault.rawValue & 0x0F) << 4)
            let chargeBits: TelemetryFlags = [.charging, .dock5V]
            var type: PacketType?
            if let lf = lastFlags, lf.intersection(chargeBits) != st.flags.intersection(chargeBits) {
                type = .chargeEvent
            } else if let lm = lastModeFault, lm != modeFault {
                type = .modeEvent
            }
            if type == nil && now + 1e-9 >= nextPeriodic {
                type = .periodic
            }
            if now + 1e-9 >= nextPeriodic {
                nextPeriodic += Double(MDPProtocol.telemetryPeriodMs) / 1000
            }
            lastFlags = st.flags
            lastModeFault = modeFault

            if let type {
                out.append(Telemetry(type: type, seq: seq, robotTimeMs: UInt32((now * 1000).rounded()),
                                     tiltCdeg: tilt, tiltPeakCdeg: peakAbsCdeg, batteryMv: st.batteryMv,
                                     batteryPct: st.batteryPct, flags: st.flags, mode: st.mode,
                                     fault: st.fault, lastCmd: st.lastCmd, odomCm: st.odomCm))
                seq &+= 1
                peakAbsCdeg = 0
            }
        }
        return out
    }
}

private func expDecay(_ t: Double, tau: Double) -> Double { exp(-t / tau) }

/// Küçük, platformdan bağımsız deterministik RNG.
struct SplitMix64: Sendable {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// [-1, 1)
    mutating func nextSignedUnit() -> Double {
        Double(next() >> 11) / Double(1 << 53) * 2 - 1
    }
}
