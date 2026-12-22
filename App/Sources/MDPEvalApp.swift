import SwiftUI

@main
struct MDPEvalApp: App {
    @StateObject private var link = LinkViewModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(link)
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
