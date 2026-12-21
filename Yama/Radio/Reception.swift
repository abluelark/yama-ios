import AVFoundation
import Synchronization
import os

/// Simulated radio reception for station playback. Hi-Fi leaves the audio untouched. FM, AM and
/// Shortwave band-limit the signal the way those broadcasts are band-limited, add the loud sound
/// of broadcast processing, and mix in the noise each band is known for. Changing station plays
/// a short burst of tuning static. Library playback is never processed.
nonisolated enum ReceptionMode: String, CaseIterable, Identifiable, Sendable {
    case hifi, fm, am, shortwave

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hifi: "Hi-Fi"
        case .fm: "FM"
        case .am: "AM"
        case .shortwave: "Shortwave"
        }
    }

    var shortLabel: String { self == .shortwave ? "SW" : label }

    var description: String {
        switch self {
        case .hifi: "The original sound, no processing."
        case .fm: "Broadcast compression, 15 kHz bandwidth, faint hiss."
        case .am: "Mono, narrow and warm, with hiss and crackle."
        case .shortwave: "Distant and noisy, fading in and out."
        }
    }

    var profile: ReceptionProfile? {
        switch self {
        case .hifi: nil
        case .fm: .fm
        case .am: .am
        case .shortwave: .shortwave
        }
    }

    var index: Int { Self.allCases.firstIndex(of: self)! }
}

/// The same values as the web player's `reception.ts`.
nonisolated struct ReceptionProfile: Sendable {
    struct Compression: Sendable {
        let threshold: Float, ratio: Float, knee: Float, attack: Float, release: Float, makeup: Float
    }

    let mono: Bool
    let highpass: Float
    let lowpass: Float
    /// Cascaded low-pass filters; more is a steeper cutoff.
    let lowpassStages: Int
    var presence: (frequency: Float, gain: Float)?
    /// Soft saturation, 0 (clean) to 1.
    let drive: Float
    let compressor: Compression
    /// Stereo width: 1 is the original, 0 is mono. Ignored for mono profiles.
    let width: Float
    let hiss: Float
    let hissBand: (low: Float, high: Float)
    let crackle: Float
    /// How far the signal fades (0 to 1) and how fast (Hz).
    let fadeDepth: Float
    let fadeRate: Float
    let whistle: Float
    let burst: Float

    static let fm = ReceptionProfile(
        mono: false, highpass: 30, lowpass: 15000, lowpassStages: 1, drive: 0,
        compressor: Compression(threshold: -22, ratio: 3.5, knee: 8, attack: 0.005, release: 0.2, makeup: 1.5),
        width: 0.8, hiss: 0.0025, hissBand: (2500, 15000), crackle: 0, fadeDepth: 0, fadeRate: 0, whistle: 0, burst: 0.3
    )
    static let am = ReceptionProfile(
        mono: true, highpass: 150, lowpass: 4500, lowpassStages: 2, presence: (1800, 3), drive: 0.25,
        compressor: Compression(threshold: -28, ratio: 6, knee: 6, attack: 0.003, release: 0.3, makeup: 2.1),
        width: 0, hiss: 0.012, hissBand: (250, 4500), crackle: 0.22, fadeDepth: 0.12, fadeRate: 0.07, whistle: 0, burst: 0.45
    )
    static let shortwave = ReceptionProfile(
        mono: true, highpass: 350, lowpass: 2700, lowpassStages: 2, presence: (1400, 4), drive: 0.45,
        compressor: Compression(threshold: -30, ratio: 8, knee: 6, attack: 0.003, release: 0.35, makeup: 2.3),
        width: 0, hiss: 0.035, hissBand: (300, 3200), crackle: 0.4, fadeDepth: 0.55, fadeRate: 0.09, whistle: 0.006, burst: 0.55
    )
}

/// State the main thread sets and the audio threads read, without locks.
nonisolated final class ReceptionSettings: Sendable {
    let mode = Atomic<Int>(0)
    /// Closed while tuning, so the old station is muted under the static.
    let gateOpen = Atomic<Bool>(true)
}

/// Owns the reception settings, the per-item audio taps, and the tuning static.
final class Reception {
    private(set) var mode: ReceptionMode {
        didSet { settings.mode.store(mode.index, ordering: .relaxed) }
    }

    private let settings = ReceptionSettings()
    private let tuningStatic = TuningStatic()
    private var tuneStartedAt: ContinuousClock.Instant?
    private var tuneGeneration = 0

    private static let storageKey = "radio.reception"
    /// The static stays audible for at least this long, so a fast station change still sounds tuned.
    private static let minimumStatic = Duration.milliseconds(450)

    init() {
        mode = UserDefaults.standard.string(forKey: Self.storageKey).flatMap(ReceptionMode.init) ?? .fm
        settings.mode.store(mode.index, ordering: .relaxed)
    }

    func setMode(_ mode: ReceptionMode) {
        self.mode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.storageKey)
    }

    /// Routes a station's audio through the reception processing. Without it, it plays clean.
    func attach(to item: AVPlayerItem) async {
        let tracks: [AVAssetTrack]
        do {
            tracks = try await item.asset.loadTracks(withMediaType: .audio)
        } catch {
            Logger(subsystem: "com.abluelark.yama", category: "Reception").error("Audio tracks could not be loaded: \(error, privacy: .public)")
            return
        }
        guard let track = tracks.first, let tap = ReceptionTap.make(settings: settings) else {
            Logger(subsystem: "com.abluelark.yama", category: "Reception").error("No reception tap: \(tracks.count) audio tracks")
            return
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
    }

    /// Mutes the station and plays tuning static until `endTune`.
    func beginTune() {
        tuneGeneration += 1
        tuneStartedAt = .now
        settings.gateOpen.store(false, ordering: .relaxed)
        if let profile = mode.profile { tuningStatic.begin(profile: profile) }
    }

    /// Brings the new station in, keeping the static audible for at least a moment.
    func endTune() async {
        let generation = tuneGeneration
        if let tuneStartedAt {
            let remaining = Self.minimumStatic - (ContinuousClock.now - tuneStartedAt)
            if remaining > .zero { try? await Task.sleep(for: remaining) }
        }
        guard generation == tuneGeneration else { return }
        tuneStartedAt = nil
        settings.gateOpen.store(true, ordering: .relaxed)
        tuningStatic.end()
    }

    /// Stops any static and leaves the gate open, for leaving radio.
    func cancelTune() {
        tuneGeneration += 1
        tuneStartedAt = nil
        settings.gateOpen.store(true, ordering: .relaxed)
        tuningStatic.end()
    }
}
