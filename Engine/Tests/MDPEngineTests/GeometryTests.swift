import XCTest
@testable import MDPEngine

/// Sentetik sahne: telefon tripodda ~1 m yükseklikte, zemine ~45° bakıyor.
enum Scene {
    /// zemin -> kamera dönüşümü (kamera z ekseni zemine doğru eğik bakar).
    static func camera(heightCm: Double = 100, pitchDeg: Double = 45, yawDeg: Double = 0,
                       offset: Vec3 = Vec3(0, -120, 0)) -> Pose {
        // Kamera eksenleri zemin çerçevesinde: önce aşağı bakan kamera, sonra pitch/yaw.
        let p = pitchDeg * .pi / 180, yw = yawDeg * .pi / 180
        let fwd = Vec3(sin(yw) * sin(p), cos(yw) * sin(p), -cos(p))          // kamera +z (bakış)
        let right = Vec3(cos(yw), -sin(yw), 0)                               // kamera +x
        let down = fwd.cross(right).normalized                               // kamera +y (görüntüde aşağı); right x down = fwd
        let camToFloorR = Mat3(columns: right, down, fwd)
        let camPos = offset + Vec3(0, 0, heightCm)
        let camToFloor = Pose(R: camToFloorR, t: camPos)
        return camToFloor.inverse
    }

    /// Zemindeki bir nesnenin üstündeki marker'ın pozu (marker -> zemin).
    static func markerOnFloor(x: Double, y: Double, headingDeg: Double, heightCm: Double = 0,
                              tiltDeg: Double = 0) -> Pose {
        // marker +y = robotun önü = heading yönü; marker +z yukarı.
        let h = headingDeg * .pi / 180
        let fwd = Vec3(cos(h), sin(h), 0)
        let up = Vec3(0, 0, 1)
        let right = fwd.cross(up)
        var R = Mat3(columns: right, fwd, up)
        if tiltDeg != 0 {
            // gövde öne eğilir: sağ eksen etrafında dönme
            R = Mat3.rotation(axis: right, angle: -tiltDeg * .pi / 180) * R
        }
        return Pose(R: R, t: Vec3(x, y, heightCm))
    }

    /// marker -> kamera (kameranın göreceği poz).
    static func observe(_ markerToFloor: Pose, camera floorToCam: Pose) -> Pose { floorToCam * markerToFloor }
}

final class GeometryTests: XCTestCase {
    func testRodriguesMatchesAxisAngle() {
        let R = Mat3.rodrigues(Vec3(0, 0, .pi / 2))
        let v = R * Vec3(1, 0, 0)
        XCTAssertEqual(v.x, 0, accuracy: 1e-12)
        XCTAssertEqual(v.y, 1, accuracy: 1e-12)
    }

    func testPoseInverse() {
        let p = Pose(rvec: Vec3(0.3, -0.2, 0.9), tvec: Vec3(10, -4, 70))
        let q = p * p.inverse
        let v = q.apply(Vec3(1, 2, 3))
        XCTAssertEqual(v.x, 1, accuracy: 1e-9)
        XCTAssertEqual(v.y, 2, accuracy: 1e-9)
        XCTAssertEqual(v.z, 3, accuracy: 1e-9)
    }

    func testCameraLooksAtFloor() {
        // Zemin orijini kameranın önünde (z > 0) olmalı.
        let cam = Scene.camera()
        XCTAssertGreaterThan(cam.apply(Vec3(0, 0, 0)).z, 0)
    }

    func testPlanarRecoversPositionAndHeading() {
        let cam = Scene.camera(yawDeg: 12)
        let floor = FloorFrame(reference: Scene.observe(Scene.markerOnFloor(x: 0, y: 0, headingDeg: 90), camera: cam))
        for (x, y, h, z) in [(0.0, 0.0, 90.0, 0.0), (35, 80, 0, 25), (-40, 150, 135, 25), (10, 60, -90, 30)] {
            let obs = Scene.observe(Scene.markerOnFloor(x: x, y: y, headingDeg: h, heightCm: z), camera: cam)
            let p = floor.planar(obs)
            XCTAssertEqual(p.x, x, accuracy: 1e-6)
            XCTAssertEqual(p.y, y, accuracy: 1e-6)
            XCTAssertEqual(wrapDeg(p.headingDeg - h), 0, accuracy: 1e-6)
        }
    }

    /// Marker robotun üstünde (25 cm yüksekte): zemin düzlemi varsayımı yapılsaydı paralaks hatası olurdu;
    /// tam 3B poz kullandığımız için konum doğru.
    func testElevatedMarkerHasNoParallaxError() {
        let cam = Scene.camera()
        let floor = FloorFrame(reference: Scene.observe(Scene.markerOnFloor(x: 0, y: 0, headingDeg: 90), camera: cam))
        let a = floor.planar(Scene.observe(Scene.markerOnFloor(x: 0, y: 50, headingDeg: 90, heightCm: 25), camera: cam))
        let b = floor.planar(Scene.observe(Scene.markerOnFloor(x: 0, y: 150, headingDeg: 90, heightCm: 25), camera: cam))
        XCTAssertEqual(a.distance(to: b), 100, accuracy: 1e-6)
    }

    func testTiltFromMarker() {
        let cam = Scene.camera()
        let floor = FloorFrame(reference: Scene.observe(Scene.markerOnFloor(x: 0, y: 0, headingDeg: 90), camera: cam))
        let obs = Scene.observe(Scene.markerOnFloor(x: 0, y: 80, headingDeg: 30, heightCm: 25, tiltDeg: 8), camera: cam)
        XCTAssertEqual(floor.tiltDeg(obs), 8, accuracy: 1e-6)
        // eğim konumu bozmaz (marker merkezi aynı)
        XCTAssertEqual(floor.planar(obs).y, 80, accuracy: 1e-6)
    }

    func testPoseAverage() {
        var rng = SplitMix64(seed: 9)
        let truth = Pose(rvec: Vec3(0.4, -0.3, 1.1), tvec: Vec3(5, -10, 120))
        var samples: [Pose] = []
        for _ in 0..<50 {
            let jitter = Mat3.rodrigues(Vec3(rng.nextSignedUnit(), rng.nextSignedUnit(), rng.nextSignedUnit()) * 0.01)
            samples.append(Pose(R: jitter * truth.R,
                                t: truth.t + Vec3(rng.nextSignedUnit(), rng.nextSignedUnit(), rng.nextSignedUnit()) * 0.5))
        }
        let avg = Pose.average(samples)
        XCTAssertLessThan((avg.t - truth.t).length, 0.3)
        let d = avg.R.transposed * truth.R          // ~ birim matris
        XCTAssertEqual(d.m[0], 1, accuracy: 1e-3)
        XCTAssertEqual(d.m[4], 1, accuracy: 1e-3)
        XCTAssertEqual(d.m[8], 1, accuracy: 1e-3)
        // ortogonal (geçerli dönme)
        XCTAssertEqual(avg.R.column(0).dot(avg.R.column(1)), 0, accuracy: 1e-9)
        XCTAssertEqual(avg.R.column(2).length, 1, accuracy: 1e-9)
    }

    func testWrapDeg() {
        XCTAssertEqual(wrapDeg(190), -170, accuracy: 1e-12)
        XCTAssertEqual(wrapDeg(-190), 170, accuracy: 1e-12)
        XCTAssertEqual(wrapDeg(180), 180, accuracy: 1e-12)
        XCTAssertEqual(wrapDeg(-180), 180, accuracy: 1e-12)
        XCTAssertEqual(wrapDeg(720 + 45), 45, accuracy: 1e-12)
    }
}
