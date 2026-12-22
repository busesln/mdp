import Foundation

/// Basılı markerlar (scripts/make_markers.py ile üretilir, DICT_4X4_50).
/// Boyut = siyah karenin DIŞ kenarı (cm). Baskıdan sonra cetvelle ölçüp gerekirse buradan düzelt.
enum MarkerConfig {
    static let robotID = 0
    static let boxID = 1
    static let stationID = 2
    static let floorID = 10

    static let sizesCm: [Int: Double] = [
        robotID: 8.0,     // robotun üstü (≥8x8 cm düz alan, ROADMAP §7)
        boxID: 5.0,       // ilaç kutusunun kapağı
        stationID: 8.0,   // şarj istasyonu
        floorID: 18.0,    // zemin referansı (A4)
    ]
}
