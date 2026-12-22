import Foundation
import MDPEngine

/// Bağlantı durumu (UI'da gösterilir).
enum ConnectionState: Equatable {
    case idle
    case bluetoothOff
    case unauthorized
    case unsupported
    case scanning
    case connecting
    case discovering      // servis/karakteristik aranıyor
    case connected        // bildirimlere abone, paket bekleniyor/geliyor
    case reconnecting     // koptu, otomatik yeniden bağlanıyor
}

struct DiscoveredDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
    var rssi: Int
}

enum SourceEvent {
    case state(ConnectionState)
    case devices([DiscoveredDevice])
    case packet(Telemetry, receivedAt: TimeInterval)
    case decodeError(String)
}

/// Telemetri kaynağı: gerçek robot (BLE) veya sahte robot (FakeRobot).
/// KURAL: Kaynaklar robota HİÇBİR ŞEY yazmaz (şartname §5.1) — yalnız dinler.
protocol TelemetrySource: AnyObject {
    var onEvent: ((SourceEvent) -> Void)? { get set }
    func start()
    func stop()
    func connect(to id: UUID)
    func disconnect()
}

/// Monoton telefon saati (s). Duvar saati değişse de geri gitmez.
func monotonicNow() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
