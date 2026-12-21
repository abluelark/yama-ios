import SwiftUI

struct RadioView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player

    private var radio: RadioLibrary { model.radio }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("LIVE").font(.caption.weight(.semibold)).tracking(2.4).foregroundStyle(.tint)
                    Text("Every station is on the air. Tune in and it plays from right now.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ReceptionPicker()

                TimelineView(.periodic(from: .now, by: 5)) { context in
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 22) {
                        ForEach(Array(radio.stations.enumerated()), id: \.element.id) { index, station in
                            StationCard(
                                station: station,
                                onAir: radio.onAir(station, at: context.date),
                                tuned: player.isRadio && player.currentSong?.id == station.id,
                                playing: player.isPlaying
                            ) {
                                tune(index)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
        .overlay {
            if let errorMessage = radio.errorMessage, radio.stations.isEmpty {
                ContentUnavailableView("Stations could not be loaded", systemImage: "wifi.exclamationmark", description: Text(errorMessage))
            } else if radio.isLoading, radio.stations.isEmpty {
                ProgressView()
            } else if radio.stations.isEmpty {
                ContentUnavailableView("No stations", systemImage: "radio")
            }
        }
        .navigationTitle("Radio")
        .refreshable {
            if let client = model.client { await radio.reload(client: client) }
        }
    }

    private func tune(_ index: Int) {
        let station = radio.stations[index]
        if player.isRadio, player.currentSong?.id == station.id, player.isPlaying {
            player.pause()
        } else {
            player.playStation(radio.stations, at: index)
        }
    }
}

struct StationCard: View {
    let station: Song
    let onAir: OnAir?
    let tuned: Bool
    let playing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                CoverArt(id: station.coverArt, cornerRadius: 10)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(tuned ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2)
                    }
                    .overlay(alignment: .topLeading) {
                        if tuned { LiveBadge(playing: playing).padding(8) }
                    }
                Text(station.stationName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(tuned ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                Text(onAir?.line ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tuned && playing ? "Pause \(station.stationName)" : "Tune to \(station.stationName)")
        .accessibilityValue(onAir?.line ?? "")
    }
}

/// A small "live" marker: a pulsing dot while the station plays.
struct LiveBadge: View {
    let playing: Bool
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(playing ? Color.red : Color.secondary)
                .frame(width: 6, height: 6)
                .opacity(playing && pulse ? 0.35 : 1)
                .animation(playing ? .easeInOut(duration: 0.9).repeatForever() : .default, value: pulse)
            Text("LIVE").font(.system(size: 10, weight: .semibold)).tracking(1.4)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 6))
        .onAppear { pulse = true }
    }
}

/// Hi-Fi / FM / AM / Shortwave.
struct ReceptionPicker: View {
    @Environment(Player.self) private var player
    var describes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Reception", selection: Binding(get: { player.reception }, set: { player.setReception($0) })) {
                ForEach(ReceptionMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if describes {
                Text(player.reception.description).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
