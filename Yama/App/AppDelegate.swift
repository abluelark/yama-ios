import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// iOS relaunches Yama in the background to hand over finished downloads.
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == DownloadStore.sessionIdentifier else { return completionHandler() }
        AppModel.shared.downloads.handleBackgroundEvents(completion: completionHandler)
    }
}
