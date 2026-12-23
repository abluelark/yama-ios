import AVFoundation
import Combine
import MediaPlayer
import Observation
import UIKit
import os

private let log = Logger(subsystem: "com.abluelark.yama", category: "Player")

/// Plays a queue of songs, or a live radio station, from the Subsonic server, and keeps the lock
/// screen, Control Center, AirPlay, and CarPlay's Now Playing screen in sync.
@Observable
final class Player {
    enum Mode { case library, radio }

    enum RepeatMode: String, CaseIterable {
        case off, all, one

        var next: RepeatMode {
            switch self {
            case .off: .all
            case .all: .one
            case .one: .off
            }
        }
    }

    /// In radio mode the queue holds the stations, and the current one plays live.
    private(set) var mode: Mode = .library
    private(set) var queue: [Song] = []
    private(set) var currentIndex: Int?
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var position: Double = 0
    private(set) var errorMessage: String?
    private(set) var shuffleEnabled = UserDefaults.standard.bool(forKey: "player.shuffle") {
        didSet { UserDefaults.standard.set(shuffleEnabled, forKey: "player.shuffle") }
    }
    private(set) var repeatMode = UserDefaults.standard.string(forKey: "player.repeat").flatMap(RepeatMode.init) ?? .off {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "player.repeat") }
    }
    private(set) var reception: ReceptionMode
    /// The current station's running order (empty until loaded, or for a station without one).
    private(set) var radioGuide: [GuideItem] = []

    var isRadio: Bool { mode == .radio }
    var currentSong: Song? { currentIndex.flatMap { queue.indices.contains($0) ? queue[$0] : nil } }
    var duration: Double {
        if isRadio, let duration = currentSong?.duration, duration > 0 { return Double(duration) }
        // A song the server converts is padded after its end, so its own length would be too long.
        if let item = player.currentItem, streams[ObjectIdentifier(item)] != nil, let duration = currentSong?.duration {
            return item.forwardPlaybackEndTime.seconds.finiteOrNil ?? Double(duration)
        }
        return player.currentItem?.duration.seconds.finiteOrNil ?? Double(currentSong?.duration ?? 0)
    }
    var hasNext: Bool {
        guard let currentIndex else { return false }
        return isRadio ? queue.count > 1 : currentIndex + 1 < queue.count || repeatMode == .all
    }
    var upNext: ArraySlice<Song> {
        guard let currentIndex, !isRadio, currentIndex + 1 < queue.count else { return [] }
        return queue[(currentIndex + 1)...]
    }
    /// What the tuned station is broadcasting.
    var onAir: OnAir? {
        guard isRadio, let station = currentSong else { return nil }
        return OnAir(guide: radioGuide, position: position, duration: duration, stationName: station.stationName)
    }

    @ObservationIgnored private let player = AVQueuePlayer()
    @ObservationIgnored private let receptionEngine = Reception()
    /// The queue in its original order, to restore when shuffle is turned off.
    @ObservationIgnored private var originalQueue: [Song] = []
    @ObservationIgnored private var itemIndex: [ObjectIdentifier: Int] = [:]
    @ObservationIgnored private var tracker = PlayTracker()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var artworkCoverID: String?
    @ObservationIgnored private var guideIndex: Int?
    @ObservationIgnored private var stationTask: Task<Void, Never>?
    /// While a station loads, the player's clock is not yet at the live position, so the
    /// position shown comes from the station's clock instead.
    @ObservationIgnored private var joiningLive = false
    @ObservationIgnored private let model: AppModel
    /// Each library item's loudness processor, by item.
    @ObservationIgnored private var levelers: [ObjectIdentifier: LevelingProcessor] = [:]
    @ObservationIgnored private var libraryTask: Task<Void, Never>?
    /// Songs the server converts while they play, by player item. AVFoundation does not keep them.
    @ObservationIgnored private var streams: [ObjectIdentifier: TranscodedStream] = [:]
    /// Set while a song loads that starts partway in, so the player's own zero is not shown or saved.
    @ObservationIgnored private var isResuming = false
    /// Waits for the player to move on from a song that ended.
    @ObservationIgnored private var advance: AnyCancellable?
    @ObservationIgnored private var savedPlayback: SavedPlayback?
    @ObservationIgnored private var savedPosition: Double = 0
    @ObservationIgnored private let pendingScrobbles = PendingScrobbles()
    let leveler = LoudnessLeveler()

    init(model: AppModel) {
        self.model = model
        reception = receptionEngine.mode
        // AirPlay as audio, not as a video handoff of the stream URL. External playback would
        // also skip the reception processing, which runs on this device.
        player.allowsExternalPlayback = false
        player.actionAtItemEnd = .advance
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        observeNotifications()
        configureRemoteCommands()
        restorePlayback()
    }

    // MARK: Saved playback

    /// Brings back the last queue, paused. Nothing loads until Play, so this also works offline.
    private func restorePlayback() {
        guard model.client != nil, let saved = SavedPlayback.load() else { return }
        savedPlayback = saved
        mode = saved.isRadio ? .radio : .library
        queue = saved.queue
        originalQueue = saved.originalQueue
        currentIndex = saved.currentIndex
        let song = queue[saved.currentIndex]
        if isRadio {
            // A station rejoins its broadcast live, wherever it was left.
            position = LiveClock.position(stationKey: song.stationKey, duration: duration)
            loadGuide(for: song)
        } else {
            position = SavedPlayback.position(of: song)
            savedPosition = position
        }
        updateNowPlaying()
    }

    /// Saves the queue when it changed. Every change to it ends in `updateNowPlaying`.
    private func saveQueue() {
        let current = currentIndex.map {
            SavedPlayback(isRadio: isRadio, queue: queue, originalQueue: originalQueue, currentIndex: $0)
        }
        guard current != savedPlayback else { return }
        savedPlayback = current
        if let current { current.save() } else { SavedPlayback.clear() }
    }

    /// Also called when the app leaves the foreground, since iOS may close it at any time after.
    func savePosition() {
        guard !isRadio, let song = currentSong else { return }
        savedPosition = position
        SavedPlayback.savePosition(position, songID: song.id)
    }

    // MARK: Library playback

    func play(_ songs: [Song], startingAt index: Int = 0) {
        guard songs.indices.contains(index) else { return }
        leaveRadio()
        originalQueue = songs
        if shuffleEnabled {
            var rest = songs
            let first = rest.remove(at: index)
            queue = [first] + rest.shuffled()
            jump(to: 0)
        } else {
            queue = songs
            jump(to: index)
        }
    }

    /// Plays in random order and leaves shuffle on, like the web player.
    func shuffle(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        shuffleEnabled = true
        play(songs, startingAt: Int.random(in: songs.indices))
    }

    func toggleShuffle() {
        guard !isRadio else { return }
        shuffleEnabled.toggle()
        guard let current = currentSong, let currentIndex else { return }
        if shuffleEnabled {
            var rest = queue
            rest.remove(at: currentIndex)
            queue = [current] + rest.shuffled()
            self.currentIndex = 0
        } else {
            queue = originalQueue
            self.currentIndex = queue.firstIndex(of: current) ?? 0
        }
        requeueNext()
        updateNowPlaying()
    }

    func cycleRepeat() {
        guard !isRadio else { return }
        repeatMode = repeatMode.next
        requeueNext()
        updateNowPlaying()
    }

    /// Inserts songs right after the current one.
    func playNext(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        guard !isRadio, let currentIndex else { return play(songs) }
        let originalPosition = originalQueue.firstIndex(of: queue[currentIndex]).map { $0 + 1 } ?? originalQueue.count
        queue.insert(contentsOf: songs, at: currentIndex + 1)
        originalQueue.insert(contentsOf: songs, at: originalPosition)
        requeueNext()
        updateNowPlaying()
    }

    /// Adds songs to the end of the queue. While radio plays, they become a new, paused queue.
    func addToQueue(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        if isRadio || currentIndex == nil {
            stop()
            originalQueue = songs
            queue = shuffleEnabled ? songs.shuffled() : songs
            load(0, autoplay: false)
            return
        }
        queue += shuffleEnabled ? songs.shuffled() : songs
        originalQueue += songs
        requeueNext()
        updateNowPlaying()
    }

    func removeFromQueue(at offsets: IndexSet) {
        guard let currentIndex, !isRadio else { return }
        let removed = offsets.filter { $0 != currentIndex }
        for song in removed.map({ queue[$0] }) {
            if let index = originalQueue.firstIndex(of: song) { originalQueue.remove(at: index) }
        }
        queue.remove(atOffsets: IndexSet(removed))
        self.currentIndex = currentIndex - removed.filter { $0 < currentIndex }.count
        requeueNext()
        updateNowPlaying()
    }

    func moveInQueue(from source: IndexSet, to destination: Int) {
        guard let currentIndex, !isRadio else { return }
        // Track the current entry by position, since the same song may be queued twice.
        var positions = Array(queue.indices)
        positions.move(fromOffsets: source, toOffset: destination)
        queue.move(fromOffsets: source, toOffset: destination)
        self.currentIndex = positions.firstIndex(of: currentIndex)
        requeueNext()
        updateNowPlaying()
    }

    /// Clears everything after the current song.
    func clearUpNext() {
        guard let currentIndex, !isRadio else { return }
        queue.removeSubrange((currentIndex + 1)...)
        originalQueue = queue
        requeueNext()
        updateNowPlaying()
    }

    // MARK: Radio

    /// Tunes to a station: the queue becomes the station list, and next/previous change station.
    func playStation(_ stations: [Song], at index: Int) {
        guard stations.indices.contains(index) else { return }
        let same = isRadio && currentSong?.id == stations[index].id && player.currentItem != nil && errorMessage == nil
        mode = .radio
        queue = stations
        originalQueue = []
        currentIndex = index
        if same {
            resume()
        } else {
            load(index, autoplay: true)
        }
    }

    func setReception(_ mode: ReceptionMode) {
        receptionEngine.setMode(mode)
        reception = mode
        if isRadio, isPlaying, !joiningLive { flushAheadBuffer() }
    }

    /// AirPlay 2 sends audio well ahead of what is heard, and processing happens as audio is
    /// decoded, so a change would only be heard once that buffer drains. Seeking to where the
    /// listener is drops the buffered audio and decodes it again with the change applied. Local
    /// output buffers little, so it is left alone there.
    private func flushAheadBuffer() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard outputs.contains(where: { $0.portType == .airPlay }) else { return }
        let time = player.currentTime()
        log.info("Re-rendering the AirPlay buffer from \(time.seconds)")
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func leaveRadio() {
        guard isRadio else { return }
        stationTask?.cancel()
        joiningLive = false
        receptionEngine.cancelTune()
        mode = .library
        radioGuide = []
        guideIndex = nil
    }

    /// Jump to what the station is broadcasting right now, unless already there.
    private func syncToLive() async {
        guard let station = currentSong, duration > 0 else { return }
        let live = LiveClock.position(stationKey: station.stationKey, duration: duration)
        guard abs(player.currentTime().seconds - live) > LiveClock.tolerance else { return }
        log.info("Seeking to live position \(live)")
        let finished = await player.seek(
            to: CMTime(seconds: live, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600)
        )
        log.info("Seek finished \(finished), now at \(self.player.currentTime().seconds)")
        position = live
    }

    /// Waits for the station to load, joins it live, then lets it play out of the static.
    private func startStation(_ item: AVPlayerItem, station: Song) {
        stationTask?.cancel()
        stationTask = Task {
            log.info("Tuning to \(station.stationName, privacy: .public)")
            await receptionEngine.attach(to: item)
            log.info("Reception attached, waiting for the station to load")
            guard !Task.isCancelled else { return }
            // AsyncPublisher drops values that arrive while nothing is awaiting, so a quick
            // unknown -> ready change could be missed and the station never start. Filtering
            // inside Combine keeps the first decisive status until it is awaited.
            var status: AVPlayerItem.Status?
            for await value in item.publisher(for: \.status).first(where: { $0 != .unknown }).values {
                status = value
            }
            guard !Task.isCancelled, let status else { return }
            log.info("Station item status \(status.rawValue)")
            guard status == .readyToPlay else {
                log.error("Station failed: \(String(describing: item.error), privacy: .public)")
                fail("\(station.stationName) could not be played: \(item.error?.localizedDescription ?? "unknown error")")
                return
            }
            await syncToLive()
            guard !Task.isCancelled else { return }
            joiningLive = false
            guard isPlaying else {
                log.info("Station loaded while paused")
                return
            }
            player.play()
            log.info("Playing live from \(self.player.currentTime().seconds)")
            await receptionEngine.endTune()
        }
    }

    private func loadGuide(for station: Song) {
        radioGuide = model.radio.guide(for: station)
        guideIndex = nil
        guard radioGuide.isEmpty, let client = model.client else { return }
        Task {
            let guide = RadioGuide.parse((try? await client.lyrics(songId: station.id)) ?? [])
            guard currentSong?.id == station.id else { return }
            radioGuide = guide
            updateNowPlaying()
        }
    }

    // MARK: Transport

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard let currentIndex else { return }
        // After the queue ends, or after an error, the player is empty; load the song again.
        // A restored song, or one that lost its connection, continues where it was.
        guard player.currentItem != nil, errorMessage == nil else { return load(currentIndex, autoplay: true, at: position) }
        activateAudioSession()
        isPlaying = true
        if isRadio {
            // A station keeps broadcasting while paused, so it resumes live, not where it stopped.
            Task {
                await syncToLive()
                guard isPlaying else { return }
                player.play()
                updateNowPlaying()
            }
        } else {
            player.play()
        }
        updateNowPlaying()
    }

    func pause() {
        player.pause()
        // Pausing mid-tune ends the static and unmutes, so resuming plays the station.
        if isRadio { receptionEngine.cancelTune() }
        isPlaying = false
        savePosition()
        updateNowPlaying()
    }

    func next() {
        guard let currentIndex, !queue.isEmpty else { return }
        if isRadio {
            load((currentIndex + 1) % queue.count, autoplay: true)
        } else if currentIndex + 1 < queue.count {
            load(currentIndex + 1, autoplay: true)
        } else if repeatMode == .all {
            load(0, autoplay: true)
        }
    }

    /// Restarts the song when more than three seconds in, like most players.
    func previous() {
        guard let currentIndex, !queue.isEmpty else { return }
        if isRadio {
            load((currentIndex - 1 + queue.count) % queue.count, autoplay: true)
        } else if position > 3 || currentIndex == 0 {
            seek(to: 0)
        } else {
            load(currentIndex - 1, autoplay: true)
        }
    }

    func seek(to seconds: Double) {
        guard !isRadio, currentSong != nil else { return }
        position = seconds
        tracker.seek(to: seconds)
        if let item = player.currentItem { levelers[ObjectIdentifier(item)]?.stopMeasuring() }
        // While a song loads to resume partway in, it starts from `position` once it is ready.
        if !isResuming {
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        savePosition()
        updateNowPlaying()
    }

    func jump(to index: Int) {
        load(index, autoplay: true)
    }

    func stop() {
        leaveRadio()
        libraryTask?.cancel()
        clearItems()
        queue = []
        originalQueue = []
        currentIndex = nil
        isPlaying = false
        isLoading = false
        position = 0
        errorMessage = nil
        tracker.reset()
        updateNowPlaying()
    }

    // MARK: Internals

    private func clearItems() {
        player.removeAllItems()
        itemIndex.removeAll()
        levelers.removeAll()
        streams.values.forEach { $0.cancel() }
        streams.removeAll()
        advance = nil
        isResuming = false
    }

    private func load(_ index: Int, autoplay: Bool, at start: Double = 0) {
        guard queue.indices.contains(index), let client = model.client else { return }
        errorMessage = nil
        stationTask?.cancel()
        libraryTask?.cancel()
        player.pause()
        clearItems()
        currentIndex = index
        position = isRadio ? 0 : start
        isPlaying = autoplay
        if autoplay { activateAudioSession() }

        if isRadio {
            let station = queue[index]
            player.actionAtItemEnd = .pause
            tracker.reset()
            if autoplay { receptionEngine.beginTune() }
            // The original file is served with byte ranges, so the live position is reachable at once.
            let item = AVPlayerItem(url: client.streamURL(id: station.id, raw: true))
            itemIndex[ObjectIdentifier(item)] = index
            joiningLive = true
            position = LiveClock.position(stationKey: station.stationKey, duration: duration)
            player.insert(item, after: nil)
            loadGuide(for: station)
            startStation(item, station: station)
        } else {
            player.actionAtItemEnd = .advance
            let leveling = enqueue(index, client: client)
            requeueNext()
            tracker.begin(songID: queue[index].id)
            tracker.seek(to: start)
            isResuming = start > 0
            savePosition()
            // Start once the loudness gain is in place, so the song does not jump in level.
            libraryTask = Task {
                await leveling?.value
                if isResuming { await resumePosition() }
                guard !Task.isCancelled, isPlaying, currentIndex == index else { return }
                player.play()
            }
        }
        updateNowPlaying()
    }

    /// Moves a freshly loaded song to `position`, which a seek may have changed in the meantime.
    private func resumePosition() async {
        guard let item = player.currentItem else { return }
        levelers[ObjectIdentifier(item)]?.stopMeasuring()
        // Filtered inside Combine, since AsyncPublisher drops values while nothing awaits them.
        for await _ in item.publisher(for: \.status).first(where: { $0 != .unknown }).values {}
        guard !Task.isCancelled, player.currentItem === item else { return }
        if item.status == .readyToPlay {
            _ = await player.seek(
                to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero
            )
        }
        guard !Task.isCancelled else { return }
        isResuming = false
    }

    /// The downloaded file, or else a stream: the original, or on cellular a smaller one if chosen.
    private func playerItem(for song: Song, client: SubsonicClient) -> AVPlayerItem {
        if let file = model.downloads.localURL(for: song.id) { return AVPlayerItem(url: file) }
        guard let bitRate = model.streamQuality.bitRate(for: song), let duration = song.duration, duration > 0 else {
            return AVPlayerItem(url: client.streamURL(id: song.id))
        }
        let stream = TranscodedStream(
            url: client.transcodedStreamURL(id: song.id, bitRate: bitRate), duration: duration, bitRate: bitRate
        )
        let item = AVPlayerItem(asset: stream.asset)
        // End exactly with the audio, not with the padding after it, for a gapless transition.
        stream.onComplete = { [weak item] length in
            let end = CMTime(seconds: length, preferredTimescale: 48000)
            Task { @MainActor in item?.forwardPlaybackEndTime = end }
        }
        streams[ObjectIdentifier(item)] = stream
        return item
    }

    /// Adds a song to the end of the player's items: the downloaded file when there is one,
    /// with its loudness gain. Returns the task that installs the gain.
    @discardableResult
    private func enqueue(_ index: Int, client: SubsonicClient) -> Task<Void, Never>? {
        guard queue.indices.contains(index) else { return nil }
        let song = queue[index]
        let item = playerItem(for: song, client: client)
        itemIndex[ObjectIdentifier(item)] = index
        player.insert(item, after: player.items().last)
        guard leveler.mode != .off || leveler.needsMeasurement(song) else { return nil }
        let processor = LevelingProcessor(
            gain: leveler.gain(for: song, inAlbum: playingAlbumInOrder),
            measureSeconds: leveler.needsMeasurement(song) ? Double(song.duration ?? 900) : nil
        )
        levelers[ObjectIdentifier(item)] = processor
        return Task {
            guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first else { return }
            _ = AudioTap.attach(processor, to: item, track: track)
        }
    }

    /// Whether one album is playing in order, for automatic album leveling.
    private var playingAlbumInOrder: Bool {
        guard !shuffleEnabled, let albumID = queue.first?.albumId, queue.count > 1 else { return false }
        return queue.allSatisfy { $0.albumId == albumID }
    }

    func setLoudnessMode(_ mode: LoudnessMode) {
        leveler.setMode(mode)
        defer { if !isRadio, isPlaying { flushAheadBuffer() } }
        for item in player.items() {
            guard let index = itemIndex[ObjectIdentifier(item)], queue.indices.contains(index) else { continue }
            levelers[ObjectIdentifier(item)]?.setGain(leveler.gain(for: queue[index], inAlbum: playingAlbumInOrder))
        }
        // Songs added without a processor (leveling was off) get one from the next song on.
        requeueNext()
    }

    /// The song after the current one, given the queue and repeat mode.
    private var followingIndex: Int? {
        guard let currentIndex, !isRadio else { return nil }
        if repeatMode == .one { return currentIndex }
        if currentIndex + 1 < queue.count { return currentIndex + 1 }
        return repeatMode == .all && !queue.isEmpty ? 0 : nil
    }

    /// Keeps exactly one following item preloaded for a smooth transition.
    private func requeueNext() {
        guard !isRadio, let client = model.client, let current = player.currentItem else { return }
        for item in player.items() where item !== current {
            player.remove(item)
        }
        itemIndex = [:]
        levelers = levelers.filter { $0.key == ObjectIdentifier(current) }
        for (key, stream) in streams where key != ObjectIdentifier(current) {
            stream.cancel()
            streams[key] = nil
        }
        if let currentIndex { itemIndex[ObjectIdentifier(current)] = currentIndex }
        if let followingIndex { enqueue(followingIndex, client: client) }
    }

    private func tick(_ seconds: Double) {
        guard let item = player.currentItem, itemIndex[ObjectIdentifier(item)] != nil, seconds.isFinite else { return }
        if isRadio, joiningLive, let station = currentSong {
            position = LiveClock.position(stationKey: station.stationKey, duration: duration)
            return
        }
        guard !isResuming else { return }
        position = seconds
        if !isRadio, abs(seconds - savedPosition) >= 5 { savePosition() }
        let loading = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if loading != isLoading {
            log.info("Waiting to play: \(loading), reason \(self.player.reasonForWaitingToPlay?.rawValue ?? "none", privacy: .public)")
        }
        isLoading = loading
        if isRadio {
            // Live: nothing is scrobbled; keep the media controls showing the item on air.
            let index = RadioGuide.index(in: radioGuide, at: seconds)
            if index != guideIndex {
                guideIndex = index
                updateNowPlaying()
            }
            return
        }
        if let play = tracker.progress(position: seconds, duration: duration) {
            report(play)
        }
    }

    private func report(_ play: (songID: String, startedAt: Date)) {
        guard let client = model.client else { return }
        let pending = pendingScrobbles
        Task {
            await pending.submit(play.songID, startedAt: play.startedAt, client: client)
        }
    }

    /// Sends plays that were made offline. Called when the app comes back to the foreground.
    func flushPendingScrobbles() {
        guard let client = model.client else { return }
        let pending = pendingScrobbles
        Task { await pending.flush(client: client) }
    }

    private func itemDidFinish(_ item: AVPlayerItem) {
        guard let finished = itemIndex[ObjectIdentifier(item)], queue.indices.contains(finished) else { return }
        if isRadio {
            // The station's broadcast loops: its end runs straight into its start.
            player.seek(to: .zero)
            if isPlaying { player.play() }
            return
        }
        let song = queue[finished]
        let length = item.forwardPlaybackEndTime.seconds.finiteOrNil ?? item.duration.seconds.finiteOrNil ?? Double(song.duration ?? 0)
        if let play = tracker.progress(position: length, duration: length) { report(play) }
        if let measurement = levelers.removeValue(forKey: ObjectIdentifier(item))?.finishMeasurement(duration: length) {
            leveler.record(measurement, for: song.id)
            log.info("Measured \(song.title, privacy: .public): \(measurement.loudness) LUFS")
        }
        itemIndex[ObjectIdentifier(item)] = nil
        // AVQueuePlayer moves on to the preloaded item by itself, at some point after this
        // notification. Follow it once it has: any sooner looks like the end of the queue.
        advance = player.publisher(for: \.currentItem)
            .receive(on: DispatchQueue.main)
            .first { [weak self] current in
                MainActor.assumeIsolated {
                    current !== item && (current != nil || self?.followingIndex == nil)
                }
            }
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.followAdvance() }
            }
    }

    private func followAdvance() {
        if let item = player.currentItem, let next = itemIndex[ObjectIdentifier(item)] {
            currentIndex = next
            position = 0
            tracker.begin(songID: queue[next].id)
            requeueNext()
        } else {
            isPlaying = false
            position = 0
        }
        savePosition()
        updateNowPlaying()
    }

    private func fail(_ message: String) {
        log.error("\(message, privacy: .public)")
        errorMessage = message
        isPlaying = false
        isLoading = false
        receptionEngine.cancelTune()
        updateNowPlaying()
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
            MainActor.assumeIsolated {
                guard let self, let index = self.itemIndex[ObjectIdentifier(item)], self.queue.indices.contains(index) else { return }
                self.fail("\(self.queue[index].title) could not be played: \(error?.localizedDescription ?? "unknown error")")
            }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init) ?? []
            MainActor.assumeIsolated {
                switch type {
                case .began: self?.pause()
                case .ended where options.contains(.shouldResume): self?.resume()
                default: break
                }
            }
        }
        // Unplugging headphones or losing a Bluetooth or AirPlay route pauses, as on every iPhone.
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            guard reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { self?.pause() }
        }
    }

    private func activateAudioSession() {
        do {
            // Long-form audio sends AirPlay 2 as an audio stream and shows the music route picker.
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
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
            guard let self, !self.isRadio, let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self.seek(to: event.positionTime)
            return .success
        }
        center.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let self, !self.isRadio, let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            if (event.shuffleType != .off) != self.shuffleEnabled { self.toggleShuffle() }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let self, !self.isRadio, let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            self.repeatMode = switch event.repeatType {
            case .off: .off
            case .one: .one
            default: .all
            }
            self.requeueNext()
            self.updateNowPlaying()
            return .success
        }
    }

    private func updateNowPlaying() {
        saveQueue()
        let center = MPNowPlayingInfoCenter.default()
        guard let song = currentSong else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            artworkCoverID = nil
            return
        }
        let commands = MPRemoteCommandCenter.shared()
        commands.changePlaybackPositionCommand.isEnabled = !isRadio
        commands.changeShuffleModeCommand.isEnabled = !isRadio
        commands.changeRepeatModeCommand.isEnabled = !isRadio
        commands.changeShuffleModeCommand.currentShuffleType = shuffleEnabled ? .items : .off
        commands.changeRepeatModeCommand.currentRepeatType = switch repeatMode {
        case .off: .off
        case .all: .all
        case .one: .one
        }

        var info = center.nowPlayingInfo ?? [:]
        if artworkCoverID != song.coverArt { info[MPMediaItemPropertyArtwork] = nil }
        if let onAir {
            // A live station: the item on air as the title, the station as the album.
            info[MPMediaItemPropertyTitle] = onAir.title
            info[MPMediaItemPropertyArtist] = onAir.subtitle
            info[MPMediaItemPropertyAlbumTitle] = song.stationName
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
            info[MPMediaItemPropertyPlaybackDuration] = nil
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = nil
        } else {
            info[MPMediaItemPropertyTitle] = song.title
            info[MPMediaItemPropertyArtist] = song.artistLine
            info[MPMediaItemPropertyAlbumTitle] = song.album
            info[MPNowPlayingInfoPropertyIsLiveStream] = false
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        }
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = currentIndex
        info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.count
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        loadArtwork(for: song)
    }

    private func loadArtwork(for song: Song) {
        guard artworkCoverID != song.coverArt, let coverArt = song.coverArt else { return }
        artworkCoverID = coverArt
        Task {
            guard let image = await model.images.image(id: coverArt, size: 600), currentSong?.coverArt == coverArt else { return }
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
