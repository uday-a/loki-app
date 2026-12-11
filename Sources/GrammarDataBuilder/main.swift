// Writes the grammar files Loki ships; scripts/build_grammar_data.sh runs it.
// usage: GrammarDataBuilder <source dir> <output dir>
import Foundation
import LokiGrammar

let args = CommandLine.arguments
guard args.count == 3 else { print("usage: GrammarDataBuilder <source dir> <output dir>"); exit(2) }
let out = URL(fileURLWithPath: args[2])
print(try GrammarChecker.buildData(from: URL(fileURLWithPath: args[1]), to: out))
// Load what was written, as the app will, and check two known mistakes.
let found = try GrammarChecker(directory: out).check("This is a example of of bad text.")
print("check: \(found.map { "\($0.ruleID) → \($0.suggestions.first ?? "")" })")
guard found.count >= 2 else { print("FAILED: expected two fixes"); exit(1) }
