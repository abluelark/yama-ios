import AVFoundation
import MediaToolbox
import Synchronization

// Real-time audio code: everything here runs on audio threads, so it never allocates, locks,
// or touches the main actor while processing.

// MARK: - Building blocks

nonisolated struct Biquad {
    enum Kind {
        case lowpass, highpass, bandpass
        case peaking(gain: Float)
    }

    private var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    private var z1: Float = 0, z2: Float = 0

    init() {}

    /// Normalized coefficients (a0 = 1).
    init(b0: Float, b1: Float, b2: Float, a1: Float, a2: Float) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    /// RBJ cookbook coefficients.
    init(_ kind: Kind, frequency: Float, q: Float, sampleRate: Float) {
        let omega = 2 * Float.pi * min(frequency, sampleRate * 0.45) / sampleRate
        let cosine = cos(omega)
        let alpha = sin(omega) / (2 * q)
        var (n0, n1, n2): (Float, Float, Float)
        var (d0, d1, d2): (Float, Float, Float) = (1 + alpha, -2 * cosine, 1 - alpha)
        switch kind {
        case .lowpass:
            (n0, n1, n2) = ((1 - cosine) / 2, 1 - cosine, (1 - cosine) / 2)
        case .highpass:
            (n0, n1, n2) = ((1 + cosine) / 2, -(1 + cosine), (1 + cosine) / 2)
        case .bandpass:
            (n0, n1, n2) = (alpha, 0, -alpha)
        case .peaking(let gain):
            let amplitude = pow(10, gain / 40)
            (n0, n1, n2) = (1 + alpha * amplitude, -2 * cosine, 1 - alpha * amplitude)
            (d0, d1, d2) = (1 + alpha / amplitude, -2 * cosine, 1 - alpha / amplitude)
        }
        b0 = n0 / d0; b1 = n1 / d0; b2 = n2 / d0; a1 = d1 / d0; a2 = d2 / d0
    }

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

/// A feed-forward compressor with a soft knee. Like Web Audio's DynamicsCompressorNode, it adds
/// automatic makeup gain, so the explicit `makeup` stacks on top as it does in the web player.
nonisolated struct Compressor {
    private let threshold: Float, ratio: Float, knee: Float
    private let attack: Float, release: Float
    private let makeup: Float
    private var reduction: Float = 0

    init(threshold: Float, ratio: Float, knee: Float, attack: Float, release: Float, makeup: Float, sampleRate: Float) {
        self.threshold = threshold
        self.ratio = ratio
        self.knee = knee
        self.attack = exp(-1 / (max(attack, 0.0001) * sampleRate))
        self.release = exp(-1 / (max(release, 0.0001) * sampleRate))
        let automatic = pow(1 / Self.amplitude(Self.curve(0, threshold: threshold, ratio: ratio, knee: knee)), 0.6)
        self.makeup = makeup * automatic
    }

    /// Gain change in dB (zero or negative) for an input level in dB.
    private static func curve(_ level: Float, threshold: Float, ratio: Float, knee: Float) -> Float {
        let over = level - threshold
        let slope = 1 / ratio - 1
        if knee > 0, abs(over) <= knee / 2 {
            let x = over + knee / 2
            return slope * x * x / (2 * knee)
        }
        return over > 0 ? slope * over : 0
    }

    private static func amplitude(_ decibels: Float) -> Float { pow(10, decibels / 20) }

    mutating func gain(for level: Float) -> Float {
        let target = Self.curve(20 * log10(max(level, 1e-6)), threshold: threshold, ratio: ratio, knee: knee)
        let coefficient = target < reduction ? attack : release
        reduction = target + coefficient * (reduction - target)
        return Self.amplitude(reduction) * makeup
    }
}

/// xorshift32: cheap, allocation-free noise.
nonisolated struct NoiseSource {
    private var state: UInt32 = 0x9E37_79B9

    init(seed: UInt32) { state = seed | 1 }

    mutating func next() -> Float {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        return Float(state) / Float(UInt32.max) * 2 - 1
    }

    mutating func unit() -> Float { (next() + 1) / 2 }
}

/// Sparse clicks and pops of random size: the crackle of atmospheric noise.
nonisolated struct CrackleSource {
    private var noise = NoiseSource(seed: 0x1234_5679)
    private var untilNext = 0
    private var remaining = 0
    private var length: Float = 1
    private var position: Float = 0
    private var amplitude: Float = 0

    mutating func next(sampleRate: Float) -> Float {
        if remaining > 0 {
            remaining -= 1
            position += 1
            return amplitude * exp(-position / (length / 4)) * noise.next()
        }
        if untilNext > 0 {
            untilNext -= 1
            return 0
        }
        let magnitude = noise.unit()
        amplitude = magnitude * magnitude * magnitude * (noise.next() < 0 ? -1 : 1)
        length = sampleRate * (0.0005 + noise.unit() * 0.004)
        remaining = Int(length)
        position = 0
        untilNext = Int(sampleRate * (0.02 + noise.unit() * 0.35))
        return 0
    }
}

// MARK: - Reception processor

/// Applies a reception profile to a station's audio, inside an MTAudioProcessingTap.
/// Used only from the tap's audio thread.
nonisolated final class ReceptionProcessor: AudioTapProcessor, @unchecked Sendable {
    private let settings: ReceptionSettings
    private var sampleRate: Float = 44100
    private var supported = false
    private var modeIndex = -1
    private var profile: ReceptionProfile?

    private var highpass = [Biquad](repeating: Biquad(), count: 2)
    private var lowpass = [[Biquad]](repeating: [Biquad(), Biquad()], count: 2)
    private var presence = [Biquad](repeating: Biquad(), count: 2)
    private var compressor = Compressor(threshold: 0, ratio: 1, knee: 0, attack: 0.01, release: 0.1, makeup: 1, sampleRate: 44100)
    private var limiter = Compressor(threshold: 0, ratio: 1, knee: 0, attack: 0.01, release: 0.1, makeup: 1, sampleRate: 44100)
    private var drive: Float = 0
    private var driveNormal: Float = 1
    private var keep: Float = 1
    private var cross: Float = 0

    private var gate: Float = 1
    private var gateUp: Float = 0
    private var gateDown: Float = 0

    private var noise = NoiseSource(seed: 0x2545_F491)
    private var hissHighpass = Biquad()
    private var hissLowpass = Biquad()
    private var crackle = CrackleSource()
    private var crackleFilter = Biquad()
    private var hissLevel: Float = 0, crackleLevel: Float = 0, whistleLevel: Float = 0
    private var levelSmoothing: Float = 0
    private var fadePhase1: Float = 0, fadePhase2: Float = 0
    private var fadeStep1: Float = 0, fadeStep2: Float = 0
    private var whistlePhase: Float = 0, driftPhase: Float = 0

    init(settings: ReceptionSettings) {
        self.settings = settings
        gate = settings.gateOpen.load(ordering: .relaxed) ? 1 : 0
    }

    func prepare(format: AudioStreamBasicDescription) {
        supported = AudioTap.isSupported(format)
        sampleRate = Float(format.mSampleRate > 0 ? format.mSampleRate : 44100)
        gateUp = 1 / (0.35 * sampleRate)
        gateDown = 1 / (0.06 * sampleRate)
        levelSmoothing = 1 - exp(-1 / (0.03 * sampleRate))
        crackleFilter = Biquad(.bandpass, frequency: 1800, q: 0.4, sampleRate: sampleRate)
        modeIndex = -1
    }

    private func configure(_ index: Int) {
        modeIndex = index
        let mode = ReceptionMode.allCases[min(max(index, 0), ReceptionMode.allCases.count - 1)]
        profile = mode.profile
        guard let profile else { return }
        for channel in 0..<2 {
            highpass[channel] = Biquad(.highpass, frequency: profile.highpass, q: 0.707, sampleRate: sampleRate)
            for stage in 0..<2 {
                lowpass[channel][stage] = Biquad(.lowpass, frequency: profile.lowpass, q: 0.707, sampleRate: sampleRate)
            }
            if let presenceBand = profile.presence {
                presence[channel] = Biquad(.peaking(gain: presenceBand.gain), frequency: presenceBand.frequency, q: 0.9, sampleRate: sampleRate)
            }
        }
        let settings = profile.compressor
        compressor = Compressor(
            threshold: settings.threshold, ratio: settings.ratio, knee: settings.knee,
            attack: settings.attack, release: settings.release, makeup: settings.makeup, sampleRate: sampleRate
        )
        limiter = Compressor(threshold: -1.5, ratio: 20, knee: 0, attack: 0.002, release: 0.1, makeup: 1, sampleRate: sampleRate)
        drive = 1 + profile.drive * 8
        driveNormal = tanh(drive)
        keep = (1 + profile.width) / 2
        cross = (1 - profile.width) / 2
        hissHighpass = Biquad(.highpass, frequency: profile.hissBand.low, q: 0.707, sampleRate: sampleRate)
        hissLowpass = Biquad(.lowpass, frequency: profile.hissBand.high, q: 0.707, sampleRate: sampleRate)
        let rate = profile.fadeRate > 0 ? profile.fadeRate : 0.05
        fadeStep1 = 2 * .pi * rate / sampleRate
        fadeStep2 = 2 * .pi * rate * 0.43 / sampleRate
    }

    func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard supported, frames > 0, let first = buffers.first?.mData else { return }
        let index = settings.mode.load(ordering: .relaxed)
        if index != modeIndex { configure(index) }
        let gateTarget: Float = settings.gateOpen.load(ordering: .relaxed) ? 1 : 0

        let left = first.assumingMemoryBound(to: Float.self)
        let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
        let hissTarget = profile?.hiss ?? 0
        let crackleTarget = profile?.crackle ?? 0
        let whistleTarget = profile?.whistle ?? 0
        let depth = profile?.fadeDepth ?? 0
        let twoPi = 2 * Float.pi

        for frame in 0..<frames {
            var l = left[frame]
            var r = right?[frame] ?? l
            var hissFade: Float = 1

            if let profile {
                if profile.mono {
                    let mid = 0.5 * (l + r)
                    l = mid
                    r = mid
                }
                l = highpass[0].process(l)
                r = highpass[1].process(r)
                for stage in 0..<profile.lowpassStages {
                    l = lowpass[0][stage].process(l)
                    r = lowpass[1][stage].process(r)
                }
                if profile.presence != nil {
                    l = presence[0].process(l)
                    r = presence[1].process(r)
                }
                if profile.drive > 0 {
                    l = tanh(drive * l) / driveNormal
                    r = tanh(drive * r) / driveNormal
                }
                let squeeze = compressor.gain(for: max(abs(l), abs(r)))
                l *= squeeze
                r *= squeeze

                // Two slow oscillators at unrelated rates make the fading irregular. The fade sits
                // before the limiter, so a faded signal is not pumped back up, and the noise rises
                // as the signal fades, like a receiver's gain control chasing a weak signal.
                fadePhase1 += fadeStep1
                if fadePhase1 > twoPi { fadePhase1 -= twoPi }
                fadePhase2 += fadeStep2
                if fadePhase2 > twoPi { fadePhase2 -= twoPi }
                let swing = sin(fadePhase1) + sin(fadePhase2)
                let fade = 1 - depth / 2 + depth / 4 * swing
                hissFade = 1 - depth / 2 * swing
                l *= fade
                r *= fade

                let ceiling = limiter.gain(for: max(abs(l), abs(r)))
                l *= ceiling
                r *= ceiling

                if !profile.mono, profile.width < 1 {
                    let narrowed = keep * l + cross * r
                    r = cross * l + keep * r
                    l = narrowed
                }
            }

            if gate < gateTarget {
                gate = min(gateTarget, gate + gateUp)
            } else if gate > gateTarget {
                gate = max(gateTarget, gate - gateDown)
            }
            l *= gate
            r *= gate

            hissLevel += (hissTarget - hissLevel) * levelSmoothing
            crackleLevel += (crackleTarget - crackleLevel) * levelSmoothing
            whistleLevel += (whistleTarget - whistleLevel) * levelSmoothing
            if hissLevel > 1e-6 || crackleLevel > 1e-6 || whistleLevel > 1e-6 {
                var bed = hissLowpass.process(hissHighpass.process(noise.next())) * hissLevel * hissFade
                bed += crackleFilter.process(crackle.next(sampleRate: sampleRate)) * crackleLevel
                if whistleLevel > 1e-6 {
                    // A heterodyne whistle drifting slowly around 1.1 kHz.
                    driftPhase += twoPi * 0.031 / sampleRate
                    if driftPhase > twoPi { driftPhase -= twoPi }
                    whistlePhase += twoPi * (1100 + 260 * sin(driftPhase)) / sampleRate
                    if whistlePhase > twoPi { whistlePhase -= twoPi }
                    bed += sin(whistlePhase) * whistleLevel
                }
                l += bed
                r += bed
            }

            left[frame] = l
            right?[frame] = r
        }
    }
}

// MARK: - Audio tap

/// Processes a player item's decoded audio in place, on the item's audio thread.
nonisolated protocol AudioTapProcessor: AnyObject, Sendable {
    func prepare(format: AudioStreamBasicDescription)
    func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int)
}

nonisolated enum AudioTap {
    /// An MTAudioProcessingTap that owns `processor` until the tap is finalized.
    static func make(_ processor: any AudioTapProcessor) -> MTAudioProcessingTap? {
        let box = Unmanaged.passRetained(ProcessorBox(processor))
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: box.toOpaque(),
            init: { _, clientInfo, storage in
                storage.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<ProcessorBox>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                Unmanaged<ProcessorBox>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue().processor
                    .prepare(format: format.pointee)
            },
            unprepare: nil,
            process: { tap, frameCount, _, bufferList, frameCountOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frameCount, bufferList, flagsOut, nil, frameCountOut) == noErr
                else { return }
                Unmanaged<ProcessorBox>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue().processor
                    .process(UnsafeMutableAudioBufferListPointer(bufferList), frames: Int(frameCountOut.pointee))
            }
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr else {
            box.release()
            return nil
        }
        return tap
    }

    /// Routes `track` of `item` through `processor`.
    @MainActor static func attach(_ processor: any AudioTapProcessor, to item: AVPlayerItem, track: AVAssetTrack) -> Bool {
        guard let tap = make(processor) else { return false }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
        return true
    }

    /// Whether the processor can work on this format: 32-bit float, one buffer per channel.
    static func isSupported(_ format: AudioStreamBasicDescription) -> Bool {
        let flags = format.mFormatFlags
        return format.mFormatID == kAudioFormatLinearPCM
            && flags & kAudioFormatFlagIsFloat != 0
            && flags & kAudioFormatFlagIsNonInterleaved != 0
            && format.mBitsPerChannel == 32
    }

    private final class ProcessorBox {
        let processor: any AudioTapProcessor
        init(_ processor: any AudioTapProcessor) { self.processor = processor }
    }
}

// MARK: - Tuning static

/// The burst of static between stations, played by its own small audio engine because nothing
/// comes out of the player while the new station loads.
final class TuningStatic {
    private nonisolated final class Generator: @unchecked Sendable {
        /// Float bit patterns, set by the main thread.
        let target = Atomic<UInt32>(0)
        let center = Atomic<UInt32>(Float(1000).bitPattern)
        private var level: Float = 0
        private var noise = NoiseSource(seed: 0x6C07_8965)
        private var filter = Biquad()
        private var filterCenter: Float = 0
        private var sampleRate: Float = 44100

        init(sampleRate: Double) { self.sampleRate = Float(sampleRate) }

        var isSilent: Bool { level < 1e-4 && Float(bitPattern: target.load(ordering: .relaxed)) == 0 }

        func render(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
            let goal = Float(bitPattern: target.load(ordering: .relaxed))
            let centerFrequency = Float(bitPattern: center.load(ordering: .relaxed))
            if centerFrequency != filterCenter {
                filterCenter = centerFrequency
                filter = Biquad(.bandpass, frequency: centerFrequency, q: 0.5, sampleRate: sampleRate)
            }
            // Fades in quickly as the old station drops out, and away as the new one comes in.
            let rise = 1 / (0.06 * sampleRate)
            let fall = 1 / (0.35 * sampleRate)
            for frame in 0..<frames {
                level = level < goal ? min(goal, level + rise * goal) : max(goal, level - fall * max(level, 0.001))
                let sample = filter.process(noise.next()) * level
                for buffer in buffers {
                    buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = sample
                }
            }
        }
    }

    private var engine: AVAudioEngine?
    private var generator: Generator?
    private var stopTask: Task<Void, Never>?

    func begin(profile: ReceptionProfile) {
        stopTask?.cancel()
        guard profile.burst > 0, let generator = startEngine() else { return }
        generator.center.store(sqrt(profile.hissBand.low * profile.hissBand.high).bitPattern, ordering: .relaxed)
        generator.target.store(profile.burst.bitPattern, ordering: .relaxed)
    }

    func end() {
        guard let generator else { return }
        generator.target.store(Float(0).bitPattern, ordering: .relaxed)
        stopTask?.cancel()
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, self.generator?.isSilent == true else { return }
            self.engine?.stop()
        }
    }

    private func startEngine() -> Generator? {
        if let engine, let generator {
            if !engine.isRunning { try? engine.start() }
            return engine.isRunning ? generator : nil
        }
        let engine = AVAudioEngine()
        let format = engine.outputNode.inputFormat(forBus: 0)
        guard let monoFormat = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else { return nil }
        let generator = Generator(sampleRate: format.sampleRate)
        let source = Self.makeSource(generator, format: monoFormat)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: monoFormat)
        do {
            try engine.start()
        } catch {
            print("Tuning static is unavailable: \(error)")
            return nil
        }
        self.engine = engine
        self.generator = generator
        return generator
    }

    private nonisolated static func makeSource(_ generator: Generator, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList in
            generator.render(UnsafeMutableAudioBufferListPointer(audioBufferList), frames: Int(frameCount))
            return noErr
        }
    }
}
