import Foundation
import MDPEngine
import SwiftUI

/// Bağlantı + canlı telemetri durumu. Ekranlar yalnız bunu gözler.
///
/// Başlatma argümanları (simülatör / UI testleri / ekran görüntüsü):
///   -fakeScenario <ad>   sahte robotu bu senaryoyla seç ve otomatik bağlan (ör. staticBalance)
///   -autoConfirm YES     bağlantıyı otomatik onayla
@MainActor
final class LinkViewModel: ObservableObject {
    enum SourceKind: String, CaseIterable, Identifiable {
        case robot, simulated
        var id: String { rawValue }
    }

    @Published var sourceKind: SourceKind = .robot
    @Published var scenario: FakeScenario = .staticBalance
    @Published private(set) var state: ConnectionState = .idle
    @Published private(set) var devices: [DiscoveredDevice] = []
    @Published private(set) var connectedName: String?
    @Published private(set) var latest: Telemetry?
    @Published private(set) var health = LinkHealth()
    @Published private(set) var lastError: String?
    /// Kullanıcı bağlantıyı onayladı mı (şartname §5.2 m.2).
    @Published private(set) var confirmed = false
    /// Arayüzdeki "yaş" göstergesi için 4 Hz yenilenen saat.
    @Published private(set) var now: TimeInterval = monotonicNow()

    private var source: TelemetrySource?
    /// Her telemetri paketinde çağrılır (ör. kamera takibine eğim beslemek için).
    var onTelemetry: (@MainActor (Telemetry) -> Void)?
    private var ticker: Timer?
    private var autoConnect = false
    private var autoConfirm = false

    init() {
        let defaults = UserDefaults.standard
        if let name = defaults.string(forKey: "fakeScenario"), let sc = FakeScenario(rawValue: name) {
            sourceKind = .simulated
            scenario = sc
            autoConnect = true
            autoConfirm = defaults.bool(forKey: "autoConfirm")
        }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = monotonicNow() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
        if autoConnect { startScan() }
    }

    // MARK: - Eylemler

    func startScan() {
        source?.stop()
        resetSession()
        let s: TelemetrySource = sourceKind == .robot ? BLESource() : FakeSource(scenario: scenario)
        s.onEvent = { [weak self] e in
            Task { @MainActor in self?.handle(e) }
        }
        source = s
        s.start()
    }

    func connect(_ device: DiscoveredDevice) {
        connectedName = device.name
        source?.connect(to: device.id)
    }

    /// Kullanıcı ilk veriyi görüp doğru robot olduğunu onaylar.
    func confirm() {
        guard canConfirm else { return }
        confirmed = true
    }

    func disconnect() {
        source?.disconnect()
        source = nil
        confirmed = false
        connectedName = nil
        state = .idle
    }

    var canConfirm: Bool { state == .connected && latest != nil }

    var linkStatus: LinkStatus { health.status(now: now) }

    /// Link raporu dosyası (paylaş menüsü için).
    func exportLinkReport() -> URL? {
        let name = "mdp-link-\(Int(Date().timeIntervalSince1970)).csv"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        var text = "# MDP link report, source=\(sourceKind.rawValue)"
        if sourceKind == .simulated { text += ", scenario=\(scenario.rawValue)" }
        text += ", device=\(connectedName ?? "-")\n"
        text += health.csv()
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    // MARK: - Olaylar

    private func handle(_ e: SourceEvent) {
        switch e {
        case .state(let s):
            let old = state
            state = s
            if s == .connected && old != .connected { health.markConnected(at: monotonicNow()) }
            if s == .reconnecting && old == .connected { health.markDisconnected(at: monotonicNow()) }
        case .devices(let list):
            devices = list
            if autoConnect, let first = list.first {
                autoConnect = false
                connect(first)
            }
        case .packet(let p, let t):
            health.record(p, at: t)
            latest = p
            onTelemetry?(p)
            if autoConfirm && canConfirm {
                autoConfirm = false
                confirmed = true
            }
        case .decodeError(let msg):
            lastError = msg
        }
    }

    private func resetSession() {
        devices = []
        latest = nil
        health = LinkHealth()
        confirmed = false
        connectedName = nil
        lastError = nil
    }
}
