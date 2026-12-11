import Foundation
import Testing
@testable import Loki

struct RedactRequestFolderTests {
    private let folder = "/work/Example Project"
    private let prefix = "Primary working directory: "

    @Test func conflictingOrMissingMetadataDoesNotAttributeARequestToAnotherProject() throws {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let message = [["role": "user", "content": prefix + folder]]
        func resolve(_ system: [String], metadata: [String: String]? = nil) throws -> String? {
            var body: [String: Any] = ["system": system.map { ["type": "text", "text": $0] }, "messages": message]
            if let metadata { body["client_metadata"] = metadata }
            return try RedactRequestFolder.resolve(in: JSONSerialization.data(withJSONObject: body), codexState: state)
        }
        #expect(try resolve([]) == nil)
        #expect(try resolve([prefix + folder, "- " + prefix + folder]) == folder)
        #expect(try resolve([prefix + folder, prefix + "/different"]) == nil)
        #expect(try resolve([prefix + "relative/path"]) == nil)
        #expect(try resolve([prefix + folder], metadata: ["thread_id": UUID().uuidString]) == nil)
        #expect(!FileManager.default.fileExists(atPath: state.path))
    }
}
