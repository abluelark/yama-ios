import Foundation

/// What a station broadcasts over one stretch of its file.
nonisolated enum GuideKind: String, Sendable {
    case song, ad, news, talk, jingle, other

    var label: String {
        switch self {
        case .song: "Music"
        case .ad: "Commercial break"
        case .news: "News"
        case .jingle: "Station ID"
        case .talk, .other: "On the air"
        }
    }
}

nonisolated struct GuideItem: Hashable, Sendable {
    /// Seconds from the start of the station's file.
    let start: Double
    let kind: GuideKind
    var artist: String?
    var title: String?

    /// "Artist - Title" for a song, the title alone without an artist, or nil for a break.
    var line: String? {
        guard let title else { return nil }
        return [artist, title].compactMap(\.self).joined(separator: " - ")
    }
}

/// A station's running order, embedded in its lyrics tag as one line per item:
/// `H:MM:SS.s <TAB> kind <TAB> artist <TAB> title`. Shared with the web player.
nonisolated enum RadioGuide {
    /// The server trims each line, so trailing empty fields may be missing. Lines in any other
    /// format are ignored, so ordinary lyrics yield no guide.
    static func parse(_ lyrics: [StructuredLyrics]) -> [GuideItem] {
        let pattern = /^(\d+):(\d{2}):(\d{2}(?:\.\d+)?)\t([^\t]*)(?:\t([^\t]*))?(?:\t([^\t]*))?$/
        for entry in lyrics where !entry.synced {
            var items: [GuideItem] = []
            for line in entry.line ?? [] {
                let text = line.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let match = text.wholeMatch(of: pattern),
                      let hours = Double(match.1), let minutes = Double(match.2), let seconds = Double(match.3)
                else { continue }
                items.append(GuideItem(
                    start: hours * 3600 + minutes * 60 + seconds,
                    kind: GuideKind(rawValue: String(match.4)) ?? .other,
                    artist: nonEmpty(match.5),
                    title: nonEmpty(match.6)
                ))
            }
            if !items.isEmpty { return items.sorted { $0.start < $1.start } }
        }
        return []
    }

    private static func nonEmpty(_ text: Substring?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Index of the item on air at `position` seconds, or nil before the first item.
    static func index(in guide: [GuideItem], at position: Double) -> Int? {
        var low = 0
        var high = guide.count - 1
        var found: Int?
        while low <= high {
            let middle = (low + high) / 2
            if guide[middle].start <= position {
                found = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return found
    }

    /// The next song after `index` (breaks are skipped), wrapping around the end of the file.
    static func nextSong(in guide: [GuideItem], after index: Int) -> GuideItem? {
        guard !guide.isEmpty else { return nil }
        for step in 1...guide.count {
            let item = guide[(index + step) % guide.count]
            if item.kind == .song, item.title != nil { return item }
        }
        return nil
    }

    /// What to show for an item: its own title, or a label for breaks that have none.
    static func describe(_ item: GuideItem?, stationName: String) -> (title: String, subtitle: String) {
        guard let item else { return (stationName, "Live") }
        if let title = item.title { return (title, item.artist ?? stationName) }
        return (item.kind.label, stationName)
    }
}

/// What a station is broadcasting at one moment.
nonisolated struct OnAir: Hashable, Sendable {
    var item: GuideItem?
    var title: String
    var subtitle: String
    /// Seconds into the current item, and its length (until the next item starts).
    var elapsed: Double
    var length: Double
    var upNext: GuideItem?

    init(guide: [GuideItem], position: Double, duration: Double, stationName: String) {
        let index = RadioGuide.index(in: guide, at: position)
        let item = index.map { guide[$0] }
        let end = index.flatMap { $0 + 1 < guide.count ? guide[$0 + 1].start : nil } ?? duration
        let described = RadioGuide.describe(item, stationName: stationName)
        self.item = item
        title = described.title
        subtitle = described.subtitle
        elapsed = item.map { max(0, position - $0.start) } ?? 0
        length = item.map { max(0, end - $0.start) } ?? 0
        upNext = index.flatMap { RadioGuide.nextSong(in: guide, after: $0) }
    }

    /// "Artist - Title" for a song, otherwise the break's label.
    var line: String { item?.line ?? title }
}
