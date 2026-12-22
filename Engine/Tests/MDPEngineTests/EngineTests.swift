import XCTest
@testable import MDPEngine

final class EngineTests: XCTestCase {
    func testVersionIsSet() {
        XCTAssertEqual(Engine.version, "0.1.0")
    }
}
