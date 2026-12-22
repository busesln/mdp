import XCTest
@testable import MDPEngine

final class LinkHealthTests: XCTestCase {
    private func pkt(_ seq: UInt16, _ type: PacketType = .periodic) -> Telemetry {
        Telemetry(type: type, seq: seq)
    }

    func testNoData() {
        let h = LinkHealth()
        XCTAssertEqual(h.status(now: 5), .noData)
        XCTAssertNil(h.age(now: 5))
        XCTAssertNil(h.rateHz(now: 5))
    }

    func testSteadyOneHz() {
        var h = LinkHealth()
        h.markConnected(at: 100)
        for i in 0..<30 { h.record(pkt(UInt16(i)), at: 100 + Double(i)) }
        XCTAssertEqual(h.received, 30)
        XCTAssertEqual(h.lost, 0)
        XCTAssertEqual(h.longestGap, 1.0, accuracy: 1e-9)
        XCTAssertEqual(h.interruptions, 0)
        XCTAssertEqual(h.rateHz(now: 129.2) ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(h.status(now: 130.0), .ok)
        XCTAssertEqual(h.status(now: 130.8), .late)
        XCTAssertEqual(h.status(now: 131.1), .interrupted)
    }

    func testEventPacketsDoNotInflateRate() {
        var h = LinkHealth()
        for i in 0..<10 {
            h.record(pkt(UInt16(2 * i)), at: Double(i))
            h.record(pkt(UInt16(2 * i + 1), .chargeEvent), at: Double(i) + 0.3)
        }
        XCTAssertEqual(h.rateHz(now: 9.5) ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(h.received, 20)
    }

    func testLostAndDuplicate() {
        var h = LinkHealth()
        h.record(pkt(1), at: 0)
        h.record(pkt(2), at: 1)
        h.record(pkt(2), at: 1.01)  // tekrar
        h.record(pkt(5), at: 2)     // 3, 4 kayıp
        XCTAssertEqual(h.duplicates, 1)
        XCTAssertEqual(h.lost, 2)
        XCTAssertEqual(h.received, 3)
    }

    func testSeqWrapIsNotLoss() {
        var h = LinkHealth()
        h.record(pkt(0xFFFF), at: 0)
        h.record(pkt(0x0000), at: 1)
        XCTAssertEqual(h.lost, 0)
        XCTAssertEqual(h.robotResets, 0)
    }

    func testRobotReset() {
        var h = LinkHealth()
        h.record(pkt(500), at: 0)
        h.record(pkt(0), at: 1.2)
        XCTAssertEqual(h.robotResets, 1)
        XCTAssertEqual(h.lost, 0)
    }

    func testInterruptionCountedOverTwoSeconds() {
        var h = LinkHealth()
        h.record(pkt(0), at: 0)
        h.record(pkt(1), at: 1.9)
        h.record(pkt(2), at: 4.2)   // 2.3 s boşluk
        XCTAssertEqual(h.interruptions, 1)
        XCTAssertEqual(h.longestGap, 2.3, accuracy: 1e-9)
    }

    func testReconnectCount() {
        var h = LinkHealth()
        h.markConnected(at: 0)
        h.markDisconnected(at: 5)
        h.markConnected(at: 5.8)
        XCTAssertEqual(h.reconnects, 1)
    }

    func testWithFakeRobotSilence() {
        var robot = FakeRobot(scenario: .silence3s)
        var h = LinkHealth()
        for p in robot.advance(to: 15) { h.record(p, at: Double(p.robotTimeMs) / 1000) }
        XCTAssertEqual(h.interruptions, 1)
        XCTAssertGreaterThanOrEqual(h.longestGap, 2.9)
        XCTAssertEqual(h.lost, 0)
    }

    func testCSV() {
        var h = LinkHealth()
        h.markConnected(at: 10)
        h.record(pkt(7), at: 10.5)
        h.record(pkt(8), at: 11.5)
        let lines = h.csv().split(separator: "\n").map(String.init)
        XCTAssertEqual(lines[0], "t_s,event,seq,type,gap_s")
        XCTAssertEqual(lines[1], "0.000,connected,,,")
        XCTAssertEqual(lines[2], "0.500,packet,7,1,")
        XCTAssertEqual(lines[3], "1.500,packet,8,1,1.000")
        XCTAssertTrue(lines.last!.contains("longest_gap_s=1.000"))
    }

    func testFmt() {
        XCTAssertEqual(fmt(0), "0.000")
        XCTAssertEqual(fmt(1.5), "1.500")
        XCTAssertEqual(fmt(12.0456), "12.046")
        XCTAssertEqual(fmt(-0.25), "-0.250")
    }
}
