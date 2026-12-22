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
                        TrackRow(song: song, isCurrent: player.currentSong?.id == song.id, download: model.downloads.state(of: song)) {
                            player.play(songs, startingAt: songs.firstIndex(of: song) ?? 0)
                        }
                        .contextMenu { SongMenu(songs: [song]) }
                    }
                } header: {
                    if discs.count > 1 {
                        DiscHeader(disc: disc)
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
            ToolbarItem(placement: .topBarTrailing) { FavoriteButton(item: .album(album)) }
            ToolbarItem(placement: .topBarTrailing) {
                DownloadButton(songs: songs, album: loaded ?? album)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu { SongMenu(songs: songs) } label: { MoreIcon().accessibilityLabel("More") }
                    .disabled(songs.isEmpty)
            }
        }
        .task {
            guard loaded == nil else { return }
            // Downloaded songs show at once and without a connection; the server then fills in the rest.
            let offline = model.downloads.downloadedSongs(of: album.id)
            if !offline.isEmpty {
                var local = model.downloads.albums[album.id]?.album ?? album
                local.song = offline
                loaded = local
            }
            guard let client = model.client else { return }
            do {
                loaded = try await client.album(id: album.id)
            } catch {
                if offline.isEmpty { errorMessage = error.localizedDescription }
            }
        }
    }
}

/// A multi-disc album's disc title, with Play, and a menu with the rest, for just that disc.
private struct DiscHeader: View {
    @Environment(Player.self) private var player
    let disc: Disc

    private var name: String { disc.title.map { "Disc \(disc.number): \($0)" } ?? "Disc \(disc.number)" }

    var body: some View {
        HStack(spacing: 4) {
            Text(name).lineLimit(1)
            Spacer()
            Button { player.play(disc.tracks) } label: {
                Image(systemName: "play.fill").frame(width: 36, height: 30)
            }
            .accessibilityLabel("Play \(name)")
            Menu {
                Button { player.shuffle(disc.tracks) } label: { Label("Shuffle", systemImage: "shuffle") }
                    .accessibilityIdentifier("Shuffle disc")
                Divider()
                SongMenu(songs: disc.tracks)
            } label: {
                MoreIcon().frame(width: 36, height: 30)
            }
            .accessibilityLabel("More for \(name)")
        }
        .buttonStyle(.borderless)
    }
}

/// Vertical three dots, like the web player's menus.
struct MoreIcon: View {
    var body: some View {
        Image(systemName: "ellipsis").rotationEffect(.degrees(90))
    }
}

struct TrackRow: View {
    @Environment(AppModel.self) private var model
    let song: Song
    var isCurrent = false
    var showsArtwork = false
    var download: DownloadStore.State = .none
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
                if model.favorites.contains(.song(song)) {
                    Image(systemName: "heart.fill").font(.caption2).foregroundStyle(.tint).accessibilityLabel("Favorite")
                }
                if download != .none {
                    DownloadStateIcon(state: download)
                        .font(.caption)
                        .scaleEffect(0.75)
                        .accessibilityLabel(download == .downloaded ? "Downloaded" : "Downloading")
                }
                if let duration = song.duration {
                    Text(Formatting.duration(Double(duration))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
