import MDPEngine
import SwiftUI
import UIKit

/// Canlı telemetri paneli (şartname §2-D, C4.1): şarj, eğim, batarya, mod, arıza, eldiven + link sağlığı.
struct TelemetryView: View {
    @EnvironmentObject var link: LinkViewModel
    @State private var share: ShareItem?

    var body: some View {
        List {
            // Bağlantı özeti en üstte: listenin altı ekran dışında kalınca bile her zaman görünür.
            Section {
                HStack(spacing: 14) {
                    HStack(spacing: 6) {
                        Circle().fill(Fmt.statusColor(link.linkStatus)).frame(width: 10, height: 10)
                        Text(Fmt.statusKey(link.linkStatus)).font(.subheadline.weight(.semibold))
                    }
                    .probe("linkStatus", link.linkStatus.rawValue)
                    Spacer()
                    // 2 s'yi aşan kesinti sayısı (şartname §5.2) — kalıcı sayaç
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle")
                        Text(verbatim: "\(link.health.interruptions)")
                    }
                    .font(.subheadline).monospacedDigit()
                    .foregroundStyle(link.health.interruptions > 0 ? .red : .secondary)
                    .probe("interruptionCount", "\(link.health.interruptions)")
                    Text(verbatim: link.health.rateHz(now: link.now).map { "\(Fmt.num($0, 2)) Hz" } ?? "— Hz")
                        .font(.subheadline).monospacedDigit()
                        .probe("rateValue", link.health.rateHz(now: link.now).map { Fmt.num($0, 2) } ?? "")
                    Text(verbatim: link.health.age(now: link.now).map { "\(Fmt.num($0, 1)) s" } ?? "—")
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
            }

            Section {
                NavigationLink {
                    TaskFlowView()
                } label: {
                    Label("open_tasks", systemImage: "flag.checkered")
                }
                .accessibilityIdentifier("openTasks")
                NavigationLink {
                    TrackingView()
                } label: {
                    Label("open_tracking", systemImage: "camera.viewfinder")
                }
                .accessibilityIdentifier("openTracking")
                NavigationLink {
                    HistoryView()
                } label: {
                    Label("history", systemImage: "clock.arrow.circlepath")
                }
                .accessibilityIdentifier("openHistory")
                NavigationLink {
                    AboutView()
                } label: {
                    Label("about_title", systemImage: "info.circle")
                }
            }

            if let t = link.latest {
                Section {
                    HStack(alignment: .center, spacing: 20) {
                        TiltIndicator(degrees: t.tiltDeg)
                            .frame(width: 90, height: 90)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("tilt").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: "\(Fmt.num(t.tiltDeg, 2))°")
                                .font(.system(size: 40, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Text("peak_value \(Fmt.num(t.tiltPeakDeg, 2))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .probe("tiltValue", Fmt.num(t.tiltDeg, 2))
                }

                Section("power") {
                    LabeledContent("charging") {
                        Label(LocalizedStringKey(t.isCharging ? "charging_yes" : "charging_no"),
                              systemImage: t.isCharging ? "bolt.fill" : "bolt.slash")
                            .foregroundStyle(t.isCharging ? .green : .secondary)
                    }
                    .probe("chargingValue", t.isCharging ? "charging" : "not_charging")
                    LabeledContent("dock_power") { Text(LocalizedStringKey(t.isDockPowered ? "yes" : "no")) }
                    LabeledContent("battery") {
                        let pct = t.batteryPercent.map { " · \($0)%" } ?? ""
                        Text(verbatim: "\(Fmt.num(Double(t.batteryMv) / 1000, 2)) V\(pct)").monospacedDigit()
                    }
                }

                Section("robot") {
                    LabeledContent("mode") { Text(Fmt.modeKey(t)) }
                    LabeledContent("fault") {
                        Text(Fmt.faultKey(t)).foregroundStyle(t.fault == RobotFault.none ? Color.secondary : .red)
                    }
                    LabeledContent("motors") { Text(LocalizedStringKey(t.flags.contains(.motorsOn) ? "on" : "off")) }
                    LabeledContent("glove") {
                        Text(LocalizedStringKey(t.flags.contains(.gloveLink) ? "glove_connected" : "glove_lost"))
                    }
                    LabeledContent("last_command") { Text(Fmt.cmdKey(t)) }
                }
            }

            Section("link") {
                LabeledContent("connection") { Text(Fmt.stateKey(link.state)) }
                LabeledContent("last_packet_age") {
                    Text(verbatim: link.health.age(now: link.now).map { "\(Fmt.num($0, 1)) s" } ?? "—").monospacedDigit()
                }
                LabeledContent("rate") {
                    Text(verbatim: link.health.rateHz(now: link.now).map { "\(Fmt.num($0, 2)) Hz" } ?? "—")
                        .monospacedDigit()
                }
                LabeledContent("longest_gap") {
                    Text(verbatim: "\(Fmt.num(link.health.longestGap, 2)) s").monospacedDigit()
                }
                LabeledContent("packets") {
                    Text(verbatim: "\(link.health.received) / −\(link.health.lost)").monospacedDigit()
                }
                LabeledContent("interruptions") { Text(verbatim: "\(link.health.interruptions)") }
                LabeledContent("reconnects") { Text(verbatim: "\(link.health.reconnects)") }
            }

            Section {
                Button {
                    if let url = link.exportLinkReport() { share = ShareItem(url: url) }
                } label: {
                    Label("share_link_report", systemImage: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    link.disconnect()
                } label: {
                    Label("disconnect", systemImage: "xmark.circle")
                }
            }
        }
        .navigationTitle(Text(verbatim: link.connectedName ?? "MDP"))
        .sheet(item: $share) { item in
            ActivityView(items: [item.url])
        }
    }
}

/// Robot gövdesini eğim açısıyla gösteren basit çizim (+ = ileri).
struct TiltIndicator: View {
    let degrees: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 2)
            Rectangle().fill(Color.secondary.opacity(0.4)).frame(height: 1)       // zemin çizgisi
            Capsule()
                .fill(abs(degrees) > 10 ? Color.red : Color.accentColor)
                .frame(width: 10, height: 60)
                .offset(y: -20)
                .rotationEffect(.degrees(max(-90, min(90, degrees))), anchor: .center)
                .animation(.easeOut(duration: 0.2), value: degrees)
        }
        .accessibilityHidden(true)
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

extension View {
    /// UI testleri için: satırı tek erişilebilirlik öğesi yapar, kimlik + makinece okunur değer verir.
    /// (Görünen metin yerelleştirilir; testler dilden bağımsız olarak `value`yu okur.)
    func probe(_ id: String, _ value: String) -> some View {
        accessibilityElement(children: .combine)
            .accessibilityIdentifier(id)
            .accessibilityValue(Text(verbatim: value))
    }
}
