import CryptoKit
import Foundation

nonisolated struct SubsonicClientError: LocalizedError, Sendable {
    let message: String
    var code: Int?
    /// The server could not be reached at all, so nothing was received or saved.
    var isConnectionFailure = false

    var errorDescription: String? { message }
}

/// A Subsonic API client using salted token authentication (API 1.13+).
nonisolated final class SubsonicClient: Sendable {
    static let apiVersion = "1.16.1"
    static let clientName = "yama-ios"

    let config: ServerConfig
    private let session: URLSession

    init(config: ServerConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    // MARK: URLs

    static func token(password: String, salt: String) -> String {
        Insecure.MD5.hash(data: Data((password + salt).utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func randomSalt() -> String {
        (0..<12).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    func url(_ endpoint: String, _ parameters: [(String, String)] = [], salt: String = randomSalt()) -> URL {
        var components = URLComponents(
            url: config.baseURL.appending(path: "rest").appending(path: endpoint),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "u", value: config.username),
            URLQueryItem(name: "t", value: Self.token(password: config.password, salt: salt)),
            URLQueryItem(name: "s", value: salt),
            URLQueryItem(name: "v", value: Self.apiVersion),
            URLQueryItem(name: "c", value: Self.clientName),
            URLQueryItem(name: "f", value: "json"),
        ] + parameters.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.url!
    }

    func coverArtURL(id: String, size: Int) -> URL {
        url("getCoverArt", [("id", id), ("size", String(size))])
    }

    /// `raw` asks for the original file, which the server serves with byte ranges (seekable).
    func streamURL(id: String, raw: Bool = true) -> URL {
        url("stream", raw ? [("id", id), ("format", "raw")] : [("id", id)])
    }

    /// An MP3 made by the server at `bitRate` kbit/s, or the original when that is no larger.
    /// The server makes it on the fly, so it has no length or byte ranges; see `TranscodedStream`.
    func transcodedStreamURL(id: String, bitRate: Int) -> URL {
        url("stream", [("id", id), ("format", "mp3"), ("maxBitRate", String(bitRate))])
    }

    // MARK: Requests

    private func request<Body: Decodable & Sendable>(
        _ endpoint: String,
        _ parameters: [(String, String)] = [],
        as _: Body.Type = Body.self
    ) async throws -> Body {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url(endpoint, parameters))
        } catch {
            throw SubsonicClientError(message: "Could not reach the server: \(error.localizedDescription)", isConnectionFailure: true)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SubsonicClientError(message: "The server returned HTTP \(http.statusCode).")
        }

        let decoder = JSONDecoder()
        guard let status = try? decoder.decode(SubsonicEnvelope<StatusBody>.self, from: data).response else {
            throw SubsonicClientError(message: "The server did not return a Subsonic response. Check the server address.")
        }
        guard status.status == "ok" else {
            throw SubsonicClientError(
                message: status.error?.message ?? "The Subsonic request failed.",
                code: status.error?.code
            )
        }
        do {
            return try decoder.decode(SubsonicEnvelope<Body>.self, from: data).response
        } catch {
            throw SubsonicClientError(message: "The server's \(endpoint) response could not be read: \(error)")
        }
    }

    private static func libraryFilter(_ musicFolderId: String?) -> [(String, String)] {
        musicFolderId.map { [("musicFolderId", $0)] } ?? []
    }

    func ping() async throws {
        _ = try await request("ping", as: StatusBody.self)
    }

    func musicFolders() async throws -> [MusicFolder] {
        try await request("getMusicFolders", as: MusicFoldersBody.self).musicFolders?.musicFolder ?? []
    }

    func artists(musicFolderId: String? = nil) async throws -> [Artist] {
        let body = try await request("getArtists", Self.libraryFilter(musicFolderId), as: ArtistsBody.self)
        return body.artists?.index?.flatMap { $0.artist ?? [] } ?? []
    }

    func artist(id: String) async throws -> Artist {
        guard let artist = try await request("getArtist", [("id", id)], as: ArtistBody.self).artist else {
            throw SubsonicClientError(message: "The artist was not found.")
        }
        return artist
    }

    func albumList(
        _ type: AlbumListType,
        size: Int = 60,
        offset: Int = 0,
        musicFolderId: String? = nil
    ) async throws -> [Album] {
        let parameters = [("type", type.rawValue), ("size", String(size)), ("offset", String(offset))]
            + Self.libraryFilter(musicFolderId)
        return try await request("getAlbumList2", parameters, as: AlbumListBody.self).albumList2?.album ?? []
    }

    func album(id: String) async throws -> Album {
        guard let album = try await request("getAlbum", [("id", id)], as: AlbumBody.self).album else {
            throw SubsonicClientError(message: "The album was not found.")
        }
        return album
    }

    func randomSongs(size: Int = 100, musicFolderId: String? = nil) async throws -> [Song] {
        let parameters = [("size", String(size))] + Self.libraryFilter(musicFolderId)
        return try await request("getRandomSongs", parameters, as: RandomSongsBody.self).randomSongs?.song ?? []
    }

    func search(_ query: String, musicFolderId: String? = nil) async throws -> SearchResults {
        let parameters = [("query", query), ("artistCount", "20"), ("albumCount", "24"), ("songCount", "50")]
            + Self.libraryFilter(musicFolderId)
        let result = try await request("search3", parameters, as: SearchBody.self).searchResult3
        return SearchResults(artists: result?.artist ?? [], albums: result?.album ?? [], songs: result?.song ?? [])
    }

    // MARK: Playlists

    func playlists() async throws -> [Playlist] {
        try await request("getPlaylists", as: PlaylistsBody.self).playlists?.playlist ?? []
    }

    func playlist(id: String) async throws -> Playlist {
        guard let playlist = try await request("getPlaylist", [("id", id)], as: PlaylistBody.self).playlist else {
            throw SubsonicClientError(message: "The playlist was not found.")
        }
        return playlist
    }

    func createPlaylist(name: String) async throws -> Playlist {
        guard let playlist = try await request("createPlaylist", [("name", name)], as: PlaylistBody.self).playlist else {
            throw SubsonicClientError(message: "The playlist could not be created.")
        }
        return playlist
    }

    func renamePlaylist(id: String, to name: String) async throws {
        _ = try await request("updatePlaylist", [("playlistId", id), ("name", name)], as: StatusBody.self)
    }

    func deletePlaylist(id: String) async throws {
        _ = try await request("deletePlaylist", [("id", id)], as: StatusBody.self)
    }

    func addToPlaylist(id: String, songIDs: [String]) async throws {
        // Batches keep the URL within practical limits for large selections.
        for start in stride(from: 0, to: songIDs.count, by: 100) {
            let batch = songIDs[start..<min(start + 100, songIDs.count)]
            _ = try await request("updatePlaylist", [("playlistId", id)] + batch.map { ("songIdToAdd", $0) }, as: StatusBody.self)
        }
    }

    /// Removes one song by its place in the playlist. The server counts places in its stored list,
    /// which includes files that are missing from the library, but leaves those out of what it
    /// returns. So this first checks that both agree, or another song could be removed instead.
    func removeFromPlaylist(id: String, index: Int, songID: String) async throws {
        async let stored = playlists()
        async let current = playlist(id: id)
        let songs = try await current.entry ?? []
        guard songs.indices.contains(index), songs[index].id == songID else {
            throw SubsonicClientError(message: "The playlist changed on another device. Pull to refresh and try again.")
        }
        guard try await stored.first(where: { $0.id == id })?.songCount == songs.count else {
            throw SubsonicClientError(
                message: "This playlist lists files that are missing from your library, so songs cannot be removed safely."
            )
        }
        _ = try await request("updatePlaylist", [("playlistId", id), ("songIndexToRemove", String(index))], as: StatusBody.self)
    }

    // MARK: Favorites

    func starred() async throws -> Starred {
        try await request("getStarred2", as: StarredBody.self).starred2 ?? Starred()
    }

    func setStarred(_ starred: Bool, _ item: FavoriteItem) async throws {
        _ = try await request(starred ? "star" : "unstar", [item.parameter], as: StatusBody.self)
    }

    /// OpenSubsonic songLyrics; an empty list when the server has none for the song.
    func lyrics(songId: String) async throws -> [StructuredLyrics] {
        try await request("getLyricsBySongId", [("id", songId)], as: LyricsListBody.self).lyricsList?.structuredLyrics ?? []
    }

    /// `startedAt` is when listening began. Submit exactly once: gonic counts submission=false
    /// calls as plays too, and it may return an error after saving the play, so never retry.
    func scrobble(id: String, startedAt: Date) async throws {
        let time = String(Int64(startedAt.timeIntervalSince1970 * 1000))
        _ = try await request("scrobble", [("id", id), ("time", time), ("submission", "true")], as: StatusBody.self)
    }
}
