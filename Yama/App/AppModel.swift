import Foundation
import Observation

/// App-wide state shared by the phone UI and the CarPlay scene.
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var client: SubsonicClient?
    private(set) var musicFolders: [MusicFolder] = []
    /// nil means all libraries.
    var musicFolderID: String? {
        didSet {
            UserDefaults.standard.set(musicFolderID, forKey: Self.folderKey)
            NotificationCenter.default.post(name: .yamaLibraryChanged, object: nil)
        }
    }

    @ObservationIgnored private(set) lazy var player = Player(model: self)
    @ObservationIgnored let images = ImageCache()

    private static let folderKey = "library.musicFolderID"

    private init() {
        musicFolderID = UserDefaults.standard.string(forKey: Self.folderKey)
        if let config = CredentialStore.load() { client = SubsonicClient(config: config) }
    }

    /// Checks the credentials against the server before saving them.
    func connect(_ config: ServerConfig) async throws {
        let candidate = SubsonicClient(config: config)
        try await candidate.ping()
        try CredentialStore.save(config)
        player.stop()
        images.removeAll()
        musicFolderID = nil
        client = candidate
        await refreshMusicFolders()
        NotificationCenter.default.post(name: .yamaLibraryChanged, object: nil)
    }

    func signOut() {
        player.stop()
        CredentialStore.clear()
        images.removeAll()
        client = nil
        musicFolders = []
        musicFolderID = nil
    }

    func refreshMusicFolders() async {
        guard let client else { return }
        do {
            musicFolders = try await client.musicFolders()
            if let musicFolderID, !musicFolders.contains(where: { $0.id == musicFolderID }) { self.musicFolderID = nil }
        } catch {
            print("Libraries could not be loaded: \(error)")
        }
    }
}

extension Notification.Name {
    /// The server or the selected library changed, so lists need reloading.
    static let yamaLibraryChanged = Notification.Name("YamaLibraryChanged")
}
