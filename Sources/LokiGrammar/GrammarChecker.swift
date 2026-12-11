import Foundation

/// One grammar fix: a UTF-16 range of the checked text and its replacements.
public struct GrammarIssue: Equatable, Sendable {
    public let range: NSRange
    public let ruleID: String
    public let message: String
    public let suggestions: [String]
}

/// The whole engine, loaded from the compiled files `GrammarDataBuilder`
/// writes (memory-mapped, about 30 ms). Safe to call from any thread.
public final class GrammarChecker: @unchecked Sendable {
    /// The files a data folder must hold.
    public static let files = ["grammar-rules.bin", "disambiguation.bin", "english-tags.bin",
                               "det_a.txt", "det_an.txt", "idiom-phrases.json"]
    private let engine: LanguageToolRules

    public init(directory: URL) throws {
        func f(_ name: String) -> URL { directory.appendingPathComponent(name) }
        engine = try LanguageToolRules(compiled: f("grammar-rules.bin"))
        engine.tagger = try .init(packed: f("english-tags.bin"))
        engine.disambiguator = try .init(compiled: f("disambiguation.bin"))
        engine.javaRules = try .init(detA: f("det_a.txt"), detAn: f("det_an.txt"))
        engine.idiomPhrases = try .init(json: f("idiom-phrases.json"))
    }

    public func check(_ text: String) -> [GrammarIssue] {
        engine.check(text).map { GrammarIssue(range: $0.range, ruleID: $0.ruleID, message: $0.message, suggestions: $0.suggestions) }
    }
}

extension GrammarChecker {
    /// Build time only: compiles the source files in `source` (LanguageTool's
    /// grammar.xml, style.xml, disambiguation.xml, det_a.txt, det_an.txt,
    /// added.txt, removed.txt, do-not-synthesize.txt, the dictionary exports
    /// english-tags.txt / english-synth.txt, and Loki's idiom-rules.xml,
    /// idiom-phrases.json) into `files` in `output`. Returns a summary.
    public static func buildData(from source: URL, to output: URL) throws -> String {
        func s(_ name: String) -> URL { source.appendingPathComponent(name) }
        func o(_ name: String) -> URL { output.appendingPathComponent(name) }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let rules = try LanguageToolRules(files: ["grammar.xml", "style.xml", "idiom-rules.xml"].map(s))
        try rules.writeCompiled(to: o("grammar-rules.bin"))
        try LanguageToolRules.Disambiguator(file: s("disambiguation.xml")).writeCompiled(to: o("disambiguation.bin"))
        try autoreleasepool {
            try LanguageToolRules.Tagger(dictionary: s("english-tags.txt"), synthesis: s("english-synth.txt"), added: s("added.txt"),
                                         removed: s("removed.txt"), doNotSynthesize: s("do-not-synthesize.txt")).write(to: o("english-tags.bin"))
        }
        for name in ["det_a.txt", "det_an.txt", "idiom-phrases.json"] {
            try? FileManager.default.removeItem(at: o(name))
            try FileManager.default.copyItem(at: s(name), to: o(name))
        }
        return "rules \(rules.rules.count); skipped \(rules.skipped.values.reduce(0, +)): \(rules.skipped)"
    }
}
