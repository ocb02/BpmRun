import SwiftUI

@main
struct BpmRunApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            SimulationView()
                .tabItem { Label("시뮬레이션", systemImage: "waveform.path.ecg") }
            HistoryView()
                .tabItem { Label("기록", systemImage: "clock") }
            SettingsView()
                .tabItem { Label("설정", systemImage: "gearshape") }
        }
        .tint(Theme.music)
        .preferredColorScheme(.dark)
    }
}
