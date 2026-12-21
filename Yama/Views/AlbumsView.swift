import SwiftUI

struct AlbumsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("albums.listType") private var listType: AlbumListType = .newest
    /// Everything fetched, stations included; `visible` removes them.
    @State private var albums: [Album] = []
    @State private var isLoading = false
    @State private var reachedEnd = false
    @State private var errorMessage: String?

    private static let pageSize = 60

    /// Filtered when shown, so stations disappear as soon as the radio library has loaded.
    private var visible: [Album] {
        model.filtersStations ? albums.filter { !model.radio.excludes($0) } : albums
    }

    var body: some View {
        ScrollView {
            AlbumGrid(albums: visible) { album in
                if album.id == visible.last?.id { Task { await loadMore() } }
            }
            .padding(.horizontal)
            if isLoading { ProgressView().padding() }
        }
        .overlay {
            if let errorMessage, visible.isEmpty {
                ContentUnavailableView("Albums could not be loaded", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
            } else if !isLoading, visible.isEmpty {
                ContentUnavailableView("No albums", systemImage: "square.stack")
            }
        }
        .navigationTitle(listType.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $listType) {
                        ForEach(AlbumListType.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
            }
        }
        .refreshable { await reload() }
        .task(id: ReloadKey(listType: listType, folder: model.musicFolderID)) { await reload() }
    }

    private struct ReloadKey: Equatable {
        let listType: AlbumListType
        let folder: String?
    }

    private func reload() async {
        albums = []
        reachedEnd = false
        await loadMore()
    }

    private func loadMore() async {
        guard !isLoading, !reachedEnd, let client = model.client else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            // Filter after paging, so a page shortened by removing stations does not end paging.
            // A page of only stations shows nothing new, so keep going until something does.
            let before = visible.count
            while visible.count == before, !reachedEnd {
                let page = try await client.albumList(listType, size: Self.pageSize, offset: albums.count, musicFolderId: model.musicFolderID)
                // Random lists repeat, so never page them.
                reachedEnd = page.count < Self.pageSize || listType == .random
                // Random lists may repeat albums; the offset still counts every fetched album.
                albums += page
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

extension AlbumListType {
    var title: String {
        switch self {
        case .newest: "Recently Added"
        case .recent: "Recently Played"
        case .frequent: "Most Played"
        case .random: "Random"
        case .alphabeticalByName: "By Title"
        case .alphabeticalByArtist: "By Artist"
        }
    }
}

struct AlbumGrid: View {
    let albums: [Album]
    var onAppear: (Album) -> Void = { _ in }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
            ForEach(albums) { album in
                NavigationLink(value: album) {
                    VStack(alignment: .leading, spacing: 6) {
                        CoverArt(id: album.coverArt)
                        Text(album.name).font(.subheadline.weight(.medium)).lineLimit(1)
                        Text(album.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .contextMenu { AlbumMenu(album: album) }
                .onAppear { onAppear(album) }
            }
        }
        .navigationDestination(for: Album.self) { AlbumDetailView(album: $0) }
    }
}
