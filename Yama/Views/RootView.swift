import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var showsNowPlaying = false

    var body: some View {
        if model.client == nil {
            ConnectView()
        } else if !model.foldersLoaded {
            // The tabs depend on the libraries (a radio library adds Radio), so wait for them
            // rather than inserting a tab under the person's finger.
            ProgressView().task { await model.refreshMusicFolders() }
        } else {
            TabView {
                Tab("Albums", systemImage: "square.stack") {
                    NavigationStack { AlbumsView().toolbar { ToolbarItem(placement: .topBarLeading) { SettingsButton() } } }
                }
                if model.radio.folder != nil {
                    Tab("Radio", systemImage: "dot.radiowaves.left.and.right") {
                        NavigationStack { RadioView().toolbar { ToolbarItem(placement: .topBarLeading) { SettingsButton() } } }
                    }
                }
                Tab("Artists", systemImage: "music.microphone") {
                    NavigationStack { ArtistsView().toolbar { ToolbarItem(placement: .topBarLeading) { SettingsButton() } } }
                }
                Tab("Downloads", systemImage: "arrow.down.circle") {
                    NavigationStack { DownloadsView().toolbar { ToolbarItem(placement: .topBarLeading) { SettingsButton() } } }
                }
                Tab(role: .search) {
                    NavigationStack { SearchView() }
                }
            }
            .tabViewBottomAccessory(isEnabled: player.currentSong != nil) {
                MiniPlayer()
                    .contentShape(.rect)
                    .onTapGesture { showsNowPlaying = true }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("Mini player")
                    .accessibilityAction(named: "Open Now Playing") { showsNowPlaying = true }
            }
            .sheet(isPresented: $showsNowPlaying) { NowPlayingView() }
        }
    }
}
