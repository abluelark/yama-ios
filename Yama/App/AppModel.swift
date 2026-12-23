import Foundation
import Observation

/// App-wide state shared by the phone UI and the CarPlay scene.
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var client: SubsonicClient?
    private(set) var musicFolders: [MusicFolder] = []
    private(set) var foldersLoaded = false
    /// nil means all libraries.
    var musicFolderID: String? {
        didSet {
            guard musicFolderID != oldValue else { return }
            UserDefaults.standard.set(musicFolderID, forKey: Self.folderKey)
            NotificationCenter.default.post(name: .yamaLibraryChanged, object: nil)
        }
    }

    let radio = RadioLibrary()
    let downloads = DownloadStore()
    let favorites = Favorites()
    let streamQuality = StreamQuality()
    /// Songs waiting for a playlist to be chosen, which shows the playlist picker.
    var songsForPlaylist: [Song]?
    @ObservationIgnored private(set) lazy var player = Player(model: self)
    @ObservationIgnored let images = ImageCache()

    /// Music libraries only: a radio library has its own view and is never a library choice.
    var libraryFolders: [MusicFolder] { musicFolders.filter { !RadioLibrary.isRadioFolder($0) } }
    /// Whether stations must be removed from music results on the client.
    var filtersStations: Bool { musicFolderID == nil && radio.folder != nil }

    private static let folderKey = "library.musicFolderID"

    private init() {
        #if DEBUG
        // UI tests start signed out, with default settings and no downloads.
        if ProcessInfo.processInfo.arguments.contains("-resetForUITests") {
            CredentialStore.clear()
            UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
            SavedPlayback.clear()
            downloads.removeAll()
        }
        #endif
        musicFolderID = UserDefaults.standard.string(forKey: Self.folderKey)
        if let config = CredentialStore.load() { client = SubsonicClient(config: config) }
        // Measure each download's loudness once, so leveling works for it from the first play.
        downloads.onDownloaded = { [weak self] record, url in
            Task { [weak self] in
                guard let self, self.player.leveler.measurement(for: record.id) == nil,
                      record.song.replayGain?.trackGain == nil,
                      let measurement = try? await LoudnessMeter.measure(fileAt: url) else { return }
                self.player.leveler.record(measurement, for: record.id)
            }
        }
    }

    /// Checks the credentials against the server before saving them.
    func connect(_ config: ServerConfig) async throws {
        let candidate = SubsonicClient(config: config)
        try await candidate.ping()
        try CredentialStore.save(config)
        player.stop()
        images.removeAll()
        radio.reset()
        favorites.reset()
        musicFolderID = nil
        foldersLoaded = false
        client = candidate
        await refreshMusicFolders()
        NotificationCenter.default.post(name: .yamaLibraryChanged, object: nil)
    }

    func signOut() {
        player.stop()
        CredentialStore.clear()
        images.removeAll()
        radio.reset()
        favorites.reset()
        client = nil
        musicFolders = []
        foldersLoaded = false
        musicFolderID = nil
        NotificationCenter.default.post(name: .yamaLibraryChanged, object: nil)
    }

    func refreshMusicFolders() async {
        guard let client else { return }
        do {
            musicFolders = try await client.musicFolders()
            if let musicFolderID, !libraryFolders.contains(where: { $0.id == musicFolderID }) { self.musicFolderID = nil }
        } catch {
            print("Libraries could not be loaded: \(error)")
        }
        let hadRadio = radio.folder != nil
        let radioFolder = musicFolders.first(where: RadioLibrary.isRadioFolder)
        let loading = radio.load(folder: radioFolder, client: client)
        foldersLoaded = true
        if (radioFolder != nil) != hadRadio {
            NotificationCenter.default.post(name: .yamaLibraryChanged, object: nil)
        }
        await loading.value
    }

    // MARK: Music without stations

    /// A short album list for a type. With all libraries and a radio library, the newest albums
    /// could all be stations and filter to nothing, so each music library is asked instead and
    /// the results are merged, as the web player's Home rails do.
    func musicAlbums(_ type: AlbumListType, size: Int) async throws -> [Album] {
        guard let client else { return [] }
        guard filtersStations else { return try await client.albumList(type, size: size, musicFolderId: musicFolderID) }
        let lists = try await withThrowingTaskGroup(of: [Album].self) { group in
            for folder in libraryFolders {
                group.addTask { try await client.albumList(type, size: size, musicFolderId: folder.id) }
            }
            var lists: [[Album]] = []
            for try await list in group { lists.append(list) }
            return lists
        }
        let albums = lists.flatMap(\.self)
        let sorted: [Album] = switch type {
        case .newest: albums.sorted { ($0.created ?? "") > ($1.created ?? "") }
        case .recent: albums.sorted { ($0.played ?? "") > ($1.played ?? "") }
        case .frequent: albums.sorted { ($0.playCount ?? 0) > ($1.playCount ?? 0) }
        case .random: albums.shuffled()
        case .alphabeticalByName: albums.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .alphabeticalByArtist: albums.sorted { $0.artistLine.localizedStandardCompare($1.artistLine) == .orderedAscending }
        }
        return Array(sorted.prefix(size))
    }

    func musicArtists() async throws -> [Artist] {
        guard let client else { return [] }
        let artists = try await client.artists(musicFolderId: musicFolderID)
        return filtersStations ? artists.filter { !radio.excludes($0) } : artists
    }

    func musicRandomSongs(size: Int) async throws -> [Song] {
        guard let client else { return [] }
        let songs = try await client.randomSongs(size: size, musicFolderId: musicFolderID)
        return filtersStations ? songs.filter { !radio.excludes($0) } : songs
    }

    func musicSearch(_ query: String) async throws -> SearchResults {
        guard let client else { return SearchResults() }
        let results = try await client.search(query, musicFolderId: musicFolderID)
        return filtersStations ? radio.filter(results) : results
    }
}

extension Notification.Name {
    /// The server, the selected library, or the radio library changed, so lists need reloading.
    static let yamaLibraryChanged = Notification.Name("YamaLibraryChanged")
}
