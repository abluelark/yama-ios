import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var query = ""
    @State private var results = SearchResults()
    @State private var errorMessage: String?

    var body: some View {
        List {
            if !results.artists.isEmpty {
                Section("Artists") {
                    ForEach(results.artists) { artist in
                        NavigationLink(artist.name, value: artist)
                    }
                }
            }
            if !results.albums.isEmpty {
                Section("Albums") {
                    ForEach(results.albums) { album in
                        NavigationLink(value: album) {
                            HStack(spacing: 12) {
                                CoverArt(id: album.coverArt, size: 100, cornerRadius: 4).frame(width: 44)
                                VStack(alignment: .leading) {
                                    Text(album.name).lineLimit(1)
                                    Text(album.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            if !results.songs.isEmpty {
                Section("Songs") {
                    ForEach(results.songs) { song in
                        TrackRow(song: song, isCurrent: player.currentSong?.id == song.id, showsArtwork: true) {
                            player.play(results.songs, startingAt: results.songs.firstIndex(of: song) ?? 0)
                        }
                        .contextMenu { SongMenu(songs: [song]) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Search")
        .navigationDestination(for: Artist.self) { ArtistDetailView(artist: $0) }
        .navigationDestination(for: Album.self) { AlbumDetailView(album: $0) }
        .searchable(text: $query, prompt: "Artists, albums, songs")
        .overlay {
            if let errorMessage {
                ContentUnavailableView("Search failed", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
            } else if query.count >= 2, results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .task(id: query) { await search() }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else {
            results = SearchResults()
            errorMessage = nil
            return
        }
        // Debounce typing; .task(id:) cancels this when the query changes.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        do {
            results = try await model.musicSearch(text)
            errorMessage = nil
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
