import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var showsNowPlaying = false

    var body: some View {
        @Bindable var model = model
        @Bindable var favorites = model.favorites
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
                // Playlists, favorites, and downloads share a tab: iPhone shows at most five.
                Tab("Library", systemImage: "music.note.list") {
                    NavigationStack { LibraryView().toolbar { ToolbarItem(placement: .topBarLeading) { SettingsButton() } } }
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
            .sheet(isPresented: Binding(get: { model.songsForPlaylist != nil }, set: { if !$0 { model.songsForPlaylist = nil } })) {
                PlaylistPicker(songs: model.songsForPlaylist ?? [])
            }
            .alert(
                "Favorite not saved",
                isPresented: Binding(get: { favorites.changeError != nil }, set: { if !$0 { favorites.changeError = nil } }),
                presenting: favorites.changeError
            ) { _ in } message: { Text($0) }
            // Hearts are optional decoration, so a failure here only leaves them empty.
            .task(id: model.client?.config) {
                if let client = model.client { try? await favorites.load(client: client) }
            }
        }
    }
}
