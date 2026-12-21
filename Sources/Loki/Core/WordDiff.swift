import AppKit
import SwiftUI

/// Word- and punctuation-level LCS diffing between original and rewritten text.
/// Strikes through ONLY deleted/replaced tokens in the original string and
/// highlights ONLY added/updated tokens in the rewritten string.
public enum WordDiff {
    public struct Segment: Equatable, Sendable {
        public let text: String
        public let isChanged: Bool

        public init(text: String, isChanged: Bool) {
            self.text = text
            self.isChanged = isChanged
        }
    }

    private enum TokenKind {
        case word
        case whitespace
        case punctuation
    }

    private struct Token {
        let text: String
        let kind: TokenKind
    }

    private static func tokenize(_ input: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var currentKind: TokenKind?

        func kind(of ch: Character) -> TokenKind {
            if ch.isWhitespace { return .whitespace }
            if ch.isLetter || ch.isNumber || ch == "'" || ch == "’" { return .word }
            return .punctuation
        }

        for ch in input {
            let k = kind(of: ch)
            if k == .punctuation {
                if let ck = currentKind, !current.isEmpty {
                    tokens.append(Token(text: current, kind: ck))
                    current = ""
                    currentKind = nil
                }
                tokens.append(Token(text: String(ch), kind: .punctuation))
            } else if k == currentKind {
                current.append(ch)
            } else {
                if let ck = currentKind, !current.isEmpty {
                    tokens.append(Token(text: current, kind: ck))
                }
                current = String(ch)
                currentKind = k
            }
        }
        if let ck = currentKind, !current.isEmpty {
            tokens.append(Token(text: current, kind: ck))
        }
        return tokens
    }

    private struct DiffCacheKey: Hashable, Sendable {
        let original: String
        let corrected: String
    }

    private final class DiffCacheStorage: @unchecked Sendable {
        static let shared = DiffCacheStorage()
        private let lock = NSLock()
        private var map: [DiffCacheKey: (original: [Segment], corrected: [Segment])] = [:]
        private var order: [DiffCacheKey] = []
        private let capacity = 256

        func get(_ key: DiffCacheKey) -> (original: [Segment], corrected: [Segment])? {
            lock.lock()
            defer { lock.unlock() }
            return map[key]
        }

        func set(_ value: (original: [Segment], corrected: [Segment]), for key: DiffCacheKey) {
            lock.lock()
            defer { lock.unlock() }
            if map[key] == nil {
                if order.count >= capacity, let oldest = order.first {
                    order.removeFirst()
                    map.removeValue(forKey: oldest)
                }
                order.append(key)
            }
            map[key] = value
        }
    }

    /// Computes diff segments for `(original, corrected)` using token-level LCS.
    public static func diff(original: String, corrected: String) -> (original: [Segment], corrected: [Segment]) {
        let cacheKey = DiffCacheKey(original: original, corrected: corrected)
        if let cached = DiffCacheStorage.shared.get(cacheKey) {
            return cached
        }

        let origTokens = tokenize(original)
        let corrTokens = tokenize(corrected)

        let origNonWS = origTokens.enumerated().filter { $0.element.kind != .whitespace }
        let corrNonWS = corrTokens.enumerated().filter { $0.element.kind != .whitespace }

        let m = origNonWS.count
        let n = corrNonWS.count

        // Guard against pathological inputs (> 500 tokens): fall back to whole-string diff
        if m > 500 || n > 500 {
            let changed = original.trimmingCharacters(in: .whitespacesAndNewlines) != corrected.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = (
                original: [Segment(text: original, isChanged: changed)],
                corrected: [Segment(text: corrected, isChanged: changed)]
            )
            DiffCacheStorage.shared.set(fallback, for: cacheKey)
            return fallback
        }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if origNonWS[i].element.text == corrNonWS[j].element.text {
                        dp[i][j] = 1 + dp[i + 1][j + 1]
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        var keptOrigIndices = Set<Int>()
        var keptCorrIndices = Set<Int>()
        var i = 0
        var j = 0
        while i < m && j < n {
            if origNonWS[i].element.text == corrNonWS[j].element.text {
                keptOrigIndices.insert(origNonWS[i].offset)
                keptCorrIndices.insert(corrNonWS[j].offset)
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }

        func coalesce(_ tokens: [Token], kept: Set<Int>) -> [Segment] {
            var segments: [Segment] = []
            for (idx, tok) in tokens.enumerated() {
                let changed: Bool
                if tok.kind == .whitespace {
                    changed = false
                } else {
                    changed = !kept.contains(idx)
                }
                if let last = segments.last, last.isChanged == changed {
                    segments[segments.count - 1] = Segment(text: last.text + tok.text, isChanged: changed)
                } else {
                    segments.append(Segment(text: tok.text, isChanged: changed))
                }
            }
            return segments
        }

        let computed = (
            original: coalesce(origTokens, kept: keptOrigIndices),
            corrected: coalesce(corrTokens, kept: keptCorrIndices)
        )
        DiffCacheStorage.shared.set(computed, for: cacheKey)
        return computed
    }

    /// Renders `original` with ONLY the removed/changed words struck through in red.
    public static func originalDiffAttributed(original: String, corrected: String, fontSize: CGFloat = 12) -> AttributedString {
        let segments = diff(original: original, corrected: corrected).original
        var result = AttributedString()
        for seg in segments {
            var part = AttributedString(seg.text)
            part.font = .system(size: fontSize, weight: seg.isChanged ? .medium : .regular)
            if seg.isChanged {
                part.foregroundColor = UI.diffRemoved
                part.strikethroughStyle = Text.LineStyle(pattern: .solid, color: UI.diffRemoved)
            } else {
                part.foregroundColor = UI.textSecondary
            }
            result.append(part)
        }
        return result
    }

    /// Renders `corrected` with ONLY the added/updated/fixed words highlighted in bold azure.
    public static func correctedDiffAttributed(original: String, corrected: String, fontSize: CGFloat = 12.5) -> AttributedString {
        let segments = diff(original: original, corrected: corrected).corrected
        var result = AttributedString()
        for seg in segments {
            var part = AttributedString(seg.text)
            if seg.isChanged {
                part.font = .system(size: fontSize, weight: .bold)
                part.foregroundColor = UI.diffAdded
                part.backgroundColor = UI.accent.opacity(0.18)
            } else {
                part.font = .system(size: fontSize, weight: .medium)
                part.foregroundColor = UI.textPrimary
            }
            result.append(part)
        }
        return result
    }
}
