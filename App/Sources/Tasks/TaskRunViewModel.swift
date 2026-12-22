import Foundation
import MDPEngine
import SwiftUI
import UIKit

/// Bir test koşusunun kaydı (P5'te değiştirilemez diske yazılır; P4'te bellekte).
struct RunRecord: Identifiable, Equatable {
    let id: UUID
    let task: TaskKind
    let direction: GuidanceDirection?
    let startedAt: Date
    let result: TaskResult
    let videoURL: URL?
}

/// Görev akışı (şartname §5.2 m.3-10, C4.3):
/// görev seç -> "Start Test" (t0 + kamera kaydı) -> canlı ölçüm + zamanlayıcı -> "End Test" veya otomatik bitiş
/// -> Engine'in gerekçeli PASS/FAIL kararı.
@MainActor
final class TaskRunViewModel: ObservableObject {
    enum Phase: Equatable { case setup, running, finishing, finished }

    @Published var kind: TaskKind = .staticBalance
    @Published var direction: GuidanceDirection = .forward
    @Published private(set) var phase: Phase = .setup
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var current: RunRecord?
    @Published private(set) var history: [RunRecord] = []

    private var session: TaskSession?
    private var t0: Double = 0
    private var startedAt = Date()
    private var timer: Timer?
    private weak var tracking: TrackingViewModel?

    func attach(tracking: TrackingViewModel) {
        self.tracking = tracking
        tracking.onSnapshot = { [weak self] s in self?.feedVision(s) }
    }

    // MARK: - Akış

    func start() {
        guard phase == .setup || phase == .finished, let tracking else { return }
        session = TaskSession(kind: kind, guidanceDirection: direction)
        tracking.resetMeasurement()                 // mesafe/dönüş bu andan ölçülür
        t0 = hostNow()                              // şartname: Start = başlangıç zaman damgası
        startedAt = Date()
        elapsed = 0
        current = nil
        let orientation = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.interfaceOrientation }.first ?? .portrait
        tracking.recorder.start(url: Self.videoURL(for: startedAt), transform: VideoRecorder.transform(for: orientation))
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

    // MARK: - Girdiler

    func feedVision(_ s: TrackingSnapshot) {
        guard phase == .running, s.time >= t0 else { return }
        let v = VisionSample(robot: s.robotVisible ? s.robot : nil, station: s.station, motion: s.state,
                             netDisplacementCm: s.netDisplacementCm, netForwardCm: s.netForwardCm,
                             pathLengthCm: s.pathLengthCm, totalTurnDeg: s.totalTurnDeg,
                             box: s.boxStatus, boxFell: s.boxFell)
        session?.addVision(v, at: s.time - t0)
    }

    func feedTelemetry(_ p: Telemetry) {
        guard phase == .running else { return }
        session?.addTelemetry(p, at: hostNow() - t0)
    }

    // MARK: - İç

    private func tick() {
        guard phase == .running else { return }
        elapsed = hostNow() - t0
        if let reason = session?.checkAutoEnd(at: elapsed) { finish(by: reason) }
    }

    private func finish(by reason: EndReason) {
        guard phase == .running, let session else { return }
        timer?.invalidate()
        timer = nil
        let end = hostNow() - t0
        elapsed = end
        let result = session.evaluate(endedAt: end, by: reason)
        phase = .finishing
        let kind = self.kind, dir: GuidanceDirection? = kind == .guidance ? direction : nil, started = startedAt
        let finalize: (URL?) -> Void = { [weak self] url in
            guard let self else { return }
            let rec = RunRecord(id: UUID(), task: kind, direction: dir, startedAt: started, result: result, videoURL: url)
            self.current = rec
            self.history.insert(rec, at: 0)
            self.phase = .finished
        }
        if let recorder = tracking?.recorder, recorder.isRecording {
            recorder.stop { url in Task { @MainActor in finalize(url) } }
        } else {
            finalize(nil)
        }
    }

    private static func videoURL(for date: Date) -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("runs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("run-\(Int(date.timeIntervalSince1970 * 1000)).mov")
    }
}
