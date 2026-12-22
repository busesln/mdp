import XCTest
@testable import MDPEngine

final class EngineTests: XCTestCase {
    func testVersionIsSet() {
        XCTAssertFalse(Engine.version.isEmpty)
    }
}
