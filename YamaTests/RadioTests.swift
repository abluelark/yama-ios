import AVFoundation
import Testing
@testable import Yama

struct LiveClockTests {
    /// Reference values computed by the web player's live.ts, so every device hears the same moment.
    @Test(arguments: [
        ("KYMA 98.7 FM", 14400.0, Int64(1_766_361_600_123), UInt32(3_295_801_912), 1912.123),
        ("Café Radio", 7262.9, Int64(1_766_361_600_999), UInt32(4_176_432_687), 1945.999),
        ("日本ラジオ", 3600.0, Int64(1_700_000_000_500), UInt32(1_465_978_389), 1589.5),
    ])
    func matchesTheWebPlayer(key: String, duration: Double, milliseconds: Int64, hash: UInt32, position: Double) {
        #expect(LiveClock.hash(key) == hash)
        #expect(abs(LiveClock.position(stationKey: key, duration: duration, milliseconds: milliseconds) - position) < 1e-9)
    }

    @Test func aStationWithoutADurationStaysAtTheStart() {
        #expect(LiveClock.position(stationKey: "Any", duration: 0, milliseconds: 123_456) == 0)
    }
}

struct RadioGuideTests {
    private static let lyrics = [
        StructuredLyrics(synced: true, line: [.init(start: 0, value: "0:00:00.0\tsong\tIgnored\tSynced")]),
        StructuredLyrics(synced: false, line: [
            .init(value: "0:03:30.5\tad"),
            .init(value: "0:00:00.0\tsong\tThe Band\tFirst Song"),
            .init(value: "not a guide line"),
            .init(value: "0:04:00.0\tjingle\t\t"),
            .init(value: "1:00:00.0\tweather\tNobody\tForecast"),
            .init(value: "0:05:00.0\tsong\tSolo\tSecond Song"),
        ]),
    ]

    @Test func parsesTheUnsyncedRunningOrderInOrder() {
        let guide = RadioGuide.parse(Self.lyrics)
        #expect(guide.map(\.start) == [0, 210.5, 240, 300, 3600])
        #expect(guide.map(\.kind) == [.song, .ad, .jingle, .song, .other])
        #expect(guide[0].artist == "The Band")
        #expect(guide[0].title == "First Song")
        #expect(guide[2].artist == nil)
        #expect(guide[2].title == nil)
    }

    @Test func ordinaryLyricsYieldNoGuide() {
        let lyrics = [StructuredLyrics(synced: false, line: [.init(value: "Hello darkness, my old friend")])]
        #expect(RadioGuide.parse(lyrics).isEmpty)
    }

    @Test func findsWhatIsOnAirAndWhatIsNext() {
        let guide = RadioGuide.parse(Self.lyrics)
        let onAir = OnAir(guide: guide, position: 220, duration: 4000, stationName: "KYMA")
        #expect(onAir.title == "Commercial break")
        #expect(onAir.subtitle == "KYMA")
        #expect(onAir.elapsed == 9.5)
        #expect(onAir.length == 29.5)
        #expect(onAir.upNext?.title == "Second Song")
        #expect(onAir.line == "Commercial break")

        let song = OnAir(guide: guide, position: 10, duration: 4000, stationName: "KYMA")
        #expect(song.line == "The Band - First Song")
        #expect(song.subtitle == "The Band")
    }

    @Test func upNextWrapsAroundTheEndOfTheFile() {
        let guide = RadioGuide.parse(Self.lyrics)
        let last = OnAir(guide: guide, position: 3700, duration: 4000, stationName: "KYMA")
        #expect(last.length == 400)
        #expect(last.upNext?.title == "First Song")
    }

    @Test func withoutAGuideTheStationIsLive() {
        let onAir = OnAir(guide: [], position: 10, duration: 100, stationName: "KYMA")
        #expect(onAir.title == "KYMA")
        #expect(onAir.subtitle == "Live")
    }

    @Test(arguments: [("Radio", true), ("Internet radio", true), ("RADIO", true), ("Radiohead", false), ("Music", false)])
    func recognizesRadioLibraries(name: String, isRadio: Bool) {
        #expect(RadioLibrary.isRadioFolder(MusicFolder(id: "1", name: name)) == isRadio)
    }
}

struct ReceptionDSPTests {
    @Test func hiFiPassesAudioThrough() {
        let settings = ReceptionSettings()
        settings.mode.store(ReceptionMode.hifi.index, ordering: .relaxed)
        let output = Self.run(settings, frames: 512) { sin(Float($0) * 0.05) * 0.5 }
        for (index, sample) in output.left.enumerated() {
            #expect(abs(sample - sin(Float(index) * 0.05) * 0.5) < 1e-6)
        }
    }

    @Test func amIsMonoAndNoisyEvenInSilence() {
        let settings = ReceptionSettings()
        settings.mode.store(ReceptionMode.am.index, ordering: .relaxed)
        let output = Self.run(settings, frames: 44100) { _ in 0 }
        #expect(output.left == output.right)
        #expect(output.left.contains { abs($0) > 1e-4 })
        #expect(output.left.allSatisfy { abs($0) < 1 })
    }

    @Test func loudInputStaysUnderTheLimiter() {
        let settings = ReceptionSettings()
        settings.mode.store(ReceptionMode.fm.index, ordering: .relaxed)
        let output = Self.run(settings, frames: 44100) { sin(Float($0) * 2 * .pi * 440 / 44100) }
        let tail = output.left.suffix(22050)
        #expect(tail.allSatisfy { abs($0) < 1.05 })
        #expect(tail.contains { abs($0) > 0.5 })
    }

    @Test func aClosedGateMutesTheStation() {
        let settings = ReceptionSettings()
        settings.mode.store(ReceptionMode.hifi.index, ordering: .relaxed)
        settings.gateOpen.store(false, ordering: .relaxed)
        let output = Self.run(settings, frames: 512) { _ in 0.8 }
        #expect(output.left.allSatisfy { $0 == 0 })
    }

    private static func run(_ settings: ReceptionSettings, frames: Int, signal: (Int) -> Float) -> (left: [Float], right: [Float]) {
        let processor = ReceptionProcessor(settings: settings)
        processor.prepare(format: AudioStreamBasicDescription(
            mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        ))
        var left = (0..<frames).map(signal)
        var right = (0..<frames).map { -signal($0) * 0.5 }
        left.withUnsafeMutableBufferPointer { leftPointer in
            right.withUnsafeMutableBufferPointer { rightPointer in
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(list.unsafeMutablePointer) }
                list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: leftPointer.baseAddress)
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: rightPointer.baseAddress)
                processor.process(list, frames: frames)
            }
        }
        return (left, right)
    }
}
