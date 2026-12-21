import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var showsNowPlaying = false

    var body: some View {
        if model.client == nil {
            ConnectView()
        } else {
            TabView {
                Tab("Albums", systemImage: "square.stack") {
                    NavigationStack { AlbumsView() }
                }
                Tab("Artists", systemImage: "music.microphone") {
                    NavigationStack { ArtistsView() }
                }
                Tab("Settings", systemImage: "gearshape") {
                    NavigationStack { SettingsView() }
                }
                Tab(role: .search) {
                    NavigationStack { SearchView() }
                }
            }
            .tabViewBottomAccessory(isEnabled: player.currentSong != nil) {
                MiniPlayer()
                    .contentShape(.rect)
                    .onTapGesture { showsNowPlaying = true }
            }
            .sheet(isPresented: $showsNowPlaying) { NowPlayingView() }
            .task { await model.refreshMusicFolders() }
        }
    }
}
