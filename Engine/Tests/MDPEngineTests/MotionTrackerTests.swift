import XCTest
@testable import MDPEngine

final class MotionTrackerTests: XCTestCase {
    /// 30 fps kamera, ±noise cm konum ve ±noiseDeg yön gürültüsü.
    private struct Sim {
        var rng = SplitMix64(seed: 42)
        var t = 0.0
        let dt = 1.0 / 30
        var x = 0.0, y = 0.0, h = 90.0
        var noiseCm = 0.5, noiseDeg = 0.5

        mutating func step(_ tr: inout MotionTracker, speed: Double = 0, yawRate: Double = 0) {
            t += dt
            h += yawRate * dt
            x += speed * dt * cos(h * .pi / 180)
            y += speed * dt * sin(h * .pi / 180)
            let p = PlanarPose(x: x + rng.nextSignedUnit() * noiseCm, y: y + rng.nextSignedUnit() * noiseCm,
                               headingDeg: wrapDeg(h + rng.nextSignedUnit() * noiseDeg))
            tr.addPose(p, at: t)
        }

        mutating func run(_ tr: inout MotionTracker, seconds: Double, speed: Double = 0, yawRate: Double = 0,
                          record: inout [MotionState]) {
            for _ in 0..<Int(seconds / dt) {
                step(&tr, speed: speed, yawRate: yawRate)
                record.append(tr.state)
            }
        }
    }

    func testStationaryWithNoiseStaysStationary() {
        var tr = MotionTracker()
        var sim = Sim()
        var states: [MotionState] = []
        sim.run(&tr, seconds: 10, record: &states)
        let settled = states.dropFirst(15)
        XCTAssertTrue(settled.allSatisfy { $0 == .stationary }, "gürültü statiği bozmamalı: \(Set(settled))")
        XCTAssertLessThan(tr.pathLengthCm, 5, "gürültü yola eklenmemeli")
        XCTAssertLessThan(tr.netDisplacementCm, 1.5)
    }

    func testOneMeterForward() {
        var tr = MotionTracker()
        var sim = Sim()
        var s: [MotionState] = []
        sim.run(&tr, seconds: 2, record: &s)
        sim.run(&tr, seconds: 4, speed: 25, record: &s)          // 100 cm
        XCTAssertEqual(tr.state, .moving)
        XCTAssertEqual(tr.direction, .forward)
        XCTAssertEqual(tr.speedCmS, 25, accuracy: 3)
        sim.run(&tr, seconds: 3, record: &s)
        XCTAssertEqual(tr.state, .stationary)
        XCTAssertEqual(tr.netDisplacementCm, 100, accuracy: 2)   // P3 kabulü ≤5 cm
        XCTAssertEqual(tr.netForwardCm, 100, accuracy: 2)
    }

    func testOneMeterBackward() {
        var tr = MotionTracker()
        var sim = Sim()
        var s: [MotionState] = []
        sim.run(&tr, seconds: 1, record: &s)
        sim.run(&tr, seconds: 4, speed: -25, record: &s)
        XCTAssertEqual(tr.state, .moving)
        XCTAssertEqual(tr.direction, .backward)
        sim.run(&tr, seconds: 2, record: &s)
        XCTAssertEqual(tr.netForwardCm, -100, accuracy: 2)
    }

    func testTurnLeftNinety() {
        var tr = MotionTracker()
        var sim = Sim()
        var s: [MotionState] = []
        sim.run(&tr, seconds: 1, record: &s)
        sim.run(&tr, seconds: 2, yawRate: 45, record: &s)        // 90° sola
        XCTAssertEqual(tr.state, .turning)
        XCTAssertEqual(tr.direction, .left)
        sim.run(&tr, seconds: 2, record: &s)
        XCTAssertEqual(tr.state, .stationary)
        XCTAssertEqual(tr.totalTurnDeg, 90, accuracy: 2)         // P3 kabulü ±5°
    }

    func testTurnRightAcrossWrap() {
        var tr = MotionTracker()
        var sim = Sim()
        sim.h = -170                                             // ±180 sınırından geçecek
        var s: [MotionState] = []
        sim.run(&tr, seconds: 1, record: &s)
        sim.run(&tr, seconds: 2, yawRate: -45, record: &s)
        XCTAssertEqual(tr.direction, .right)
        sim.run(&tr, seconds: 1, record: &s)
        XCTAssertEqual(tr.totalTurnDeg, -90, accuracy: 2)
    }

    /// Eşik çevresinde gezinen hız etiketi titretmemeli (histerezis).
    func testHysteresisNoFlicker() {
        var tr = MotionTracker()
        var sim = Sim()
        var s: [MotionState] = []
        sim.run(&tr, seconds: 1, record: &s)
        s.removeAll()
        sim.run(&tr, seconds: 6, speed: 4, record: &s)           // 3 ile 5 arası: başladığı durumda kalmalı
        let changes = zip(s, s.dropFirst()).filter { $0 != $1 }.count
        XCTAssertLessThanOrEqual(changes, 1, "etiket titriyor: \(changes) değişim")
    }

    func testRecoveryFromTilt() {
        var tr = MotionTracker()
        var sim = Sim()
        var s: [MotionState] = []
        sim.run(&tr, seconds: 1, record: &s)
        // 10° itme, sönüm
        for i in 0..<30 {
            sim.step(&tr)
            tr.addTilt(10 * exp(-Double(i) / 10), at: sim.t)
            if i == 10 { XCTAssertEqual(tr.state, .recovering) }   // bekleme süresi (0.2 s) sonrası
        }
        tr.addTilt(0.3, at: sim.t + 0.01)
        sim.run(&tr, seconds: 0.5, record: &s)
        XCTAssertEqual(tr.state, .stationary)
    }

    func testLostWhenNoPoses() {
        var tr = MotionTracker()
        var sim = Sim()
        var s: [MotionState] = []
        sim.run(&tr, seconds: 1, record: &s)
        tr.tick(now: sim.t + 0.3)
        XCTAssertEqual(tr.state, .stationary)
        tr.tick(now: sim.t + 0.8)
        XCTAssertEqual(tr.state, .unknown)
    }

    func testSlope() {
        XCTAssertEqual(slope([(0, 1), (1, 3), (2, 5)]), 2, accuracy: 1e-12)
        XCTAssertEqual(slope([(0, 1)]), 0)
    }
}
