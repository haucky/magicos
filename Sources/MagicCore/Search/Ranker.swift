import Foundation

/// Parsed launcher query: optional app filter prefix + words.
public struct WindowQuery: Equatable, Sendable {
    public var app: WindowApp?
    public var words: [String]

    public init(app: WindowApp? = nil, words: [String]) {
        self.app = app
        self.words = words
    }

    /// `t foo` → Terminal only, `f foo` → Finder only. A lone `t`/`f` lists all windows of that app.
    public static func parse(_ raw: String) -> WindowQuery {
        var words = raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var app: WindowApp?
        switch words.first?.lowercased() {
        case "t": app = .terminal
        case "f": app = .finder
        default: break
        }
        if app != nil { words.removeFirst() }
        return WindowQuery(app: app, words: words)
    }
}

public struct RankedEntry: Sendable {
    public var entry: WindowEntry
    public var score: Double
    /// Human-readable reasons, one per contribution.
    public var reasons: [String]
}

public struct Ranker: Sendable {
    /// Recency bonus for the most recently used window; the n-th most recent gets weight / n.
    public var recencyWeight: Double = 1.0

    public init() {}

    public func rank(_ entries: [WindowEntry], query raw: String, now: Date = Date()) -> [RankedEntry] {
        rank(entries, query: WindowQuery.parse(raw), now: now)
    }

    public func rank(_ entries: [WindowEntry], query: WindowQuery, now: Date = Date()) -> [RankedEntry] {
        let order = Self.recencyOrder(entries)
        var out: [RankedEntry] = []
        for entry in entries {
            if let app = query.app, entry.app != app { continue }
            guard var r = score(entry, words: query.words) else { continue }
            let (bonus, why) = recency(entry, rank: order[entry.id] ?? entries.count, now: now)
            r.score += bonus
            r.reasons.append(why)
            out.append(r)
        }
        return out.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return (order[$0.entry.id] ?? 0) < (order[$1.entry.id] ?? 0)
        }
    }

    /// Rank by last use (focus history), windows never seen by the tracker after that by z-order.
    /// Rank-based instead of time-based so a window used 3 days ago still beats one never used.
    static func recencyOrder(_ entries: [WindowEntry]) -> [String: Int] {
        let sorted = entries.sorted { a, b in
            switch (a.lastUsed, b.lastUsed) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.zOrder < b.zOrder
            }
        }
        var order: [String: Int] = [:]
        for (i, e) in sorted.enumerated() where order[e.id] == nil { order[e.id] = i }
        return order
    }

    /// Every word must match at least one field; per word the best weighted field counts.
    func score(_ entry: WindowEntry, words: [String]) -> RankedEntry? {
        guard let (s, reasons) = score(fields: entry.fields, words: words) else { return nil }
        return RankedEntry(entry: entry, score: s, reasons: reasons)
    }

    /// Text-match part of the score. nil if any word matches no field.
    public func score(fields: [SearchField], words: [String]) -> (Double, [String])? {
        var total = 0.0
        var reasons: [String] = []
        for word in words {
            var best: (score: Double, field: SearchField, kind: FuzzyMatcher.Match.Kind)?
            for field in fields {
                guard let m = FuzzyMatcher.match(word: word, in: field.value) else { continue }
                let s = m.score * field.weight
                if best == nil || s > best!.score { best = (s, field, m.kind) }
            }
            guard let b = best else { return nil }
            total += b.score
            reasons.append(String(format: "\"%@\" %@ in %@ ×%.1f = %.2f",
                                  word, b.kind.rawValue, b.field.name, b.field.weight, b.score))
        }
        return (total, reasons)
    }

    func recency(_ entry: WindowEntry, rank: Int, now: Date) -> (Double, String) {
        let bonus = recencyWeight / Double(1 + rank)
        if let last = entry.lastUsed {
            let age = max(0, now.timeIntervalSince(last))
            return (bonus, String(format: "recency #%d (vor %@) = %.2f", rank + 1, Self.formatAge(age), bonus))
        }
        return (bonus, String(format: "recency #%d (z-order, nie fokussiert) = %.2f", rank + 1, bonus))
    }

    static func formatAge(_ s: TimeInterval) -> String {
        if s < 60 { return "\(Int(s))s" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        return "\(Int(s / 86400))d"
    }
}
