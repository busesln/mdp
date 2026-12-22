// BoxMonitor.swift — ilaç kutusu robotun üstünde mi? (şartname §5.2 m.10 "taşınan nesnenin durumu", §7: kutu düşerse FAIL)
//
// İki kanıt kaynağı:
//  1. Kutu kapağındaki ArUco marker'ı (ID 1): robot marker'ına göre konumu öğrenilir; sapma = düşme.
//  2. Görüntüden kutu tanıma (BoxDetector, kullanıcının Colab'da eğiteceği Core ML modeli): "robotun üstünde kutu
//     görülüyor mu" + güven skoru. Model gelene kadar bu girdi kullanılmaz.
// Herhangi biri "kutu robotta" diyorsa kutu görülmüş sayılır; marker sapması ise kesin düşme kanıtıdır.

import Foundation

public enum BoxStatus: String, Sendable {
    case unknown   // henüz öğrenilmedi / robot görünmüyor
    case onRobot
    case missing   // robot görünüyor ama kutu kanıtı yok (örtülme olabilir)
    case fell      // kutu robottan ayrıldı (kesin) veya uzun süre kayıp — MANDALLI
}

public struct BoxConfig: Sendable {
    public var learnSeconds = 1.0        // başta robot+kutu birlikte bu kadar görülünce göreli konum öğrenilir
    public var maxOffsetCm = 8.0         // öğrenilen konumdan bu kadar sapma = kutu yerinden oynadı
    public var offsetPersist = 0.5       // sapma bu kadar sürerse düştü
    public var missingAfter = 1.5        // kanıt yoksa "missing"
    public var fellAfterMissing = 4.0    // bu kadar uzun kayıp = düştü sayılır
    public var detectorMinConfidence = 0.5
    public init() {}
}

public struct BoxMonitor: Sendable {
    public let config: BoxConfig
    public private(set) var status: BoxStatus = .unknown
    /// Düşme bir kez tespit edildiyse koşu sonuna kadar true (karar bunu kullanır).
    public private(set) var fellLatched = false
    /// Robot çerçevesinde öğrenilen kutu konumu (cm): x = sağ, y = ön.
    public private(set) var learnedOffset: (x: Double, y: Double)?
    public private(set) var lastDeviationCm: Double?

    private var learnSamples: [(t: Double, x: Double, y: Double)] = []
    private var lastEvidence: Double?
    private var offsetSince: Double?
    private var lastRobotSeen: Double?

    public init(config: BoxConfig = BoxConfig()) { self.config = config }

    /// Kamera karesi (marker kanıtı). robot/box: o karede görülen pozlar (yoksa nil).
    public mutating func update(robot: PlanarPose?, box: PlanarPose?, at t: Double) {
        if robot != nil { lastRobotSeen = t }
        if let r = robot, let b = box {
            let off = relative(box: b, robot: r)
            if let learned = learnedOffset {
                let dev = hypot(off.x - learned.x, off.y - learned.y)
                lastDeviationCm = dev
                if dev > config.maxOffsetCm {
                    if offsetSince == nil { offsetSince = t }
                    if t - offsetSince! >= config.offsetPersist { latchFell() }
                } else {
                    offsetSince = nil
                    lastEvidence = t
                }
            } else {
                learnSamples.append((t, off.x, off.y))
                if let first = learnSamples.first, t - first.t >= config.learnSeconds {
                    let n = Double(learnSamples.count)
                    learnedOffset = (learnSamples.reduce(0) { $0 + $1.x } / n, learnSamples.reduce(0) { $0 + $1.y } / n)
                }
                lastEvidence = t
            }
        }
        // Robot görünmüyor ama kutu görünüyorsa tek başına karar verilmez.
        refresh(at: t)
    }

    /// Görüntüden kutu tanıma (Core ML) kanıtı: robotun üstünde kutu görülüyor mu.
    public mutating func updateDetector(boxOnRobot: Bool, confidence: Double, at t: Double) {
        if boxOnRobot && confidence >= config.detectorMinConfidence { lastEvidence = t }
        refresh(at: t)
    }

    /// Kanıt gelmeden zaman ilerledi.
    public mutating func tick(now t: Double) { refresh(at: t) }

    private mutating func refresh(at t: Double) {
        if fellLatched { status = .fell; return }
        guard learnedOffset != nil || lastEvidence != nil else { status = .unknown; return }
        guard let rs = lastRobotSeen, t - rs <= config.missingAfter else { status = .unknown; return }
        let since = lastEvidence.map { t - $0 } ?? .infinity
        if since <= config.missingAfter {
            status = offsetSince == nil ? .onRobot : .missing
        } else if since >= config.fellAfterMissing {
            latchFell()
        } else {
            status = .missing
        }
    }

    private mutating func latchFell() {
        fellLatched = true
        status = .fell
    }

    /// Kutunun robot çerçevesindeki konumu (x = sağ, y = ön), cm.
    private func relative(box b: PlanarPose, robot r: PlanarPose) -> (x: Double, y: Double) {
        let h = r.headingDeg * .pi / 180
        let dx = b.x - r.x, dy = b.y - r.y
        let front = dx * cos(h) + dy * sin(h)
        let right = dx * sin(h) - dy * cos(h)
        return (right, front)
    }
}
