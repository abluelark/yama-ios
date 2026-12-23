import SwiftUI

/// Play Next and Add to Queue for one or more songs.
struct SongMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let songs: [Song]

    var body: some View {
        Button { player.playNext(songs) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.addToQueue(songs) } label: { Label("Add to Queue", systemImage: "text.append") }
        Button { model.songsForPlaylist = songs } label: { Label("Add to Playlist", systemImage: "text.badge.plus") }
        if songs.count == 1, let song = songs.first { FavoriteButton(item: .song(song)) }
        Divider()
        if model.downloads.state(of: songs) == .downloaded {
            Button(role: .destructive) { model.downloads.remove(songs.map(\.id)) } label: {
                Label("Remove Download", systemImage: "trash")
            }
        } else {
            Button {
                if let client = model.client { model.downloads.download(songs, client: client) }
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
        }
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
        Button { withSongs { model.songsForPlaylist = $0 } } label: { Label("Add to Playlist", systemImage: "text.badge.plus") }
        FavoriteButton(item: .album(album))
        Divider()
        if model.downloads.albums[album.id] != nil {
            Button(role: .destructive) { model.downloads.removeAlbum(album.id) } label: { Label("Remove Download", systemImage: "trash") }
        } else {
            Button {
                withSongs { songs in
                    if let client = model.client { model.downloads.download(songs, of: album, client: client) }
                }
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
        }
    }

    /// The album's songs from the server, or the downloaded ones without a connection.
    private func withSongs(_ action: @escaping ([Song]) -> Void) {
        let offline = model.downloads.downloadedSongs(of: album.id)
        Task {
            if let client = model.client, let loaded = try? await client.album(id: album.id) {
                action(Disc.group(loaded.song ?? [], titles: loaded.discTitles ?? []).flatMap(\.tracks))
            } else if !offline.isEmpty {
                action(offline)
            }
        }
    }
}
