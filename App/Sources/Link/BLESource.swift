import CoreBluetooth
import Foundation
import MDPEngine

/// Gerçek robot: CoreBluetooth central.
/// Akış: servis UUID'si ile tara -> bağlan -> servis/karakteristik bul -> bildirimlere abone ol -> çöz.
/// Kopunca hemen bekleyen bir `connect` başlatılır; iOS robot yeniden reklam yapar yapmaz bağlanır
/// (ROADMAP P2: robot resetlenince ≤1.5 s'de geri bağlanma).
/// KURAL: Hiçbir karakteristiğe YAZILMAZ (şartname §5.1).
final class BLESource: NSObject, TelemetrySource {
    var onEvent: ((SourceEvent) -> Void)?

    private let serviceUUID = CBUUID(string: MDPProtocol.serviceUUID)
    private let telemetryUUID = CBUUID(string: MDPProtocol.telemetryUUID)

    private var central: CBCentralManager?
    private var discovered: [UUID: (peripheral: CBPeripheral, device: DiscoveredDevice)] = [:]
    private var target: CBPeripheral?
    private var wantConnection = false
    private var wantScan = false

    func start() {
        wantScan = true
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)   // durum güncellemesi delegate'e gelir
        } else {
            beginScanIfPossible()
        }
    }

    func stop() {
        wantScan = false
        wantConnection = false
        central?.stopScan()
        if let p = target { central?.cancelPeripheralConnection(p) }
        target = nil
        onEvent?(.state(.idle))
    }

    func connect(to id: UUID) {
        guard let central, let entry = discovered[id] else { return }
        wantScan = false
        central.stopScan()
        wantConnection = true
        target = entry.peripheral
        entry.peripheral.delegate = self
        onEvent?(.state(.connecting))
        central.connect(entry.peripheral, options: nil)
    }

    func disconnect() {
        wantConnection = false
        if let p = target { central?.cancelPeripheralConnection(p) }
        target = nil
        onEvent?(.state(.idle))
    }

    private func beginScanIfPossible() {
        guard wantScan, let central, central.state == .poweredOn else { return }
        discovered.removeAll()
        onEvent?(.devices([]))
        onEvent?(.state(.scanning))
        central.scanForPeripherals(withServices: [serviceUUID],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    private func publishDevices() {
        let list = discovered.values.map(\.device).sorted { $0.rssi > $1.rssi }
        onEvent?(.devices(list))
    }
}

extension BLESource: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if wantConnection, let p = target {
                onEvent?(.state(.reconnecting))
                central.connect(p, options: nil)
            } else {
                beginScanIfPossible()
            }
        case .poweredOff, .resetting:
            onEvent?(.state(.bluetoothOff))
        case .unauthorized:
            onEvent?(.state(.unauthorized))
        case .unsupported:
            onEvent?(.state(.unsupported))
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "MDP-ROBOT-?"
        discovered[peripheral.identifier] = (peripheral, DiscoveredDevice(id: peripheral.identifier, name: name,
                                                                           rssi: RSSI.intValue))
        publishDevices()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        onEvent?(.state(.discovering))
        peripheral.discoverServices([serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard wantConnection else { return }
        onEvent?(.state(.reconnecting))
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard wantConnection, peripheral == target else {
            onEvent?(.state(.idle))
            return
        }
        // Hemen yeniden bağlan: CoreBluetooth'ta connect zaman aşımına uğramaz, cihaz görünür olunca tamamlanır.
        onEvent?(.state(.reconnecting))
        central.connect(peripheral, options: nil)
    }
}

extension BLESource: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let svc = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            onEvent?(.decodeError("service not found"))
            return
        }
        peripheral.discoverCharacteristics([telemetryUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let ch = service.characteristics?.first(where: { $0.uuid == telemetryUUID }) else {
            onEvent?(.decodeError("telemetry characteristic not found"))
            return
        }
        peripheral.setNotifyValue(true, for: ch)   // yalnız abonelik (CCCD) — veri yazımı değil
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        if characteristic.isNotifying {
            onEvent?(.state(.connected))
        } else if let error {
            onEvent?(.decodeError("notify: \(error.localizedDescription)"))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let now = monotonicNow()
        guard characteristic.uuid == telemetryUUID, let data = characteristic.value else { return }
        do {
            let t = try Telemetry.decode([UInt8](data))
            onEvent?(.packet(t, receivedAt: now))
        } catch {
            onEvent?(.decodeError("\(error) [\(Hex.encode([UInt8](data)))]"))
        }
    }
}
