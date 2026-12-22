import Foundation
import Testing
@testable import Yama

struct PlaylistTests {
    @Test func decodesAPlaylistWithARepeatedSong() throws {
        let json = #"""
        {"subsonic-response":{"status":"ok","playlist":{"id":"pl-1","name":"Mix","owner":"ann","songCount":2,"duration":40,
        "entry":[{"id":"tr-1","title":"A","bitRate":900},{"id":"tr-1","title":"A","bitRate":900}]}}}
        """#
        let playlist = try #require(try JSONDecoder().decode(SubsonicEnvelope<PlaylistBody>.self, from: Data(json.utf8)).response.playlist)
        #expect(playlist.entry?.map(\.id) == ["tr-1", "tr-1"])
        #expect(playlist.entry?.first?.bitRate == 900)
    }

    @Test func favoritesUseTheParameterOfTheirKind() {
        #expect(FavoriteItem.song(Song(id: "tr-1", title: "A")).parameter == ("id", "tr-1"))
        #expect(FavoriteItem.album(Album(id: "al-1", name: "A")).parameter == ("albumId", "al-1"))
        #expect(FavoriteItem.artist(Artist(id: "ar-1", name: "A")).parameter == ("artistId", "ar-1"))
    }
}

struct SavedPlaybackTests {
    private let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/playback.json")

    @Test func returnsAsItWasSaved() {
        let songs = [Song(id: "a", title: "A"), Song(id: "b", title: "B")]
        let saved = SavedPlayback(isRadio: false, queue: songs.reversed(), originalQueue: songs, currentIndex: 1)
        saved.save(to: url)
        #expect(SavedPlayback.load(from: url) == saved)
        SavedPlayback.clear(at: url)
        #expect(SavedPlayback.load(from: url) == nil)
    }

    @Test func ignoresAnIndexOutsideTheQueue() {
        SavedPlayback(isRadio: false, queue: [], originalQueue: [], currentIndex: 0).save(to: url)
        #expect(SavedPlayback.load(from: url) == nil)
    }
}

struct TranscodedStreamTests {
    @Test func readsTheBitRateAfterAnID3Tag() {
        let frame = Data([0xFF, 0xFB, 0xB0, 0x00])
        #expect(TranscodedStream.bitRate(of: frame) == 192)
        let tag = Data("ID3".utf8) + Data([4, 0, 0, 0, 0, 1, 2]) + Data(count: 130)
        #expect(TranscodedStream.bitRate(of: tag + frame) == 192)
        #expect(TranscodedStream.bitRate(of: Data("not an mp3".utf8)) == nil)
        #expect(TranscodedStream.bitRate(of: Data()) == nil)
    }

    @Test func theEstimateIsNeverTooShort() {
        // The server reports 20 seconds for anything up to 21, plus a header.
        #expect(TranscodedStream.estimatedLength(duration: 20, bitRate: 128) > 128 * 125 * 21)
    }
}
