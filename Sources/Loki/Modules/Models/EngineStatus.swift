import Foundation

/// Live on-device model + active-model status shared by the status menu, the
/// sidebar footer, and the Home page. `AppDelegate`'s health timer is the
/// only writer (via `refresh()`); views and menu items just read.
@Observable
@MainActor
public final class EngineStatus {
    public static let shared = EngineStatus()

    /// Whether the active model was loaded and ready at last check.
    public private(set) var isOnline = false
    /// Whether the active model is macOS built-in Apple Intelligence.
    public private(set) var isBuiltInAppleModel = false
    /// The model is unloaded on purpose: Writing and Voice AI polish are off.
    public private(set) var isStoppedByChoice = false
    /// Stopped after a while unused; typing or a rewrite starts it again.
    public private(set) var isAsleep = false
    /// Started and still loading the model (`MLXServerController` sets it).
    public internal(set) var isWaking = false
    /// Display name of the active model (falls back to its identifier).
    public private(set) var activeModelName = "Loading…"

    private init() {}

    public func refresh() async {
        let manager = ModelManager.shared
        if manager.activeModelId == ModelInfo.appleIntelligenceId {
            activeModelName = "Apple Intelligence (On-Device)"
        } else {
            activeModelName = manager.availableModels.first(where: { $0.id == manager.activeModelId })?.name
                ?? manager.activeModelId
        }
        isBuiltInAppleModel = (manager.activeModelId == ModelInfo.appleIntelligenceId)
        isOnline = await MLXClient.shared.isServerReachable()
        isStoppedByChoice = !isOnline && !MLXServerController.shared.isNeeded
        isAsleep = !isOnline && !isBuiltInAppleModel && MLXServerController.shared.isAsleep
    }

    /// Status-menu wording (kept stable; menu and docs reference it).
    public var menuTitle: String {
        if isBuiltInAppleModel {
            return isOnline ? "Engine: Apple Intelligence (On-Device)" : "Engine: Apple Intelligence Unavailable"
        }
        if isStoppedByChoice { return "MLX Engine: Stopped (not needed)" }
        if isWaking { return "MLX Engine: Waking up" }
        if isAsleep { return "MLX Engine: Asleep (starts when you type)" }
        return isOnline ? "MLX Engine: Online (built-in)" : "MLX Engine: Offline"
    }

    /// One-word status for compact UI (sidebar footer).
    public var shortStatus: String { isOnline ? "Online" : "Offline" }

    /// Concise engine/model name for the sidebar footer.
    public var shortModelName: String {
        let id = ModelManager.shared.activeModelId
        switch id {
        case ModelInfo.appleIntelligenceId:
            return "Apple Intelligence"
        case "mlx-community/gemma-4-e2b-it-4bit":
            return "Gemma 4 E2B"
        case "mlx-community/gemma-4-e4b-it-4bit":
            return "Gemma 4 E4B"
        case "mlx-community/gemma-2-2b-it-4bit":
            return "Gemma 2 2B"
        case "mlx-community/Qwen2.5-3B-Instruct-4bit":
            return "Qwen 2.5 3B"
        case "mlx-community/Llama-3.2-3B-Instruct-4bit":
            return "Llama 3.2 3B"
        default:
            return activeModelName
        }
    }

    /// Compact subtitle for the sidebar footer (`Online · On-Device` or `Online · MLX`).
    public var sidebarSubtitle: String {
        guard isOnline else { return "Offline" }
        return isBuiltInAppleModel ? "Online · On-Device" : "Online · MLX"
    }

    /// The engine's state in one word, for compact status labels.
    public var stateWord: String {
        if isWaking { return "Waking" }
        if isOnline { return "Ready" }
        if isAsleep { return "Asleep" }
        return isStoppedByChoice ? "Off" : "Offline"
    }

    /// Offline while something needs it: the only state shown as a problem.
    public var isProblem: Bool { !isOnline && !isStoppedByChoice && !isAsleep && !isWaking }

    /// Metadata of the currently selected catalog model, if found.
    public var activeModelInfo: ModelInfo? {
        let id = ModelManager.shared.activeModelId
        return ModelManager.shared.availableModels.first { $0.id == id }
    }

    /// Compact hardware spec line for the sidebar model card (e.g. "MLX 4-bit · 3.6 GB · ~2.8 GB RAM").
    public var modelSpecLine: String {
        guard let info = activeModelInfo else {
            return "MLX · Local"
        }
        if info.isBuiltInAppleModel {
            return "Neural Engine · 0 GB · On-Device"
        }
        return "MLX 4-bit · \(info.sizeDisplay) · \(info.ramRequired)"
    }

    /// Sentence-case detail for the Models page (no em-dashes, no localhost jargon).
    public var detailText: String {
        if isBuiltInAppleModel {
            return isOnline
                ? "Ready · using built-in macOS Apple Intelligence."
                : "Unavailable · enable Apple Intelligence in System Settings."
        }
        if isStoppedByChoice {
            return "Stopped · not loaded while Writing and Voice cleanup are off. Turning either on starts it."
        }
        if isWaking { return "Waking up · loading the model, ready in a few seconds." }
        if isAsleep {
            let wait = ModelManager.idleTimeoutSpoken(ModelManager.shared.idleTimeout)
            return "Asleep · frees its memory after \(wait) unused and loads again when you start typing."
        }
        guard isOnline else { return "Offline · the model couldn't load. Click Restart Engine above." }
        return "Ready · running the configured model on this Mac."
    }
}
