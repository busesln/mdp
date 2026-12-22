// RecordStore.swift — değiştirilemez test kayıtları (şartname §5.2 son madde, C4.4; ROADMAP P5).
//
// Her koşu bir klasör:  runs/<seq 6 hane>-<uuid>/
//   events.jsonl   zaman damgalı olay günlüğü (her satır anında diske; çökmede en fazla son satır kaybolur)
//   video.mov      kamera kaydı (varsa)
//   result.json    TaskResult (karar + kriterler)
//   manifest.json  dosya hash'leri + sonuç özeti + önceki manifest hash'i (zincir) — İMZALANAN gövde
//   manifest.sig   { manifestSha256, signature, publicKey } — manifest.json baytlarının özeti imzalanır
// Kök:  head.json + head.sig — en son mühürlenen koşunun seq + manifest hash'i (son kaydın silinmesini yakalar)
//
// Uygulamada düzenleme/silme YOK. Herhangi bir baytın değişmesi, "FAIL"→"PASS" düzenlemesi, bir koşunun silinmesi
// veya sırasının değişmesi verify() ile yakalanır. İmza anahtarı iPhone'da Secure Enclave'de (dışarı çıkarılamaz);
// Engine yalnız RecordSigner/SignatureVerifier arayüzlerini bilir.

import Foundation

public protocol RecordSigner: Sendable {
    var publicKey: Data { get }
    func sign(_ digest: Data) throws -> Data
}

public protocol SignatureVerifier: Sendable {
    func verify(signature: Data, digest: Data, publicKey: Data) -> Bool
}

public struct ManifestFile: Codable, Equatable, Sendable {
    public var name: String
    public var sha256: String
    public var bytes: Int
}

public struct RunManifest: Codable, Equatable, Sendable {
    public var format = "mdp-run/1"
    public var seq: Int
    public var runId: String
    public var task: String
    public var startedAt: Date
    public var sealedAt: Date
    public var appVersion: String
    public var verdict: String            // "PASS" | "FAIL" | "ABORTED"
    public var durationS: Double?
    public var files: [ManifestFile]
    public var prevManifestSha256: String // zincir; ilk koşuda 64 sıfır
}

public struct SignatureEnvelope: Codable, Equatable, Sendable {
    public var digestSha256: String       // imzalanan gövdenin (manifest.json / head.json) SHA-256'sı
    public var signature: String          // base64
    public var publicKey: String          // base64
}

public struct ChainHead: Codable, Equatable, Sendable {
    public var seq: Int
    public var manifestSha256: String
    public var updatedAt: Date
}

/// Olay günlüğü satırı (events.jsonl).
public struct RunEvent: Codable, Equatable, Sendable {
    public var t: Double                  // Start'tan itibaren s (monoton saat)
    public var wall: Date                 // duvar saati (insan okuması için)
    public var kind: String               // start, telemetry, vision, end, note ...
    public var data: [String: String]

    public init(t: Double, wall: Date = Date(), kind: String, data: [String: String] = [:]) {
        self.t = t; self.wall = wall; self.kind = kind; self.data = data
    }
}

public struct VerificationIssue: Equatable, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable {
        case manifestMissing, manifestUnreadable, signatureMissing, signatureInvalid, digestMismatch
        case fileMissing, fileHashMismatch, fileSizeMismatch, unlistedFile
        case chainBroken, seqGap, headMissing, headInvalid, headMismatch, resultMismatch
    }
    public var kind: Kind
    public var run: String?
    public var detail: String
    public var description: String { "\(kind.rawValue)\(run.map { " [\($0)]" } ?? ""): \(detail)" }
}

public struct VerificationReport: Equatable, Sendable {
    public var runsChecked: Int
    public var issues: [VerificationIssue]
    public var ok: Bool { issues.isEmpty }
}

public enum RecordError: Error, Equatable {
    case alreadySealed, notStarted, io(String)
}

private let zeroHash = String(repeating: "0", count: 64)

private func encoder() -> JSONEncoder {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .prettyPrinted]
    e.dateEncodingStrategy = .iso8601
    return e
}

private func decoder() -> JSONDecoder {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
}

/// Bir koşunun yazıcısı. Olaylar anında diske eklenir; `seal` ile mühürlenir.
public final class RunWriter: @unchecked Sendable {
    public let dir: URL
    public let runId: String
    public let task: String
    public let startedAt: Date
    public var videoURL: URL { dir.appendingPathComponent("video.mov") }

    private let lock = NSLock()
    private var handle: FileHandle?
    private var sealed = false
    private unowned let store: RecordStore

    /// fresh = true: yeni günlük; false: yarım kalmış günlüğün sonuna ekle (çökme sonrası mühürleme).
    init(store: RecordStore, dir: URL, runId: String, task: String, startedAt: Date, fresh: Bool = true) throws {
        self.store = store
        self.dir = dir
        self.runId = runId
        self.task = task
        self.startedAt = startedAt
        let events = dir.appendingPathComponent("events.jsonl")
        if fresh || !FileManager.default.fileExists(atPath: events.path) {
            _ = FileManager.default.createFile(atPath: events.path, contents: nil)
        }
        let h = try FileHandle(forWritingTo: events)
        try h.seekToEnd()
        handle = h
    }

    /// Bir olayı günlüğe ekler (tek satır JSON, anında yazılır).
    public func append(_ e: RunEvent) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(e) else { return }
        line.append(0x0A)
        lock.lock(); defer { lock.unlock() }
        guard !sealed, let handle else { return }
        handle.write(line)
    }

    /// Sonucu yazar, dosyaları hash'ler, manifest'i imzalar, zinciri ilerletir.
    @discardableResult
    public func seal(result: TaskResult?, appVersion: String, verdictOverride: String? = nil) throws -> RunManifest {
        lock.lock()
        if sealed { lock.unlock(); throw RecordError.alreadySealed }
        sealed = true
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
        lock.unlock()
        return try store.seal(writer: self, result: result, appVersion: appVersion, verdictOverride: verdictOverride)
    }
}

public final class RecordStore: @unchecked Sendable {
    public let root: URL
    private let signer: RecordSigner
    private let verifier: SignatureVerifier
    private let hashFile: (URL) throws -> (hex: String, bytes: Int)
    private let lock = NSLock()

    public var runsDir: URL { root.appendingPathComponent("runs", isDirectory: true) }

    public init(root: URL, signer: RecordSigner, verifier: SignatureVerifier,
                hashFile: @escaping (URL) throws -> (hex: String, bytes: Int) = SHA256.hashFile(at:)) throws {
        self.root = root
        self.signer = signer
        self.verifier = verifier
        self.hashFile = hashFile
        try FileManager.default.createDirectory(at: root.appendingPathComponent("runs"), withIntermediateDirectories: true)
    }

    // MARK: - Yazma

    public func beginRun(task: String, startedAt: Date = Date(), runId: UUID = UUID()) throws -> RunWriter {
        lock.lock(); defer { lock.unlock() }
        let seq = nextSeqLocked()
        let dir = runsDir.appendingPathComponent(String(format: "%06d-%@", seq, runId.uuidString))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        // Mühürlenene kadar seq'i rezerve et (klasör adı).
        return try RunWriter(store: self, dir: dir, runId: runId.uuidString, task: task, startedAt: startedAt)
    }

    fileprivate func seal(writer w: RunWriter, result: TaskResult?, appVersion: String,
                          verdictOverride: String?) throws -> RunManifest {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        let enc = encoder()
        if let result {
            try enc.encode(result).write(to: w.dir.appendingPathComponent("result.json"))
        }
        // Klasördeki (manifest dışı) tüm dosyalar listelenir ve hash'lenir.
        let names = try fm.contentsOfDirectory(atPath: w.dir.path)
            .filter { $0 != "manifest.json" && $0 != "manifest.sig" && !$0.hasPrefix(".") }
            .sorted()
        var files: [ManifestFile] = []
        for n in names {
            let r = try hashFile(w.dir.appendingPathComponent(n))
            files.append(ManifestFile(name: n, sha256: r.hex, bytes: r.bytes))
        }
        let head = readHead()
        let seq = Self.seq(of: w.dir.lastPathComponent) ?? ((head?.seq ?? 0) + 1)
        let verdict = verdictOverride ?? (result.map { $0.passed ? "PASS" : "FAIL" } ?? "ABORTED")
        let m = RunManifest(seq: seq, runId: w.runId, task: w.task, startedAt: w.startedAt, sealedAt: Date(),
                            appVersion: appVersion, verdict: verdict, durationS: result?.durationS, files: files,
                            prevManifestSha256: head?.manifestSha256 ?? zeroHash)
        let body = try enc.encode(m)
        try body.write(to: w.dir.appendingPathComponent("manifest.json"))
        try writeSigned(body, envelopeAt: w.dir.appendingPathComponent("manifest.sig"))
        let digest = SHA256.hex(body)
        let newHead = ChainHead(seq: seq, manifestSha256: digest, updatedAt: Date())
        let headBody = try enc.encode(newHead)
        try headBody.write(to: root.appendingPathComponent("head.json"))
        try writeSigned(headBody, envelopeAt: root.appendingPathComponent("head.sig"))
        return m
    }

    /// Çökme sonrası: manifest'i olmayan (yarıda kalmış) koşuları "ABORTED" olarak mühürler.
    /// Böylece yarım bir koşu sonradan "PASS" diye tamamlanamaz.
    @discardableResult
    public func sealIncompleteRuns(appVersion: String) throws -> [RunManifest] {
        var out: [RunManifest] = []
        for dir in runDirectories() where !FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path) {
            let parts = dir.lastPathComponent.split(separator: "-", maxSplits: 1)
            let runId = parts.count == 2 ? String(parts[1]) : UUID().uuidString
            let task = firstEventTask(in: dir) ?? "unknown"
            let started = firstEventWall(in: dir) ?? Date()
            let w = try RunWriter(store: self, dir: dir, runId: runId, task: task, startedAt: started, fresh: false)
            w.append(RunEvent(t: -1, kind: "aborted", data: ["reason": "app terminated before End Test"]))
            out.append(try w.seal(result: nil, appVersion: appVersion, verdictOverride: "ABORTED"))
        }
        return out
    }

    // MARK: - Okuma

    public func manifests() -> [(dir: URL, manifest: RunManifest)] {
        runDirectories().compactMap { d in
            guard let data = try? Data(contentsOf: d.appendingPathComponent("manifest.json")),
                  let m = try? decoder().decode(RunManifest.self, from: data) else { return nil }
            return (d, m)
        }
    }

    public func result(in dir: URL) -> TaskResult? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("result.json")) else { return nil }
        return try? decoder().decode(TaskResult.self, from: data)
    }

    /// Jüri için QR metni: format|seq|görev|karar|süre|manifest hash (tam).
    public static func qrPayload(manifest m: RunManifest, manifestSha256: String) -> String {
        let d = m.durationS.map { String(format: "%.1f", $0) } ?? "-"
        return "MDP1|\(m.seq)|\(m.task)|\(m.verdict)|\(d)s|\(manifestSha256)"
    }

    public func manifestSha256(in dir: URL) -> String? {
        (try? Data(contentsOf: dir.appendingPathComponent("manifest.json"))).map(SHA256.hex)
    }

    // MARK: - Doğrulama

    public func verify() -> VerificationReport {
        var issues: [VerificationIssue] = []
        let dirs = runDirectories()
        var prevHash = zeroHash
        var expectedSeq = 1
        var lastDigest: String?
        var lastSeq = 0

        for dir in dirs {
            let name = dir.lastPathComponent
            let mURL = dir.appendingPathComponent("manifest.json")
            guard let body = try? Data(contentsOf: mURL) else {
                issues.append(.init(kind: .manifestMissing, run: name, detail: "manifest.json missing (unsealed run)"))
                continue
            }
            guard let m = try? decoder().decode(RunManifest.self, from: body) else {
                issues.append(.init(kind: .manifestUnreadable, run: name, detail: "manifest.json cannot be parsed"))
                continue
            }
            let digest = SHA256.hex(body)
            checkSignature(body: body, envelopeURL: dir.appendingPathComponent("manifest.sig"), run: name, issues: &issues)

            if m.seq != expectedSeq {
                issues.append(.init(kind: .seqGap, run: name, detail: "expected seq \(expectedSeq), found \(m.seq) (run deleted or reordered)"))
            }
            if m.prevManifestSha256 != prevHash {
                issues.append(.init(kind: .chainBroken, run: name, detail: "previous-manifest hash does not match"))
            }
            if Self.seq(of: name) != m.seq {
                issues.append(.init(kind: .seqGap, run: name, detail: "folder seq differs from manifest seq"))
            }

            // dosyalar
            let listed = Set(m.files.map(\.name))
            for f in m.files {
                let u = dir.appendingPathComponent(f.name)
                guard FileManager.default.fileExists(atPath: u.path) else {
                    issues.append(.init(kind: .fileMissing, run: name, detail: f.name)); continue
                }
                if let r = try? hashFile(u) {
                    if r.bytes != f.bytes { issues.append(.init(kind: .fileSizeMismatch, run: name, detail: f.name)) }
                    if r.hex != f.sha256 { issues.append(.init(kind: .fileHashMismatch, run: name, detail: f.name)) }
                }
            }
            let present = Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { $0 != "manifest.json" && $0 != "manifest.sig" && !$0.hasPrefix(".") })
            for extra in present.subtracting(listed).sorted() {
                issues.append(.init(kind: .unlistedFile, run: name, detail: extra))
            }
            // karar tutarlılığı: manifest özeti result.json ile aynı mı
            if let r = result(in: dir) {
                let v = r.passed ? "PASS" : "FAIL"
                if v != m.verdict { issues.append(.init(kind: .resultMismatch, run: name, detail: "manifest \(m.verdict) vs result.json \(v)")) }
            }

            prevHash = digest
            expectedSeq = m.seq + 1
            lastDigest = digest
            lastSeq = m.seq
        }

        // zincir başı: son koşu silinmiş mi?
        let headURL = root.appendingPathComponent("head.json")
        if let body = try? Data(contentsOf: headURL) {
            checkSignature(body: body, envelopeURL: root.appendingPathComponent("head.sig"), run: "head", issues: &issues)
            if let head = try? decoder().decode(ChainHead.self, from: body) {
                if head.seq != lastSeq || head.manifestSha256 != (lastDigest ?? zeroHash) {
                    issues.append(.init(kind: .headMismatch, run: nil,
                                        detail: "head says seq \(head.seq), store ends at seq \(lastSeq) (last run deleted or replaced)"))
                }
            } else {
                issues.append(.init(kind: .headInvalid, run: nil, detail: "head.json cannot be parsed"))
            }
        } else if !dirs.isEmpty {
            issues.append(.init(kind: .headMissing, run: nil, detail: "head.json missing"))
        }
        return VerificationReport(runsChecked: dirs.count, issues: issues)
    }

    // MARK: - İç

    func runDirectories() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: runsDir.path)) ?? []
        return names.filter { Self.seq(of: $0) != nil }.sorted().map { runsDir.appendingPathComponent($0, isDirectory: true) }
    }

    static func seq(of folder: String) -> Int? {
        guard folder.count > 7, folder[folder.index(folder.startIndex, offsetBy: 6)] == "-" else { return nil }
        return Int(folder.prefix(6))
    }

    private func nextSeqLocked() -> Int {
        let maxDir = runDirectories().compactMap { Self.seq(of: $0.lastPathComponent) }.max() ?? 0
        return max(maxDir, readHead()?.seq ?? 0) + 1
    }

    private func readHead() -> ChainHead? {
        guard let d = try? Data(contentsOf: root.appendingPathComponent("head.json")) else { return nil }
        return try? decoder().decode(ChainHead.self, from: d)
    }

    private func writeSigned(_ body: Data, envelopeAt url: URL) throws {
        let digest = Data(SHA256.hash(body))
        let sig = try signer.sign(digest)
        let env = SignatureEnvelope(digestSha256: hexString([UInt8](digest)), signature: sig.base64EncodedString(),
                                    publicKey: signer.publicKey.base64EncodedString())
        try encoder().encode(env).write(to: url)
    }

    private func checkSignature(body: Data, envelopeURL: URL, run: String, issues: inout [VerificationIssue]) {
        guard let envData = try? Data(contentsOf: envelopeURL),
              let env = try? decoder().decode(SignatureEnvelope.self, from: envData),
              let sig = Data(base64Encoded: env.signature), let pk = Data(base64Encoded: env.publicKey) else {
            issues.append(.init(kind: .signatureMissing, run: run, detail: envelopeURL.lastPathComponent)); return
        }
        let digest = SHA256.hash(body)
        if hexString(digest) != env.digestSha256 {
            issues.append(.init(kind: .digestMismatch, run: run, detail: "\(envelopeURL.lastPathComponent): signed body changed"))
        }
        // Yalnız bu cihazın anahtarı kabul edilir (başka anahtarla yeniden imzalama yakalanır).
        if pk != signer.publicKey || !verifier.verify(signature: sig, digest: Data(digest), publicKey: pk) {
            issues.append(.init(kind: .signatureInvalid, run: run, detail: envelopeURL.lastPathComponent))
        }
    }

    private func firstEvent(in dir: URL) -> RunEvent? {
        guard let text = try? String(contentsOf: dir.appendingPathComponent("events.jsonl"), encoding: .utf8),
              let first = text.split(separator: "\n").first else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(RunEvent.self, from: Data(first.utf8))
    }
    private func firstEventTask(in dir: URL) -> String? { firstEvent(in: dir)?.data["task"] }
    private func firstEventWall(in dir: URL) -> Date? { firstEvent(in: dir)?.wall }
}
