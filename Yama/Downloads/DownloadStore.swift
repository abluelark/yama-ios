import Foundation
import Observation
import os

private let log = Logger(subsystem: "com.abluelark.yama", category: "Downloads")

nonisolated struct DownloadedSong: Codable, Hashable, Identifiable, Sendable {
    let song: Song
    let fileName: String
    let bytes: Int64

    var id: String { song.id }
}

/// What the Downloads tab needs to show an album without the server.
nonisolated struct DownloadedAlbum: Codable, Hashable, Identifiable, Sendable {
    let album: Album
    /// The album's songs in play order, downloaded or not, so a partial download shows what is missing.
    let songIDs: [String]

    var id: String { album.id }
}

/// Songs saved on the phone for offline playback. Transfers run in a background URLSession, so
/// they continue while Yama is suspended, and the manifest survives relaunches.
@Observable
final class DownloadStore {
    enum State: Equatable {
        case none
        case queued
        case downloading(Double)
        case downloaded
        case failed
    }

    private(set) var songs: [String: DownloadedSong] = [:]
    private(set) var albums: [String: DownloadedAlbum] = [:]
    /// In-flight downloads, by song ID, with their progress from 0 to 1.
    private(set) var progress: [String: Double] = [:]
    private(set) var failed: Set<String> = []

    @ObservationIgnored private var pending: [String: Song] = [:]
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let manifestURL: URL
    @ObservationIgnored private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }()
    @ObservationIgnored private let delegate: DownloadSessionDelegate
    /// Called with each finished download, to measure its loudness.
    @ObservationIgnored var onDownloaded: ((DownloadedSong, URL) -> Void)?

    static let sessionIdentifier = "com.abluelark.yama.downloads"

    init() {
        folder = URL.applicationSupportDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
        manifestURL = folder.appending(path: "manifest.json")
        try? FileManager.default.createDirectory(at: folder.appending(path: "covers"), withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var excluded = folder
        try? excluded.setResourceValues(resourceValues)
        delegate = DownloadSessionDelegate(folder: folder)
        load()
        delegate.store = self
        reconcile()
    }

    // MARK: Queries

    func state(of song: Song) -> State {
        if songs[song.id] != nil { return .downloaded }
        if let value = progress[song.id] { return .downloading(value) }
        if pending[song.id] != nil { return .queued }
        if failed.contains(song.id) { return .failed }
        return .none
    }

    /// The album's overall state: downloaded only when every song is.
    func state(of songs: [Song]) -> State {
        guard !songs.isEmpty else { return .none }
        let states = songs.map(state(of:))
        if states.allSatisfy({ $0 == .downloaded }) { return .downloaded }
        let active = states.filter { if case .downloading = $0 { true } else { $0 == .queued } }
        if !active.isEmpty {
            let done = states.reduce(0.0) { total, state in
                switch state {
                case .downloaded: total + 1
                case .downloading(let value): total + value
                default: total
                }
            }
            return .downloading(done / Double(songs.count))
        }
        if states.contains(.failed) { return .failed }
        return .none
    }

    func isDownloaded(_ songID: String) -> Bool { songs[songID] != nil }

    func localURL(for songID: String) -> URL? {
        guard let record = songs[songID] else { return nil }
        let url = folder.appending(path: record.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func coverURL(for coverID: String) -> URL? {
        let url = folder.appending(path: "covers").appending(path: coverID)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Downloaded albums, newest name first by artist then title.
    var albumList: [DownloadedAlbum] {
        albums.values
            .filter { $0.songIDs.contains(where: { songs[$0] != nil }) }
            .sorted { ($0.album.artistLine, $0.album.name) < ($1.album.artistLine, $1.album.name) }
    }

    /// The downloaded songs of an album, in play order.
    func downloadedSongs(of albumID: String) -> [Song] {
        albums[albumID]?.songIDs.compactMap { songs[$0]?.song } ?? []
    }

    var totalBytes: Int64 { songs.values.reduce(0) { $0 + $1.bytes } }

    // MARK: Changes

    /// Downloads an album's songs (all of them, or the ones given) and its cover.
    func download(_ songs: [Song], of album: Album?, client: SubsonicClient) {
        let album = album ?? songs.first.map { Self.album(for: $0) }
        if let album {
            let existing = albums[album.id]?.songIDs ?? []
            let ids = existing + songs.map(\.id).filter { !existing.contains($0) }
            albums[album.id] = DownloadedAlbum(album: album, songIDs: ids)
            if let cover = album.coverArt { saveCover(cover, client: client) }
        }
        for song in songs where self.songs[song.id] == nil && pending[song.id] == nil && progress[song.id] == nil {
            failed.remove(song.id)
            pending[song.id] = song
            let task = session.downloadTask(with: client.streamURL(id: song.id))
            task.taskDescription = song.id
            task.countOfBytesClientExpectsToReceive = Int64(song.size ?? 0)
            task.resume()
        }
        save()
    }

    /// Downloads songs that were not from one album view, grouping them by their own albums.
    func download(_ songs: [Song], client: SubsonicClient) {
        for (_, group) in Dictionary(grouping: songs, by: { $0.albumId ?? $0.id }) {
            download(group, of: nil, client: client)
        }
    }

    func remove(_ songIDs: [String]) {
        let ids = Set(songIDs)
        session.getAllTasks { tasks in
            for task in tasks where ids.contains(task.taskDescription ?? "") { task.cancel() }
        }
        for id in ids {
            if let record = songs.removeValue(forKey: id) {
                try? FileManager.default.removeItem(at: folder.appending(path: record.fileName))
            }
            pending[id] = nil
            progress[id] = nil
            failed.remove(id)
        }
        for (albumID, album) in albums where !album.songIDs.contains(where: { songs[$0] != nil || pending[$0] != nil }) {
            albums[albumID] = nil
            if let cover = album.album.coverArt, !albums.values.contains(where: { $0.album.coverArt == cover }) {
                try? FileManager.default.removeItem(at: folder.appending(path: "covers").appending(path: cover))
            }
        }
        save()
    }

    func removeAlbum(_ albumID: String) {
        remove(albums[albumID]?.songIDs ?? [])
        albums[albumID] = nil
        save()
    }

    func removeAll() {
        remove(Array(songs.keys) + Array(pending.keys))
        albums = [:]
        save()
    }

    func retryFailed(client: SubsonicClient) {
        let songsToRetry = albums.values.flatMap(\.songIDs).filter { failed.contains($0) }
        failed.subtract(songsToRetry)
        for (albumID, album) in albums {
            let retry = album.songIDs.filter { songsToRetry.contains($0) }
            guard !retry.isEmpty else { continue }
            Task {
                guard let loaded = try? await client.album(id: albumID) else { return }
                download((loaded.song ?? []).filter { retry.contains($0.id) }, of: album.album, client: client)
            }
        }
    }

    // MARK: Session events (from the delegate, on the main actor)

    func didWrite(songID: String, fraction: Double) {
        guard pending[songID] != nil else { return }
        progress[songID] = fraction
    }

    func didFinish(songID: String, fileName: String, bytes: Int64) {
        guard let song = pending.removeValue(forKey: songID) else {
            // Removed while downloading; drop the file.
            try? FileManager.default.removeItem(at: folder.appending(path: fileName))
            return
        }
        progress[songID] = nil
        let record = DownloadedSong(song: song, fileName: fileName, bytes: bytes)
        songs[songID] = record
        save()
        onDownloaded?(record, folder.appending(path: fileName))
    }

    func didFail(songID: String, error: (any Error)?) {
        guard pending.removeValue(forKey: songID) != nil else { return }
        progress[songID] = nil
        failed.insert(songID)
        log.error("Download of \(songID, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        save()
    }

    // MARK: Persistence

    private struct Manifest: Codable {
        var songs: [DownloadedSong]
        var albums: [DownloadedAlbum]
        var pending: [Song]
        var failed: [String]
    }

    private func load() {
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return }
        songs = Dictionary(manifest.songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        albums = Dictionary(manifest.albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        pending = Dictionary(manifest.pending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        failed = Set(manifest.failed)
    }

    private func save() {
        let manifest = Manifest(songs: Array(songs.values), albums: Array(albums.values), pending: Array(pending.values), failed: Array(failed))
        guard let data = try? JSONEncoder().encode(manifest) else { return }
        try? data.write(to: manifestURL, options: .atomic)
    }

    /// Songs left pending by a previous launch whose transfer no longer exists count as failed.
    private func reconcile() {
        guard !pending.isEmpty else { return }
        session.getAllTasks { tasks in
            let running = Set(tasks.compactMap(\.taskDescription))
            Task { @MainActor in
                for id in self.pending.keys where !running.contains(id) {
                    self.didFail(songID: id, error: nil)
                }
            }
        }
    }

    private func saveCover(_ coverID: String, client: SubsonicClient) {
        guard coverURL(for: coverID) == nil else { return }
        let destination = folder.appending(path: "covers").appending(path: coverID)
        let url = client.coverArtURL(id: coverID, size: 600)
        Task {
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            try? data.write(to: destination, options: .atomic)
        }
    }

    private static func album(for song: Song) -> Album {
        Album(id: song.albumId ?? song.id, name: song.album ?? song.title, artist: song.artist, artistId: song.artistId,
              displayArtist: song.displayArtist, coverArt: song.coverArt, year: song.year)
    }

    // MARK: Background launch

    /// iOS relaunches the app to deliver finished background transfers; this completes that.
    func handleBackgroundEvents(completion: @escaping () -> Void) {
        delegate.backgroundCompletion = completion
        _ = session
    }
}

/// URLSession callbacks arrive on a background queue. A finished file must be moved before the
/// callback returns, so that happens here; everything else goes to the store on the main actor.
nonisolated final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let folder: URL
    weak var store: DownloadStore?
    var backgroundCompletion: (() -> Void)?

    init(folder: URL) { self.folder = folder }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let songID = downloadTask.taskDescription else { return }
        let response = downloadTask.response as? HTTPURLResponse
        guard let response, response.statusCode == 200 else {
            report { $0.didFail(songID: songID, error: URLError(.badServerResponse)) }
            return
        }
        let fileExtension = Self.fileExtension(for: response)
        let fileName = "\(Self.safeName(songID)).\(fileExtension)"
        let destination = folder.appending(path: fileName)
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            let bytes = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            report { $0.didFinish(songID: songID, fileName: fileName, bytes: bytes) }
        } catch {
            report { $0.didFail(songID: songID, error: error) }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let songID = downloadTask.taskDescription else { return }
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : downloadTask.countOfBytesClientExpectsToReceive
        guard expected > 0 else { return }
        let fraction = min(Double(totalBytesWritten) / Double(expected), 1)
        report { $0.didWrite(songID: songID, fraction: fraction) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let songID = task.taskDescription else { return }
        if (error as? URLError)?.code == .cancelled { return }
        report { $0.didFail(songID: songID, error: error) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { [self] in
            backgroundCompletion?()
            backgroundCompletion = nil
        }
    }

    private func report(_ action: @escaping @MainActor (DownloadStore) -> Void) {
        Task { @MainActor [weak self] in
            guard let store = self?.store else { return }
            action(store)
        }
    }

    private static func fileExtension(for response: HTTPURLResponse) -> String {
        if let name = response.suggestedFilename, let ext = name.split(separator: ".").last, ext.count <= 5, ext != name[...] {
            return String(ext)
        }
        switch response.mimeType {
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/mpeg": return "mp3"
        case "audio/mp4", "audio/x-m4a", "audio/aac": return "m4a"
        case "audio/ogg": return "ogg"
        case "audio/wav", "audio/x-wav": return "wav"
        default: return "audio"
        }
    }

    private static func safeName(_ id: String) -> String {
        id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }.map(String.init).joined()
    }
}
