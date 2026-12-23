import Foundation

nonisolated enum Formatting {
    /// 0:05, 3:07, 1:02:03
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let (hours, minutes, secs) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    static func songCount(_ count: Int) -> String { count == 1 ? "1 song" : "\(count) songs" }
}
