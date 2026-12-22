import MDPEngine
import SwiftUI

/// Kamera takibi (şartname §5.2 m.7-8, C4.2): konum, hareket durumu ve yön canlı.
struct TrackingView: View {
    @EnvironmentObject var tracking: TrackingViewModel

    var body: some View {
        let s = tracking.snapshot
        VStack(spacing: 0) {
            ZStack {
                CameraPreview(session: tracking.camera.session, markers: s.markers)
                if tracking.status != .running {
                    Text(statusKey).foregroundStyle(.white).padding().background(.black.opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityIdentifier("cameraStatus")
                }
                VStack {
                    HStack {
                        MotionBadge(state: s.state, direction: s.direction)
                        Spacer()
                        Text(verbatim: "\(Int(s.fps)) fps · \(Fmt.num(s.analysisMs, 0)) ms")
                            .font(.caption.monospacedDigit()).padding(6)
                            .background(.black.opacity(0.5)).foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    Spacer()
                }
                .padding(10)
            }
            .frame(maxHeight: .infinity)

            List {
                Section("setup") {
                    CheckRow(key: "check_floor", ok: s.floorLocked, detail: s.floorLocked ? "floor_locked" : (s.floorVisible ? "floor_learning" : nil))
                    CheckRow(key: "check_robot", ok: s.robotVisible, detail: nil)
                    CheckRow(key: "check_box", ok: s.boxVisible, detail: nil)
                    CheckRow(key: "check_station", ok: s.stationVisible, detail: nil)
                }
                Section("measurement") {
                    LabeledContent("distance_net") {
                        Text(verbatim: "\(Fmt.num(s.netDisplacementCm / 100, 2)) m").monospacedDigit()
                    }
                    LabeledContent("path_length") {
                        Text(verbatim: "\(Fmt.num(s.pathLengthCm / 100, 2)) m").monospacedDigit()
                    }
                    LabeledContent("turn_total") {
                        Text(verbatim: "\(Fmt.num(s.totalTurnDeg, 0))°").monospacedDigit()
                    }
                    LabeledContent("speed") {
                        Text(verbatim: "\(Fmt.num(s.speedCmS, 0)) cm/s").monospacedDigit()
                    }
                    LabeledContent("box_status") { Text(LocalizedStringKey("box_" + s.boxStatus.rawValue)) }
                    if let d = s.robotToStationCm {
                        LabeledContent("to_station") { Text(verbatim: "\(Fmt.num(d, 0)) cm").monospacedDigit() }
                    }
                    if let tilt = s.cameraTiltDeg {
                        LabeledContent("camera_tilt") { Text(verbatim: "\(Fmt.num(tilt, 1))°").monospacedDigit() }
                    }
                }
                Section {
                    Toggle("lock_camera", isOn: $tracking.focusLocked)
                    Button("reset_measurement") { tracking.resetMeasurement() }
                    Button("relearn_floor") { tracking.relearnFloor() }
                }
            }
            .frame(maxHeight: 360)
        }
        .navigationTitle(Text("tracking_title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await tracking.start() }
        .onDisappear { tracking.stop() }
    }

    private var statusKey: LocalizedStringKey {
        switch tracking.status {
        case .denied: return "camera_denied"
        case .unavailable: return "camera_unavailable"
        case .failed: return "camera_failed"
        case .idle, .running: return "camera_starting"
        }
    }
}

struct MotionBadge: View {
    let state: MotionState
    let direction: MotionDirection?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(LocalizedStringKey("motion_" + state.rawValue))
            if let d = direction { Text(LocalizedStringKey("dir_" + d.rawValue)) }
        }
        .font(.headline)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(color.opacity(0.85))
        .foregroundStyle(.white)
        .clipShape(Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("motionState")
        .accessibilityValue(Text(verbatim: state.rawValue + (direction.map { "/" + $0.rawValue } ?? "")))
    }

    private var icon: String {
        switch (state, direction) {
        case (.moving, .forward?): return "arrow.up"
        case (.moving, .backward?): return "arrow.down"
        case (.turning, .left?): return "arrow.counterclockwise"
        case (.turning, .right?): return "arrow.clockwise"
        case (.recovering, _): return "arrow.uturn.backward"
        case (.stationary, _): return "pause.fill"
        default: return "questionmark"
        }
    }

    private var color: Color {
        switch state {
        case .stationary: return .blue
        case .moving: return .green
        case .turning: return .orange
        case .recovering: return .purple
        case .unknown: return .gray
        }
    }
}

struct CheckRow: View {
    let key: String
    let ok: Bool
    let detail: String?

    var body: some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ok ? .green : .secondary)
            Text(LocalizedStringKey(key))
            Spacer()
            if let detail { Text(LocalizedStringKey(detail)).foregroundStyle(.secondary).font(.caption) }
        }
    }
}
