import Foundation
import Testing
@testable import Yama

struct SubsonicClientTests {
    @Test func tokenMatchesTheSubsonicSpecExample() {
        #expect(SubsonicClient.token(password: "sesame", salt: "c19b2d") == "26719a1196d2a940705a59634eb18eab")
    }

    @Test func urlCarriesAuthAndParameters() throws {
        let config = ServerConfig(baseURL: URL(string: "http://music.local:4747")!, username: "ann", password: "sesame")
        let url = SubsonicClient(config: config).url("getAlbum", [("id", "al-1")], salt: "c19b2d")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(components.path == "/rest/getAlbum")
        #expect(query["u"] == "ann")
        #expect(query["t"] == "26719a1196d2a940705a59634eb18eab")
        #expect(query["s"] == "c19b2d")
        #expect(query["f"] == "json")
        #expect(query["id"] == "al-1")
    }

    @Test(arguments: [
        ("192.168.1.10:4747", "http://192.168.1.10:4747"),
        ("https://music.example.com/", "https://music.example.com"),
        ("http://host:4747/rest/", "http://host:4747"),
        ("  bridgefour:4747  ", "http://bridgefour:4747"),
    ])
    func normalizesServerAddresses(input: String, expected: String) {
        #expect(ServerConfig.normalizedURL(from: input)?.absoluteString == expected)
    }

    @Test(arguments: ["", "ftp://host", "http://"])
    func rejectsInvalidAddresses(input: String) {
        #expect(ServerConfig.normalizedURL(from: input) == nil)
    }
}

struct ModelTests {
    @Test func decodesNumericAndStringFolderIDs() throws {
        let json = #"{"subsonic-response":{"status":"ok","musicFolders":{"musicFolder":[{"id":0,"name":"Music"},{"id":"1"}]}}}"#
        let body = try JSONDecoder().decode(SubsonicEnvelope<MusicFoldersBody>.self, from: Data(json.utf8)).response
        #expect(body.musicFolders?.musicFolder == [MusicFolder(id: "0", name: "Music"), MusicFolder(id: "1", name: "Library 1")])
    }

    @Test func groupsDiscsInOrderAndKeepsSourceNumbers() {
        let songs = [
            Song(id: "c", title: "C", track: 1, discNumber: 3),
            Song(id: "b", title: "B", track: 2, discNumber: 2),
            Song(id: "a", title: "A", track: 1, discNumber: 2),
            Song(id: "d", title: "D", track: 1),
        ]
        let discs = Disc.group(songs, titles: [DiscTitle(disc: 2, title: "Live")])
        #expect(discs.map(\.number) == [1, 2, 3])
        #expect(discs[1].title == "Live")
        #expect(discs.flatMap(\.tracks).map(\.id) == ["d", "a", "b", "c"])
    }
}

struct PlayTrackerTests {
    @Test func reportsOnceAfterHalfTheTrack() {
        var tracker = PlayTracker()
        tracker.begin(songID: "s1")
        var reports: [String] = []
        for step in 1...200 {
            if let play = tracker.progress(position: Double(step) * 0.5, duration: 120) { reports.append(play.songID) }
        }
        #expect(reports == ["s1"])
    }

    @Test func capsTheRequirementAtFourMinutes() {
        var tracker = PlayTracker()
        tracker.begin(songID: "long")
        var reported: Double?
        var position = 0.0
        while position < 600, reported == nil {
            position += 0.5
            if tracker.progress(position: position, duration: 1200) != nil { reported = position }
        }
        #expect(reported == PlayTracker.maxRequiredSeconds)
    }

    @Test func seekingForwardDoesNotCount() {
        var tracker = PlayTracker()
        tracker.begin(songID: "s1")
        tracker.seek(to: 100)
        #expect(tracker.progress(position: 100.5, duration: 120) == nil)
        // A jump the player did not report as a seek is not listening either.
        #expect(tracker.progress(position: 110, duration: 120) == nil)
        #expect(tracker.listened == 0.5)
    }
}
