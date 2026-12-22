import SwiftUI
import UIKit

@main
struct MDPEvalApp: App {
    @StateObject private var link = LinkViewModel()
    @StateObject private var tracking = TrackingViewModel()
    @StateObject private var runner = TaskRunViewModel()

    init() {
        // UI testleri (-uiTesting YES): animasyonsuz, daha hızlı ve kararlı.
        if UserDefaults.standard.bool(forKey: "uiTesting") { UIView.setAnimationsEnabled(false) }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(link)
                .environmentObject(tracking)
                .environmentObject(runner)
                .onAppear {
                    // Test boyunca (3 dk'ya kadar) ekran kilitlenmesin: kamera + Bluetooth durur, kayıt yarıda kalır.
                    UIApplication.shared.isIdleTimerDisabled = true
                    let tr = tracking, run = runner
                    run.attach(tracking: tr)
                    // Robot telemetrisi -> kamera takibi (toparlanma) + görev oturumu (şarj/eğim kararı)
                    link.onTelemetry = { t in
                        tr.feedTilt(t.tiltDeg)
                        run.feedTelemetry(t)
                    }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var link: LinkViewModel

    var body: some View {
        NavigationStack {
            if link.confirmed {
                TelemetryView()
            } else {
                ConnectView()
            }
        }
    }
}
