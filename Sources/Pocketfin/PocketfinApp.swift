import SwiftUI

@main
struct PocketfinApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .onChange(of: phase) { _, p in
                    if p == .active { model.didBecomeActive() }
                }
        }
    }
}
