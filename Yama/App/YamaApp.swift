import SwiftUI

@main
struct YamaApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(model.player)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { _, phase in
            // Plays made offline go out when Yama comes back.
            if phase == .active { model.player.flushPendingScrobbles() } else { model.player.savePosition() }
        }
    }
}
