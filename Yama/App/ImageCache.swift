import UIKit

/// Cover art keyed by cover ID and size. Subsonic URLs carry a fresh salt on every request,
/// so URLCache would never hit; this cache keys on what the image is instead.
final class ImageCache {
    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    init() {
        cache.countLimit = 400
    }

    func cached(id: String, size: Int) -> UIImage? {
        cache.object(forKey: Self.key(id, size) as NSString)
    }

    func image(id: String, size: Int) async -> UIImage? {
        let key = Self.key(id, size)
        if let image = cache.object(forKey: key as NSString) { return image }
        if let task = inFlight[key] { return await task.value }
        guard let client = AppModel.shared.client else { return nil }

        let url = client.coverArtURL(id: id, size: size)
        let task = Task<UIImage?, Never> {
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            return await Self.decode(data)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image { cache.setObject(image, forKey: key as NSString) }
        return image
    }

    func removeAll() {
        cache.removeAllObjects()
        inFlight.removeAll()
    }

    private static func key(_ id: String, _ size: Int) -> String { "\(id)@\(size)" }

    /// Decodes off the main thread so scrolling stays smooth.
    @concurrent private nonisolated static func decode(_ data: Data) async -> UIImage? {
        UIImage(data: data)?.preparingForDisplay()
    }
}
