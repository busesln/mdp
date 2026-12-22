import Foundation
import MDPEngine

/// Robot olmadan uygulama akışını çalıştırır (simülatör, demo, UI testleri).
/// BLE kaynağıyla aynı olayları aynı sırada üretir.
final class FakeSource: TelemetrySource {
    var onEvent: ((SourceEvent) -> Void)?

    let scenario: FakeScenario
    private let deviceID = UUID()
    private var robot: FakeRobot
    private var timer: Timer?
    private var startedAt: TimeInterval = 0

    init(scenario: FakeScenario, seed: UInt64 = 1) {
        self.scenario = scenario
        self.robot = FakeRobot(scenario: scenario, seed: seed)
    }

    func start() {
        onEvent?(.state(.scanning))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.onEvent?(.devices([DiscoveredDevice(id: self.deviceID, name: "MDP-ROBOT-SIM", rssi: -42)]))
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        onEvent?(.state(.idle))
    }

    func connect(to id: UUID) {
        onEvent?(.state(.connecting))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.onEvent?(.state(.discovering))
            self.onEvent?(.state(.connected))
            self.robot = FakeRobot(scenario: self.scenario, seed: 1)
            self.startedAt = monotonicNow()
            let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            self.timer = t
        }
    }

    func disconnect() {
        timer?.invalidate()
        timer = nil
        onEvent?(.state(.idle))
    }

    private func tick() {
        let now = monotonicNow()
        for p in robot.advance(to: now - startedAt) {
            // Varış zamanı = paketin robot saatindeki üretim anı (gerçek BLE'deki gibi).
            // Zamanlayıcı gecikince (yavaş simülatör) biriken paketler aynı ana damgalanıp hız yanlış ölçülmesin.
            let arrival = min(now, startedAt + Double(p.robotTimeMs) / 1000)
            onEvent?(.packet(p, receivedAt: arrival))
        }
    }
}
