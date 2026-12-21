import CarPlay
import UIKit

/// The CarPlay interface: a few browsable tabs that lead to album track lists, and the system
/// Now Playing screen, which reads from MPNowPlayingInfoCenter and MPRemoteCommandCenter.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var libraryObserver: (any NSObjectProtocol)?
    private var model: AppModel { .shared }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        libraryObserver = NotificationCenter.default.addObserver(forName: .yamaLibraryChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showRoot() }
        }
        showRoot()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        if let libraryObserver { NotificationCenter.default.removeObserver(libraryObserver) }
        libraryObserver = nil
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
        let tabs = CPTabBarTemplate(templates: [
            albumListTab(.newest, title: "Recent", symbol: "clock", includesShuffle: true),
            albumListTab(.recent, title: "Played", symbol: "play.circle"),
            albumListTab(.frequent, title: "Top", symbol: "star"),
            artistsTab(),
        ])
        interfaceController.setRootTemplate(tabs, animated: false, completion: nil)
    }

    private func albumListTab(_ type: AlbumListType, title: String, symbol: String, includesShuffle: Bool = false) -> CPListTemplate {
        let template = loadingTemplate(title: title, symbol: symbol)
        Task { [weak self] in
            guard let self else { return }
            do {
                guard let client = model.client else { return }
                let limit = min(CPListTemplate.maximumItemCount, 100)
                let albums = try await client.albumList(type, size: limit, musicFolderId: model.musicFolderID)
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
                guard let client = model.client else { return }
                let artists = try await client.artists(musicFolderId: model.musicFolderID)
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
                    item.isPlaying = model.player.currentSong?.id == song.id
                    item.handler = { [weak self] _, completion in
                        self?.model.player.play(songs, startingAt: index)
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
            guard let client = model.client,
                  let songs = try? await client.randomSongs(size: 200, musicFolderId: model.musicFolderID),
                  !songs.isEmpty
            else { return }
            model.player.play(songs)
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
