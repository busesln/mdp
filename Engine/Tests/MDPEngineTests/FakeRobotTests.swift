import XCTest
@testable import MDPEngine

final class FakeRobotTests: XCTestCase {
    private func run(_ s: FakeScenario, seconds: Double, seed: UInt64 = 1) -> [Telemetry] {
        var r = FakeRobot(scenario: s, seed: seed)
        return r.advance(to: seconds)
    }

    private func times(_ p: [Telemetry]) -> [Double] { p.map { Double($0.robotTimeMs) / 1000 } }

    private func maxGap(_ p: [Telemetry]) -> Double {
        let t = times(p)
        return zip(t.dropFirst(), t).map { $0 - $1 }.max() ?? 0
    }

    func testStaticBalanceIsOneHz() {
        let p = run(.staticBalance, seconds: 30)
        XCTAssertTrue((30...31).contains(p.count), "paket sayısı \(p.count)")
        XCTAssertTrue(p.allSatisfy { $0.type == .periodic })
        XCTAssertLessThanOrEqual(maxGap(p), 1.06)
        // seq ardışık
        for (a, b) in zip(p, p.dropFirst()) { XCTAssertEqual(b.seq, a.seq &+ 1) }
        // küçük salınım
        XCTAssertTrue(p.allSatisfy { abs($0.tiltDeg) <= 0.5 })
    }

    func testIncrementalAdvanceEqualsOneShot() {
        var a = FakeRobot(scenario: .pullAway, seed: 7)
        var inc: [Telemetry] = []
        var t = 0.0
        while t < 20 { t += 0.37; inc += a.advance(to: t) }
        var b = FakeRobot(scenario: .pullAway, seed: 7)
        XCTAssertEqual(inc, b.advance(to: t))
    }

    func testDeterministic() {
        XCTAssertEqual(run(.pushRecovery, seconds: 20, seed: 3), run(.pushRecovery, seconds: 20, seed: 3))
        XCTAssertNotEqual(run(.pushRecovery, seconds: 20, seed: 3), run(.pushRecovery, seconds: 20, seed: 4))
    }

    func testDockAndChargeEvents() throws {
        let p = run(.dockAndCharge, seconds: 15)
        let events = p.filter { $0.type == .chargeEvent }
        XCTAssertEqual(events.count, 2)
        let dock = try XCTUnwrap(events.first)
        let chg = try XCTUnwrap(events.last)
        XCTAssertTrue(dock.isDockPowered && !dock.isCharging)
        XCTAssertTrue(chg.isDockPowered && chg.isCharging)
        let tDock = Double(dock.robotTimeMs) / 1000, tChg = Double(chg.robotTimeMs) / 1000
        XCTAssertEqual(tDock, 8.0, accuracy: 0.1)
        XCTAssertEqual(tChg, 10.0, accuracy: 0.1)
        XCTAssertLessThanOrEqual(tChg - tDock, 5.0)  // şartname: ≤5 s
        XCTAssertFalse(chg.flags.contains(.motorsOn))
        XCTAssertEqual(p.last?.mode, .docked)
    }

    func testPullAwayEvents() {
        let p = run(.pullAway, seconds: 20)
        let ev = p.filter { $0.type == .chargeEvent }
        XCTAssertEqual(ev.count, 2)
        XCTAssertFalse(ev[0].isCharging)
        XCTAssertEqual(Double(ev[0].robotTimeMs) / 1000, 10.0, accuracy: 0.1)
        XCTAssertTrue(ev[1].isCharging)
        XCTAssertEqual(Double(ev[1].robotTimeMs) / 1000, 16.0, accuracy: 0.1)
    }

    func testSilenceGap() {
        let p = run(.silence3s, seconds: 15)
        let g = maxGap(p)
        XCTAssertGreaterThanOrEqual(g, 2.9)
        XCTAssertLessThanOrEqual(g, 4.1)
        XCTAssertFalse(times(p).contains { $0 > 5.05 && $0 < 7.95 })
    }

    func testTipOverRaisesFault() throws {
        let p = run(.tipOver, seconds: 10)
        let ev = try XCTUnwrap(p.first { $0.type == .modeEvent })
        XCTAssertEqual(ev.fault, .tiltCutoff)
        XCTAssertEqual(ev.mode, .stopped)
        XCTAssertTrue(ev.flags.contains(.tipCutoff))
        XCTAssertGreaterThanOrEqual(ev.tiltDeg, 30)
    }

    func testPushRecoveryPeak() throws {
        let p = run(.pushRecovery, seconds: 20)
        let afterPush = try XCTUnwrap(p.first { Double($0.robotTimeMs) / 1000 > 10.0 })
        XCTAssertGreaterThan(afterPush.tiltPeakDeg, 8.5)
        // 4 s sonra yine küçük
        XCTAssertTrue(p.filter { Double($0.robotTimeMs) / 1000 > 14.5 }.allSatisfy { abs($0.tiltDeg) <= 0.5 })
    }

    func testGuidanceOdometry() {
        let p = run(.guidance, seconds: 10)
        XCTAssertTrue(p.contains { $0.lastCmd == .forward })
        XCTAssertEqual(p.last?.lastCmd, .stop)
        XCTAssertEqual(p.last?.odomCm, 100)
    }

    func testPacketsSurviveEncodeDecode() throws {
        for s in FakeScenario.allCases {
            for t in run(s, seconds: 20) {
                XCTAssertEqual(try Telemetry.decode(t.encode()), t, "\(s)")
            }
        }
    }
}
