import CoreGraphics
import CoreVideo
import Foundation
import MDPEngine

/// Bir karede görülen marker (çizim için).
struct SeenMarker: Identifiable, Equatable {
    var id: Int
    /// Köşeler, 0...1 normalize, kamera tamponu yönelimi (AVCapture "device point" ile aynı).
    var corners: [CGPoint]
}

/// Arayüze gönderilen anlık özet.
struct TrackingSnapshot: Equatable {
    /// Karenin zamanı (host saati, s).
    var time: Double = 0
    var markers: [SeenMarker] = []
    var floorLocked = false
    var floorVisible = false
    var robotVisible = false
    var boxVisible = false
    var stationVisible = false
    var robot: PlanarPose?
    var station: PlanarPose?
    var state: MotionState = .unknown
    var direction: MotionDirection?
    var speedCmS: Double = 0
    var netDisplacementCm: Double = 0
    var netForwardCm: Double = 0
    var pathLengthCm: Double = 0
    var totalTurnDeg: Double = 0
    var robotToStationCm: Double?
    var boxStatus: BoxStatus = .unknown
    var boxFell = false
    var cameraTiltDeg: Double?
    var fps: Double = 0
    var analysisMs: Double = 0
}

/// Kamera kuyruğunda çalışır: algıla -> zemine çevir -> Engine (MotionTracker, BoxMonitor).
/// Tüm durum bu kuyruğa hapsedilir; dışarıya yalnız `onSnapshot` ile değer tipi çıkar.
final class TrackingPipeline {
    var onSnapshot: ((TrackingSnapshot) -> Void)?

    private var floor: FloorFrame?
    private var floorSamples: [Pose] = []
    private var tracker = MotionTracker()
    private var box = BoxMonitor()
    private var station: PlanarPose?
    private var lastPublish = 0.0
    private var frameTimes: [Double] = []
    private var lastAnalysisMs = 0.0
    private var pendingTilt: [(Double, Double)] = []
    private let lock = NSLock()
    private var resetRequested = false
    private var unlockFloorRequested = false
    private var forcePublish = false

    #if !targetEnvironment(simulator)
    private let detector = MDPArucoDetector(markerSizes: MarkerConfig.sizesCm.reduce(into: [:]) {
        $0[NSNumber(value: $1.key)] = NSNumber(value: $1.value)
    })
    #endif

    /// Robottan gelen eğim (herhangi bir iş parçacığından).
    func addTilt(_ deg: Double, at t: Double) {
        lock.lock(); pendingTilt.append((deg, t)); lock.unlock()
    }

    /// Mesafe/dönüş ölçümünü sıfırla (yeni test başlangıcı).
    func resetMotion() { lock.lock(); resetRequested = true; lock.unlock() }

    /// Zemin referansını yeniden öğren (telefon yer değiştirdiyse).
    func relearnFloor() { lock.lock(); unlockFloorRequested = true; lock.unlock() }

    func process(_ pb: CVPixelBuffer, time t: Double, intrinsics k: CameraController.Intrinsics) {
        applyRequests()
        let t0 = CFAbsoluteTimeGetCurrent()
        let w = Double(CVPixelBufferGetWidth(pb)), h = Double(CVPixelBufferGetHeight(pb))

        var seen: [SeenMarker] = []
        var poses: [Int: Pose] = [:]
        #if !targetEnvironment(simulator)
        for m in detector.detect(in: pb, fx: k.fx, fy: k.fy, cx: k.cx, cy: k.cy) {
            let id = Int(m.markerId)
            seen.append(SeenMarker(id: id, corners: [m.c0, m.c1, m.c2, m.c3].map {
                CGPoint(x: $0.x / w, y: $0.y / h)
            }))
            if m.hasPose {
                poses[id] = Pose(rvec: Vec3(m.rx, m.ry, m.rz), tvec: Vec3(m.tx, m.ty, m.tz))
            }
        }
        #endif
        lastAnalysisMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        frameTimes.append(t)
        frameTimes.removeAll { $0 < t - 1 }

        // Zemin: ilk ~1 s'de görülen referans pozlarının ortalaması alınıp kilitlenir (telefon sabit).
        if floor == nil, let f = poses[MarkerConfig.floorID] {
            floorSamples.append(f)
            if floorSamples.count >= 20 { floor = FloorFrame(reference: Pose.average(floorSamples)) }
        }

        var robotPlanar: PlanarPose?
        var boxPlanar: PlanarPose?
        var camTilt: Double?
        if let floor {
            if let r = poses[MarkerConfig.robotID] {
                let p = floor.planar(r)
                robotPlanar = p
                camTilt = floor.tiltDeg(r)
                tracker.addPose(p, at: t)
            }
            if let b = poses[MarkerConfig.boxID] { boxPlanar = floor.planar(b) }
            if let s = poses[MarkerConfig.stationID] { station = floor.planar(s) }
            box.update(robot: robotPlanar, box: boxPlanar, at: t)
        }
        tracker.tick(now: t)
        box.tick(now: t)

        guard t - lastPublish >= 1.0 / 15 || forcePublish else { return }
        forcePublish = false
        lastPublish = t
        var s = TrackingSnapshot()
        s.time = t
        s.markers = seen
        s.floorLocked = floor != nil
        s.floorVisible = poses[MarkerConfig.floorID] != nil
        s.robotVisible = poses[MarkerConfig.robotID] != nil
        s.boxVisible = poses[MarkerConfig.boxID] != nil
        s.stationVisible = poses[MarkerConfig.stationID] != nil
        s.robot = robotPlanar ?? tracker.lastPose
        s.station = station
        s.state = tracker.state
        s.direction = tracker.direction
        s.speedCmS = tracker.speedCmS
        s.netDisplacementCm = tracker.netDisplacementCm
        s.netForwardCm = tracker.netForwardCm
        s.pathLengthCm = tracker.pathLengthCm
        s.totalTurnDeg = tracker.totalTurnDeg
        if let r = s.robot, let st = station { s.robotToStationCm = r.distance(to: st) }
        s.boxStatus = box.status
        s.boxFell = box.fellLatched
        s.cameraTiltDeg = camTilt
        s.fps = Double(frameTimes.count)
        s.analysisMs = lastAnalysisMs
        onSnapshot?(s)
    }

    private func applyRequests() {
        lock.lock()
        let tilts = pendingTilt; pendingTilt.removeAll()
        let reset = resetRequested; resetRequested = false
        let unlock = unlockFloorRequested; unlockFloorRequested = false
        lock.unlock()
        for (deg, t) in tilts { tracker.addTilt(deg, at: t) }
        if reset || unlock { tracker = MotionTracker(); box = BoxMonitor(); forcePublish = true }
        if unlock { floor = nil; floorSamples.removeAll(); station = nil }
    }
}
