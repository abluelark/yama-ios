import SwiftUI

struct AlbumDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    let album: Album

    @State private var loaded: Album?
    @State private var errorMessage: String?

    private var songs: [Song] { discs.flatMap(\.tracks) }
    private var discs: [Disc] { Disc.group(loaded?.song ?? [], titles: loaded?.discTitles ?? []) }

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    CoverArt(id: album.coverArt, size: 600, cornerRadius: 12)
                        .frame(maxWidth: 280)
                    VStack(spacing: 4) {
                        Text(album.name).font(.title3.bold()).multilineTextAlignment(.center)
                        Text(album.artistLine).foregroundStyle(.tint)
                        if let year = album.year { Text(String(year)).font(.caption).foregroundStyle(.secondary) }
                    }
                    HStack(spacing: 12) {
                        Button { player.play(songs) } label: {
                            Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                        }
                        Button { player.shuffle(songs) } label: {
                            Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(songs.isEmpty)
                    .contextMenu { SongMenu(songs: songs) }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            ForEach(discs) { disc in
                Section {
                    ForEach(disc.tracks) { song in
                        TrackRow(song: song, isCurrent: player.currentSong?.id == song.id) {
                            player.play(songs, startingAt: songs.firstIndex(of: song) ?? 0)
                        }
                        .contextMenu { SongMenu(songs: [song]) }
                    }
                } header: {
                    if discs.count > 1 {
                        Text(disc.title.map { "Disc \(disc.number): \($0)" } ?? "Disc \(disc.number)")
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if let errorMessage, loaded == nil {
                ContentUnavailableView("Album could not be loaded", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
            } else if loaded == nil {
                ProgressView()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu { SongMenu(songs: songs) } label: { Label("More", systemImage: "ellipsis") }
                    .disabled(songs.isEmpty)
            }
        }
        .task {
            guard loaded == nil, let client = model.client else { return }
            do { loaded = try await client.album(id: album.id) } catch { errorMessage = error.localizedDescription }
        }
    }
}

struct TrackRow: View {
    let song: Song
    var isCurrent = false
    var showsArtwork = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if showsArtwork {
                    CoverArt(id: song.coverArt, size: 100, cornerRadius: 4).frame(width: 44)
                } else {
                    Text(song.track.map(String.init) ?? "")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 24, alignment: .trailing)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary)).lineLimit(1)
                    Text(song.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let duration = song.duration {
                    Text(Formatting.duration(Double(duration))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
