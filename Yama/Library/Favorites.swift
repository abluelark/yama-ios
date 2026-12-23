import Foundation
import Observation

nonisolated enum FavoriteItem: Hashable, Sendable {
    case song(Song)
    case album(Album)
    case artist(Artist)

    /// The parameter that `star` and `unstar` expect for this kind of item.
    var parameter: (String, String) {
        switch self {
        case .song(let song): ("id", song.id)
        case .album(let album): ("albumId", album.id)
        case .artist(let artist): ("artistId", artist.id)
        }
    }
}

/// The server's favorites, the one source of truth for every heart in the app.
@Observable
final class Favorites {
    private(set) var songs: [Song] = []
    private(set) var albums: [Album] = []
    private(set) var artists: [Artist] = []
    private(set) var isLoaded = false
    /// Why the last change was not saved, until shown.
    var changeError: String?

    /// Raised by every change, so a list requested before a change cannot undo it.
    @ObservationIgnored private var revision = 0

    func reset() {
        revision += 1
        (songs, albums, artists) = ([], [], [])
        isLoaded = false
        changeError = nil
    }

    func load(client: SubsonicClient) async throws {
        let requested = revision
        let starred = try await client.starred()
        guard requested == revision else { return }
        songs = starred.song ?? []
        albums = starred.album ?? []
        artists = starred.artist ?? []
        isLoaded = true
    }

    func contains(_ item: FavoriteItem) -> Bool {
        switch item {
        case .song(let song): songs.contains { $0.id == song.id }
        case .album(let album): albums.contains { $0.id == album.id }
        case .artist(let artist): artists.contains { $0.id == artist.id }
        }
    }

    /// Shows the change at once, and takes it back if the server does not save it.
    func toggle(_ item: FavoriteItem, client: SubsonicClient) {
        let favorite = !contains(item)
        set(item, favorite)
        let expected = revision
        Task {
            do {
                try await client.setStarred(favorite, item)
            } catch {
                guard expected == revision else { return }
                set(item, !favorite)
                changeError = error.localizedDescription
            }
        }
    }

    private func set(_ item: FavoriteItem, _ favorite: Bool) {
        revision += 1
        switch item {
        case .song(let song): Self.set(song, favorite, in: &songs)
        case .album(let album): Self.set(album, favorite, in: &albums)
        case .artist(let artist): Self.set(artist, favorite, in: &artists)
        }
    }

    private static func set<Item: Identifiable>(_ item: Item, _ favorite: Bool, in list: inout [Item]) {
        list.removeAll { $0.id == item.id }
        if favorite { list.insert(item, at: 0) }
    }
}
