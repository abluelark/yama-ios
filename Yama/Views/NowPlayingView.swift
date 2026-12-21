import SwiftUI

struct MiniPlayer: View {
    @Environment(Player.self) private var player

    var body: some View {
        if let song = player.currentSong {
            HStack(spacing: 10) {
                CoverArt(id: song.coverArt, size: 100, cornerRadius: 6).frame(width: 32)
                VStack(alignment: .leading, spacing: 0) {
                    Text(song.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(song.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 32, height: 32)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Button { player.next() } label: {
                    Image(systemName: "forward.fill").frame(width: 32, height: 32)
                }
                .disabled(!player.hasNext)
                .accessibilityLabel("Next")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
        }
    }
}

struct NowPlayingView: View {
    @Environment(Player.self) private var player
    @State private var scrubPosition: Double?

    var body: some View {
        VStack(spacing: 28) {
            Capsule().fill(.tertiary).frame(width: 36, height: 5).padding(.top, 8)
            if let song = player.currentSong {
                CoverArt(id: song.coverArt, size: 600, cornerRadius: 14)
                    .shadow(radius: 24, y: 8)
                    .padding(.horizontal, 8)

                VStack(spacing: 4) {
                    Text(song.title).font(.title2.bold()).lineLimit(2).multilineTextAlignment(.center)
                    Text(song.artistLine).font(.title3).foregroundStyle(.tint).lineLimit(1)
                    if let album = song.album { Text(album).foregroundStyle(.secondary).lineLimit(1) }
                }

                VStack(spacing: 4) {
                    Slider(
                        value: Binding(get: { scrubPosition ?? player.position }, set: { scrubPosition = $0 }),
                        in: 0...max(player.duration, 1)
                    ) { editing in
                        if !editing, let scrubPosition {
                            player.seek(to: scrubPosition)
                            self.scrubPosition = nil
                        }
                    }
                    HStack {
                        Text(Formatting.duration(scrubPosition ?? player.position))
                        Spacer()
                        Text(Formatting.duration(player.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                HStack(spacing: 48) {
                    Button { player.previous() } label: { Image(systemName: "backward.fill") }
                        .accessibilityLabel("Previous")
                    Button { player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 44))
                    }
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    Button { player.next() } label: { Image(systemName: "forward.fill") }
                        .disabled(!player.hasNext)
                        .accessibilityLabel("Next")
                }
                .font(.title)
                .buttonStyle(.plain)

                if let errorMessage = player.errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .presentationDragIndicator(.hidden)
    }
}
