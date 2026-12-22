import SwiftUI

/// Favorites, downloads, and the server's playlists.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var playlists: [Playlist]?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                NavigationLink { FavoritesView() } label: { Label("Favorites", systemImage: "heart") }
                NavigationLink { DownloadsView() } label: { Label("Downloads", systemImage: "arrow.down.circle") }
            }
            Section("Playlists") {
                if let playlists {
                    ForEach(playlists) { playlist in
                        NavigationLink(value: playlist) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name).lineLimit(1)
                                    Text(Formatting.songCount(playlist.songCount ?? 0)).font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "music.note.list")
                            }
                        }
                    }
                    if playlists.isEmpty {
                        Text("Use Add to Playlist on any song or album to start one.").font(.callout).foregroundStyle(.secondary)
                    }
                } else if let errorMessage {
                    Label(errorMessage, systemImage: "wifi.exclamationmark").font(.callout).foregroundStyle(.secondary)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Library")
        .navigationDestination(for: Playlist.self) { PlaylistDetailView(playlist: $0) }
        .refreshable { await load() }
        // Also runs on the way back from a playlist, which may have been renamed or deleted.
        .task { await load() }
        .onChange(of: model.songsForPlaylist == nil) { _, closed in
            if closed { Task { await load() } }
        }
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            playlists = try await client.playlists()
            errorMessage = nil
        } catch where !Task.isCancelled {
            errorMessage = error.localizedDescription
        } catch {}
    }
}

struct PlaylistDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    let playlist: Playlist

    @State private var loaded: Playlist?
    @State private var loadError: String?
    @State private var changeError: String?
    @State private var isRenaming = false
    @State private var confirmsDeletion = false
    @State private var newName = ""

    private var songs: [Song] { loaded?.entry ?? [] }
    private var name: String { loaded?.name ?? playlist.name }
    /// The server silently ignores changes to someone else's shared playlist.
    private var isEditable: Bool {
        guard let owner = playlist.owner else { return true }
        return owner == model.client?.config.username
    }

    var body: some View {
        List {
            if !songs.isEmpty {
                PlayButtons(songs: songs)
                // By position, since the same song may appear more than once.
                ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                    TrackRow(
                        song: song, isCurrent: player.currentSong?.id == song.id, showsArtwork: true,
                        download: model.downloads.state(of: song)
                    ) {
                        player.play(songs, startingAt: index)
                    }
                    .contextMenu {
                        SongMenu(songs: [song])
                        if isEditable {
                            Button(role: .destructive) { remove(at: index) } label: {
                                Label("Remove from Playlist", systemImage: "minus.circle")
                            }
                        }
                    }
                    .swipeActions {
                        if isEditable { Button("Remove", role: .destructive) { remove(at: index) } }
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if let loadError, loaded == nil {
                ContentUnavailableView("Playlist could not be loaded", systemImage: "wifi.exclamationmark", description: Text(loadError))
            } else if loaded == nil {
                ProgressView()
            } else if songs.isEmpty {
                ContentUnavailableView("Empty playlist", systemImage: "music.note.list")
            }
        }
        .navigationTitle(name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { DownloadButton(songs: songs, album: nil) }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !songs.isEmpty { SongMenu(songs: songs) }
                    if isEditable {
                        Divider()
                        Button { newName = name; isRenaming = true } label: { Label("Rename", systemImage: "pencil") }
                        Button(role: .destructive) { confirmsDeletion = true } label: { Label("Delete Playlist", systemImage: "trash") }
                    }
                } label: {
                    MoreIcon().accessibilityLabel("More")
                }
            }
        }
        .alert("Rename Playlist", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { rename() }.disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .confirmationDialog("Delete “\(name)”?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) { delete() }
        } message: {
            Text("The songs stay in your library.")
        }
        .alert(
            "Playlist not changed", isPresented: Binding(get: { changeError != nil }, set: { if !$0 { changeError = nil } }),
            presenting: changeError
        ) { _ in } message: { Text($0) }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            loaded = try await client.playlist(id: playlist.id)
            loadError = nil
        } catch where !Task.isCancelled {
            loadError = error.localizedDescription
        } catch {}
    }

    private func change(_ action: @escaping (SubsonicClient) async throws -> Void) {
        guard let client = model.client else { return }
        Task {
            do { try await action(client) } catch { changeError = error.localizedDescription }
            await load()
        }
    }

    private func remove(at index: Int) {
        let song = songs[index]
        change { try await $0.removeFromPlaylist(id: playlist.id, index: index, songID: song.id) }
    }

    private func rename() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        change { try await $0.renamePlaylist(id: playlist.id, to: name) }
    }

    private func delete() {
        guard let client = model.client else { return }
        Task {
            do {
                try await client.deletePlaylist(id: playlist.id)
                dismiss()
            } catch {
                changeError = error.localizedDescription
            }
        }
    }
}

struct FavoritesView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var errorMessage: String?

    // A favorite station belongs to the Radio tab, not here.
    private var songs: [Song] { model.favorites.songs.filter { !model.radio.excludes($0) } }
    private var albums: [Album] { model.favorites.albums.filter { !model.radio.excludes($0) } }
    private var artists: [Artist] { model.favorites.artists.filter { !model.radio.excludes($0) } }

    var body: some View {
        List {
            if !songs.isEmpty {
                Section("Songs") {
                    PlayButtons(songs: songs)
                    ForEach(songs) { song in
                        TrackRow(
                            song: song, isCurrent: player.currentSong?.id == song.id, showsArtwork: true,
                            download: model.downloads.state(of: song)
                        ) {
                            player.play(songs, startingAt: songs.firstIndex(of: song) ?? 0)
                        }
                        .contextMenu { SongMenu(songs: [song]) }
                    }
                }
            }
            if !albums.isEmpty {
                Section("Albums") {
                    ForEach(albums) { album in
                        NavigationLink(value: album) {
                            HStack(spacing: 12) {
                                CoverArt(id: album.coverArt, size: 100, cornerRadius: 4).frame(width: 44)
                                VStack(alignment: .leading) {
                                    Text(album.name).lineLimit(1)
                                    Text(album.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .contextMenu { AlbumMenu(album: album) }
                    }
                }
            }
            if !artists.isEmpty {
                Section("Artists") {
                    ForEach(artists) { artist in NavigationLink(artist.name, value: artist) }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if songs.isEmpty, albums.isEmpty, artists.isEmpty {
                if let errorMessage {
                    ContentUnavailableView("Favorites could not be loaded", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
                } else if !model.favorites.isLoaded {
                    ProgressView()
                } else {
                    ContentUnavailableView("No favorites", systemImage: "heart", description: Text("Tap the heart on a song, album, or artist."))
                }
            }
        }
        .navigationTitle("Favorites")
        .navigationDestination(for: Album.self) { AlbumDetailView(album: $0) }
        .navigationDestination(for: Artist.self) { ArtistDetailView(artist: $0) }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            try await model.favorites.load(client: client)
            errorMessage = nil
        } catch where !Task.isCancelled {
            errorMessage = error.localizedDescription
        } catch {}
    }
}

/// Adds or removes a favorite, as a toolbar heart or a menu item.
struct FavoriteButton: View {
    @Environment(AppModel.self) private var model
    let item: FavoriteItem

    var body: some View {
        let isFavorite = model.favorites.contains(item)
        Button {
            if let client = model.client { model.favorites.toggle(item, client: client) }
        } label: {
            Label(isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: isFavorite ? "heart.fill" : "heart")
        }
    }
}

/// Play and Shuffle at the top of a list of songs.
private struct PlayButtons: View {
    @Environment(Player.self) private var player
    let songs: [Song]

    var body: some View {
        HStack(spacing: 12) {
            Button { player.play(songs) } label: { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity) }
            Button { player.shuffle(songs) } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .listRowSeparator(.hidden)
    }
}

/// Adds songs to an existing or a new playlist.
struct PlaylistPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let songs: [Song]

    @State private var playlists: [Playlist]?
    @State private var newName = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var trimmedName: String { newName.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            List {
                Section("New Playlist") {
                    HStack {
                        TextField("Playlist name", text: $newName).onSubmit(create)
                        Button("Create", action: create).disabled(trimmedName.isEmpty)
                    }
                }
                if let errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(.red)
                }
                Section("Playlists") {
                    if let playlists {
                        ForEach(playlists) { playlist in
                            Button { save { _ in playlist.id } } label: {
                                LabeledContent(playlist.name, value: Formatting.songCount(playlist.songCount ?? 0))
                            }
                            .foregroundStyle(.primary)
                        }
                        if playlists.isEmpty { Text("No playlists yet.").foregroundStyle(.secondary) }
                    } else if errorMessage == nil {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
            }
            .disabled(isSaving)
            .navigationTitle("Add \(Formatting.songCount(songs.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task {
                guard let client = model.client else { return }
                do {
                    let username = client.config.username
                    playlists = try await client.playlists().filter { $0.owner == nil || $0.owner == username }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func create() {
        let name = trimmedName
        guard !name.isEmpty else { return }
        save { try await $0.createPlaylist(name: name).id }
    }

    private func save(to playlistID: @escaping (SubsonicClient) async throws -> String) {
        guard let client = model.client, !isSaving else { return }
        isSaving = true
        errorMessage = nil
        Task {
            defer { isSaving = false }
            do {
                try await client.addToPlaylist(id: playlistID(client), songIDs: songs.map(\.id))
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
