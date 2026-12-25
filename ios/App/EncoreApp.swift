import SwiftUI

@main struct EncoreApp: App {
    @StateObject private var test = PhoneTest()
    @Environment(\.scenePhase) private var scene
    var body: some Scene {
        WindowGroup {
            TestScreen(test: test)
                .onChange(of: scene) { _, now in if now == .background { test.leftScreen() } }
        }
    }
}
