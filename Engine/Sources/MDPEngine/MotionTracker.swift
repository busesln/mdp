// MotionTracker.swift — kamera ile ölçülen robot pozlarından hız, hareket durumu, yön ve mesafe.
// Şartname §5.2 m.8: hareket durumu (hareket, dönüş, statik denge, toparlanma) + yön (ileri, geri, sağ, sol) canlı.
// ROADMAP §4 eşikleri; histerezis etiket titremesini önler.
// Mesafe YALNIZ kameradan (şartname §7 m.5); robot odometrisi burada kullanılmaz.

import Foundation

public enum MotionState: String, Sendable {
    case unknown     // robot görünmüyor / yeterli veri yok
    case stationary  // statik denge
    case moving
    case turning
    case recovering  // eğim > 5° ve azalıyor (robot IMU'sundan)
}

public enum MotionDirection: String, Sendable {
    case forward, backward, left, right
}

public struct MotionConfig: Sendable {
    public var velocityWindow = 0.5        // s — hız için doğrusal regresyon penceresi
    public var dwell = 0.2                 // s — yeni durum bu kadar sürmeden etikete yansımaz (titreme önleme)
    public var pathStepCm = 2.0            // yol uzunluğuna eklenecek en küçük adım (gürültü eşiği)
    public var staticExit = 5.0            // cm/s: statikten harekete
    public var staticEnter = 3.0           // cm/s: hareketten statiğe
    public var turnEnter = 15.0            // °/s
    public var turnExit = 10.0             // °/s
    public var recoveryTiltDeg = 5.0
    public var lostAfter = 0.5             // s — bu süre poz yoksa .unknown
    public init() {}
}

public struct MotionTracker: Sendable {
    public let config: MotionConfig
    public private(set) var state: MotionState = .unknown
    public private(set) var direction: MotionDirection?
    public private(set) var speedCmS: Double = 0          // işaretli: + ileri, - geri
    public private(set) var yawRateDegS: Double = 0       // + sola
    public private(set) var pathLengthCm: Double = 0      // toplam yol (gürültü eşiği uygulanmış)
    public private(set) var startPose: PlanarPose?
    public private(set) var lastPose: PlanarPose?
    public private(set) var lastPoseTime: Double?
    /// Başlangıçtan bu yana toplam dönüş (°, + sola). Sarma (wrap) giderilmiş.
    public private(set) var totalTurnDeg: Double = 0

    private var samples: [(t: Double, x: Double, y: Double, h: Double)] = []   // h: sarılmamış heading
    private var lastTilt: (t: Double, deg: Double)?
    private var tiltDecreasing = false
    private var pathAnchor: PlanarPose?
    private var startUnwrapped: Double?
    private var candidate: (state: MotionState, dir: MotionDirection?, since: Double)?
    private var lastUnwrapped: Double?

    public init(config: MotionConfig = MotionConfig()) { self.config = config }

    /// Net yer değiştirme (başlangıç -> son), cm. Görev kararı bunu kullanır.
    public var netDisplacementCm: Double {
        guard let a = startPose, let b = lastPose else { return 0 }
        return a.distance(to: b)
    }

    /// Net yer değiştirmenin başlangıç yönüne göre işareti: + ileri, - geri.
    public var netForwardCm: Double {
        guard let a = startPose, let b = lastPose else { return 0 }
        let h = a.headingDeg * .pi / 180
        return (b.x - a.x) * cos(h) + (b.y - a.y) * sin(h)
    }

    /// Kameradan yeni robot pozu.
    public mutating func addPose(_ p: PlanarPose, at t: Double) {
        if startPose == nil { startPose = p; pathAnchor = p }
        // sarma giderme: -179° -> +179° geçişi 358° değil -2° sayılır
        let h = lastUnwrapped.map { $0 + wrapDeg(p.headingDeg - $0) } ?? p.headingDeg
        if startUnwrapped == nil { startUnwrapped = h }
        lastUnwrapped = h
        totalTurnDeg = h - (startUnwrapped ?? h)
        samples.append((t, p.x, p.y, h))
        samples.removeAll { $0.t < t - config.velocityWindow }
        lastPose = p
        lastPoseTime = t

        // Yol uzunluğu: pencere ortalamasıyla yumuşatılmış konum + en küçük adım eşiği (gürültü yola eklenmez).
        let n = Double(samples.count)
        let smooth = PlanarPose(x: samples.reduce(0) { $0 + $1.x } / n, y: samples.reduce(0) { $0 + $1.y } / n,
                                headingDeg: p.headingDeg)
        if let a = pathAnchor, a.distance(to: smooth) >= config.pathStepCm {
            pathLengthCm += a.distance(to: smooth)
            pathAnchor = smooth
        }

        computeRates()
        classify(now: t)
    }

    /// Robottan gelen eğim (toparlanma tespiti için).
    public mutating func addTilt(_ deg: Double, at t: Double) {
        if let last = lastTilt, t > last.t {
            tiltDecreasing = abs(deg) < abs(last.deg) - 0.05
        }
        lastTilt = (t, deg)
        classify(now: t)
    }

    /// Zaman ilerledi ama poz gelmedi (robot görünmüyor) — durum güncellemesi.
    public mutating func tick(now t: Double) {
        classify(now: t)
    }

    private mutating func computeRates() {
        guard samples.count >= 3, let f = samples.first, let l = samples.last, l.t - f.t >= 0.15 else {
            speedCmS = 0; yawRateDegS = 0; return
        }
        let vx = slope(samples.map { ($0.t, $0.x) })
        let vy = slope(samples.map { ($0.t, $0.y) })
        let vh = slope(samples.map { ($0.t, $0.h) })
        let h = (lastPose?.headingDeg ?? 0) * .pi / 180
        // ileri bileşen işaretli hız; yan kayma büyüklüğe eklenir
        let along = vx * cos(h) + vy * sin(h)
        let mag = hypot(vx, vy)
        speedCmS = along >= 0 ? mag : -mag
        yawRateDegS = vh
    }

    private mutating func classify(now t: Double) {
        guard let lt = lastPoseTime, t - lt <= config.lostAfter else {
            state = .unknown; direction = nil; candidate = nil; return
        }
        let (s, d) = rawClassification()
        if s == state && d == direction { candidate = nil; return }
        // İlk geçerli durum (unknown'dan çıkış) bekletilmez.
        if state == .unknown { state = s; direction = d; candidate = nil; return }
        if let c = candidate, c.state == s, c.dir == d {
            if t - c.since >= config.dwell { state = s; direction = d; candidate = nil }
        } else {
            candidate = (s, d, t)
        }
    }

    /// Histerezisli anlık sınıflandırma (bekleme süresi uygulanmadan).
    private func rawClassification() -> (MotionState, MotionDirection?) {
        if let tilt = lastTilt, abs(tilt.deg) > config.recoveryTiltDeg, tiltDecreasing {
            return (.recovering, nil)
        }
        let speed = abs(speedCmS), yaw = abs(yawRateDegS)
        let turning = state == .turning ? yaw > config.turnExit : yaw > config.turnEnter
        let moving = state == .moving ? speed > config.staticEnter : speed > config.staticExit
        if turning && !(moving && speed > 2 * config.staticExit) {
            return (.turning, yawRateDegS > 0 ? .left : .right)
        } else if moving {
            return (.moving, speedCmS >= 0 ? .forward : .backward)
        }
        return (.stationary, nil)
    }
}

/// En küçük kareler eğimi (dy/dt).
func slope(_ pts: [(Double, Double)]) -> Double {
    let n = Double(pts.count)
    guard n >= 2 else { return 0 }
    let mt = pts.reduce(0) { $0 + $1.0 } / n
    let mv = pts.reduce(0) { $0 + $1.1 } / n
    var num = 0.0, den = 0.0
    for (t, v) in pts { num += (t - mt) * (v - mv); den += (t - mt) * (t - mt) }
    return den > 0 ? num / den : 0
}
