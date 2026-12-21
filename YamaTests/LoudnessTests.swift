import AVFoundation
import Testing
@testable import Yama

struct LoudnessMeterTests {
    private static func sine(amplitude: Float, seconds: Double, sampleRate: Double = 48000, frequency: Float = 997) -> [Float] {
        (0..<Int(seconds * sampleRate)).map { amplitude * sin(2 * .pi * frequency * Float($0) / Float(sampleRate)) }
    }

    private static func measure(left: [Float], right: [Float]?, sampleRate: Double = 48000) -> LoudnessMeter {
        let meter = LoudnessMeter(sampleRate: sampleRate, maxSeconds: Double(left.count) / sampleRate + 1)
        left.withUnsafeBufferPointer { l in
            if let right {
                right.withUnsafeBufferPointer { r in meter.feed(left: l.baseAddress!, right: r.baseAddress!, frames: left.count) }
            } else {
                meter.feed(left: l.baseAddress!, right: nil, frames: left.count)
            }
        }
        return meter
    }

    /// BS.1770's calibration: a 0 dBFS 997 Hz sine in both channels reads 0 LUFS (-3.01 in one).
    @Test(arguments: [48000.0, 44100.0])
    func matchesTheBS1770Calibration(sampleRate: Double) throws {
        let tone = Self.sine(amplitude: 1, seconds: 5, sampleRate: sampleRate)
        let stereo = try #require(Self.measure(left: tone, right: tone, sampleRate: sampleRate).integratedLoudness)
        #expect(abs(stereo) < 0.1)
        let mono = try #require(Self.measure(left: tone, right: nil, sampleRate: sampleRate).integratedLoudness)
        #expect(abs(mono + 3.01) < 0.1)
    }

    @Test func scalesWithLevel() throws {
        let tone = Self.sine(amplitude: 0.1, seconds: 5)
        let loudness = try #require(Self.measure(left: tone, right: tone).integratedLoudness)
        #expect(abs(loudness + 20) < 0.1)
    }

    @Test func silenceIsGatedOut() throws {
        let tone = Self.sine(amplitude: 0.1, seconds: 4) + [Float](repeating: 0, count: 48000 * 8)
        let loudness = try #require(Self.measure(left: tone, right: tone).integratedLoudness)
        #expect(abs(loudness + 20) < 0.2)
        #expect(Self.measure(left: [Float](repeating: 0, count: 48000 * 2), right: nil).integratedLoudness == nil)
    }

    @Test func tracksThePeak() {
        let tone = Self.sine(amplitude: 0.5, seconds: 1)
        #expect(abs(Self.measure(left: tone, right: tone).peak - 0.5) < 0.001)
    }
}

struct LevelingTests {
    @Test func gainNeverClipsThePeak() {
        #expect(abs(LoudnessLeveler.linear(decibels: -6, peak: 1) - 0.501) < 0.001)
        // +6 dB would push a 0.8 peak past full scale, so it is held at 1 / 0.8.
        #expect(abs(LoudnessLeveler.linear(decibels: 6, peak: 0.8) - 1.25) < 0.001)
        #expect(abs(LoudnessLeveler.linear(decibels: 3, peak: 0) - 1.4125) < 0.001)
    }

    @Test func processorAppliesItsGain() {
        let processor = LevelingProcessor(gain: 0.5, measureSeconds: nil)
        processor.prepare(format: Self.format)
        var left = [Float](repeating: 0.8, count: 64)
        var right = [Float](repeating: -0.8, count: 64)
        Self.run(processor, &left, &right)
        #expect(left.allSatisfy { abs($0 - 0.4) < 1e-6 })
        #expect(right.allSatisfy { abs($0 + 0.4) < 1e-6 })
    }

    @Test func measuresASongThatPlaysThrough() throws {
        let processor = LevelingProcessor(gain: 1, measureSeconds: 3)
        processor.prepare(format: Self.format)
        var left = (0..<44100 * 3).map { 0.1 * sin(2 * Float.pi * 997 * Float($0) / 44100) }
        var right = left
        Self.run(processor, &left, &right)
        let measurement = try #require(processor.finishMeasurement(duration: 3))
        #expect(abs(measurement.loudness + 20) < 0.2)
        // Asked again, there is nothing more to report.
        #expect(processor.finishMeasurement(duration: 3) == nil)
    }

    @Test func aSeekSpoilsTheMeasurement() {
        let processor = LevelingProcessor(gain: 1, measureSeconds: 3)
        processor.prepare(format: Self.format)
        var left = [Float](repeating: 0.1, count: 44100 * 3)
        var right = left
        processor.stopMeasuring()
        Self.run(processor, &left, &right)
        #expect(processor.finishMeasurement(duration: 3) == nil)
    }

    @Test func aSongThatStoppedEarlyIsNotMeasured() {
        let processor = LevelingProcessor(gain: 1, measureSeconds: 10)
        processor.prepare(format: Self.format)
        var left = [Float](repeating: 0.1, count: 44100 * 3)
        var right = left
        Self.run(processor, &left, &right)
        #expect(processor.finishMeasurement(duration: 10) == nil)
    }

    private static let format = AudioStreamBasicDescription(
        mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
    )

    private static func run(_ processor: LevelingProcessor, _ left: inout [Float], _ right: inout [Float]) {
        let frames = left.count
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(list.unsafeMutablePointer) }
                // Feed it in render-sized slices, as a tap would.
                var offset = 0
                while offset < frames {
                    let count = min(4096, frames - offset)
                    list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(count * 4), mData: l.baseAddress! + offset)
                    list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(count * 4), mData: r.baseAddress! + offset)
                    processor.process(list, frames: count)
                    offset += count
                }
            }
        }
    }
}
