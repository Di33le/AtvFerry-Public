import SwiftUI

@main
struct AtvFerryApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.discovery)
        }
    }
}
