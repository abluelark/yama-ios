import Foundation

nonisolated struct Artist: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    var coverArt: String?
    var albumCount: Int?
    var album: [Album]?
}

nonisolated struct Album: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    var artist: String?
    var artistId: String?
    var displayArtist: String?
    var coverArt: String?
    var songCount: Int?
    var duration: Int?
    var year: Int?
    var genre: String?
    var discTitles: [DiscTitle]?
    var created: String?
    var played: String?
    var playCount: Int?
    var song: [Song]?

    var artistLine: String { displayArtist ?? artist ?? "Unknown Artist" }
}

/// OpenSubsonic ReplayGain values, in dB and linear peak. gonic reports 0 for missing album values.
nonisolated struct ReplayGain: Codable, Hashable, Sendable {
    var trackGain: Double?
    var albumGain: Double?
    var trackPeak: Double?
    var albumPeak: Double?
}

nonisolated struct ArtistRef: Codable, Hashable, Sendable {
    let id: String
    let name: String?
}

nonisolated struct DiscTitle: Codable, Hashable, Sendable {
    let disc: Int
    let title: String
}

nonisolated struct Song: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    var album: String?
    var albumId: String?
    var artist: String?
    var artistId: String?
    var displayArtist: String?
    var track: Int?
    var discNumber: Int?
    var year: Int?
    var coverArt: String?
    var duration: Int?
    var suffix: String?
    var contentType: String?
    var albumArtists: [ArtistRef]?
    var replayGain: ReplayGain?
    var size: Int?
    /// In kbit/s.
    var bitRate: Int?

    var artistLine: String { displayArtist ?? artist ?? "Unknown Artist" }
}

nonisolated struct MusicFolder: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String

    private enum CodingKeys: String, CodingKey { case id, name }

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// Subsonic servers send folder IDs as numbers, OpenSubsonic servers may send strings.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let number = try? container.decode(Int.self, forKey: .id) {
            id = String(number)
        } else {
            id = try container.decode(String.self, forKey: .id)
        }
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Library \(id)"
    }
}

/// One disc of an album, with its tracks in play order.
nonisolated struct Disc: Hashable, Identifiable, Sendable {
    let number: Int
    let title: String?
    let tracks: [Song]

    var id: Int { number }

    /// Keeps source disc numbers (which need not start at 1) and orders tracks within each disc.
    /// Missing disc metadata defaults to disc 1.
    static func group(_ songs: [Song], titles: [DiscTitle] = []) -> [Disc] {
        let titleByDisc = Dictionary(titles.map { ($0.disc, $0.title) }, uniquingKeysWith: { first, _ in first })
        let groups = Dictionary(grouping: songs) { $0.discNumber ?? 1 }
        return groups.keys.sorted().map { number in
            Disc(
                number: number,
                title: titleByDisc[number],
                tracks: groups[number, default: []].sorted { ($0.track ?? 0) < ($1.track ?? 0) }
            )
        }
    }
}

nonisolated enum AlbumListType: String, Sendable, CaseIterable {
    case newest, recent, frequent, random, alphabeticalByName, alphabeticalByArtist
}

// MARK: - Response envelopes

nonisolated struct SubsonicEnvelope<Body: Decodable & Sendable>: Decodable, Sendable {
    let response: Body

    private enum CodingKeys: String, CodingKey { case response = "subsonic-response" }
}

nonisolated struct SubsonicError: Decodable, Sendable {
    let code: Int?
    let message: String?
}

nonisolated struct StatusBody: Decodable, Sendable {
    let status: String
    let error: SubsonicError?
}

nonisolated struct MusicFoldersBody: Decodable, Sendable {
    struct Folders: Decodable, Sendable { let musicFolder: [MusicFolder]? }
    let musicFolders: Folders?
}

nonisolated struct ArtistsBody: Decodable, Sendable {
    struct Index: Decodable, Sendable { let artist: [Artist]? }
    struct Indexes: Decodable, Sendable { let index: [Index]? }
    let artists: Indexes?
}

nonisolated struct ArtistBody: Decodable, Sendable { let artist: Artist? }

nonisolated struct AlbumListBody: Decodable, Sendable {
    struct List: Decodable, Sendable { let album: [Album]? }
    let albumList2: List?
}

nonisolated struct AlbumBody: Decodable, Sendable { let album: Album? }

nonisolated struct RandomSongsBody: Decodable, Sendable {
    struct Songs: Decodable, Sendable { let song: [Song]? }
    let randomSongs: Songs?
}

nonisolated struct SearchBody: Decodable, Sendable {
    struct Result: Decodable, Sendable {
        let artist: [Artist]?
        let album: [Album]?
        let song: [Song]?
    }
    let searchResult3: Result?
}

/// OpenSubsonic songLyrics extension: one entry per lyrics source.
nonisolated struct StructuredLyrics: Codable, Hashable, Sendable {
    struct Line: Codable, Hashable, Sendable {
        var start: Double?
        let value: String
    }
    var lang: String?
    let synced: Bool
    var line: [Line]?
}

nonisolated struct LyricsListBody: Decodable, Sendable {
    struct List: Decodable, Sendable { let structuredLyrics: [StructuredLyrics]? }
    let lyricsList: List?
}

nonisolated struct SearchResults: Sendable {
    var artists: [Artist] = []
    var albums: [Album] = []
    var songs: [Song] = []

    var isEmpty: Bool { artists.isEmpty && albums.isEmpty && songs.isEmpty }
}

// MARK: - Playlists and favorites

nonisolated struct Playlist: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    var comment: String?
    var owner: String?
    var songCount: Int?
    var duration: Int?
    var coverArt: String?
    /// The songs in order, when loaded; the same song may appear more than once.
    var entry: [Song]?
}

nonisolated struct PlaylistsBody: Decodable, Sendable {
    struct List: Decodable, Sendable { let playlist: [Playlist]? }
    let playlists: List?
}

nonisolated struct PlaylistBody: Decodable, Sendable { let playlist: Playlist? }

/// Favorites, called starred items by Subsonic, newest first.
nonisolated struct Starred: Decodable, Sendable {
    var artist: [Artist]?
    var album: [Album]?
    var song: [Song]?
}

nonisolated struct StarredBody: Decodable, Sendable { let starred2: Starred? }
