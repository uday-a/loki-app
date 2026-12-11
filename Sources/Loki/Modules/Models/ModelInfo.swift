import Foundation

public struct ModelInfo: Identifiable, Sendable, Equatable {
    public static let appleIntelligenceId = "apple/foundation-model-on-device"

    public let id: String
    public let name: String
    public let badge: String?
    public let description: String
    public let sizeDisplay: String
    public let ramRequired: String
    public let hfRepo: String

    public var isBuiltInAppleModel: Bool {
        id == Self.appleIntelligenceId
    }

    public static let catalog: [ModelInfo] = [
        ModelInfo(
            id: appleIntelligenceId,
            name: "Apple Intelligence (On-Device)",
            badge: "Built-in",
            description: "Built into macOS. No download and no server; used when no Gemma model is active.",
            sizeDisplay: "Built-in (0 GB)",
            ramRequired: "System shared",
            hfRepo: appleIntelligenceId
        ),
        ModelInfo(
            id: "mlx-community/gemma-4-e2b-it-4bit",
            name: "Gemma 4 E2B",
            badge: "Recommended",
            description: "Google's 2B Gemma 4. Fast, accurate grammar and typo fixes; the default.",
            sizeDisplay: "3.6 GB · 4-bit",
            ramRequired: "~2.8 GB RAM",
            hfRepo: "mlx-community/gemma-4-e2b-it-4bit"
        ),
        ModelInfo(
            id: "mlx-community/gemma-4-e4b-it-4bit",
            name: "Gemma 4 E4B",
            badge: "High Reasoning",
            description: "Google's 4B Gemma 4. Better with nuance, slower, and needs more memory.",
            sizeDisplay: "5.2 GB · 4-bit",
            ramRequired: "~4.5 GB RAM",
            hfRepo: "mlx-community/gemma-4-e4b-it-4bit"
        )
    ]
}
