// Geometry.swift — kamera koordinatlarındaki marker pozlarını zemin düzlemine (cm, derece) çevirir.
//
// Koordinat kuralları:
//  - Kamera çerçevesi (OpenCV): x sağ, y aşağı, z ileri (görüntüye doğru). Birim: cm.
//  - Marker çerçevesi (OpenCV ArUco, IPPE_SQUARE): merkez orijin, x sağ kenara, y ÜST kenara, z marker yüzeyinden dışarı.
//    Pose(R, t): p_cam = R * p_marker + t.
//  - Zemin çerçevesi: yere düz konan referans marker'ı (ID 10) tanımlar. x/y zeminde, z yukarı (sağ el kuralı).
//    Saat yönünün tersine (yukarıdan bakınca) açı pozitif → SOLA dönüş pozitif.
//  - Robotun "önü": robot marker'ının ÜST kenarı (+y) robotun ön tarafına bakacak şekilde yapıştırılır.

import Foundation

public struct Vec3: Equatable, Sendable {
    public var x, y, z: Double
    public init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }

    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public func dot(_ b: Vec3) -> Double { x * b.x + y * b.y + z * b.z }
    public func cross(_ b: Vec3) -> Vec3 { Vec3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x) }
    public var length: Double { sqrt(dot(self)) }
    public var normalized: Vec3 { let l = length; return l > 0 ? self * (1 / l) : self }
}

/// 3x3 matris (satır öncelikli).
public struct Mat3: Equatable, Sendable {
    public var m: [Double]   // 9 eleman
    public init(_ m: [Double]) { precondition(m.count == 9); self.m = m }
    public static let identity = Mat3([1, 0, 0, 0, 1, 0, 0, 0, 1])

    /// Sütunlardan kur (her sütun bir eksen).
    public init(columns c0: Vec3, _ c1: Vec3, _ c2: Vec3) {
        self.m = [c0.x, c1.x, c2.x, c0.y, c1.y, c2.y, c0.z, c1.z, c2.z]
    }

    public func column(_ i: Int) -> Vec3 { Vec3(m[i], m[3 + i], m[6 + i]) }
    public var transposed: Mat3 { Mat3([m[0], m[3], m[6], m[1], m[4], m[7], m[2], m[5], m[8]]) }

    public static func * (a: Mat3, v: Vec3) -> Vec3 {
        Vec3(a.m[0] * v.x + a.m[1] * v.y + a.m[2] * v.z,
             a.m[3] * v.x + a.m[4] * v.y + a.m[5] * v.z,
             a.m[6] * v.x + a.m[7] * v.y + a.m[8] * v.z)
    }

    public static func * (a: Mat3, b: Mat3) -> Mat3 {
        var r = [Double](repeating: 0, count: 9)
        for i in 0..<3 { for j in 0..<3 { for k in 0..<3 { r[3 * i + j] += a.m[3 * i + k] * b.m[3 * k + j] } } }
        return Mat3(r)
    }

    /// Rodrigues vektöründen (OpenCV rvec) dönme matrisi.
    public static func rodrigues(_ r: Vec3) -> Mat3 {
        let th = r.length
        if th < 1e-12 { return .identity }
        let k = r * (1 / th)
        let c = cos(th), s = sin(th), v = 1 - c
        return Mat3([
            c + k.x * k.x * v, k.x * k.y * v - k.z * s, k.x * k.z * v + k.y * s,
            k.y * k.x * v + k.z * s, c + k.y * k.y * v, k.y * k.z * v - k.x * s,
            k.z * k.x * v - k.y * s, k.z * k.y * v + k.x * s, c + k.z * k.z * v,
        ])
    }

    /// Eksen-açı (radyan) dönmesi.
    public static func rotation(axis: Vec3, angle: Double) -> Mat3 { rodrigues(axis.normalized * angle) }
}

/// Katı cisim dönüşümü: p_cam = R * p_local + t.
public struct Pose: Equatable, Sendable {
    public var R: Mat3
    public var t: Vec3
    public init(R: Mat3, t: Vec3) { self.R = R; self.t = t }
    /// OpenCV solvePnP çıktısından (rvec, tvec).
    public init(rvec: Vec3, tvec: Vec3) { self.R = Mat3.rodrigues(rvec); self.t = tvec }

    public func apply(_ p: Vec3) -> Vec3 { R * p + t }
    public var inverse: Pose { let rt = R.transposed; return Pose(R: rt, t: (rt * t) * -1) }
    public static func * (a: Pose, b: Pose) -> Pose { Pose(R: a.R * b.R, t: a.R * b.t + a.t) }

    /// Gürültülü pozların ortalaması: konum aritmetik ortalama; dönme için x/y eksenlerinin ortalaması
    /// + Gram-Schmidt (küçük saçılımda yeterli). Zemin referansını kilitlerken kullanılır.
    public static func average(_ poses: [Pose]) -> Pose {
        precondition(!poses.isEmpty)
        let n = Double(poses.count)
        var t = Vec3(0, 0, 0), x = Vec3(0, 0, 0), y = Vec3(0, 0, 0)
        for p in poses { t = t + p.t; x = x + p.R.column(0); y = y + p.R.column(1) }
        t = t * (1 / n)
        let ex = x.normalized
        let ey = (y - ex * y.dot(ex)).normalized
        return Pose(R: Mat3(columns: ex, ey, ex.cross(ey)), t: t)
    }
}

/// Zemindeki 2B konum + yön.
public struct PlanarPose: Equatable, Sendable {
    public var x: Double          // cm
    public var y: Double          // cm
    public var headingDeg: Double // (-180, 180], 0 = zemin +x; sola dönüş pozitif
    public init(x: Double, y: Double, headingDeg: Double) { self.x = x; self.y = y; self.headingDeg = headingDeg }

    public func distance(to o: PlanarPose) -> Double { hypot(o.x - x, o.y - y) }
}

/// Zemin referans marker'ının kameradaki pozu ile tanımlanan zemin çerçevesi.
public struct FloorFrame: Sendable {
    /// zemin -> kamera
    public let floorToCamera: Pose
    private let cameraToFloor: Pose

    public init(reference: Pose) {
        floorToCamera = reference
        cameraToFloor = reference.inverse
    }

    /// Kamera çerçevesindeki noktayı zemin çerçevesine taşır (z = zeminden yükseklik, cm).
    public func toFloor(_ pCam: Vec3) -> Vec3 { cameraToFloor.apply(pCam) }

    /// Bir marker pozunu (marker -> kamera) zemin düzlemine izdüşürür.
    /// Marker robotun üstünde, zeminden yüksekte olsa da konum doğru çıkar (z atılır).
    /// Yön: marker'ın +y ekseninin (robotun önü) zemine izdüşümü.
    public func planar(_ marker: Pose) -> PlanarPose {
        let markerToFloor = cameraToFloor * marker
        let c = markerToFloor.t
        let fwd = markerToFloor.R.column(1)    // marker +y, zemin çerçevesinde
        let heading = atan2(fwd.y, fwd.x) * 180 / .pi
        return PlanarPose(x: c.x, y: c.y, headingDeg: heading)
    }

    /// Marker yüzeyinin zeminle yaptığı açı (derece). Robot üstündeki marker için ≈ gövde eğimi
    /// (kamera tabanlı çapraz kontrol; asıl eğim robotun IMU'sundan gelir).
    public func tiltDeg(_ marker: Pose) -> Double {
        let n = (cameraToFloor * marker).R.column(2)
        return acos(max(-1, min(1, n.z))) * 180 / .pi
    }
}

/// Açıyı (-180, 180] aralığına getirir.
public func wrapDeg(_ a: Double) -> Double {
    var x = a.truncatingRemainder(dividingBy: 360)
    if x <= -180 { x += 360 }
    if x > 180 { x -= 360 }
    return x
}
