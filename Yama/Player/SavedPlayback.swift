import Foundation

/// The queue as it was left, so it is there again after iOS closes the app.
nonisolated struct SavedPlayback: Codable, Equatable, Sendable {
    var isRadio: Bool
    var queue: [Song]
    /// The order to return to when shuffle is turned off.
    var originalQueue: [Song]
    var currentIndex: Int

    private static let positionKey = "player.position"
    private static var fileURL: URL { URL.applicationSupportDirectory.appending(path: "playback.json") }

    static func load(from url: URL = fileURL) -> SavedPlayback? {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(SavedPlayback.self, from: data),
              saved.queue.indices.contains(saved.currentIndex) else { return nil }
        return saved
    }

    func save(to url: URL = fileURL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    static func clear(at url: URL = fileURL) {
        try? FileManager.default.removeItem(at: url)
        UserDefaults.standard.removeObject(forKey: positionKey)
    }

    // The position is kept apart from the queue, because it is saved every few seconds.

    static func savePosition(_ position: Double, songID: String) {
        UserDefaults.standard.set(["song": songID, "position": position], forKey: positionKey)
    }

    /// Where the song was left, or 0 when another song was playing last.
    static func position(of song: Song) -> Double {
        guard let saved = UserDefaults.standard.dictionary(forKey: positionKey),
              saved["song"] as? String == song.id, let position = saved["position"] as? Double,
              position > 0, position < Double(song.duration ?? .max) else { return 0 }
        return position
    }
}
