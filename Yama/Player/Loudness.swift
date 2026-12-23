import AVFoundation
import Foundation
import Observation
import Synchronization

/// How loudness is leveled across songs.
nonisolated enum LoudnessMode: String, CaseIterable, Identifiable, Sendable {
    case off, track, album, automatic

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: "Off"
        case .track: "Track"
        case .album: "Album"
        case .automatic: "Automatic"
        }
    }

    var description: String {
        switch self {
        case .off: "Songs play at their original level."
        case .track: "Every song plays at the same loudness."
        case .album: "Albums play at the same loudness, keeping the differences within an album."
        case .automatic: "Album leveling when an album plays in order, track leveling otherwise."
        }
    }
}

/// A song's measured loudness: integrated loudness (LUFS, EBU R128) and sample peak (linear).
nonisolated struct LoudnessMeasurement: Codable, Hashable, Sendable {
    let loudness: Double
    let peak: Double
}

// MARK: - Meter

/// Integrated loudness per ITU-R BS.1770 / EBU R128: K-weighting, 400 ms blocks with 75% overlap,
/// an absolute gate at -70 LUFS, and a relative gate 10 LU below the ungated level.
/// Storage is allocated up front, so feeding it is real-time safe.
nonisolated final class LoudnessMeter: @unchecked Sendable {
    private let sampleRate: Double
    private let subblockFrames: Int
    private let capacity: Int
    private let energies: UnsafeMutableBufferPointer<Double>
    private var count = 0
    private var shelf = [Biquad](repeating: Biquad(), count: 2)
    private var highpass = [Biquad](repeating: Biquad(), count: 2)
    private var energy: Double = 0
    private var framesInSubblock = 0
    private(set) var peak: Float = 0
    private(set) var frames = 0

    /// `maxSeconds` bounds how much audio can be measured; anything longer is ignored.
    init(sampleRate: Double, maxSeconds: Double) {
        self.sampleRate = sampleRate
        subblockFrames = max(1, Int((sampleRate / 10).rounded()))
        capacity = max(4, Int(maxSeconds * 10) + 4)
        energies = .allocate(capacity: capacity)
        let (shelfFilter, highpassFilter) = Self.kWeighting(sampleRate: sampleRate)
        shelf = [shelfFilter, shelfFilter]
        highpass = [highpassFilter, highpassFilter]
    }

    deinit { energies.deallocate() }

    /// The two K-weighting stages, designed for any sample rate (as in libebur128).
    private static func kWeighting(sampleRate: Double) -> (Biquad, Biquad) {
        var f0 = 1681.974450955533, gain = 3.999843853973347, q = 0.7071752369554196
        var k = tan(Double.pi * f0 / sampleRate)
        let vh = pow(10, gain / 20)
        let vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        let shelf = Biquad(
            b0: Float((vh + vb * k / q + k * k) / a0), b1: Float(2 * (k * k - vh) / a0), b2: Float((vh - vb * k / q + k * k) / a0),
            a1: Float(2 * (k * k - 1) / a0), a2: Float((1 - k / q + k * k) / a0)
        )
        f0 = 38.13547087602444
        q = 0.5003270373238773
        gain = 0
        k = tan(Double.pi * f0 / sampleRate)
        a0 = 1 + k / q + k * k
        let highpass = Biquad(b0: 1, b1: -2, b2: 1, a1: Float(2 * (k * k - 1) / a0), a2: Float((1 - k / q + k * k) / a0))
        return (shelf, highpass)
    }

    var seconds: Double { Double(frames) / sampleRate }

    func feed(left: UnsafePointer<Float>, right: UnsafePointer<Float>?, frames frameCount: Int) {
        for index in 0..<frameCount {
            let l = left[index]
            peak = max(peak, abs(l))
            let weightedLeft = Double(highpass[0].process(shelf[0].process(l)))
            var sum = weightedLeft * weightedLeft
            if let right {
                let r = right[index]
                peak = max(peak, abs(r))
                let weightedRight = Double(highpass[1].process(shelf[1].process(r)))
                sum += weightedRight * weightedRight
            }
            energy += sum
            framesInSubblock += 1
            if framesInSubblock == subblockFrames {
                if count < capacity {
                    energies[count] = energy / Double(subblockFrames)
                    count += 1
                }
                energy = 0
                framesInSubblock = 0
            }
        }
        frames += frameCount
    }

    /// Integrated loudness in LUFS, or nil when nothing above the absolute gate was heard.
    var integratedLoudness: Double? {
        guard count >= 4 else { return nil }
        let blockCount = count - 3
        func loudness(_ meanSquare: Double) -> Double { -0.691 + 10 * log10(meanSquare) }
        var blocks = [Double]()
        blocks.reserveCapacity(blockCount)
        for start in 0..<blockCount {
            blocks.append((energies[start] + energies[start + 1] + energies[start + 2] + energies[start + 3]) / 4)
        }
        let audible = blocks.filter { $0 > 0 && loudness($0) > -70 }
        guard !audible.isEmpty else { return nil }
        let relativeGate = loudness(audible.reduce(0, +) / Double(audible.count)) - 10
        let gated = audible.filter { loudness($0) > relativeGate }
        guard !gated.isEmpty else { return nil }
        return loudness(gated.reduce(0, +) / Double(gated.count))
    }

    var measurement: LoudnessMeasurement? {
        integratedLoudness.map { LoudnessMeasurement(loudness: $0, peak: Double(peak)) }
    }

    /// Measures a whole local file, for downloads.
    @concurrent static func measure(fileAt url: URL) async throws -> LoudnessMeasurement? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let duration = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true,
            AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var meter: LoudnessMeter?
        while let buffer = output.copyNextSampleBuffer() {
            guard let format = CMSampleBufferGetFormatDescription(buffer).flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee
            else { continue }
            if meter == nil { meter = LoudnessMeter(sampleRate: format.mSampleRate, maxSeconds: duration.isFinite ? duration + 1 : 7200) }
            var blockBuffer: CMBlockBuffer?
            let channels = Int(format.mChannelsPerFrame)
            let list = AudioBufferList.allocate(maximumBuffers: channels)
            defer { free(list.unsafeMutablePointer) }
            let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                buffer, bufferListSizeNeededOut: nil, bufferListOut: list.unsafeMutablePointer,
                bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: channels),
                blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &blockBuffer
            )
            guard status == noErr, let left = list[0].mData?.assumingMemoryBound(to: Float.self) else { continue }
            let right = list.count > 1 ? list[1].mData.map { UnsafePointer($0.assumingMemoryBound(to: Float.self)) } : nil
            meter?.feed(left: left, right: right, frames: CMSampleBufferGetNumSamples(buffer))
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return meter?.measurement
    }
}

// MARK: - Leveling processor

/// Applies a fixed gain to one song, and measures its loudness while it plays when the song
/// has none on record yet. The gain is part of the item's own audio, so it changes exactly at
/// the boundary between gapless songs.
nonisolated final class LevelingProcessor: AudioTapProcessor, @unchecked Sendable {
    /// Float bit pattern, set by the main thread.
    private let targetGain: Atomic<UInt32>
    /// Set by the main thread when the measurement must stop: a seek, or reading the result.
    private let measuringStopped = Atomic<Bool>(false)
    private let measureSeconds: Double?
    private var gain: Float
    private var smoothing: Float = 0.001
    private var supported = false
    private(set) var meter: LoudnessMeter?

    init(gain: Float, measureSeconds: Double?) {
        targetGain = Atomic(gain.bitPattern)
        self.gain = gain
        self.measureSeconds = measureSeconds
    }

    func setGain(_ gain: Float) { targetGain.store(gain.bitPattern, ordering: .relaxed) }

    /// Stops measuring, for a seek: a measurement must cover the song as it plays through.
    func stopMeasuring() { measuringStopped.store(true, ordering: .relaxed) }

    /// The song's loudness, when it played through from the start. Stops the measurement.
    func finishMeasurement(duration: Double) -> LoudnessMeasurement? {
        let alreadyStopped = measuringStopped.exchange(true, ordering: .acquiringAndReleasing)
        guard !alreadyStopped, let meter, duration > 0, meter.seconds >= duration * 0.9 else { return nil }
        return meter.measurement
    }

    func prepare(format: AudioStreamBasicDescription) {
        supported = AudioTap.isSupported(format)
        smoothing = 1 - exp(-1 / (0.05 * Float(max(format.mSampleRate, 8000))))
        if supported, let measureSeconds, meter == nil {
            meter = LoudnessMeter(sampleRate: format.mSampleRate, maxSeconds: measureSeconds + 5)
        }
    }

    func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard supported, frames > 0, let first = buffers.first?.mData else { return }
        let left = first.assumingMemoryBound(to: Float.self)
        let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
        if let meter, !measuringStopped.load(ordering: .acquiring) {
            meter.feed(left: left, right: right.map { UnsafePointer($0) }, frames: frames)
        }
        let target = Float(bitPattern: targetGain.load(ordering: .relaxed))
        if gain == target, target == 1 { return }
        for frame in 0..<frames {
            gain += (target - gain) * smoothing
            left[frame] *= gain
            right?[frame] *= gain
        }
        if abs(gain - target) < 1e-5 { gain = target }
    }
}

// MARK: - Leveler

/// Decides each song's gain from its ReplayGain tags, or from loudness Yama measured, and keeps
/// those measurements. The reference is ReplayGain 2's -18 LUFS.
@Observable
final class LoudnessLeveler {
    private(set) var mode: LoudnessMode

    @ObservationIgnored private var measurements: [String: LoudnessMeasurement] = [:]
    @ObservationIgnored private let fileURL: URL

    static let referenceLoudness = -18.0
    private static let modeKey = "player.loudness"

    init() {
        mode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(LoudnessMode.init) ?? .automatic
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appending(path: "loudness.json")
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: LoudnessMeasurement].self, from: data) {
            measurements = saved
        }
    }

    func setMode(_ mode: LoudnessMode) {
        self.mode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
    }

    var measuredCount: Int { measurements.count }

    func measurement(for songID: String) -> LoudnessMeasurement? { measurements[songID] }

    func record(_ measurement: LoudnessMeasurement, for songID: String) {
        measurements[songID] = measurement
        save()
    }

    func forgetMeasurements() {
        measurements = [:]
        save()
    }

    /// Whether to measure a song while it plays: leveling is on and nothing is known about it.
    func needsMeasurement(_ song: Song) -> Bool {
        mode != .off && song.replayGain?.trackGain == nil && measurements[song.id] == nil
    }

    /// Linear gain for `song`. `inAlbum` is true when its album plays in order.
    func gain(for song: Song, inAlbum: Bool) -> Float {
        let useAlbum = mode == .album || (mode == .automatic && inAlbum)
        guard mode != .off else { return 1 }
        let tags = song.replayGain
        // gonic reports a missing album gain as 0 with a 0 peak.
        if useAlbum, let gain = tags?.albumGain, let peak = tags?.albumPeak, peak > 0 {
            return Self.linear(decibels: gain, peak: peak)
        }
        if let gain = tags?.trackGain {
            return Self.linear(decibels: gain, peak: tags?.trackPeak ?? 0)
        }
        if let measured = measurements[song.id] {
            return Self.linear(decibels: Self.referenceLoudness - measured.loudness, peak: measured.peak)
        }
        return 1
    }

    /// Converts a gain to linear, never louder than the peak allows without clipping.
    nonisolated static func linear(decibels: Double, peak: Double) -> Float {
        var gain = pow(10, decibels / 20)
        if peak > 0 { gain = min(gain, 1 / peak) }
        return Float(min(max(gain, 0.05), 8))
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(measurements) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
