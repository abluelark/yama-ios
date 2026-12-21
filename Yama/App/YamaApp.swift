import SwiftUI

@main
struct YamaApp: App {
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(model.player)
                .preferredColorScheme(.dark)
        }
    }
}
