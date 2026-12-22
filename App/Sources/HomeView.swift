import SwiftUI
import MDPEngine

struct HomeView: View {
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("home_title").font(.title2).bold()
            Text("home_subtitle").font(.body)
            Text("version_label \(appVersion)").font(.callout)
            Text("engine_label \(Engine.version)").font(.callout)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview {
    HomeView()
}
