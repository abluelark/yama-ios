import Foundation
import Observation

/// A server library whose name contains the word "radio" holds live stations: one album per
/// station, with a single long track and the station's running order in its lyrics tag.
@Observable
final class RadioLibrary {
    private(set) var folder: MusicFolder?
    /// Station tracks, sorted by station name.
    private(set) var stations: [Song] = []
    private(set) var guides: [String: [GuideItem]] = [:]
    private(set) var isLoading = false
    private(set) var errorMessage: String?

    /// Observed, so music views filter again once the stations arrive.
    private(set) var albumIDs: Set<String> = []
    private(set) var artistIDs: Set<String> = []
    private(set) var songIDs: Set<String> = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    private static let maxStations = 500

    nonisolated static func isRadioFolder(_ folder: MusicFolder) -> Bool {
        folder.name.contains(/(?i)\bradio\b/)
    }

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        folder = nil
        stations = []
        guides = [:]
        errorMessage = nil
        albumIDs = []
        artistIDs = []
        songIDs = []
    }

    /// Starts loading the stations of `folder`, or clears them when there is no radio library.
    /// The folder is set at once; the stations arrive when the returned task finishes. Loading
    /// the same folder again returns the load already done or in progress.
    @discardableResult
    func load(folder: MusicFolder?, client: SubsonicClient) -> Task<Void, Never> {
        if folder == self.folder { return loadTask ?? Task {} }
        reset()
        self.folder = folder
        guard let folder else { return Task {} }
        let task = Task { await fetch(folder: folder, client: client) }
        loadTask = task
        return task
    }

    func reload(client: SubsonicClient) async {
        let folder = self.folder
        reset()
        await load(folder: folder, client: client).value
    }

    private func fetch(folder: MusicFolder, client: SubsonicClient) async {
        isLoading = true
        defer { isLoading = false }
        do {
            // One request returns every station track; Subsonic has no "all songs of a folder" call.
            let songs = try await client.randomSongs(size: Self.maxStations, musicFolderId: folder.id)
            guard !Task.isCancelled else { return }
            let sorted = songs.sorted { $0.stationName.localizedStandardCompare($1.stationName) == .orderedAscending }
            albumIDs = Set(sorted.compactMap(\.albumId))
            artistIDs = Set(sorted.flatMap { [$0.artistId].compactMap(\.self) + ($0.albumArtists ?? []).map(\.id) })
            songIDs = Set(sorted.map(\.id))
            stations = sorted
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        await withTaskGroup(of: (String, [GuideItem]).self) { group in
            for station in stations {
                group.addTask {
                    // A station without a running order still plays; it just shows its name.
                    let lyrics = (try? await client.lyrics(songId: station.id)) ?? []
                    return (station.id, RadioGuide.parse(lyrics))
                }
            }
            for await (id, guide) in group where !Task.isCancelled {
                guides[id] = guide
            }
        }
    }

    func guide(for station: Song) -> [GuideItem] { guides[station.id] ?? [] }

    /// What `station` is broadcasting at `now`, or nil when it has no running order.
    func onAir(_ station: Song, at now: Date = .now) -> OnAir? {
        let guide = guide(for: station)
        guard !guide.isEmpty, let duration = station.duration else { return nil }
        let position = LiveClock.position(stationKey: station.stationKey, duration: Double(duration), now: now)
        return OnAir(guide: guide, position: position, duration: Double(duration), stationName: station.stationName)
    }

    // MARK: Keeping stations out of the music views

    /// Subsonic filters by one library only, so with all libraries selected, stations are
    /// removed from music results on the client.
    func excludes(_ album: Album) -> Bool { albumIDs.contains(album.id) }
    func excludes(_ artist: Artist) -> Bool { artistIDs.contains(artist.id) }
    func excludes(_ song: Song) -> Bool { songIDs.contains(song.id) }

    func filter(_ results: SearchResults) -> SearchResults {
        SearchResults(
            artists: results.artists.filter { !excludes($0) },
            albums: results.albums.filter { !excludes($0) },
            songs: results.songs.filter { !excludes($0) }
        )
    }
}

extension Song {
    /// A station is identified by its album (station) name, so its live offset survives a rescan.
    nonisolated var stationKey: String { album ?? title }
    nonisolated var stationName: String { album ?? title }
}
