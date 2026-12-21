import SwiftUI

struct QueueView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let current = player.currentSong {
                    Section("Now Playing") {
                        TrackRow(song: current, isCurrent: true, showsArtwork: true) {}
                    }
                }
                if let currentIndex = player.currentIndex, !player.upNext.isEmpty {
                    Section("Up Next") {
                        ForEach(Array(player.upNext.enumerated()), id: \.offset) { offset, song in
                            TrackRow(song: song, showsArtwork: true) { player.jump(to: currentIndex + 1 + offset) }
                        }
                        .onDelete { offsets in
                            player.removeFromQueue(at: IndexSet(offsets.map { $0 + currentIndex + 1 }))
                        }
                        .onMove { source, destination in
                            player.moveInQueue(
                                from: IndexSet(source.map { $0 + currentIndex + 1 }),
                                to: destination + currentIndex + 1
                            )
                        }
                    }
                }
            }
            .listStyle(.plain)
            .accessibilityIdentifier("Queue list")
            .overlay {
                if player.upNext.isEmpty {
                    ContentUnavailableView("Nothing up next", systemImage: "list.bullet", description: Text("Use Play Next or Add to Queue on any song or album."))
                }
            }
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear", role: .destructive) { player.clearUpNext() }
                        .disabled(player.upNext.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton().disabled(player.upNext.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
