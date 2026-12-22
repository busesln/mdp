import MDPEngine
import SwiftUI
import UIKit

/// Sürüm + parmak izi + tanılama. Şartname §4.1: final başladıktan sonra yazılım değişmez —
/// uygulama ikili dosyasının SHA-256'sı burada görünür; final öncesi ve sonrası karşılaştırılabilir.
struct AboutView: View {
    @EnvironmentObject var link: LinkViewModel
    @EnvironmentObject var runner: TaskRunViewModel
    @State private var binaryHash: String?
    @State private var share: ShareItem?

    static let openCVVersion = "4.14.0"

    var body: some View {
        List {
            Section("versions") {
                LabeledContent("app_version") { Text(verbatim: TaskRunViewModel.appVersion).monospacedDigit() }
                    .accessibilityIdentifier("aboutAppVersion")
                LabeledContent("engine_version") { Text(verbatim: Engine.version).monospacedDigit() }
                LabeledContent("protocol_version") { Text(verbatim: "\(MDPProtocol.version)").monospacedDigit() }
                LabeledContent("opencv_version") { Text(verbatim: Self.openCVVersion).monospacedDigit() }
            }
            Section {
                LabeledContent("binary_hash") {
                    Text(verbatim: binaryHash.map { String($0.prefix(16)) + "…" } ?? "…")
                        .font(.caption.monospaced())
                }
                .contextMenu { if let h = binaryHash { Button("copy") { UIPasteboard.general.string = h } } }
            } header: {
                Text("fingerprint")
            } footer: {
                Text("fingerprint_footer")
            }
            Section("device") {
                LabeledContent("device_model") { Text(verbatim: UIDevice.current.model) }
                LabeledContent("ios_version") { Text(verbatim: UIDevice.current.systemVersion) }
                LabeledContent("signing_key") { Text(LocalizedStringKey("signer_" + runner.signerKind)) }
                LabeledContent("records_count") { Text(verbatim: "\(runner.history.count)") }
            }
            Section {
                Button {
                    if let url = link.exportLinkReport() { share = ShareItem(url: url) }
                } label: { Label("share_diagnostics", systemImage: "ladybug") }
            } footer: {
                Text("share_diagnostics_footer")
            }
        }
        .navigationTitle(Text("about_title"))
        .sheet(item: $share) { ActivityView(items: [$0.url]) }
        .task {
            guard binaryHash == nil, let exe = Bundle.main.executableURL else { return }
            let h = await Task.detached { try? DeviceSigner.hashFile(at: exe).hex }.value
            binaryHash = h ?? "-"
        }
    }
}
