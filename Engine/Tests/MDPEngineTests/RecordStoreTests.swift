import XCTest
@testable import MDPEngine

/// Testlerde Secure Enclave yerine HMAC tabanlı sahte imzalayıcı (aynı arayüz).
struct FakeSigner: RecordSigner, SignatureVerifier {
    let secret: [UInt8]
    var publicKey: Data { Data(SHA256.hash(secret)) }          // "açık anahtar" = sırrın özeti (yalnız test)
    func sign(_ digest: Data) throws -> Data { Data(SHA256.hmac(key: secret, message: [UInt8](digest))) }
    func verify(signature: Data, digest: Data, publicKey: Data) -> Bool {
        publicKey == self.publicKey && signature == Data(SHA256.hmac(key: secret, message: [UInt8](digest)))
    }
}

/// ROADMAP P5 kabulü: 1 bayt değişikliği, FAIL→PASS düzenlemesi, koşu silme -> "Doğrula" geçersiz der.
final class RecordStoreTests: XCTestCase {
    var root: URL!
    let signer = FakeSigner(secret: Array("device-key".utf8))

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mdp-store-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func store(_ s: FakeSigner? = nil) throws -> RecordStore {
        let k = s ?? signer
        return try RecordStore(root: root, signer: k, verifier: k)
    }

    private func result(_ pass: Bool) -> TaskResult {
        TaskResult(task: .guidance, passed: pass, durationS: 12.3, endedBy: .auto,
                   criteria: [Criterion("distance", pass, measured: pass ? "1.00 m" : "0.76 m", required: "0.80 m–1.20 m")],
                   metrics: ["net_displacement_cm": pass ? 100 : 76], notes: [])
    }

    @discardableResult
    private func addRun(_ st: RecordStore, pass: Bool, video: Bool = true) throws -> (URL, RunManifest) {
        let w = try st.beginRun(task: "guidance")
        w.append(RunEvent(t: 0, kind: "start", data: ["task": "guidance"]))
        w.append(RunEvent(t: 1.0, kind: "telemetry", data: ["hex": "02 01 02 01"]))
        if video { try Data(repeating: 0xAB, count: 50_000).write(to: w.videoURL) }
        let m = try w.seal(result: result(pass), appVersion: "0.5.0")
        return (w.dir, m)
    }

    private func kinds(_ r: VerificationReport) -> Set<VerificationIssue.Kind> { Set(r.issues.map(\.kind)) }

    // MARK: Olumlu

    func testSealAndVerifyChain() throws {
        let st = try store()
        let (_, m1) = try addRun(st, pass: false)
        let (_, m2) = try addRun(st, pass: true)
        XCTAssertEqual(m1.seq, 1)
        XCTAssertEqual(m2.seq, 2)
        XCTAssertEqual(m1.prevManifestSha256, String(repeating: "0", count: 64))
        XCTAssertEqual(m2.prevManifestSha256, st.manifestSha256(in: st.runDirectories()[0]))
        XCTAssertEqual(Set(m2.files.map(\.name)), ["events.jsonl", "result.json", "video.mov"])
        XCTAssertEqual(m1.verdict, "FAIL")
        XCTAssertEqual(m2.verdict, "PASS")
        let r = st.verify()
        XCTAssertTrue(r.ok, r.issues.description)
        XCTAssertEqual(r.runsChecked, 2)
    }

    func testEmptyStoreVerifies() throws {
        XCTAssertTrue(try store().verify().ok)
    }

    func testEventsAreOnDiskBeforeSeal() throws {
        let st = try store()
        let w = try st.beginRun(task: "staticBalance")
        for i in 0..<10 { w.append(RunEvent(t: Double(i), kind: "telemetry", data: ["i": "\(i)"])) }
        // seal ÇAĞRILMADAN dosyada olmalı (uygulama zorla kapanırsa veri kaybı yok)
        let text = try String(contentsOf: w.dir.appendingPathComponent("events.jsonl"), encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").count, 10)
    }

    func testReopenedStoreContinuesChain() throws {
        try addRun(try store(), pass: true)
        let st2 = try store()                         // uygulama yeniden açıldı
        let (_, m) = try addRun(st2, pass: true)
        XCTAssertEqual(m.seq, 2)
        XCTAssertTrue(st2.verify().ok)
    }

    func testQRPayload() throws {
        let st = try store()
        let (dir, m) = try addRun(st, pass: true)
        let h = st.manifestSha256(in: dir)!
        XCTAssertEqual(RecordStore.qrPayload(manifest: m, manifestSha256: h), "MDP1|1|guidance|PASS|12.3s|\(h)")
    }

    // MARK: Kurcalama -> geçersiz

    func testOneByteChangeInVideoDetected() throws {
        let st = try store()
        let (dir, _) = try addRun(st, pass: true)
        var v = try Data(contentsOf: dir.appendingPathComponent("video.mov"))
        v[1234] ^= 0x01
        try v.write(to: dir.appendingPathComponent("video.mov"))
        XCTAssertEqual(kinds(st.verify()), [.fileHashMismatch])
    }

    func testFailToPassEditInResultDetected() throws {
        let st = try store()
        let (dir, _) = try addRun(st, pass: false)
        let u = dir.appendingPathComponent("result.json")
        let edited = try String(contentsOf: u, encoding: .utf8).replacingOccurrences(of: "\"passed\" : false", with: "\"passed\" : true")
        try edited.write(to: u, atomically: true, encoding: .utf8)
        let k = kinds(st.verify())
        XCTAssertTrue(k.contains(.fileHashMismatch), "\(k)")
        XCTAssertTrue(k.contains(.resultMismatch), "\(k)")
    }

    func testFailToPassEditInManifestDetected() throws {
        let st = try store()
        let (dir, _) = try addRun(st, pass: false)
        let u = dir.appendingPathComponent("manifest.json")
        let edited = try String(contentsOf: u, encoding: .utf8).replacingOccurrences(of: "\"FAIL\"", with: "\"PASS\"")
        try edited.write(to: u, atomically: true, encoding: .utf8)
        let k = kinds(st.verify())
        XCTAssertTrue(k.contains(.digestMismatch), "\(k)")
        XCTAssertTrue(k.contains(.signatureInvalid), "\(k)")
        XCTAssertTrue(k.contains(.headMismatch), "\(k)")
    }

    func testDeletingMiddleRunDetected() throws {
        let st = try store()
        try addRun(st, pass: true); try addRun(st, pass: false); try addRun(st, pass: true)
        try FileManager.default.removeItem(at: st.runDirectories()[1])
        let k = kinds(st.verify())
        XCTAssertTrue(k.contains(.seqGap), "\(k)")
        XCTAssertTrue(k.contains(.chainBroken), "\(k)")
    }

    func testDeletingLastRunDetected() throws {
        let st = try store()
        try addRun(st, pass: true); try addRun(st, pass: false)
        try FileManager.default.removeItem(at: st.runDirectories()[1])     // başarısız son koşuyu sil
        XCTAssertEqual(kinds(st.verify()), [.headMismatch])
    }

    func testDeletedFileDetected() throws {
        let st = try store()
        let (dir, _) = try addRun(st, pass: true)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("video.mov"))
        XCTAssertEqual(kinds(st.verify()), [.fileMissing])
    }

    func testExtraFileDetected() throws {
        let st = try store()
        let (dir, _) = try addRun(st, pass: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("fake-result.json"))
        XCTAssertEqual(kinds(st.verify()), [.unlistedFile])
    }

    func testResignWithOtherKeyDetected() throws {
        let st = try store()
        let (dir, _) = try addRun(st, pass: false)
        // saldırgan manifest'i değiştirip KENDİ anahtarıyla yeniden imzalar
        let attacker = FakeSigner(secret: Array("attacker".utf8))
        let u = dir.appendingPathComponent("manifest.json")
        let body = Data(try String(contentsOf: u, encoding: .utf8).replacingOccurrences(of: "\"FAIL\"", with: "\"PASS\"").utf8)
        try body.write(to: u)
        let digest = Data(SHA256.hash(body))
        let env = SignatureEnvelope(digestSha256: hexString([UInt8](digest)),
                                    signature: try attacker.sign(digest).base64EncodedString(),
                                    publicKey: attacker.publicKey.base64EncodedString())
        try JSONEncoder().encode(env).write(to: dir.appendingPathComponent("manifest.sig"))
        let k = kinds(st.verify())
        XCTAssertTrue(k.contains(.signatureInvalid), "\(k)")
    }

    // MARK: Çökme

    func testIncompleteRunSealedAsAborted() throws {
        let st = try store()
        try addRun(st, pass: true)
        let w = try st.beginRun(task: "integrated")
        w.append(RunEvent(t: 0, kind: "start", data: ["task": "integrated"]))
        w.append(RunEvent(t: 3, kind: "telemetry"))
        // uygulama burada çöktü: seal yok
        XCTAssertTrue(kinds(st.verify()).contains(.manifestMissing))

        let st2 = try store()
        let sealed = try st2.sealIncompleteRuns(appVersion: "0.5.0")
        XCTAssertEqual(sealed.count, 1)
        XCTAssertEqual(sealed[0].verdict, "ABORTED")
        XCTAssertEqual(sealed[0].task, "integrated")
        XCTAssertEqual(sealed[0].seq, 2)
        let text = try String(contentsOf: w.dir.appendingPathComponent("events.jsonl"), encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").count, 3, "eski olaylar korunmalı + 'aborted'")
        XCTAssertTrue(st2.verify().ok, st2.verify().issues.description)
        // sonraki koşu zinciri sürdürür
        let (_, m) = try addRun(st2, pass: true)
        XCTAssertEqual(m.seq, 3)
        XCTAssertTrue(st2.verify().ok)
    }

    func testCannotSealTwice() throws {
        let st = try store()
        let w = try st.beginRun(task: "guidance")
        try w.seal(result: result(true), appVersion: "0.5.0")
        XCTAssertThrowsError(try w.seal(result: result(true), appVersion: "0.5.0"))
    }
}
