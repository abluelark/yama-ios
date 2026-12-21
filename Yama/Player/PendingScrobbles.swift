import Foundation

/// Plays that could not be reported because the server was unreachable, kept until it is back.
/// Only connection failures are kept: gonic may save a play and still return an error, so a
/// play that reached the server is never sent twice.
actor PendingScrobbles {
    private struct Play: Codable {
        let songID: String
        let startedAt: Date
    }

    private var plays: [Play]
    private let fileURL = URL.applicationSupportDirectory.appending(path: "pending-scrobbles.json")

    init() {
        plays = (try? JSONDecoder().decode([Play].self, from: Data(contentsOf: fileURL))) ?? []
    }

    func submit(_ songID: String, startedAt: Date, client: SubsonicClient) async {
        if await send(Play(songID: songID, startedAt: startedAt), client: client) {
            await flush(client: client)
        }
    }

    func flush(client: SubsonicClient) async {
        let waiting = plays
        plays = []
        save()
        for play in waiting where !(await send(play, client: client)) {
            plays.append(play)
        }
        save()
    }

    /// Returns whether the server was reachable.
    private func send(_ play: Play, client: SubsonicClient) async -> Bool {
        do {
            try await client.scrobble(id: play.songID, startedAt: play.startedAt)
        } catch let error as SubsonicClientError where error.isConnectionFailure {
            plays.append(play)
            save()
            return false
        } catch {
            print("The play could not be fully reported: \(error)")
        }
        return true
    }

    private func save() {
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(plays).write(to: fileURL, options: .atomic)
    }
}
