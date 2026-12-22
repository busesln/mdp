// LinkHealth.swift — BLE bağlantı sağlığı (şartname §5.2: 1 Hz veri, bağlantı 2 s'den fazla kesilmez).
// Zaman, telefonun monoton saatiyle (saniye) verilir; robot saatine güvenilmez.

public enum LinkStatus: String, Sendable {
    case noData      // henüz paket yok
    case ok          // son paket ≤ 1.5 s önce (ROADMAP P2 hedefi)
    case late        // 1.5 s < yaş ≤ 2.0 s
    case interrupted // yaş > 2.0 s — şartname ihlali
}

public struct LinkLogEntry: Equatable, Sendable {
    public enum Kind: String, Sendable { case packet, connected, disconnected, robotReset }
    public var t: Double          // telefon saati (s), oturum başından itibaren
    public var kind: Kind
    public var seq: UInt16?
    public var type: UInt8?
    public var gap: Double?       // önceki pakete göre (yalnız packet)
}

public struct LinkHealth: Sendable {
    public static let okAge = 1.5
    public static let maxAllowedGap = 2.0   // şartname §5.2

    public let rateWindow: Double
    public private(set) var received = 0
    public private(set) var lost = 0
    public private(set) var duplicates = 0
    public private(set) var robotResets = 0
    public private(set) var reconnects = 0
    /// Bağlıyken iki paket arasındaki en uzun süre (s). Kopma süresi de dahildir.
    public private(set) var longestGap = 0.0
    /// 2 s'yi aşan boşluk sayısı (şartname ihlali sayacı).
    public private(set) var interruptions = 0
    public private(set) var lastPacketAt: Double?
    public private(set) var log: [LinkLogEntry] = []

    private var lastSeq: UInt16?
    private var periodicTimes: [Double] = []
    private var origin: Double?
    private var connectedOnce = false

    public init(rateWindow: Double = 10) {
        self.rateWindow = rateWindow
    }

    public mutating func markConnected(at t: Double) {
        if origin == nil { origin = t }
        if connectedOnce { reconnects += 1 }
        connectedOnce = true
        log.append(LinkLogEntry(t: rel(t), kind: .connected))
    }

    public mutating func markDisconnected(at t: Double) {
        if origin == nil { origin = t }
        log.append(LinkLogEntry(t: rel(t), kind: .disconnected))
    }

    public mutating func record(_ p: Telemetry, at t: Double) {
        if origin == nil { origin = t }
        var gap: Double?
        if let last = lastPacketAt {
            let g = t - last
            gap = g
            longestGap = max(longestGap, g)
            if g > Self.maxAllowedGap { interruptions += 1 }
        }
        lastPacketAt = t

        if let ls = lastSeq {
            let diff = p.seq &- ls
            if diff == 0 {
                duplicates += 1
                return   // tekrarlanan paket: istatistiğe ve log'a girmez
            } else if diff < 0x8000 {
                lost += Int(diff) - 1
            } else {
                // seq geri gitti: robot yeniden başladı
                robotResets += 1
                log.append(LinkLogEntry(t: rel(t), kind: .robotReset, seq: p.seq))
            }
        }
        lastSeq = p.seq
        received += 1

        if p.type == .periodic {
            periodicTimes.append(t)
            periodicTimes.removeAll { $0 < t - rateWindow }
        }
        log.append(LinkLogEntry(t: rel(t), kind: .packet, seq: p.seq, type: p.typeRaw, gap: gap))
    }

    /// Son paketin yaşı (s).
    public func age(now: Double) -> Double? {
        lastPacketAt.map { now - $0 }
    }

    public func status(now: Double) -> LinkStatus {
        guard let a = age(now: now) else { return .noData }
        if a <= Self.okAge { return .ok }
        if a <= Self.maxAllowedGap { return .late }
        return .interrupted
    }

    /// Periyodik paket hızı (Hz), son `rateWindow` saniyede. En az 2 paket gerekir.
    public func rateHz(now: Double) -> Double? {
        let recent = periodicTimes.filter { $0 >= now - rateWindow }
        guard recent.count >= 2, let first = recent.first, let last = recent.last, last > first else { return nil }
        return Double(recent.count - 1) / (last - first)
    }

    /// Link raporu (CSV) — ROADMAP P2 testi için dışa aktarılır.
    public func csv() -> String {
        var s = "t_s,event,seq,type,gap_s\n"
        for e in log {
            s += "\(fmt(e.t)),\(e.kind.rawValue),\(e.seq.map { String($0) } ?? ""),\(e.type.map { String($0) } ?? ""),\(e.gap.map(fmt) ?? "")\n"
        }
        s += "# received=\(received) lost=\(lost) duplicates=\(duplicates) robot_resets=\(robotResets) "
        s += "reconnects=\(reconnects) longest_gap_s=\(fmt(longestGap)) interruptions_over_2s=\(interruptions)\n"
        return s
    }

    private func rel(_ t: Double) -> Double { t - (origin ?? t) }
}

/// Foundation'sız sabit 3 ondalık biçim (Linux/iOS aynı çıktı).
func fmt(_ x: Double) -> String {
    let neg = x < 0
    let ms = Int((abs(x) * 1000).rounded())
    let frac = ms % 1000
    let f = frac < 10 ? "00\(frac)" : frac < 100 ? "0\(frac)" : "\(frac)"
    return (neg && ms != 0 ? "-" : "") + "\(ms / 1000).\(f)"
}
