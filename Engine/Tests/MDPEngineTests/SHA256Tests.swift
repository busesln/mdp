import XCTest
@testable import MDPEngine

/// NIST FIPS 180-4 / RFC 4231 test vektörleri.
final class SHA256Tests: XCTestCase {
    private func h(_ s: String) -> String { hexString(SHA256.hash(Array(s.utf8))) }

    func testEmpty() {
        XCTAssertEqual(h(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testABC() {
        XCTAssertEqual(h("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testTwoBlock() {
        XCTAssertEqual(h("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testMillionA() {
        var s = SHA256()
        let chunk = [UInt8](repeating: 0x61, count: 1000)
        for _ in 0..<1000 { s.update(chunk) }
        XCTAssertEqual(hexString(s.finalize()), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    /// Parça sınırları sonucu değiştirmemeli (akış).
    func testStreamingEqualsOneShot() {
        let data = (0..<1000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
        for split in [0, 1, 55, 56, 63, 64, 65, 500, 999] {
            var s = SHA256()
            s.update(Array(data[..<split])); s.update(Array(data[split...]))
            XCTAssertEqual(s.finalize(), SHA256.hash(data), "split \(split)")
        }
    }

    func testFileHash() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sha-\(UUID()).bin")
        let data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0) })
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try SHA256.hashFile(at: url)
        XCTAssertEqual(r.bytes, 3_000_000)
        XCTAssertEqual(r.hex, SHA256.hex(data))
    }

    func testHMACRFC4231Case2() {
        let mac = SHA256.hmac(key: Array("Jefe".utf8), message: Array("what do ya want for nothing?".utf8))
        XCTAssertEqual(hexString(mac), "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
    }
}
