import CarPlay
import UIKit

/// The CarPlay interface: browsable tabs that lead to album track lists and radio stations, and
/// the system Now Playing screen, which reads from MPNowPlayingInfoCenter and MPRemoteCommandCenter.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPNowPlayingTemplateObserver {
    private var interfaceController: CPInterfaceController?
    private var libraryObserver: (any NSObjectProtocol)?
    private var stationRefresh: Task<Void, Never>?
    private var model: AppModel { .shared }
    private var player: Player { model.player }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        libraryObserver = NotificationCenter.default.addObserver(forName: .yamaLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showRoot() }
        }
        CPNowPlayingTemplate.shared.add(self)
        observePlayer()
        showRoot()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        if let libraryObserver { NotificationCenter.default.removeObserver(libraryObserver) }
        libraryObserver = nil
        stationRefresh?.cancel()
        CPNowPlayingTemplate.shared.remove(self)
        self.interfaceController = nil
    }

    // MARK: Root

    private func showRoot() {
        guard let interfaceController else { return }
        guard model.client != nil else {
            let template = CPListTemplate(title: "Yama", sections: [])
            template.emptyViewTitleVariants = ["Not Connected"]
            template.emptyViewSubtitleVariants = ["Open Yama on your iPhone to connect to your music server."]
            interfaceController.setRootTemplate(template, animated: false, completion: nil)
            return
        }
        guard model.foldersLoaded else {
            interfaceController.setRootTemplate(loadingTemplate(title: "Yama"), animated: false, completion: nil)
            Task { [weak self] in
                await self?.model.refreshMusicFolders()
                self?.showRoot()
            }
            return
        }
        var tabs = [albumListTab(.newest, title: "Recent", symbol: "clock", includesShuffle: true)]
        if model.radio.folder != nil { tabs.append(radioTab()) }
        if !model.downloads.albumList.isEmpty { tabs.append(downloadsTab()) }
        tabs += [
            albumListTab(.recent, title: "Played", symbol: "play.circle"),
            artistsTab(),
            albumListTab(.frequent, title: "Top", symbol: "star"),
        ]
        let root = CPTabBarTemplate(templates: Array(tabs.prefix(CPTabBarTemplate.maximumTabCount)))
        interfaceController.setRootTemplate(root, animated: false, completion: nil)
    }

    private func albumListTab(_ type: AlbumListType, title: String, symbol: String, includesShuffle: Bool = false) -> CPListTemplate {
        let template = loadingTemplate(title: title, symbol: symbol)
        Task { [weak self] in
            guard let self else { return }
            do {
                let albums = try await model.musicAlbums(type, size: min(CPListTemplate.maximumItemCount, 100))
                var sections = [CPListSection(items: albums.map(albumItem))]
                if includesShuffle {
                    let shuffle = CPListItem(text: "Shuffle All", detailText: nil, image: UIImage(systemName: "shuffle"))
                    shuffle.handler = { [weak self] _, completion in
                        self?.shuffleAll(completion: completion)
                    }
                    sections.insert(CPListSection(items: [shuffle]), at: 0)
                }
                template.updateSections(sections)
                template.emptyViewTitleVariants = ["No Albums"]
            } catch {
                show(error, in: template)
            }
        }
        return template
    }

    private func artistsTab() -> CPListTemplate {
        let template = loadingTemplate(title: "Artists", symbol: "music.microphone")
        Task { [weak self] in
            guard let self else { return }
            do {
                let artists = try await model.musicArtists()
                let items = artists.prefix(CPListTemplate.maximumItemCount).map { artist in
                    let item = CPListItem(text: artist.name, detailText: artist.albumCount.map { $0 == 1 ? "1 album" : "\($0) albums" })
                    item.accessoryType = .disclosureIndicator
                    item.handler = { [weak self] _, completion in
                        self?.showArtist(artist)
                        completion()
                    }
                    return item
                }
                template.updateSections([CPListSection(items: Array(items))])
                template.emptyViewTitleVariants = ["No Artists"]
            } catch {
                show(error, in: template)
            }
        }
        return template
    }

    // MARK: Downloads

    /// Downloaded albums, which play without a connection.
    private func downloadsTab() -> CPListTemplate {
        let downloads = model.downloads
        let items = downloads.albumList.prefix(CPListTemplate.maximumItemCount).map { entry in
            let item = CPListItem(text: entry.album.name, detailText: entry.album.artistLine, image: placeholder)
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self] _, completion in
                self?.showSongs(downloads.downloadedSongs(of: entry.id), title: entry.album.name)
                completion()
            }
            loadArtwork(entry.album.coverArt, into: item)
            return item
        }
        let template = CPListTemplate(title: "Downloads", sections: [CPListSection(items: Array(items))])
        template.tabImage = UIImage(systemName: "arrow.down.circle")
        template.emptyViewTitleVariants = ["No Downloads"]
        return template
    }

    private func showSongs(_ songs: [Song], title: String) {
        let items = songs.enumerated().map { index, song in
            let item = CPListItem(text: song.title, detailText: song.artistLine)
            item.isPlaying = player.currentSong?.id == song.id
            item.handler = { [weak self] _, completion in
                self?.player.play(songs, startingAt: index)
                self?.showNowPlaying()
                completion()
            }
            return item
        }
        interfaceController?.pushTemplate(CPListTemplate(title: title, sections: [CPListSection(items: items)]), animated: true, completion: nil)
    }

    // MARK: Radio

    private func radioTab() -> CPListTemplate {
        let template = loadingTemplate(title: "Radio", symbol: "dot.radiowaves.left.and.right")
        Task { [weak self] in
            guard let self, let client = model.client else { return }
            await model.radio.load(folder: model.radio.folder, client: client).value
            fillStations(template)
        }
        return template
    }

    /// Stations with what each is playing now, refreshed while the list is up.
    private func fillStations(_ template: CPListTemplate) {
        let radio = model.radio
        if let errorMessage = radio.errorMessage {
            template.emptyViewTitleVariants = ["Could Not Load"]
            template.emptyViewSubtitleVariants = [errorMessage]
            template.updateSections([])
            return
        }
        let reception = CPListItem(text: "Reception: \(player.reception.label)", detailText: player.reception.description,
                                   image: UIImage(systemName: "antenna.radiowaves.left.and.right"))
        reception.handler = { [weak self] item, completion in
            guard let self else { return completion() }
            cycleReception()
            (item as? CPListItem)?.setText("Reception: \(player.reception.label)")
            (item as? CPListItem)?.setDetailText(player.reception.description)
            completion()
        }
        let stations = radio.stations
        let items = stations.prefix(CPListTemplate.maximumItemCount).enumerated().map { index, station in
            let item = CPListItem(text: station.stationName, detailText: radio.onAir(station)?.line, image: placeholder)
            item.isPlaying = player.isRadio && player.currentSong?.id == station.id
            item.handler = { [weak self] _, completion in
                self?.player.playStation(stations, at: index)
                self?.showNowPlaying()
                completion()
            }
            loadArtwork(station.coverArt, into: item)
            return item
        }
        template.updateSections([CPListSection(items: [reception]), CPListSection(items: Array(items))])
        template.emptyViewTitleVariants = ["No Stations"]

        stationRefresh?.cancel()
        stationRefresh = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled else { return }
                for (station, item) in zip(stations, items) {
                    item.setDetailText(model.radio.onAir(station)?.line)
                    item.isPlaying = player.isRadio && player.currentSong?.id == station.id
                }
            }
        }
    }

    private func cycleReception() {
        let modes = ReceptionMode.allCases
        player.setReception(modes[(player.reception.index + 1) % modes.count])
        updateNowPlayingButtons()
    }

    // MARK: Now Playing

    /// On the radio: a reception button that shows and cycles the mode, and the station list
    /// under Up Next. Shuffle and repeat stay with the system buttons for library playback.
    private func updateNowPlayingButtons() {
        let template = CPNowPlayingTemplate.shared
        if player.isRadio {
            let button = CPNowPlayingImageButton(image: Self.badge(player.reception.shortLabel)) { [weak self] _ in
                self?.cycleReception()
            }
            template.updateNowPlayingButtons([button])
            template.upNextTitle = "Stations"
            template.isUpNextButtonEnabled = true
        } else {
            template.updateNowPlayingButtons([CPNowPlayingShuffleButton { [weak self] _ in self?.player.toggleShuffle() },
                                              CPNowPlayingRepeatButton { [weak self] _ in self?.player.cycleRepeat() }])
            template.upNextTitle = "Up Next"
            template.isUpNextButtonEnabled = !player.upNext.isEmpty
        }
    }

    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        if player.isRadio {
            let template = loadingTemplate(title: "Stations")
            fillStations(template)
            interfaceController?.pushTemplate(template, animated: true, completion: nil)
        } else {
            showUpNext()
        }
    }

    private func showUpNext() {
        guard let currentIndex = player.currentIndex else { return }
        let items = player.upNext.prefix(CPListTemplate.maximumItemCount).enumerated().map { offset, song in
            let item = CPListItem(text: song.title, detailText: song.artistLine, image: placeholder)
            item.handler = { [weak self] _, completion in
                self?.player.jump(to: currentIndex + 1 + offset)
                self?.interfaceController?.popTemplate(animated: true, completion: nil)
                completion()
            }
            loadArtwork(song.coverArt, into: item)
            return item
        }
        let template = CPListTemplate(title: "Up Next", sections: [CPListSection(items: Array(items))])
        interfaceController?.pushTemplate(template, animated: true, completion: nil)
    }

    /// Re-renders the Now Playing buttons whenever the player's mode, reception or queue changes.
    private func observePlayer() {
        withObservationTracking {
            _ = player.mode
            _ = player.reception
            _ = player.upNext.count
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.interfaceController != nil else { return }
                self.updateNowPlayingButtons()
                self.observePlayer()
            }
        }
        updateNowPlayingButtons()
    }

    /// A rounded label such as "FM", sized for a Now Playing button.
    private static func badge(_ text: String) -> UIImage {
        let size = CGSize(width: 44, height: 44)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 9)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 6)
            path.lineWidth = 2
            UIColor.black.setStroke()
            path.stroke()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: text.count > 3 ? 11 : 14, weight: .bold),
                .foregroundColor: UIColor.black,
            ]
            let label = NSAttributedString(string: text, attributes: attributes)
            let labelSize = label.size()
            label.draw(at: CGPoint(x: (size.width - labelSize.width) / 2, y: (size.height - labelSize.height) / 2))
        }
        // Template rendering lets CarPlay color it for light and dark appearances.
        return image.withRenderingMode(.alwaysTemplate)
    }

    // MARK: Drill-down

    private func showArtist(_ artist: Artist) {
        let template = loadingTemplate(title: artist.name)
        interfaceController?.pushTemplate(template, animated: true, completion: nil)
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let client = model.client else { return }
                let albums = (try await client.artist(id: artist.id).album ?? []).sorted { ($0.year ?? 0) > ($1.year ?? 0) }
                template.updateSections([CPListSection(items: albums.map(albumItem))])
            } catch {
                show(error, in: template)
            }
        }
    }

    private func albumItem(_ album: Album) -> CPListItem {
        let item = CPListItem(text: album.name, detailText: album.artistLine, image: placeholder)
        item.accessoryType = .disclosureIndicator
        item.handler = { [weak self] _, completion in
            self?.showAlbum(album)
            completion()
        }
        loadArtwork(album.coverArt, into: item)
        return item
    }

    private func showAlbum(_ album: Album) {
        let template = loadingTemplate(title: album.name)
        interfaceController?.pushTemplate(template, animated: true, completion: nil)
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let client = model.client else { return }
                let loaded = try await client.album(id: album.id)
                let songs = Disc.group(loaded.song ?? [], titles: loaded.discTitles ?? []).flatMap(\.tracks)
                let items = songs.enumerated().map { index, song in
                    let item = CPListItem(
                        text: song.title,
                        detailText: [song.artistLine, song.duration.map { Formatting.duration(Double($0)) }]
                            .compactMap(\.self).joined(separator: " · ")
                    )
                    item.isPlaying = player.currentSong?.id == song.id
                    item.handler = { [weak self] _, completion in
                        self?.player.play(songs, startingAt: index)
                        self?.showNowPlaying()
                        completion()
                    }
                    return item
                }
                template.updateSections([CPListSection(items: items)])
            } catch {
                show(error, in: template)
            }
        }
    }

    private func shuffleAll(completion: @escaping () -> Void) {
        Task {
            defer { completion() }
            guard let songs = try? await model.musicRandomSongs(size: 200), !songs.isEmpty else { return }
            player.play(songs)
            showNowPlaying()
        }
    }

    private func showNowPlaying() {
        guard let interfaceController, !(interfaceController.topTemplate is CPNowPlayingTemplate) else { return }
        interfaceController.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
    }

    // MARK: Helpers

    private var placeholder: UIImage? { UIImage(systemName: "music.note") }

    private func loadingTemplate(title: String, symbol: String? = nil) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        template.emptyViewTitleVariants = ["Loading…"]
        if let symbol { template.tabImage = UIImage(systemName: symbol) }
        return template
    }

    private func show(_ error: any Error, in template: CPListTemplate) {
        template.emptyViewTitleVariants = ["Could Not Load"]
        template.emptyViewSubtitleVariants = [error.localizedDescription]
        template.updateSections([])
    }

    private func loadArtwork(_ coverArt: String?, into item: CPListItem) {
        guard let coverArt else { return }
        if let image = model.images.cached(id: coverArt, size: 300) {
            item.setImage(image)
            return
        }
        Task {
            if let image = await model.images.image(id: coverArt, size: 300) { item.setImage(image) }
        }
    }
}
