import SwiftUI

struct ArtistsView: View {
    @Environment(AppModel.self) private var model
    @State private var artists: [Artist] = []
    @State private var filter = ""
    @State private var isLoading = true
    @State private var errorMessage: String?

    private var visible: [Artist] {
        filter.isEmpty ? artists : artists.filter { $0.name.localizedStandardContains(filter) }
    }

    var body: some View {
        List(visible) { artist in
            NavigationLink(value: artist) {
                HStack(spacing: 12) {
                    CoverArt(id: artist.coverArt, size: 100, cornerRadius: 22).frame(width: 44)
                    VStack(alignment: .leading) {
                        Text(artist.name).lineLimit(1)
                        if let count = artist.albumCount {
                            Text(count == 1 ? "1 album" : "\(count) albums").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $filter, prompt: "Filter artists")
        .navigationTitle("Artists")
        .navigationDestination(for: Artist.self) { ArtistDetailView(artist: $0) }
        .overlay {
            if let errorMessage, artists.isEmpty {
                ContentUnavailableView("Artists could not be loaded", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
            } else if isLoading, artists.isEmpty {
                ProgressView()
            }
        }
        .refreshable { await load() }
        .task(id: "\(model.musicFolderID ?? "all")-\(model.radio.stations.count)") { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            artists = try await model.musicArtists()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ArtistDetailView: View {
    @Environment(AppModel.self) private var model
    let artist: Artist
    @State private var albums: [Album]?
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            AlbumGrid(albums: albums ?? []).padding()
        }
        .overlay {
            if let errorMessage, albums == nil {
                ContentUnavailableView("Artist could not be loaded", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
            } else if albums == nil {
                ProgressView()
            }
        }
        .navigationTitle(artist.name)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { FavoriteButton(item: .artist(artist)) } }
        .task {
            guard albums == nil, let client = model.client else { return }
            do {
                albums = (try await client.artist(id: artist.id).album ?? []).sorted { ($0.year ?? 0) > ($1.year ?? 0) }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
