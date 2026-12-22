import MDPEngine
import SwiftUI

/// Adım 1: kaynak seç -> tara -> bağlan -> ilk veriyi gör -> "Bağlantıyı onayla" (şartname §5.2 m.2).
struct ConnectView: View {
    @EnvironmentObject var link: LinkViewModel

    var body: some View {
        Form {
            Section {
                Picker("source", selection: $link.sourceKind) {
                    Text("source_robot").tag(LinkViewModel.SourceKind.robot)
                    Text("source_simulated").tag(LinkViewModel.SourceKind.simulated)
                }
                .pickerStyle(.segmented)
                if link.sourceKind == .simulated {
                    Picker("scenario", selection: $link.scenario) {
                        ForEach(FakeScenario.allCases, id: \.self) { s in
                            Text(Fmt.scenarioKey(s)).tag(s)
                        }
                    }
                }
                Button {
                    link.startScan()
                } label: {
                    Label("scan", systemImage: "antenna.radiowaves.left.and.right")
                }
                .accessibilityIdentifier("scanButton")
            } footer: {
                Text("app_listens_only")
            }

            Section("status") {
                HStack {
                    Text(Fmt.stateKey(link.state))
                        .accessibilityIdentifier("connectionState")
                    Spacer()
                    if [ConnectionState.scanning, .connecting, .discovering, .reconnecting].contains(link.state) {
                        ProgressView()
                    }
                }
                if let err = link.lastError {
                    Text(verbatim: err).font(.footnote).foregroundStyle(.red)
                }
            }

            if !link.devices.isEmpty && link.state != .connected {
                Section("devices") {
                    ForEach(link.devices) { d in
                        Button {
                            link.connect(d)
                        } label: {
                            HStack {
                                Text(verbatim: d.name)
                                Spacer()
                                Text(verbatim: "\(d.rssi) dBm").foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("device_\(d.name)")
                    }
                }
            }

            if link.state == .connected {
                Section("first_data") {
                    if let t = link.latest {
                        LabeledContent("tilt") { Text(verbatim: "\(Fmt.num(t.tiltDeg, 2))°") }
                        LabeledContent("charging") { Text(LocalizedStringKey(t.isCharging ? "yes" : "no")) }
                        LabeledContent("battery") {
                            Text(verbatim: "\(Fmt.num(Double(t.batteryMv) / 1000, 2)) V")
                        }
                    } else {
                        Text("waiting_first_packet")
                    }
                    Button {
                        link.confirm()
                    } label: {
                        Label("confirm_connection", systemImage: "checkmark.seal.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!link.canConfirm)
                    .accessibilityIdentifier("confirmConnection")
                }
            }
        }
        .navigationTitle(Text("connect_title"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink { AboutView() } label: { Image(systemName: "info.circle") }
                    .accessibilityIdentifier("openAbout")
            }
        }
    }
}
