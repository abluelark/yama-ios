import SwiftUI

struct MiniPlayer: View {
    @Environment(Player.self) private var player

    var body: some View {
        if let song = player.currentSong {
            HStack(spacing: 10) {
                CoverArt(id: song.coverArt, size: 100, cornerRadius: 6).frame(width: 32)
                VStack(alignment: .leading, spacing: 0) {
                    Text(player.onAir?.title ?? song.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(player.isRadio ? song.stationName : song.artistLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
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
                .accessibilityLabel(player.isRadio ? "Next station" : "Next")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
        }
    }
}

struct NowPlayingView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var scrubPosition: Double?
    @State private var showsQueue = false

    var body: some View {
        VStack(spacing: 24) {
            Text(player.isRadio ? "ON THE RADIO" : "NOW PLAYING")
                .font(.caption2.weight(.semibold))
                .tracking(2.4)
                .foregroundStyle(.secondary)
                .padding(.top, 20)

            if let song = player.currentSong {
                // Station logos are small, so they are shown smaller than album artwork.
                CoverArt(id: song.coverArt, size: 600, cornerRadius: 14)
                    .frame(maxWidth: player.isRadio ? 240 : .infinity)
                    .shadow(radius: 24, y: 8)
                    .padding(.horizontal, 8)

                if let onAir = player.onAir {
                    StationDetails(station: song, onAir: onAir)
                } else {
                    SongDetails(song: song, scrubPosition: $scrubPosition)
                }

                TransportControls()

                if let errorMessage = player.errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }
            }
            Spacer(minLength: 0)

            HStack {
                AirPlayButton().frame(width: 44, height: 44)
                Spacer()
                if !player.isRadio, let song = player.currentSong {
                    FavoriteButton(item: .song(song)).labelStyle(.iconOnly).font(.title3).frame(width: 44, height: 44)
                        .foregroundStyle(model.favorites.contains(.song(song)) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    Spacer()
                    Button { showsQueue = true } label: {
                        Image(systemName: "list.bullet").font(.title3).frame(width: 44, height: 44)
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Queue")
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("Now Playing")
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showsQueue) { QueueView() }
    }
}

private struct SongDetails: View {
    @Environment(Player.self) private var player
    let song: Song
    @Binding var scrubPosition: Double?

    var body: some View {
        VStack(spacing: 20) {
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
                    // Rounded, to match the server's whole-second lengths in track lists.
                    Text(Formatting.duration(player.duration.rounded()))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// The radio half of Now Playing: what is on air, how far into it, the next song, and reception.
private struct StationDetails: View {
    @Environment(Player.self) private var player
    let station: Song
    let onAir: OnAir

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                LiveBadge(playing: player.isPlaying)
                Text(station.stationName).font(.footnote.weight(.medium)).foregroundStyle(.tint).lineLimit(1)
            }
            VStack(spacing: 4) {
                Text(onAir.title).font(.title2.bold()).lineLimit(2).multilineTextAlignment(.center)
                // During a break the subtitle is the station name, already shown above.
                if onAir.subtitle != station.stationName {
                    Text(onAir.subtitle).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            VStack(spacing: 4) {
                ProgressView(value: onAir.length > 0 ? min(onAir.elapsed / onAir.length, 1) : 0)
                    .accessibilityLabel("Progress of what is on air")
                HStack {
                    Text(Formatting.duration(onAir.elapsed))
                    Spacer()
                    if onAir.length > 0 { Text(Formatting.duration(onAir.length)) }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Text("UP NEXT").font(.caption2.weight(.semibold)).tracking(1.4).foregroundStyle(.tertiary)
                Text(onAir.upNext?.line ?? "Stay tuned").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            ReceptionPicker(describes: true)
        }
    }
}

/// Keeps the same number of equally sized buttons on each side so Play stays centered. Radio has
/// no shuffle or repeat, and previous/next change station.
private struct TransportControls: View {
    @Environment(Player.self) private var player

    var body: some View {
        HStack {
            toggle("shuffle", active: player.shuffleEnabled, label: "Shuffle") { player.toggleShuffle() }
                .opacity(player.isRadio ? 0 : 1)
                .disabled(player.isRadio)
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                .accessibilityLabel(player.isRadio ? "Previous station" : "Previous")
            Spacer()
            Button { player.togglePlayPause() } label: {
                ZStack {
                    Circle().fill(.tint).frame(width: 68, height: 68)
                    if player.isLoading && player.isPlaying {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(.black)
                    }
                }
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                .disabled(!player.hasNext)
                .accessibilityLabel(player.isRadio ? "Next station" : "Next")
            Spacer()
            toggle(player.repeatMode == .one ? "repeat.1" : "repeat", active: player.repeatMode != .off, label: "Repeat") {
                player.cycleRepeat()
            }
            .accessibilityValue(player.repeatMode.rawValue)
            .opacity(player.isRadio ? 0 : 1)
            .disabled(player.isRadio)
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ symbol: String, active: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 40, height: 40)
                .background(active ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear), in: .circle)
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
