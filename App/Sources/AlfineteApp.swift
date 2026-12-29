import SwiftUI

@main
struct AlfineteApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MapScreen(model: model, keepAlive: model.keepAlive, places: model.places)
                .tint(Theme.pin)
                .onChange(of: phase) { _, now in
                    if now == .active { Task { await model.becameActive() } }
                }
        }
    }
}
