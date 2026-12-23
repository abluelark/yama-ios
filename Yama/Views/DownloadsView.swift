import SwiftUI

struct DownloadsView: View {
    @Environment(AppModel.self) private var model

    private var downloads: DownloadStore { model.downloads }

    var body: some View {
        ScrollView {
            AlbumGrid(albums: downloads.albumList.map(\.album)).padding(.horizontal)
        }
        .overlay {
            if downloads.albumList.isEmpty {
                ContentUnavailableView(
                    "No downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Download albums or songs to play them without a connection.")
                )
            }
        }
        .navigationTitle("Downloads")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { model.player.play(allSongs) } label: { Label("Play All", systemImage: "play") }
                    Button { model.player.shuffle(allSongs) } label: { Label("Shuffle All", systemImage: "shuffle") }
                } label: {
                    MoreIcon().accessibilityLabel("More")
                }
                .disabled(allSongs.isEmpty)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !downloads.songs.isEmpty {
                Text("\(downloads.songs.count) songs · \(ByteCountFormatter.string(fromByteCount: downloads.totalBytes, countStyle: .file))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 8)
            }
        }
    }

    private var allSongs: [Song] { downloads.albumList.flatMap { downloads.downloadedSongs(of: $0.id) } }
}

/// Download, progress, and remove for a set of songs, as a toolbar button.
struct DownloadButton: View {
    @Environment(AppModel.self) private var model
    let songs: [Song]
    let album: Album?

    var body: some View {
        let state = model.downloads.state(of: songs)
        Button {
            switch state {
            case .downloaded: model.downloads.remove(songs.map(\.id))
            case .downloading: model.downloads.remove(songs.filter { !model.downloads.isDownloaded($0.id) }.map(\.id))
            default:
                if let client = model.client { model.downloads.download(songs, of: album, client: client) }
            }
        } label: {
            DownloadStateIcon(state: state)
        }
        .disabled(songs.isEmpty)
        .accessibilityLabel(label(for: state))
    }

    private func label(for state: DownloadStore.State) -> String {
        switch state {
        case .downloaded: "Remove Download"
        case .downloading: "Stop Downloading"
        case .failed: "Retry Download"
        default: "Download"
        }
    }
}

struct DownloadStateIcon: View {
    let state: DownloadStore.State

    var body: some View {
        switch state {
        case .downloaded:
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
        case .downloading(let fraction):
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 2.5)
                Circle().trim(from: 0, to: max(fraction, 0.03)).stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                RoundedRectangle(cornerRadius: 1.5).fill(.tint).frame(width: 6, height: 6)
            }
            .frame(width: 20, height: 20)
        case .queued:
            ProgressView().controlSize(.small)
        case .failed:
            Image(systemName: "exclamationmark.arrow.circlepath").foregroundStyle(.red)
        case .none:
            Image(systemName: "arrow.down.circle")
        }
    }
}

/// Settings, from a gear in each tab's navigation bar.
struct SettingsButton: View {
    @State private var showsSettings = false

    var body: some View {
        Button { showsSettings = true } label: { Image(systemName: "gearshape") }
            .accessibilityLabel("Settings")
            .sheet(isPresented: $showsSettings) {
                NavigationStack { SettingsView() }
            }
    }
}
