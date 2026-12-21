import SwiftUI

struct AlbumsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("albums.listType") private var listType: AlbumListType = .newest
    @State private var albums: [Album] = []
    @State private var isLoading = false
    @State private var reachedEnd = false
    @State private var errorMessage: String?

    private static let pageSize = 60

    var body: some View {
        ScrollView {
            AlbumGrid(albums: albums) { album in
                if album.id == albums.last?.id { Task { await loadMore() } }
            }
            .padding(.horizontal)
            if isLoading { ProgressView().padding() }
        }
        .overlay {
            if let errorMessage, albums.isEmpty {
                ContentUnavailableView("Albums could not be loaded", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
            } else if !isLoading, albums.isEmpty {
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
            let page = try await client.albumList(listType, size: Self.pageSize, offset: albums.count, musicFolderId: model.musicFolderID)
            // Random lists repeat, so never page them.
            reachedEnd = page.count < Self.pageSize || listType == .random
            let known = Set(albums.map(\.id))
            albums += page.filter { !known.contains($0.id) }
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
                .onAppear { onAppear(album) }
            }
        }
        .navigationDestination(for: Album.self) { AlbumDetailView(album: $0) }
    }
}
