import Foundation

/// Live radio: every station is on the air all the time. A station's position is derived from
/// the clock, so tuning away and back finds it where it would be had it kept playing, and every
/// device, including the web player, hears the same moment. Keep in step with `live.ts`.
nonisolated enum LiveClock {
    /// Positions closer than this to live are left alone instead of seeking.
    static let tolerance: Double = 2

    /// FNV-1a over UTF-16 code units, like JavaScript's charCodeAt, so the offset matches the web.
    static func hash(_ text: String) -> UInt32 {
        var value: UInt32 = 0x811C_9DC5
        for unit in text.utf16 {
            value ^= UInt32(unit)
            value = value &* 0x0100_0193
        }
        return value
    }

    /// Seconds into the station's file that are on air at `now`.
    ///
    /// The loop length is the duration in whole seconds, the precision the server reports, so
    /// every caller computes the same position. Even a fraction of a second of difference in the
    /// loop length would put two callers at unrelated positions after billions of seconds.
    static func position(stationKey: String, duration: Double, now: Date = .now) -> Double {
        position(stationKey: stationKey, duration: duration, milliseconds: Int64((now.timeIntervalSince1970 * 1000).rounded(.down)))
    }

    /// `milliseconds` since the Unix epoch, like JavaScript's Date.now().
    static func position(stationKey: String, duration: Double, milliseconds: Int64) -> Double {
        let period = Int64(duration.rounded(.down))
        guard period > 0 else { return 0 }
        let offset = Int64(hash(stationKey)) % period
        let seconds = ((milliseconds / 1000) % period + offset) % period
        return Double(seconds) + Double(milliseconds % 1000) / 1000
    }
}
