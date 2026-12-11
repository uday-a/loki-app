import Foundation

/// Master switch for the Writing module (rewrite hotkeys, floating icon,
/// Right ⌥ tap suggestions). Off means none of it runs.
@MainActor
enum WritingModule {
    static let enabledKey = "writing.isEnabled"
    static let suggestionTimeoutKey = "writing.suggestionTimeoutSeconds"
    static let defaultSuggestionTimeout = 10
    static let suggestionTimeoutRange = 1...30

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static func withSuggestionTimeout(
        _ generate: @escaping @MainActor @Sendable () async throws -> String
    ) async throws -> String {
        let saved = UserDefaults.standard.object(forKey: suggestionTimeoutKey) as? Int
        let seconds = saved.flatMap { suggestionTimeoutRange.contains($0) ? $0 : nil } ?? defaultSuggestionTimeout
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await generate() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw WritingSuggestionTimedOut(seconds: seconds)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            try Task.checkCancellation()
            return result
        }
    }
}

struct WritingSuggestionTimedOut: LocalizedError {
    let seconds: Int

    var errorDescription: String? {
        "Suggestion timed out after \(seconds) \(seconds == 1 ? "second" : "seconds"). You can allow more time in Writing settings."
    }
}
