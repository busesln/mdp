import AVFoundation
import CoreMedia
import Foundation
import MDPEngine

/// Kamera takibi ekranının durumu. Kamera + TrackingPipeline'ı yönetir.
@MainActor
final class TrackingViewModel: ObservableObject {
    enum CameraStatus: Equatable { case idle, running, denied, unavailable, failed }

    @Published private(set) var snapshot = TrackingSnapshot()
    @Published private(set) var status: CameraStatus = .idle
    @Published var focusLocked = false {
        didSet { camera.lockFocusAndExposure(focusLocked) }
    }

    let camera = CameraController()
    let recorder = VideoRecorder()
    private let pipeline = TrackingPipeline()
    /// Her yeni özet için (görev oturumu besler).
    var onSnapshot: (@MainActor (TrackingSnapshot) -> Void)?

    init() {
        pipeline.onSnapshot = { [weak self] s in
            Task { @MainActor in
                self?.snapshot = s
                self?.onSnapshot?(s)
            }
        }
        let p = pipeline, rec = recorder
        camera.onFrame = { pb, t, k, sb in
            p.process(pb, time: t, intrinsics: k)
            rec.append(sb)
        }
    }

    func start() async {
        #if targetEnvironment(simulator)
        status = .unavailable
        return
        #else
        guard status != .running else { return }
        guard await CameraController.requestAccess() else { status = .denied; return }
        do {
            try camera.configure()
            camera.start()
            status = .running
        } catch {
            status = .failed
        }
        #endif
    }

    func stop() {
        camera.stop()
        if status == .running { status = .idle }
    }

    /// Robot telemetrisinden eğim (toparlanma tespiti). Kamera kareleriyle aynı saat tabanı (host clock).
    func feedTilt(_ deg: Double) {
        pipeline.addTilt(deg, at: hostNow())
    }

    func resetMeasurement() { pipeline.resetMotion() }
    func relearnFloor() { pipeline.relearnFloor() }
}

/// Tüm görev zamanlaması için tek saat: host saati (kamera kare zaman damgalarıyla aynı taban), s.
func hostNow() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
