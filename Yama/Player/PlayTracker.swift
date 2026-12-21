import Foundation

/// Decides when a play counts: after half the track or four minutes of listening, whichever is
/// first. Only time actually played counts, so seeking forward does not.
nonisolated struct PlayTracker: Sendable {
    static let maxRequiredSeconds: Double = 240

    private(set) var songID: String?
    private(set) var startedAt = Date()
    private var lastPosition: Double = 0
    private(set) var listened: Double = 0

    mutating func begin(songID: String, at date: Date = .now) {
        self.songID = songID
        startedAt = date
        lastPosition = 0
        listened = 0
    }

    mutating func reset() { songID = nil }

    mutating func seek(to position: Double) { lastPosition = position }

    /// Returns the song to report, exactly once per `begin`, when the threshold is crossed.
    mutating func progress(position: Double, duration: Double) -> (songID: String, startedAt: Date)? {
        guard let songID else { return nil }
        // Small forward steps are playback; larger jumps are seeks the player did not report.
        let step = position - lastPosition
        if step > 0, step < 5 { listened += step }
        lastPosition = position
        let required = duration > 0 ? min(duration / 2, Self.maxRequiredSeconds) : Self.maxRequiredSeconds
        guard listened >= required else { return nil }
        self.songID = nil
        return (songID, startedAt)
    }
}
