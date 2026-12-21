import SwiftUI

/// A status line that goes away by itself ("Moved 3 items to Trash").
enum FeedbackMessage {
    /// Call from the message's `didSet`. Five seconds later `clear` gets the
    /// message that was set; it clears only if that one is still showing.
    @MainActor
    static func clearLater(_ message: String?, replacing task: Task<Void, Never>?,
                           clear: @escaping @MainActor (String) -> Void) -> Task<Void, Never>? {
        task?.cancel()
        guard let message else { return nil }
        return Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(UI.Motion.quick) { clear(message) }
        }
    }
}
