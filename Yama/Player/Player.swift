import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// Plays a queue of songs from the Subsonic server, and keeps the lock screen, Control Center,
/// and CarPlay's Now Playing screen in sync through MPNowPlayingInfoCenter.
@Observable
final class Player {
    private(set) var queue: [Song] = []
    private(set) var currentIndex: Int?
    private(set) var isPlaying = false
    private(set) var position: Double = 0
    private(set) var errorMessage: String?

    var currentSong: Song? { currentIndex.map { queue[$0] } }
    var duration: Double { player.currentItem?.duration.seconds.finiteOrNil ?? Double(currentSong?.duration ?? 0) }
    var hasNext: Bool { currentIndex.map { $0 + 1 < queue.count } ?? false }

    @ObservationIgnored private let player = AVQueuePlayer()
    @ObservationIgnored private var itemIndex: [ObjectIdentifier: Int] = [:]
    @ObservationIgnored private var tracker = PlayTracker()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var artworkSongID: String?
    @ObservationIgnored private let model: AppModel

    init(model: AppModel) {
        self.model = model
        player.actionAtItemEnd = .advance
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        observeNotifications()
        configureRemoteCommands()
    }

    // MARK: Queue control

    func play(_ songs: [Song], startingAt index: Int = 0) {
        guard songs.indices.contains(index) else { return }
        queue = songs
        jump(to: index)
    }

    func shuffle(_ songs: [Song]) {
        play(songs.shuffled())
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard let currentIndex else { return }
        // After the queue ends the player is empty; start the last song again.
        if player.currentItem == nil { return jump(to: currentIndex) }
        activateAudioSession()
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        player.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func next() {
        guard let currentIndex, currentIndex + 1 < queue.count else { return }
        jump(to: currentIndex + 1)
    }

    /// Restarts the song when more than three seconds in, like most players.
    func previous() {
        guard let currentIndex else { return }
        if position > 3 || currentIndex == 0 {
            seek(to: 0)
        } else {
            jump(to: currentIndex - 1)
        }
    }

    func seek(to seconds: Double) {
        position = seconds
        tracker.seek(to: seconds)
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        updateNowPlaying()
    }

    func jump(to index: Int) {
        guard queue.indices.contains(index), let client = model.client else { return }
        errorMessage = nil
        player.removeAllItems()
        itemIndex.removeAll()
        enqueue(index, client: client)
        enqueue(index + 1, client: client)
        setCurrent(index)
        resume()
    }

    func stop() {
        player.removeAllItems()
        itemIndex.removeAll()
        queue = []
        currentIndex = nil
        isPlaying = false
        position = 0
        tracker.reset()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: Internals

    private func enqueue(_ index: Int, client: SubsonicClient) {
        guard queue.indices.contains(index) else { return }
        let item = AVPlayerItem(url: client.streamURL(id: queue[index].id))
        itemIndex[ObjectIdentifier(item)] = index
        player.insert(item, after: nil)
    }

    private func setCurrent(_ index: Int) {
        currentIndex = index
        position = 0
        tracker.begin(songID: queue[index].id)
        updateNowPlaying()
    }

    private func tick(_ seconds: Double) {
        guard let item = player.currentItem, let index = itemIndex[ObjectIdentifier(item)] else { return }
        if index != currentIndex { setCurrent(index) }
        guard seconds.isFinite else { return }
        position = seconds
        isPlaying = player.timeControlStatus != .paused
        if let play = tracker.progress(position: seconds, duration: duration) {
            report(play)
        }
    }

    private func report(_ play: (songID: String, startedAt: Date)) {
        guard let client = model.client else { return }
        Task {
            do {
                try await client.scrobble(id: play.songID, startedAt: play.startedAt)
            } catch {
                print("The play could not be fully reported: \(error)")
            }
        }
    }

    /// AVQueuePlayer has already moved on to the preloaded item; keep one more preloaded.
    private func itemDidFinish(_ item: AVPlayerItem) {
        guard let finished = itemIndex.removeValue(forKey: ObjectIdentifier(item)) else { return }
        if finished + 1 < queue.count {
            if let client = model.client { enqueue(finished + 2, client: client) }
            setCurrent(finished + 1)
        } else {
            isPlaying = false
            position = 0
            updateNowPlaying()
        }
    }

    private func itemDidFail(_ item: AVPlayerItem, error: Error?) {
        guard let index = itemIndex[ObjectIdentifier(item)] else { return }
        errorMessage = "\(queue[index].title) could not be played: \(error?.localizedDescription ?? "unknown error")"
    }

    private func observeNotifications() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            MainActor.assumeIsolated { self?.itemDidFinish(item) }
        }
        center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated { self?.itemDidFail(item, error: error) }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init) ?? []
            MainActor.assumeIsolated {
                switch type {
                case .began: self?.isPlaying = false
                case .ended where options.contains(.shouldResume): self?.resume()
                default: break
                }
            }
        }
    }

    private func activateAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("The audio session could not be activated: \(error)")
        }
    }

    // MARK: Now Playing

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        center.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlayPause(); return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: event.positionTime)
            return .success
        }
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let song = currentSong else {
            center.nowPlayingInfo = nil
            return
        }
        var info = center.nowPlayingInfo ?? [:]
        if artworkSongID != song.id { info[MPMediaItemPropertyArtwork] = nil }
        info[MPMediaItemPropertyTitle] = song.title
        info[MPMediaItemPropertyArtist] = song.artistLine
        info[MPMediaItemPropertyAlbumTitle] = song.album
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = currentIndex
        info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.count
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        loadArtwork(for: song)
    }

    private func loadArtwork(for song: Song) {
        guard artworkSongID != song.id, let coverArt = song.coverArt else { return }
        artworkSongID = song.id
        Task {
            guard let image = await model.images.image(id: coverArt, size: 600), currentSong?.id == song.id else { return }
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = Self.artwork(image)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    /// The request handler runs on a background queue, so it must not be main-actor isolated.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}

private extension Double {
    nonisolated var finiteOrNil: Double? { isFinite && self > 0 ? self : nil }
}
