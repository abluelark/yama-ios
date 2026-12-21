import SwiftUI

/// Play Next and Add to Queue for one or more songs.
struct SongMenu: View {
    @Environment(Player.self) private var player
    let songs: [Song]

    var body: some View {
        Button { player.playNext(songs) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.addToQueue(songs) } label: { Label("Add to Queue", systemImage: "text.append") }
    }
}

/// Album actions from a grid, which first loads the album's tracks.
struct AlbumMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let album: Album

    var body: some View {
        Button { withSongs { player.play($0) } } label: { Label("Play", systemImage: "play") }
        Button { withSongs { player.shuffle($0) } } label: { Label("Shuffle", systemImage: "shuffle") }
        Divider()
        Button { withSongs { player.playNext($0) } } label: { Label("Play Next", systemImage: "text.insert") }
        Button { withSongs { player.addToQueue($0) } } label: { Label("Add to Queue", systemImage: "text.append") }
    }

    private func withSongs(_ action: @escaping ([Song]) -> Void) {
        guard let client = model.client else { return }
        Task {
            guard let loaded = try? await client.album(id: album.id) else { return }
            action(Disc.group(loaded.song ?? [], titles: loaded.discTitles ?? []).flatMap(\.tracks))
        }
    }
}
