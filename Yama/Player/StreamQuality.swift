import Foundation
import Network
import Observation

/// Whether to stream original files or smaller ones made by the server, by connection.
@Observable
final class StreamQuality {
    /// kbit/s on cellular and other metered connections; nil streams the original files.
    var cellularBitRate: Int? {
        didSet { UserDefaults.standard.set(cellularBitRate ?? 0, forKey: Self.key) }
    }
    private(set) var isMetered = false

    static let bitRates = [256, 192, 128]
    private static let key = "stream.cellularBitRate"
    @ObservationIgnored private let monitor = NWPathMonitor()

    init() {
        let saved = UserDefaults.standard.integer(forKey: Self.key)
        cellularBitRate = saved > 0 ? saved : nil
        #if DEBUG
        // The Simulator has no cellular connection.
        if ProcessInfo.processInfo.arguments.contains("-assumeCellular") {
            isMetered = true
            return
        }
        #endif
        monitor.pathUpdateHandler = { [weak self] path in
            let metered = path.isExpensive
            Task { @MainActor in self?.isMetered = metered }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    /// The bit rate to ask the server for, or nil to stream the original.
    func bitRate(for song: Song) -> Int? {
        guard isMetered, let cellularBitRate else { return nil }
        if let original = song.bitRate, original <= cellularBitRate { return nil }
        return cellularBitRate
    }
}
