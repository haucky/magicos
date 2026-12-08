import Foundation

/// Scores a single query word against a single text. nil = no match.
///
/// Tiers:
///  - 1.25 the whole text equals the word (app "Notes" for "notes")
///  - 1.0  exact match of a whole token (e.g. "magicos" in "~/CODE/magicos")
///  - 0.9  prefix of a token
///  - 0.8  initials ("vsc" → "Visual Studio Code")
///  - 0.7  substring anywhere
///  - 0.15...0.5 subsequence ("mgcs" → "magicos"), lower the more spread out
public enum FuzzyMatcher {
    public struct Match: Equatable, Sendable {
        public var score: Double
        public var kind: Kind
        public enum Kind: String, Sendable { case full, exact, prefix, initials, substring, fuzzy }
    }

    public static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static let separators = CharacterSet.alphanumerics.inverted

    /// First letter of each word, also splitting camelCase ("GoogleChrome" → "GC").
    static func initialsOf(_ text: String) -> [Character] {
        var out: [Character] = []
        var prev: Character?
        for ch in text {
            let isAlnum = ch.isLetter || ch.isNumber
            let startsWord = isAlnum && (prev == nil || !(prev!.isLetter || prev!.isNumber)
                                         || (ch.isUppercase && prev!.isLowercase))
            if startsWord { out.append(ch) }
            prev = ch
        }
        return out
    }

    public static func match(word: String, in text: String) -> Match? {
        let w = normalize(word)
        let t = normalize(text)
        guard !w.isEmpty, !t.isEmpty else { return nil }

        // The whole field is the word ("notes" → app "Notes"): best possible match.
        if t.trimmingCharacters(in: .whitespaces) == w { return Match(score: 1.25, kind: .full) }

        if t.contains(w) {
            let tokens = t.components(separatedBy: separators).filter { !$0.isEmpty }
            if tokens.contains(w) { return Match(score: 1.0, kind: .exact) }
            if tokens.contains(where: { $0.hasPrefix(w) }) { return Match(score: 0.9, kind: .prefix) }
            return Match(score: 0.7, kind: .substring)
        }

        // Initials: "vsc" → "Visual Studio Code", "gc" → "GoogleChrome".
        if w.count >= 2 {
            let initials = String(initialsOf(text))
            if normalize(initials).hasPrefix(w) { return Match(score: 0.8, kind: .initials) }
        }

        // Subsequence: every char of w appears in order in t.
        guard w.count >= 2 else { return nil }
        let tc = Array(t), wc = Array(w)
        var ti = 0, first = -1, last = -1
        for ch in wc {
            while ti < tc.count && tc[ti] != ch { ti += 1 }
            guard ti < tc.count else { return nil }
            if first < 0 { first = ti }
            last = ti
            ti += 1
        }
        let span = Double(last - first + 1)
        let density = Double(wc.count) / span // 1.0 = contiguous
        // Very spread-out matches are noise.
        guard density >= 0.3 else { return nil }
        return Match(score: 0.15 + 0.35 * density, kind: .fuzzy)
    }
}
