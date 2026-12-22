import XCTest
@testable import MDPEngine

/// ROADMAP P4 kabulü: her görev için PASS ve FAIL örnekleri; sınırlar 0.79/0.81/1.19/1.21 m, 4.9/5.1 s.
final class TaskEngineTests: XCTestCase {

    /// 30 Hz kamera + 1 Hz telemetri senaryo üreticisi.
    struct Script {
        var s: TaskSession
        var t = 0.0
        let dt = 1.0 / 30
        var x = 0.0, y = 0.0, h = 90.0
        let start = PlanarPose(x: 0, y: 0, headingDeg: 90)
        var station: PlanarPose?
        var turn = 0.0
        var path = 0.0
        var tilt = 0.0
        var flags: TelemetryFlags = [.motorsOn, .gloveLink]
        var cmd: GloveCommand = .none
        var box: BoxStatus = .onRobot
        var boxFell = false
        var robotVisible = true
        var nextTelemetry = 0.0
        var seq: UInt16 = 0
        var ended: (Double, EndReason)?

        init(_ kind: TaskKind, direction: GuidanceDirection = .forward) {
            s = TaskSession(kind: kind, guidanceDirection: direction)
        }

        mutating func run(_ seconds: Double, speed: Double = 0, yawRate: Double = 0) {
            let motion: MotionState = yawRate != 0 ? .turning : (speed != 0 ? .moving : .stationary)
            let end = t + seconds
            while t < end - 1e-9, ended == nil {
                t += dt
                h += yawRate * dt
                turn += yawRate * dt
                x += speed * dt * cos(h * .pi / 180)
                y += speed * dt * sin(h * .pi / 180)
                path += abs(speed) * dt
                let r = PlanarPose(x: x, y: y, headingDeg: wrapDeg(h))
                let a = start.headingDeg * .pi / 180
                s.addVision(VisionSample(robot: robotVisible ? r : nil, station: station, motion: motion,
                                         netDisplacementCm: start.distance(to: r),
                                         netForwardCm: x * cos(a) + y * sin(a), pathLengthCm: path,
                                         totalTurnDeg: turn, box: box, boxFell: boxFell), at: t)
                if t >= nextTelemetry {
                    nextTelemetry += 1
                    sendTelemetry()
                }
                if let r = s.checkAutoEnd(at: t) { ended = (t, r) }
            }
        }

        /// Olay paketi gibi anında telemetri (CHG/dock değişimi).
        mutating func sendTelemetry() {
            s.addTelemetry(Telemetry(type: .periodic, seq: seq, tiltCdeg: Int16(tilt * 100), batteryMv: 11_800,
                                     batteryPct: 72, flags: flags, mode: .balance, lastCmd: cmd, odomCm: Int16(path)),
                           at: t)
            seq &+= 1
        }

        func result(manualAt: Double? = nil) -> TaskResult {
            if let e = ended { return s.evaluate(endedAt: e.0, by: e.1) }
            return s.evaluate(endedAt: manualAt ?? t, by: .manual)
        }
    }

    private func crit(_ r: TaskResult, _ id: String) -> Criterion? { r.criteria.first { $0.id == id } }

    // MARK: Statik denge

    func testStaticBalancePass() {
        var sc = Script(.staticBalance)
        sc.run(40)
        let r = sc.result()
        XCTAssertEqual(r.endedBy, .auto)
        XCTAssertEqual(r.durationS, 32, accuracy: 0.05)
        XCTAssertTrue(r.passed, r.failureSummary)
    }

    func testStaticBalanceToleranceBoundary() {
        var a = Script(.staticBalance); a.run(28.1)
        XCTAssertTrue(a.result().passed, "28.1 s ≥ 28 s (30 ± 2)")
        var b = Script(.staticBalance); b.run(27.9)
        let r = b.result()
        XCTAssertFalse(r.passed)
        XCTAssertEqual(crit(r, "balance_duration")?.passed, false)
    }

    func testStaticBalanceTipOverFails() {
        var sc = Script(.staticBalance)
        sc.run(10)
        sc.tilt = 45; sc.flags = [.tipCutoff]
        sc.sendTelemetry()
        sc.run(1)
        let r = sc.result()
        XCTAssertEqual(r.endedBy, .auto, "devrilince erken bitmeli")
        XCTAssertFalse(r.passed)
        XCTAssertEqual(crit(r, "no_tip_over")?.passed, false)
    }

    func testStaticBalanceDriftFails() {
        var sc = Script(.staticBalance)
        sc.run(5)
        sc.run(2, speed: 6)          // 12 cm kayma
        sc.run(30)
        let r = sc.result()
        XCTAssertEqual(crit(r, "displacement")?.passed, false, r.failureSummary)
    }

    // MARK: Yönlendirme — mesafe sınırları

    private func guidance(_ cm: Double, direction: GuidanceDirection = .forward, speedSign: Double = 1) -> TaskResult {
        var sc = Script(.guidance, direction: direction)
        sc.run(2)
        sc.cmd = speedSign > 0 ? .forward : .backward
        sc.run(cm / 25, speed: 25 * speedSign)
        sc.cmd = .stop
        sc.run(10)
        return sc.result()
    }

    func testGuidanceDistanceBoundaries() {
        for (cm, pass) in [(79.0, false), (81.0, true), (100.0, true), (119.0, true), (121.0, false)] {
            let r = guidance(cm)
            XCTAssertEqual(r.endedBy, .auto, "\(cm) cm: durduktan 3 s sonra otomatik bitmeli")
            XCTAssertEqual(crit(r, "distance")?.passed, pass, "\(cm) cm: \(r.failureSummary)")
            XCTAssertEqual(r.passed, pass, "\(cm) cm: \(r.failureSummary)")
        }
    }

    func testGuidanceReasonText() {
        let r = guidance(75)
        let d = crit(r, "distance")!
        let net = r.metrics["net_displacement_cm"]!
        XCTAssertEqual(d.measured, String(format: "%.2f m", net / 100))   // ör. "0.76 m"
        XCTAssertEqual(d.required, "0.80 m–1.20 m")
        XCTAssertTrue(r.failureSummary.hasPrefix("distance: 0.7"), r.failureSummary)
    }

    func testGuidanceAutoEndsThreeSecondsAfterStop() {
        var sc = Script(.guidance)
        sc.run(2); sc.run(4, speed: 25); let stopAt = sc.t
        sc.run(10)
        let r = sc.result()
        XCTAssertEqual(r.durationS - stopAt, 3, accuracy: 0.1)
    }

    func testGuidanceWrongDirectionFails() {
        let r = guidance(100, direction: .forward, speedSign: -1)
        XCTAssertEqual(crit(r, "direction")?.passed, false)
        XCTAssertFalse(r.passed)
        let ok = guidance(100, direction: .backward, speedSign: -1)
        XCTAssertTrue(ok.passed, ok.failureSummary)
    }

    func testGuidanceBoxFellFails() {
        var sc = Script(.guidance)
        sc.run(2); sc.run(2, speed: 25)
        sc.boxFell = true; sc.box = .fell
        sc.run(3, speed: 25); sc.run(5)
        let r = sc.result()
        XCTAssertEqual(crit(r, "box_on_robot")?.passed, false)
        XCTAssertFalse(r.passed)
    }

    func testRobotNotVisibleFailsCoverage() {
        var sc = Script(.staticBalance)
        sc.robotVisible = false
        sc.run(40)
        let r = sc.result()
        XCTAssertEqual(crit(r, "vision_coverage")?.passed, false)
        XCTAssertFalse(r.passed)
    }

    // MARK: Şarj — gecikme sınırları

    private func charging(delay: Double, dockSignal: Bool = true) -> TaskResult {
        var sc = Script(.charging)
        sc.station = PlanarPose(x: 0, y: 15, headingDeg: -90)   // robot istasyona 15 cm
        sc.run(3)
        sc.tilt = 4
        if dockSignal { sc.flags = [.dock5V, .gloveLink]; sc.sendTelemetry() }
        sc.run(delay)
        sc.flags = dockSignal ? [.dock5V, .charging, .gloveLink] : [.charging, .gloveLink]
        sc.sendTelemetry()
        sc.run(10)
        return sc.result()
    }

    func testChargeDelayBoundaries() {
        for (d, pass) in [(4.9, true), (5.1, false), (1.0, true)] {
            let r = charging(delay: d)
            XCTAssertEqual(r.endedBy, .auto, "CHG 3 s kararlı olunca bitmeli")
            XCTAssertEqual(crit(r, "charge_delay")?.passed, pass, "gecikme \(d) s: \(r.failureSummary)")
            XCTAssertEqual(r.passed, pass, "gecikme \(d) s: \(r.failureSummary)")
            XCTAssertEqual(r.metrics["charge_delay_s"] ?? -1, d, accuracy: 0.05)
        }
    }

    func testChargeWithoutDockSignalUsesCamera() {
        let r = charging(delay: 2, dockSignal: false)
        XCTAssertTrue(r.notes.contains { $0.contains("dock_5v not seen") })
        // kamera varışı t≈0 (robot başından beri istasyonda) -> gecikme ≈ 5 s+ ; burada ölçüm tutarlı olmalı
        XCTAssertNotNil(r.metrics["charge_delay_s"])
    }

    func testChargeNeverStartsTimesOut() {
        var sc = Script(.charging)
        sc.station = PlanarPose(x: 0, y: 15, headingDeg: -90)
        sc.flags = [.dock5V]; sc.sendTelemetry()
        sc.run(70)
        let r = sc.result()
        XCTAssertEqual(r.endedBy, .timeout)
        XCTAssertEqual(r.durationS, 60, accuracy: 0.05)
        XCTAssertFalse(r.passed)
        XCTAssertEqual(crit(r, "charge_delay")?.measured, "no CHG")
    }

    func testChargeRobotFarFromStationFails() {
        var sc = Script(.charging)
        sc.station = PlanarPose(x: 0, y: 80, headingDeg: -90)
        sc.flags = [.dock5V]; sc.sendTelemetry()
        sc.run(1)
        sc.flags = [.dock5V, .charging]; sc.sendTelemetry()
        sc.run(5)
        XCTAssertEqual(crit(sc.result(), "at_station_camera")?.passed, false)
    }

    // MARK: Entegre görev (C5)

    private func integrated(waitFirst: Double = 6, distance: Double = 100, targetWait: Double = 6,
                            turn: Bool = true, chargeDelay: Double = 2, boxFallDuringTransit: Bool = false) -> TaskResult {
        var sc = Script(.integrated)
        sc.station = PlanarPose(x: -90, y: distance, headingDeg: 0)
        sc.run(waitFirst)                                    // 1) başta bekle
        sc.cmd = .forward
        sc.run(distance / 25, speed: 25)                     // 2) ~1 m ileri
        if turn {
            sc.cmd = .left
            sc.run(2, yawRate: 45)                           //    90° sola
        }
        sc.cmd = .stop
        sc.run(targetWait)                                   // 3) hedefte bekle
        if boxFallDuringTransit { sc.boxFell = true; sc.box = .fell }
        sc.cmd = .dock
        sc.run(70.0 / 25, speed: 25)                         // 4) istasyona doğru (heading 180: -x)
        sc.run(1)
        sc.tilt = 4
        sc.flags = [.dock5V, .gloveLink]; sc.sendTelemetry() // 5) yerleşme
        sc.run(chargeDelay)
        sc.flags = [.dock5V, .charging, .gloveLink]; sc.sendTelemetry()
        sc.run(10)
        return sc.result()
    }

    func testIntegratedPass() {
        let r = integrated()
        XCTAssertEqual(r.endedBy, .auto)
        XCTAssertTrue(r.passed, r.failureSummary)
        XCTAssertEqual(r.metrics["total_turn_deg"] ?? 0, 90, accuracy: 1)
    }

    func testIntegratedNoInitialWaitFails() {
        let r = integrated(waitFirst: 3)
        XCTAssertEqual(crit(r, "initial_wait")?.passed, false, r.failureSummary)
    }

    func testIntegratedNoTurnFails() {
        let r = integrated(turn: false)
        XCTAssertEqual(crit(r, "direction_change")?.passed, false)
        XCTAssertEqual(crit(r, "glove_commands")?.passed, false)
    }

    func testIntegratedShortTargetWaitFails() {
        let r = integrated(targetWait: 3)
        XCTAssertEqual(crit(r, "target_wait")?.passed, false, r.failureSummary)
        XCTAssertFalse(r.passed)
    }

    func testIntegratedBoxFallFails() {
        let r = integrated(boxFallDuringTransit: true)
        XCTAssertEqual(r.endedBy, .auto, "kutu düşünce erken bitmeli")
        XCTAssertEqual(crit(r, "box_on_robot")?.passed, false)
    }

    func testIntegratedSlowChargeFails() {
        let r = integrated(chargeDelay: 5.1)
        XCTAssertEqual(crit(r, "charge_delay")?.passed, false)
    }

    func testResultIsCodable() throws {
        let r = integrated()
        let data = try JSONEncoder().encode(r)
        XCTAssertEqual(try JSONDecoder().decode(TaskResult.self, from: data), r)
    }

    // MARK: Telemetri bağlantısı (rapor kanıtı)

    func testTelemetryLinkMetricsClean() {
        var sc = Script(.staticBalance)
        sc.run(40)
        let r = sc.result()
        XCTAssertEqual(r.metrics["telemetry_gaps_over_2s"], 0)
        XCTAssertLessThanOrEqual(r.metrics["telemetry_max_gap_s"] ?? 9, 1.05)
        XCTAssertGreaterThanOrEqual(r.metrics["telemetry_packets"] ?? 0, 31)
        XCTAssertFalse(r.notes.contains { $0.contains("telemetry") })
    }

    func testTelemetryGapIsReported() {
        var s = TaskSession(kind: .staticBalance)
        for t in [0.0, 1.0, 2.0, 5.5, 6.5] { s.addTelemetry(Telemetry(seq: UInt16(t)), at: t) }
        let r = s.evaluate(endedAt: 7, by: .manual)
        XCTAssertEqual(r.metrics["telemetry_gaps_over_2s"], 1)
        XCTAssertEqual(r.metrics["telemetry_max_gap_s"] ?? 0, 3.5, accuracy: 1e-9)
        XCTAssertTrue(r.notes.contains { $0.contains("interrupted > 2 s 1 time") }, "\(r.notes)")
    }

    func testNoTelemetryIsReported() {
        let r = TaskSession(kind: .guidance).evaluate(endedAt: 10, by: .manual)
        XCTAssertTrue(r.notes.contains("no telemetry received from robot during the run"))
    }
}
