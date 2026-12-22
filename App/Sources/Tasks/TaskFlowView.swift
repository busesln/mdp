import MDPEngine
import SwiftUI

/// Görev seç -> koşu -> sonuç (tek ekran, faza göre).
struct TaskFlowView: View {
    @EnvironmentObject var runner: TaskRunViewModel
    @EnvironmentObject var tracking: TrackingViewModel
    @EnvironmentObject var link: LinkViewModel

    var body: some View {
        Group {
            switch runner.phase {
            case .setup: TaskSetupView()
            case .running, .finishing: TaskRunningView()
            case .finished:
                if let rec = runner.current { ResultView(record: rec, showNewTest: true) } else { TaskSetupView() }
            }
        }
        .navigationTitle(Text("tasks_title"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(runner.phase == .running || runner.phase == .finishing)
        .task { await tracking.start() }
        .onDisappear { if runner.phase != .running { tracking.stop() } }
    }
}

struct TaskSetupView: View {
    @EnvironmentObject var runner: TaskRunViewModel
    @EnvironmentObject var tracking: TrackingViewModel
    @EnvironmentObject var link: LinkViewModel

    var body: some View {
        Form {
            Section("select_task") {
                Picker("task", selection: $runner.kind) {
                    ForEach(TaskKind.allCases, id: \.self) { k in
                        Text(LocalizedStringKey("task_" + k.rawValue)).tag(k)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .accessibilityIdentifier("taskPicker")
                Text(LocalizedStringKey("taskdesc_" + runner.kind.rawValue))
                    .font(.footnote).foregroundStyle(.secondary)
                if runner.kind == .guidance {
                    Picker("guidance_direction", selection: $runner.direction) {
                        Text("dir_forward").tag(GuidanceDirection.forward)
                        Text("dir_backward").tag(GuidanceDirection.backward)
                    }
                    .pickerStyle(.segmented)
                }
            }

            Section("readiness") {
                CheckRow(key: "ready_link", ok: link.linkStatus == .ok, detail: nil)
                CheckRow(key: "ready_camera", ok: tracking.status == .running, detail: nil)
                CheckRow(key: "check_floor", ok: tracking.snapshot.floorLocked, detail: nil)
                CheckRow(key: "check_robot", ok: tracking.snapshot.robotVisible, detail: nil)
                CheckRow(key: "ready_robot_still", ok: tracking.snapshot.state == .stationary, detail: nil)
                if !allReady {
                    Text("ready_warning").font(.footnote).foregroundStyle(.orange)
                }
            }

            Section {
                Button {
                    runner.start()
                } label: {
                    Label("start_test", systemImage: "record.circle")
                        .font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .accessibilityIdentifier("startTest")
            } footer: {
                Text("start_test_footer")
            }
        }
    }

    private var allReady: Bool {
        link.linkStatus == .ok && tracking.status == .running && tracking.snapshot.floorLocked
            && tracking.snapshot.robotVisible && tracking.snapshot.state == .stationary
    }
}

struct TaskRunningView: View {
    @EnvironmentObject var runner: TaskRunViewModel
    @EnvironmentObject var tracking: TrackingViewModel
    @EnvironmentObject var link: LinkViewModel

    var body: some View {
        let s = tracking.snapshot
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                CameraPreview(session: tracking.camera.session, markers: s.markers)
                HStack {
                    MotionBadge(state: s.state, direction: s.direction)
                    Spacer()
                    Label("rec", systemImage: "record.circle.fill")
                        .foregroundStyle(.white).padding(6).background(.red.opacity(0.85))
                        .clipShape(Capsule())
                }
                .padding(10)
            }
            .frame(maxHeight: .infinity)

            VStack(spacing: 12) {
                Text(LocalizedStringKey("task_" + runner.kind.rawValue)).font(.headline)
                Text(verbatim: Self.clock(runner.elapsed))
                    .font(.system(size: 56, weight: .bold, design: .monospaced))
                    .accessibilityIdentifier("elapsed")
                    .accessibilityValue(Text(verbatim: Fmt.num(runner.elapsed, 1)))
                HStack(spacing: 18) {
                    Metric(key: "distance_net", value: "\(Fmt.num(s.netDisplacementCm / 100, 2)) m")
                    Metric(key: "turn_total", value: "\(Fmt.num(s.totalTurnDeg, 0))°")
                    Metric(key: "tilt", value: link.latest.map { "\(Fmt.num($0.tiltDeg, 1))°" } ?? "—")
                    Metric(key: "charging", value: link.latest.map { $0.isCharging ? "⚡︎" : "—" } ?? "—")
                }
                Button(role: .destructive) {
                    runner.endManually()
                } label: {
                    Label("end_test", systemImage: "stop.circle.fill").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(runner.phase != .running)
                .accessibilityIdentifier("endTest")
            }
            .padding()
            .background(.regularMaterial)
        }
    }

    static func clock(_ t: Double) -> String {
        let tenths = Int((max(0, t) * 10).rounded(.down))
        return String(format: "%02d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }
}

struct Metric: View {
    let key: String
    let value: String
    var body: some View {
        VStack(spacing: 2) {
            Text(LocalizedStringKey(key)).font(.caption2).foregroundStyle(.secondary)
            Text(verbatim: value).font(.subheadline.monospacedDigit().weight(.semibold))
        }
    }
}

/// Sonuç: PASS/FAIL + kriterler (ölçülen / gereken) + mühür (QR, hash) + paylaşım.
struct ResultView: View {
    @EnvironmentObject var runner: TaskRunViewModel
    let record: RunRecord
    let showNewTest: Bool
    @State private var share: ShareItem?

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: record.passed ? "checkmark.seal.fill" : "xmark.octagon.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(record.passed ? .green : .red)
                    Text(LocalizedStringKey(verdictKey)).font(.largeTitle.bold())
                    Text(LocalizedStringKey("task_" + (record.task?.rawValue ?? "unknown"))).font(.headline)
                    if let r = record.result {
                        Text(verbatim: "\(Fmt.num(r.durationS, 1)) s · ")
                            + Text(LocalizedStringKey("ended_" + r.endedBy.rawValue))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("resultVerdict")
                .accessibilityValue(Text(verbatim: record.verdict.lowercased()))
            }

            if let r = record.result {
                Section("criteria") {
                    ForEach(r.criteria, id: \.id) { c in
                        HStack(alignment: .top) {
                            Image(systemName: c.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(c.passed ? .green : .red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(LocalizedStringKey("crit_" + c.id)).font(.subheadline.weight(.semibold))
                                Text(verbatim: c.measured).font(.callout.monospacedDigit())
                                (Text("required") + Text(verbatim: ": \(c.required)"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("crit_\(c.id)")
                        .accessibilityValue(Text(verbatim: c.passed ? "pass" : "fail"))
                    }
                }
                if !r.notes.isEmpty {
                    Section("notes") {
                        ForEach(r.notes, id: \.self) { Text(verbatim: $0).font(.footnote) }
                    }
                }
            }

            Section {
                VStack(spacing: 6) {
                    QRCodeView(text: record.qrPayload).frame(width: 200, height: 200)
                    Text("qr_hint").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("recordQR")
                .accessibilityValue(Text(verbatim: record.qrPayload))
                LabeledContent("record_no") { Text(verbatim: "#\(record.seq)").monospacedDigit() }
                LabeledContent("started_at") { Text(record.startedAt, style: .time) }
                LabeledContent("manifest_hash") {
                    Text(verbatim: String(record.manifestSha256.prefix(16)) + "…").font(.caption.monospaced())
                }
            } header: {
                Text("seal")
            } footer: {
                Text("seal_footer")
            }

            Section {
                if let url = record.videoURL {
                    Button { share = ShareItem(url: url) } label: { Label("share_video", systemImage: "film") }
                } else {
                    LabeledContent("video") { Text("no_video").foregroundStyle(.secondary) }
                }
                Button {
                    if let zip = RecordZipper.zip(record.dir) { share = ShareItem(url: zip) }
                } label: { Label("share_record_zip", systemImage: "doc.zipper") }
            }
        }
        .sheet(item: $share) { ActivityView(items: [$0.url]) }
        .toolbar {
            if showNewTest {
                ToolbarItem(placement: .primaryAction) {
                    Button { runner.reset() } label: { Label("new_test", systemImage: "arrow.counterclockwise") }
                        .accessibilityIdentifier("newTest")
                }
            }
        }
    }

    private var verdictKey: String {
        switch record.verdict {
        case "PASS": return "result_pass"
        case "FAIL": return "result_fail"
        default: return "result_aborted"
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject var runner: TaskRunViewModel

    var body: some View {
        List {
            Section {
                NavigationLink {
                    VerifyView()
                } label: {
                    Label("verify_all", systemImage: "checkmark.shield")
                }
                .accessibilityIdentifier("openVerify")
            }
            Section {
                if runner.history.isEmpty {
                    Text("no_runs").foregroundStyle(.secondary)
                }
                ForEach(runner.history) { rec in
                    NavigationLink {
                        ResultView(record: rec, showNewTest: false)
                    } label: {
                        HStack {
                            Image(systemName: rec.passed ? "checkmark.seal.fill" : "xmark.octagon.fill")
                                .foregroundStyle(rec.passed ? .green : .red)
                            VStack(alignment: .leading) {
                                Text(LocalizedStringKey("task_" + (rec.task?.rawValue ?? "unknown")))
                                Text(rec.startedAt, style: .date) + Text(verbatim: " ") + Text(rec.startedAt, style: .time)
                            }
                            .font(.subheadline)
                            Spacer()
                            Text(verbatim: "#\(rec.seq)").foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
        }
        .navigationTitle(Text("history"))
        .onAppear { runner.reloadHistory() }
    }
}
