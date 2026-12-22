import XCTest
@testable import MDPEngine

final class BoxMonitorTests: XCTestCase {
    private let dt = 1.0 / 30

    /// Robot 25 cm/s ileri giderken kutu robotun 5 cm önünde taşınıyor.
    private func carry(_ m: inout BoxMonitor, from t0: Double, seconds: Double, heading: Double = 90,
                       boxVisible: Bool = true, boxFallsAt: Double? = nil, robotVisible: Bool = true) -> Double {
        var t = t0
        var fallPos: PlanarPose?
        let h = heading * .pi / 180
        while t < t0 + seconds {
            t += dt
            let d = 25 * (t - t0)
            let r = PlanarPose(x: d * cos(h), y: d * sin(h), headingDeg: heading)
            var b = PlanarPose(x: r.x + 5 * cos(h), y: r.y + 5 * sin(h), headingDeg: heading)
            if let fall = boxFallsAt, t >= fall {
                if fallPos == nil { fallPos = b }
                b = fallPos!                                   // kutu yerde kaldı
            }
            m.update(robot: robotVisible ? r : nil, box: boxVisible ? b : nil, at: t)
        }
        return t
    }

    func testCarriedBoxStaysOnRobot() {
        var m = BoxMonitor()
        _ = carry(&m, from: 0, seconds: 6, heading: 37)
        XCTAssertNotNil(m.learnedOffset)
        XCTAssertEqual(m.learnedOffset!.y, 5, accuracy: 1e-6)   // 5 cm önde
        XCTAssertEqual(m.learnedOffset!.x, 0, accuracy: 1e-6)
        XCTAssertEqual(m.status, .onRobot)
        XCTAssertFalse(m.fellLatched)
    }

    func testBoxFallsWhileMoving() {
        var m = BoxMonitor()
        _ = carry(&m, from: 0, seconds: 5, boxFallsAt: 2.0)
        XCTAssertEqual(m.status, .fell)
        XCTAssertTrue(m.fellLatched)
    }

    func testFellIsLatched() {
        var m = BoxMonitor()
        let t = carry(&m, from: 0, seconds: 4, boxFallsAt: 2.0)
        // kutu "geri konsa" bile karar değişmez
        _ = carry(&m, from: t, seconds: 2)
        XCTAssertEqual(m.status, .fell)
    }

    func testShortOcclusionIsNotFall() {
        var m = BoxMonitor()
        var t = carry(&m, from: 0, seconds: 2)
        t = carry(&m, from: t, seconds: 1.0, boxVisible: false)      // 1 s örtüldü
        XCTAssertEqual(m.status, .onRobot)
        t = carry(&m, from: t, seconds: 1.0, boxVisible: false)      // toplam 2 s
        XCTAssertEqual(m.status, .missing)
        _ = carry(&m, from: t, seconds: 1)
        XCTAssertEqual(m.status, .onRobot)
        XCTAssertFalse(m.fellLatched)
    }

    func testLongMissingCountsAsFell() {
        var m = BoxMonitor()
        let t = carry(&m, from: 0, seconds: 2)
        _ = carry(&m, from: t, seconds: 5, boxVisible: false)
        XCTAssertTrue(m.fellLatched)
    }

    /// Marker görünmese de Core ML dedektörü kutuyu robotta görüyorsa kayıp sayılmaz.
    func testDetectorEvidenceKeepsOnRobot() {
        var m = BoxMonitor()
        var t = carry(&m, from: 0, seconds: 2)
        let end = t + 5
        while t < end {
            t += dt
            m.update(robot: PlanarPose(x: 0, y: 0, headingDeg: 90), box: nil, at: t)
            m.updateDetector(boxOnRobot: true, confidence: 0.8, at: t)
        }
        XCTAssertEqual(m.status, .onRobot)
        XCTAssertFalse(m.fellLatched)
    }

    func testLowConfidenceDetectorIgnored() {
        var m = BoxMonitor()
        var t = carry(&m, from: 0, seconds: 2)
        let end = t + 5
        while t < end {
            t += dt
            m.update(robot: PlanarPose(x: 0, y: 0, headingDeg: 90), box: nil, at: t)
            m.updateDetector(boxOnRobot: true, confidence: 0.2, at: t)
        }
        XCTAssertTrue(m.fellLatched)
    }

    func testUnknownWhenRobotNotSeen() {
        var m = BoxMonitor()
        let t = carry(&m, from: 0, seconds: 2)
        m.tick(now: t + 2)
        XCTAssertEqual(m.status, .unknown)
        XCTAssertFalse(m.fellLatched)
    }
}
