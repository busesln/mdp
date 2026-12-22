import Foundation
import MDPEngine
import SwiftUI
import UIKit

/// Mühürlenmiş bir test kaydı (diskteki koşu klasörünün özeti).
struct RunRecord: Identifiable, Equatable {
    let id: String              // runId
    let seq: Int
    let task: TaskKind?
    let startedAt: Date
    let verdict: String         // PASS | FAIL | ABORTED
    let result: TaskResult?
    let dir: URL
    let videoURL: URL?
    let manifestSha256: String
    let qrPayload: String

    var passed: Bool { verdict == "PASS" }
}

/// Görev akışı (şartname §5.2 m.3-10, C4.3) + değiştirilemez kayıt (C4.4):
/// görev seç -> "Start Test" (t0 + koşu klasörü + kamera kaydı) -> canlı ölçüm, olay günlüğü -> End (elle/otomatik)
/// -> Engine'in gerekçeli kararı -> mühürle (hash'ler + Secure Enclave imzası + zincir).
@MainActor
final class TaskRunViewModel: ObservableObject {
    enum Phase: Equatable { case setup, running, finishing, finished }

    @Published var kind: TaskKind = .staticBalance
    @Published var direction: GuidanceDirection = .forward
    @Published private(set) var phase: Phase = .setup
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var current: RunRecord?
    @Published private(set) var history: [RunRecord] = []
    @Published private(set) var storeError: String?
    @Published private(set) var signerKind: String = "-"

    private(set) var store: RecordStore?
    private var writer: RunWriter?
    private var session: TaskSession?
    private var t0: Double = 0
    private var timer: Timer?
    private var lastVisionLog = -1.0
    private weak var tracking: TrackingViewModel?

    static var appVersion: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }

    init() {
        do {
            let signer = try DeviceSigner()
            signerKind = signer.kind.rawValue
            let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("records", isDirectory: true)
            let st = try RecordStore(root: root, signer: signer, verifier: signer, hashFile: DeviceSigner.hashFile(at:))
            // Çökme sonrası yarım kalan koşuları ABORTED olarak mühürle (sonradan PASS yapılamasın).
            _ = try? st.sealIncompleteRuns(appVersion: Self.appVersion)
            store = st
            reloadHistory()
        } catch {
            storeError = error.localizedDescription
        }
    }

    func attach(tracking: TrackingViewModel) {
        self.tracking = tracking
        tracking.onSnapshot = { [weak self] s in self?.feedVision(s) }
    }

    // MARK: - Akış

    func start() {
        guard phase == .setup || phase == .finished, let tracking, let store else { return }
        let started = Date()
        guard let w = try? store.beginRun(task: kind.rawValue, startedAt: started) else {
            storeError = "cannot create run folder"; return
        }
        writer = w
        session = TaskSession(kind: kind, guidanceDirection: direction)
        tracking.resetMeasurement()                 // mesafe/dönüş bu andan ölçülür
        t0 = hostNow()                              // şartname: Start = başlangıç zaman damgası
        elapsed = 0
        lastVisionLog = -1
        current = nil
        var startData = ["task": kind.rawValue, "app": Self.appVersion, "device": UIDevice.current.model,
                         "ios": UIDevice.current.systemVersion, "signer": signerKind]
        if kind == .guidance { startData["direction"] = direction.rawValue }
        w.append(RunEvent(t: 0, kind: "start", data: startData))
        let orientation = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.interfaceOrientation }.first ?? .portrait
        tracking.recorder.start(url: w.videoURL, transform: VideoRecorder.transform(for: orientation))
        phase = .running
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Kullanıcı "End Test".
    func endManually() { finish(by: .manual) }

    /// Yeni teste hazırlan (sonuç ekranından).
    func reset() {
        guard phase == .finished else { return }
        phase = .setup
        current = nil
        elapsed = 0
    }

    func reloadHistory() {
        guard let store else { return }
        history = store.manifests().reversed().map { Self.record(from: $0.manifest, dir: $0.dir, store: store) }
    }

    // MARK: - Girdiler

    func feedVision(_ s: TrackingSnapshot) {
        guard phase == .running, s.time >= t0 else { return }
        let t = s.time - t0
        let v = VisionSample(robot: s.robotVisible ? s.robot : nil, station: s.station, motion: s.state,
                             netDisplacementCm: s.netDisplacementCm, netForwardCm: s.netForwardCm,
                             pathLengthCm: s.pathLengthCm, totalTurnDeg: s.totalTurnDeg,
                             box: s.boxStatus, boxFell: s.boxFell)
        session?.addVision(v, at: t)
        if t - lastVisionLog >= 0.2 {                // konum izi: 5 Hz
            lastVisionLog = t
            var d: [String: String] = ["state": s.state.rawValue, "box": s.boxStatus.rawValue,
                                       "net_cm": Fmt.num(s.netDisplacementCm, 1), "turn_deg": Fmt.num(s.totalTurnDeg, 1)]
            if let r = v.robot { d["x"] = Fmt.num(r.x, 1); d["y"] = Fmt.num(r.y, 1); d["h"] = Fmt.num(r.headingDeg, 1) }
            if let dir = s.direction { d["dir"] = dir.rawValue }
            if let st = s.station { d["sx"] = Fmt.num(st.x, 1); d["sy"] = Fmt.num(st.y, 1) }
            writer?.append(RunEvent(t: t, kind: "vision", data: d))
        }
    }

    func feedTelemetry(_ p: Telemetry) {
        guard phase == .running else { return }
        let t = hostNow() - t0
        session?.addTelemetry(p, at: t)
        writer?.append(RunEvent(t: t, kind: "telemetry", data: ["hex": Hex.encode(p.encode())]))
    }

    // MARK: - İç

    private func tick() {
        guard phase == .running else { return }
        elapsed = hostNow() - t0
        if let reason = session?.checkAutoEnd(at: elapsed) { finish(by: reason) }
    }

    private func finish(by reason: EndReason) {
        guard phase == .running, let session, let writer, let store else { return }
        timer?.invalidate()
        timer = nil
        let end = hostNow() - t0
        elapsed = end
        let result = session.evaluate(endedAt: end, by: reason)
        writer.append(RunEvent(t: end, kind: "end", data: ["reason": reason.rawValue,
                                                            "verdict": result.passed ? "PASS" : "FAIL"]))
        phase = .finishing
        let app = Self.appVersion
        let seal: () -> Void = { [weak self] in
            // Mühürleme (video hash'i dahil) ana iş parçacığını dondurmasın.
            Task.detached(priority: .userInitiated) {
                let manifest = try? writer.seal(result: result, appVersion: app)
                await MainActor.run {
                    guard let self else { return }
                    if let m = manifest {
                        let rec = Self.record(from: m, dir: writer.dir, store: store)
                        self.current = rec
                        self.history.insert(rec, at: 0)
                    } else {
                        self.storeError = "seal failed"
                    }
                    self.writer = nil
                    self.phase = .finished
                }
            }
        }
        if let recorder = tracking?.recorder, recorder.isRecording {
            recorder.stop { _ in seal() }            // video dosyası kapanmadan hash'lenmez
        } else {
            seal()
        }
    }

    private static func record(from m: RunManifest, dir: URL, store: RecordStore) -> RunRecord {
        let hash = store.manifestSha256(in: dir) ?? ""
        let video = dir.appendingPathComponent("video.mov")
        return RunRecord(id: m.runId, seq: m.seq, task: TaskKind(rawValue: m.task), startedAt: m.startedAt,
                         verdict: m.verdict, result: store.result(in: dir), dir: dir,
                         videoURL: FileManager.default.fileExists(atPath: video.path) ? video : nil,
                         manifestSha256: hash, qrPayload: RecordStore.qrPayload(manifest: m, manifestSha256: hash))
    }
}
