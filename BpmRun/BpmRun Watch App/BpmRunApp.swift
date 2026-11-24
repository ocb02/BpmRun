import SwiftUI

@main
struct BpmRunWatchApp: App {
    @State private var workout = WorkoutManager(bridge: WatchBridge())

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(workout)
        }
    }
}
