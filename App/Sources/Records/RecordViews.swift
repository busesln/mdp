import CoreImage
import CoreImage.CIFilterBuiltins
import MDPEngine
import SwiftUI
import UIKit

/// QR kod (jüri fotoğraflar -> cihaz dışı tanık: koşu no, görev, karar, süre, manifest hash).
struct QRCodeView: View {
    let text: String

    var body: some View {
        if let img = Self.image(for: text) {
            Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
        } else {
            Image(systemName: "qrcode").resizable().scaledToFit().foregroundStyle(.secondary)
        }
    }

    static func image(for text: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Koşu klasörünü ZIP olarak paylaşmak için (iOS'un yerleşik "forUploading" sıkıştırması).
enum RecordZipper {
    static func zip(_ dir: URL) -> URL? {
        var out: URL?
        var err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: dir, options: .forUploading, error: &err) { tmp in
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("mdp-\(dir.lastPathComponent).zip")
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.copyItem(at: tmp, to: dest)) != nil { out = dest }
        }
        return out
    }
}

/// "Doğrula": tüm kayıtların hash'leri, imzaları ve zinciri yeniden hesaplanır.
struct VerifyView: View {
    @EnvironmentObject var runner: TaskRunViewModel
    @State private var report: VerificationReport?
    @State private var running = false

    var body: some View {
        List {
            Section {
                Button {
                    run()
                } label: {
                    HStack {
                        Label("verify_run", systemImage: "checkmark.shield")
                        Spacer()
                        if running { ProgressView() }
                    }
                }
                .disabled(running || runner.store == nil)
                .accessibilityIdentifier("runVerify")
            } footer: {
                Text("verify_footer")
            }

            if let r = report {
                Section {
                    HStack {
                        Image(systemName: r.ok ? "checkmark.seal.fill" : "exclamationmark.octagon.fill")
                            .foregroundStyle(r.ok ? .green : .red).font(.title)
                        VStack(alignment: .leading) {
                            Text(LocalizedStringKey(r.ok ? "verify_ok" : "verify_invalid")).font(.headline)
                            Text(verbatim: "\(r.runsChecked) · \(r.issues.count)")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("verifyStatus")
                    .accessibilityValue(Text(verbatim: r.ok ? "ok" : "invalid"))
                }
                if !r.issues.isEmpty {
                    Section("verify_issues") {
                        ForEach(Array(r.issues.enumerated()), id: \.offset) { _, i in
                            Text(verbatim: i.description).font(.footnote.monospaced()).foregroundStyle(.red)
                        }
                    }
                }
            }
            Section {
                LabeledContent("signing_key") { Text(LocalizedStringKey("signer_" + runner.signerKind)) }
            }
        }
        .navigationTitle(Text("verify_title"))
        .onAppear { if report == nil { run() } }
    }

    private func run() {
        guard let store = runner.store, !running else { return }
        running = true
        Task.detached(priority: .userInitiated) {
            let r = store.verify()
            await MainActor.run {
                report = r
                running = false
            }
        }
    }
}
