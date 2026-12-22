import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemoval = false

    var body: some View {
        @Bindable var model = model
        @Bindable var quality = model.streamQuality
        let player = model.player
        Form {
            if let config = model.client?.config {
                Section("Server") {
                    LabeledContent("Address", value: config.baseURL.absoluteString)
                    LabeledContent("Username", value: config.username)
                }
            }
            if model.libraryFolders.count > 1 {
                Section("Library") {
                    Picker("Library", selection: $model.musicFolderID) {
                        Text("All Libraries").tag(String?.none)
                        ForEach(model.libraryFolders) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            Section {
                Picker("Loudness Leveling", selection: Binding(get: { player.leveler.mode }, set: { player.setLoudnessMode($0) })) {
                    ForEach(LoudnessMode.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Playback")
            } footer: {
                Text("\(player.leveler.mode.description) Uses ReplayGain tags from your server, or loudness Yama measures when a song is downloaded or plays through once.")
            }
            Section {
                Picker("On Cellular", selection: $quality.cellularBitRate) {
                    Text("Original").tag(Int?.none)
                    ForEach(StreamQuality.bitRates, id: \.self) { Text("\($0) kbps").tag(Optional($0)) }
                }
            } header: {
                Text("Streaming Quality")
            } footer: {
                Text("Your server converts songs to a smaller size while you are on cellular or a hotspot. Wi-Fi, downloads, and radio always use the original files.")
            }
            Section {
                LabeledContent("Downloaded", value: "\(model.downloads.songs.count) songs")
                LabeledContent("Storage", value: ByteCountFormatter.string(fromByteCount: model.downloads.totalBytes, countStyle: .file))
                if !model.downloads.failed.isEmpty, let client = model.client {
                    Button("Retry \(model.downloads.failed.count) Failed Downloads") { model.downloads.retryFailed(client: client) }
                }
                Button("Remove All Downloads", role: .destructive) { confirmsRemoval = true }
                    .disabled(model.downloads.songs.isEmpty && model.downloads.progress.isEmpty)
            } header: {
                Text("Downloads")
            } footer: {
                Text("Downloads are the original files from your server, and play without a connection.")
            }
            Section {
                Button("Sign Out", role: .destructive) {
                    dismiss()
                    model.signOut()
                }
            }
        }
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .confirmationDialog("Remove all downloads?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) { model.downloads.removeAll() }
        }
    }
}
