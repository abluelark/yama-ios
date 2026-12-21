import SwiftUI

struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server address", text: $address, prompt: Text("http://192.168.1.10:4747"))
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Server address")
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Username")
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .accessibilityLabel("Password")
                } footer: {
                    Text("Yama works with gonic and other Subsonic or OpenSubsonic servers.")
                }

                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red) }
                }

                Section {
                    Button {
                        Task { await connect() }
                    } label: {
                        HStack {
                            Text("Connect")
                            Spacer()
                            if isConnecting { ProgressView() }
                        }
                    }
                    .disabled(isConnecting || address.isEmpty || username.isEmpty || password.isEmpty)
                }
            }
            .navigationTitle("Yama")
            .onSubmit { Task { await connect() } }
        }
    }

    private func connect() async {
        guard !isConnecting else { return }
        guard let url = ServerConfig.normalizedURL(from: address) else {
            errorMessage = "Enter a server address such as http://192.168.1.10:4747."
            return
        }
        isConnecting = true
        errorMessage = nil
        defer { isConnecting = false }
        do {
            try await model.connect(ServerConfig(baseURL: url, username: username, password: password))
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
