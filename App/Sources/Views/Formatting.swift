import Foundation
import MDPEngine
import SwiftUI

/// Sayısal değerler yerelleştirilmez (Text(verbatim:)), etiketler Localizable.strings'ten gelir.
enum Fmt {
    static func num(_ x: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", x) }

    static func stateKey(_ s: ConnectionState) -> LocalizedStringKey {
        switch s {
        case .idle: return "state_idle"
        case .bluetoothOff: return "state_bluetooth_off"
        case .unauthorized: return "state_unauthorized"
        case .unsupported: return "state_unsupported"
        case .scanning: return "state_scanning"
        case .connecting: return "state_connecting"
        case .discovering: return "state_discovering"
        case .connected: return "state_connected"
        case .reconnecting: return "state_reconnecting"
        }
    }

    static func statusKey(_ s: LinkStatus) -> LocalizedStringKey {
        LocalizedStringKey("link_" + s.rawValue)
    }

    static func statusColor(_ s: LinkStatus) -> Color {
        switch s {
        case .ok: return .green
        case .late: return .orange
        case .interrupted: return .red
        case .noData: return .gray
        }
    }

    static func modeKey(_ t: Telemetry) -> LocalizedStringKey {
        guard let m = t.mode else { return LocalizedStringKey("mode_unknown") }
        switch m {
        case .boot: return "mode_boot"
        case .balance: return "mode_balance"
        case .docking: return "mode_docking"
        case .docked: return "mode_docked"
        case .stopped: return "mode_stopped"
        }
    }

    static func faultKey(_ t: Telemetry) -> LocalizedStringKey {
        guard let f = t.fault else { return LocalizedStringKey("fault_unknown") }
        switch f {
        case .none: return "fault_none"
        case .irNotFound: return "fault_ir_not_found"
        case .batteryLow: return "fault_battery_low"
        case .tiltCutoff: return "fault_tilt_cutoff"
        case .gloveLost: return "fault_glove_lost"
        }
    }

    static func cmdKey(_ t: Telemetry) -> LocalizedStringKey {
        guard let c = t.lastCmd else { return LocalizedStringKey("cmd_unknown") }
        switch c {
        case .none: return "cmd_none"
        case .forward: return "cmd_forward"
        case .backward: return "cmd_backward"
        case .left: return "cmd_left"
        case .right: return "cmd_right"
        case .stop: return "cmd_stop"
        case .dock: return "cmd_dock"
        }
    }

    static func scenarioKey(_ s: FakeScenario) -> LocalizedStringKey {
        LocalizedStringKey("scenario_" + s.rawValue)
    }
}
