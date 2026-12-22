import SwiftUI

@main
struct MDPEvalApp: App {
    @StateObject private var link = LinkViewModel()
    @StateObject private var tracking = TrackingViewModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(link)
                .environmentObject(tracking)
                .onAppear {
                    // Robot eğimi -> kamera takibi (toparlanma durumu için)
                    let tr = tracking
                    link.onTelemetry = { t in tr.feedTilt(t.tiltDeg) }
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
