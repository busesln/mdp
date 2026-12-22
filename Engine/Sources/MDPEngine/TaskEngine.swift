// TaskEngine.swift — görev kuralları ve otomatik PASS/FAIL (şartname §5.2, C4.3; ROADMAP §4).
//
// Zaman: t = "Start Test"ten itibaren saniye (telefonun monoton saati). Karar YALNIZ telefonun ölçtüklerinden
// verilir: mesafe/konum kameradan (§7 m.5); şarj/eğim robot telemetrisinden (§5.2: "robottan alınan").
// Robot odometrisi (odom_cm) kararda kullanılmaz, yalnız raporda çapraz kontrol olarak saklanır.
//
// Yorumlar (danışmana sorulacak, ROADMAP §7) — hepsi TaskRules'ta tek yerde:
//  - "±2 s tolerans": statik dengede ölçülen süre ≥ 30 − 2 s ise geçer.
//  - Şarj gecikmesi dock_5v yükselen kenarından ölçülür; dock_5v hiç gelmezse kamerada "robot istasyonda
//    ve durağan" anı referans alınır (raporda belirtilir).
//  - Yaklaşma bölgesi: istasyon marker'ına ≤ 30 cm (90° sektör kontrolü kamera ile yapılamıyor; jüri yerleştirir).

import Foundation

public enum TaskKind: String, CaseIterable, Codable, Sendable {
    case staticBalance   // Modül A
    case guidance        // Modül B
    case charging        // Modül C
    case integrated      // Modül E / C5
}

public enum GuidanceDirection: String, CaseIterable, Codable, Sendable {
    case forward, backward
}

public enum EndReason: String, Codable, Sendable {
    case manual      // kullanıcı "End Test"
    case auto        // tamamlanma koşulu algılandı
    case timeout     // süre doldu
}

/// Tüm eşikler tek yerde (şartname + ROADMAP §4).
public struct TaskRules: Codable, Sendable, Equatable {
    public var staticTargetS = 30.0
    public var durationToleranceS = 2.0
    public var staticAutoEndS = 32.0
    public var staticMaxDisplacementCm = 10.0
    public var guidanceMinCm = 80.0
    public var guidanceMaxCm = 120.0
    public var guidanceStillAfterMoveS = 3.0
    public var guidanceMovedStartCm = 20.0
    public var guidanceTimeoutS = 60.0
    public var chargeMaxDelayS = 5.0
    public var chargeStableS = 3.0
    public var chargeTimeoutS = 60.0
    public var dockedMaxDistanceCm = 30.0
    public var approachRegionCm = 30.0
    public var dockTiltMaxStdDeg = 1.0
    public var integratedWaitS = 5.0
    public var integratedMinTurnDeg = 45.0
    public var integratedTimeoutS = 180.0
    public var minVisionCoverage = 0.7     // robotun görüldüğü kare oranı
    public static let linkMaxGapS = 2.0    // şartname §5.2: bağlantı 2 s'den fazla kesilmez
    public var tipOverDeg = 30.0           // |eğim| bunu aşarsa devrildi
    public init() {}
}

/// Kamera katmanından gelen özet (TrackingSnapshot'ın Engine karşılığı).
public struct VisionSample: Sendable, Equatable {
    public var robot: PlanarPose?
    public var station: PlanarPose?
    public var motion: MotionState
    public var netDisplacementCm: Double
    public var netForwardCm: Double
    public var pathLengthCm: Double
    public var totalTurnDeg: Double
    public var box: BoxStatus
    public var boxFell: Bool

    public init(robot: PlanarPose?, station: PlanarPose? = nil, motion: MotionState, netDisplacementCm: Double = 0,
                netForwardCm: Double = 0, pathLengthCm: Double = 0, totalTurnDeg: Double = 0,
                box: BoxStatus = .onRobot, boxFell: Bool = false) {
        self.robot = robot; self.station = station; self.motion = motion
        self.netDisplacementCm = netDisplacementCm; self.netForwardCm = netForwardCm
        self.pathLengthCm = pathLengthCm; self.totalTurnDeg = totalTurnDeg
        self.box = box; self.boxFell = boxFell
    }

    public var robotToStationCm: Double? {
        guard let r = robot, let s = station else { return nil }
        return r.distance(to: s)
    }
}

/// Bir karar kriteri. `id` uygulamada yerelleştirilir ("crit_<id>"); measured/required dilden bağımsız.
public struct Criterion: Codable, Sendable, Equatable {
    public var id: String
    public var passed: Bool
    public var measured: String
    public var required: String

    public init(_ id: String, _ passed: Bool, measured: String, required: String) {
        self.id = id; self.passed = passed; self.measured = measured; self.required = required
    }
}

public struct TaskResult: Codable, Sendable, Equatable {
    public var task: TaskKind
    public var passed: Bool
    public var durationS: Double
    public var endedBy: EndReason
    public var criteria: [Criterion]
    /// Ek ölçümler (rapor için): ad -> değer.
    public var metrics: [String: Double]
    public var notes: [String]

    /// Kalmayan kriterlerin kısa açıklaması (ör. "distance: 0.76 m (required 0.80–1.20 m)").
    public var failureSummary: String {
        criteria.filter { !$0.passed }.map { "\($0.id): \($0.measured) (required \($0.required))" }.joined(separator: "; ")
    }
}

public struct TaskSession: Sendable {
    public let kind: TaskKind
    public let rules: TaskRules
    public let guidanceDirection: GuidanceDirection

    // toplanan veriler
    private var visionFrames = 0
    private var robotSeenFrames = 0
    private var lastVision: VisionSample?
    private var maxDisplacementCm = 0.0
    private var boxFellAt: Double?
    private var boxEverSeenOnRobot = false
    private var tippedAt: Double?
    private var maxAbsTilt = 0.0
    private var dockAt: Double?
    private var chargeAt: Double?
    private var chargeOnSince: Double?
    private var visualDockAt: Double?
    private var lastTelemetry: Telemetry?
    private var tiltLog: [(t: Double, deg: Double)] = []
    private var commands: [(t: Double, cmd: GloveCommand)] = []
    private var lastCmdRaw: UInt8?
    private var firstMoveAt: Double?
    private var stillSince: Double?
    private var movedEnough = false
    // entegre görev aşamaları
    private var initialStillS = 0.0
    private var initialWaitDone = false
    private var targetReachedAt: Double?      // hareketten sonra durağan kalınan ilk an
    private var targetWaitDone = false
    private var targetDisplacementCm: Double?
    private var targetTurnDeg: Double?
    private var reachedApproachAt: Double?
    private var lastT = 0.0
    // telemetri bağlantısı (şartname §5.2: 1 Hz, 2 s'den fazla kesilmez)
    private var lastTelemetryT: Double?
    private var telemetryCount = 0
    private var telemetryMaxGap = 0.0
    private var telemetryGapsOver2s = 0

    public init(kind: TaskKind, rules: TaskRules = TaskRules(), guidanceDirection: GuidanceDirection = .forward) {
        self.kind = kind
        self.rules = rules
        self.guidanceDirection = guidanceDirection
    }

    // MARK: - Girdi

    public mutating func addVision(_ v: VisionSample, at t: Double) {
        lastT = max(lastT, t)
        visionFrames += 1
        if v.robot != nil { robotSeenFrames += 1 }
        maxDisplacementCm = max(maxDisplacementCm, v.netDisplacementCm)
        if v.box == .onRobot { boxEverSeenOnRobot = true }
        if v.boxFell && boxFellAt == nil { boxFellAt = t }

        // durağanlık / hareket zamanlaması
        if v.motion == .stationary {
            if stillSince == nil { stillSince = t }
        } else if v.motion != .unknown {
            stillSince = nil
        }
        if v.netDisplacementCm >= rules.guidanceMovedStartCm {
            movedEnough = true
            if firstMoveAt == nil { firstMoveAt = t }
        }
        // kamerada istasyona varış (dock_5v yedeği)
        if let d = v.robotToStationCm, d <= rules.dockedMaxDistanceCm, v.motion == .stationary, visualDockAt == nil {
            visualDockAt = t
        }
        if let d = v.robotToStationCm, d <= rules.approachRegionCm, reachedApproachAt == nil, targetWaitDone {
            reachedApproachAt = t
        }

        if kind == .integrated { updateIntegratedPhases(v, at: t) }
        lastVision = v
    }

    public mutating func addTelemetry(_ p: Telemetry, at t: Double) {
        lastT = max(lastT, t)
        if let last = lastTelemetryT {
            let gap = t - last
            telemetryMaxGap = max(telemetryMaxGap, gap)
            if gap > TaskRules.linkMaxGapS { telemetryGapsOver2s += 1 }
        }
        lastTelemetryT = t
        telemetryCount += 1
        let tilt = p.tiltDeg
        maxAbsTilt = max(maxAbsTilt, abs(tilt), abs(p.tiltPeakDeg))
        tiltLog.append((t, tilt))
        let tipped = p.flags.contains(.tipCutoff) || p.fault == .tiltCutoff
            || abs(tilt) >= rules.tipOverDeg || abs(p.tiltPeakDeg) >= rules.tipOverDeg
        if tipped && tippedAt == nil { tippedAt = t }

        let prev = lastTelemetry?.flags ?? []
        if p.flags.contains(.dock5V) && !prev.contains(.dock5V) && dockAt == nil { dockAt = t }
        if !p.flags.contains(.dock5V) && prev.contains(.dock5V) && chargeAt == nil { dockAt = nil }  // erken çekilme
        if p.isCharging {
            if chargeOnSince == nil { chargeOnSince = t }
            if chargeAt == nil { chargeAt = t }
        } else {
            chargeOnSince = nil
        }
        if p.lastCmdRaw != lastCmdRaw {
            lastCmdRaw = p.lastCmdRaw
            if let c = p.lastCmd, c != .none { commands.append((t, c)) }
        }
        lastTelemetry = p
    }

    // MARK: - Otomatik bitiş

    /// Otomatik bitiş koşulu sağlandıysa nedeni döner.
    public mutating func checkAutoEnd(at t: Double) -> EndReason? {
        lastT = max(lastT, t)
        switch kind {
        case .staticBalance:
            if t >= rules.staticAutoEndS { return .auto }
            if tippedAt != nil || boxFellAt != nil { return .auto }   // erken bitir: zaten FAIL
        case .guidance:
            if movedEnough, let s = stillSince, t - s >= rules.guidanceStillAfterMoveS { return .auto }
            if t >= rules.guidanceTimeoutS { return .timeout }
            if tippedAt != nil || boxFellAt != nil { return .auto }
        case .charging:
            if let s = chargeOnSince, t - s >= rules.chargeStableS { return .auto }
            if t >= rules.chargeTimeoutS { return .timeout }
        case .integrated:
            if let s = chargeOnSince, t - s >= rules.chargeStableS, targetWaitDone { return .auto }
            if t >= rules.integratedTimeoutS { return .timeout }
            if tippedAt != nil || boxFellAt != nil { return .auto }
        }
        return nil
    }

    // MARK: - Karar

    public func evaluate(endedAt t: Double, by reason: EndReason) -> TaskResult {
        var c: [Criterion] = []
        var notes: [String] = []
        var metrics: [String: Double] = [
            "duration_s": t,
            "max_abs_tilt_deg": maxAbsTilt,
            "vision_coverage": coverage,
            "net_displacement_cm": lastVision?.netDisplacementCm ?? 0,
            "path_length_cm": lastVision?.pathLengthCm ?? 0,
            "total_turn_deg": lastVision?.totalTurnDeg ?? 0,
        ]
        if let o = lastTelemetry?.odomCm { metrics["robot_odometry_cm_crosscheck"] = Double(o) }
        if let b = lastTelemetry?.batteryMv { metrics["battery_mv"] = Double(b) }

        c.append(Criterion("vision_coverage", coverage >= rules.minVisionCoverage,
                           measured: pct(coverage), required: "≥ \(pct(rules.minVisionCoverage))"))
        c.append(noTip())
        c.append(boxCriterion())

        switch kind {
        case .staticBalance:
            let need = rules.staticTargetS - rules.durationToleranceS
            let balancedFor = tippedAt ?? t
            c.append(Criterion("balance_duration", balancedFor >= need,
                               measured: sec(balancedFor), required: "≥ \(sec(need)) (30 s ± 2 s)"))
            c.append(Criterion("displacement", maxDisplacementCm < rules.staticMaxDisplacementCm,
                               measured: cm(maxDisplacementCm), required: "< \(cm(rules.staticMaxDisplacementCm))"))

        case .guidance:
            let net = lastVision?.netDisplacementCm ?? 0
            c.append(Criterion("distance", net >= rules.guidanceMinCm && net <= rules.guidanceMaxCm,
                               measured: m(net), required: "\(m(rules.guidanceMinCm))–\(m(rules.guidanceMaxCm))"))
            let fwd = lastVision?.netForwardCm ?? 0
            let dirOK = guidanceDirection == .forward ? fwd > 0 : fwd < 0
            c.append(Criterion("direction", dirOK && net > 0,
                               measured: fwd >= 0 ? "forward" : "backward", required: guidanceDirection.rawValue))
            let stopped = lastVision?.motion == .stationary
            c.append(Criterion("stopped_at_end", stopped,
                               measured: lastVision?.motion.rawValue ?? "unknown", required: "stationary"))

        case .charging:
            c.append(contentsOf: chargeCriteria(notes: &notes, metrics: &metrics))

        case .integrated:
            c.append(Criterion("initial_wait", initialWaitDone,
                               measured: sec(min(initialStillS, rules.integratedWaitS)), required: "≥ \(sec(rules.integratedWaitS))"))
            let d = targetDisplacementCm ?? 0
            c.append(Criterion("distance", d >= rules.guidanceMinCm && d <= rules.guidanceMaxCm,
                               measured: m(d), required: "\(m(rules.guidanceMinCm))–\(m(rules.guidanceMaxCm))"))
            let turn = abs(targetTurnDeg ?? 0)
            c.append(Criterion("direction_change", turn >= rules.integratedMinTurnDeg,
                               measured: "\(Int(turn.rounded()))°", required: "≥ \(Int(rules.integratedMinTurnDeg))°"))
            let gloveTurns = commands.contains { $0.cmd == .left || $0.cmd == .right }
            c.append(Criterion("glove_commands", gloveTurns && commands.contains { $0.cmd == .forward || $0.cmd == .backward },
                               measured: commands.map { $0.cmd.label }.joined(separator: ","),
                               required: "forward/backward + left/right"))
            c.append(Criterion("target_wait", targetWaitDone,
                               measured: targetWaitDone ? "≥ \(sec(rules.integratedWaitS))" : "no",
                               required: "≥ \(sec(rules.integratedWaitS))"))
            c.append(Criterion("approach_region", reachedApproachAt != nil,
                               measured: reachedApproachAt.map { "t=\(sec($0))" } ?? "no",
                               required: "≤ \(cm(rules.approachRegionCm)) to station"))
            c.append(contentsOf: chargeCriteria(notes: &notes, metrics: &metrics))
        }

        // Telemetri bağlantısı (karar kriteri değil; raporda kanıt): koşu sonundaki susma da sayılır.
        let tailGap = lastTelemetryT.map { t - $0 } ?? t
        let maxGap = max(telemetryMaxGap, tailGap)
        let gaps = telemetryGapsOver2s + (tailGap > TaskRules.linkMaxGapS ? 1 : 0)
        metrics["telemetry_packets"] = Double(telemetryCount)
        metrics["telemetry_max_gap_s"] = maxGap
        metrics["telemetry_gaps_over_2s"] = Double(gaps)
        if telemetryCount == 0 {
            notes.append("no telemetry received from robot during the run")
        } else if gaps > 0 {
            notes.append("telemetry link interrupted > 2 s \(gaps) time(s); longest gap \(sec(maxGap))")
        }
        if reason == .timeout { notes.append("ended by timeout") }
        return TaskResult(task: kind, passed: c.allSatisfy(\.passed), durationS: t, endedBy: reason,
                          criteria: c, metrics: metrics, notes: notes)
    }

    // MARK: - Yardımcılar

    private var coverage: Double { visionFrames == 0 ? 0 : Double(robotSeenFrames) / Double(visionFrames) }

    private func noTip() -> Criterion {
        Criterion("no_tip_over", tippedAt == nil,
                  measured: tippedAt.map { "tipped at \(sec($0))" } ?? "max |tilt| \(deg(maxAbsTilt))",
                  required: "|tilt| < \(deg(rules.tipOverDeg)), no tilt cut-off")
    }

    private func boxCriterion() -> Criterion {
        let ok = boxFellAt == nil && boxEverSeenOnRobot
        let measured = boxFellAt.map { "fell at \(sec($0))" } ?? (boxEverSeenOnRobot ? "on robot" : "never seen")
        return Criterion("box_on_robot", ok, measured: measured, required: "on robot throughout")
    }

    private func chargeCriteria(notes: inout [String], metrics: inout [String: Double]) -> [Criterion] {
        var out: [Criterion] = []
        let ref = dockAt ?? visualDockAt
        if dockAt == nil && visualDockAt != nil { notes.append("dock_5v not seen; camera arrival used as reference") }
        if let r = ref { metrics["dock_reference_s"] = r }
        if let ch = chargeAt { metrics["charge_start_s"] = ch }
        if let r = ref, let ch = chargeAt {
            let delay = max(0, ch - r)
            metrics["charge_delay_s"] = delay
            out.append(Criterion("charge_delay", delay <= rules.chargeMaxDelayS,
                                 measured: sec(delay), required: "≤ \(sec(rules.chargeMaxDelayS))"))
        } else {
            out.append(Criterion("charge_delay", false,
                                 measured: chargeAt == nil ? "no CHG" : "no dock reference",
                                 required: "≤ \(sec(rules.chargeMaxDelayS))"))
        }
        let charging = lastTelemetry?.isCharging ?? false
        out.append(Criterion("charging_at_end", charging, measured: charging ? "CHG on" : "CHG off", required: "CHG on"))

        let dist = lastVision?.robotToStationCm
        out.append(Criterion("at_station_camera", (dist ?? .infinity) <= rules.dockedMaxDistanceCm,
                             measured: dist.map(cm) ?? "station/robot not visible",
                             required: "≤ \(cm(rules.dockedMaxDistanceCm))"))

        // eğim: istasyona yaslanmış ve sabit (son 2 s standart sapması)
        let recent = tiltLog.filter { $0.t >= lastT - 2 }.map(\.deg)
        let sd = stddev(recent)
        if let mean = recent.isEmpty ? nil : recent.reduce(0, +) / Double(recent.count) { metrics["dock_tilt_deg"] = mean }
        out.append(Criterion("docked_tilt_stable", recent.count >= 2 && sd <= rules.dockTiltMaxStdDeg,
                             measured: recent.count >= 2 ? "σ \(deg(sd))" : "no data",
                             required: "σ ≤ \(deg(rules.dockTiltMaxStdDeg))"))
        out.append(Criterion("battery_recorded", lastTelemetry?.batteryMv ?? 0 > 0,
                             measured: lastTelemetry.map { "\(Double($0.batteryMv) / 1000) V" } ?? "no data",
                             required: "present"))
        return out
    }

    private mutating func updateIntegratedPhases(_ v: VisionSample, at t: Double) {
        // 1) Başta 5 s bekleme: YALNIZ ilk hareketten önce sayılır.
        if !initialWaitDone && firstMoveAt == nil, v.motion == .stationary, let s = stillSince {
            initialStillS = t - s
            if initialStillS >= rules.integratedWaitS { initialWaitDone = true }
        }
        // 2-3) Hareketten sonra hedefte 5 s durağan. İstasyonun yaklaşma bölgesine girmeden ve dock sinyali
        //      gelmeden ÖNCE tamamlanmalı (yoksa istasyondaki bekleme hedef beklemesi sanılır).
        guard !targetWaitDone, movedEnough, let fm = firstMoveAt else { return }
        let atStation = (v.robotToStationCm ?? .infinity) <= rules.approachRegionCm || dockAt != nil
        if v.motion == .stationary, let s = stillSince, s > fm, !atStation {
            if targetReachedAt == nil {
                targetReachedAt = s
                targetDisplacementCm = v.netDisplacementCm
                targetTurnDeg = v.totalTurnDeg
            }
            if t - s >= rules.integratedWaitS { targetWaitDone = true }
        } else if v.motion != .stationary {
            targetReachedAt = nil
        }
    }
}

// MARK: - Biçim (dilden bağımsız, rapor için)

private func sec(_ x: Double) -> String { fmt1(x) + " s" }
private func cm(_ x: Double) -> String { "\(Int(x.rounded())) cm" }
private func m(_ x: Double) -> String { fmt2(x / 100) + " m" }
private func deg(_ x: Double) -> String { fmt1(x) + "°" }
private func pct(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
private func fmt1(_ x: Double) -> String { let v = (x * 10).rounded() / 10; return String(format: "%.1f", v) }
private func fmt2(_ x: Double) -> String { String(format: "%.2f", x) }

func stddev(_ xs: [Double]) -> Double {
    guard xs.count >= 2 else { return 0 }
    let mean = xs.reduce(0, +) / Double(xs.count)
    return (xs.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(xs.count - 1)).squareRoot()
}

extension GloveCommand {
    var label: String {
        switch self {
        case .none: return "none"
        case .forward: return "forward"
        case .backward: return "backward"
        case .left: return "left"
        case .right: return "right"
        case .stop: return "stop"
        case .dock: return "dock"
        }
    }
}
