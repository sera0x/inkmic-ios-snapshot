import SwiftUI

@main
struct InkmicApp: App {
    @StateObject private var model = WebViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
    }
}
