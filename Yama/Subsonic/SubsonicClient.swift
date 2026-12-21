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
