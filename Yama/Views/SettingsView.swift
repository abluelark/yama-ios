import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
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
                Button("Sign Out", role: .destructive) { model.signOut() }
            }
        }
        .navigationTitle("Settings")
    }
}
