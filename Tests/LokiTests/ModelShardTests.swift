import Foundation
import Testing
@testable import Loki

struct ModelShardTests {
    private let first = "model-00001-of-00002.safetensors"
    private let second = "model-00002-of-00002.safetensors"

    private func revision(in snapshots: URL, named name: String, weights: [String]) throws -> URL {
        let revision = snapshots.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: revision, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: revision.appendingPathComponent("config.json"))
        let map = Dictionary(uniqueKeysWithValues: weights.enumerated().map { ("layer.\($0.offset).weight", $0.element) })
        let index = try JSONSerialization.data(withJSONObject: ["metadata": ["total_size": 8], "weight_map": map])
        try index.write(to: revision.appendingPathComponent("model.safetensors.index.json"))
        return revision
    }

    @Test func complementaryPartialRevisionsDoNotCombineIntoADownloadedModel() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let a = try revision(in: root, named: "rev-a", weights: [first, first, second])
        let b = try revision(in: root, named: "rev-b", weights: [first, second])
        try Data([1, 2, 3, 4]).write(to: a.appendingPathComponent(first))
        try Data([5, 6, 7, 8]).write(to: b.appendingPathComponent(second))

        #expect(!ModelManager.isSnapshotComplete(at: root))
        try fm.copyItem(at: b.appendingPathComponent(second), to: a.appendingPathComponent(second))
        #expect(ModelManager.isSnapshotComplete(at: root))
    }

    @Test func snapshotOnlyBecomesReadyWhenTheReferencedCacheBlobIsFinished() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let snapshots = root.appendingPathComponent("snapshots")
        let rev = try revision(in: snapshots, named: "current", weights: [first, second])
        let blobs = root.appendingPathComponent("blobs")
        try fm.createDirectory(at: blobs, withIntermediateDirectories: true)
        try Data([1, 2, 3, 4]).write(to: blobs.appendingPathComponent("first"))
        let partial = blobs.appendingPathComponent("second.incomplete")
        let complete = blobs.appendingPathComponent("second")
        try Data([5, 6]).write(to: partial)
        try fm.createSymbolicLink(atPath: rev.appendingPathComponent(first).path, withDestinationPath: "../../blobs/first")
        try fm.createSymbolicLink(atPath: rev.appendingPathComponent(second).path, withDestinationPath: "../../blobs/second")

        #expect(!ModelManager.isSnapshotComplete(at: snapshots))
        try Data().write(to: complete)
        #expect(!ModelManager.isSnapshotComplete(at: snapshots))
        try Data([5, 6, 7, 8]).write(to: complete)
        #expect(ModelManager.isSnapshotComplete(at: snapshots))
    }

    @Test func aSingleIndexedGemmaWeightFileCanSupplySeveralTensors() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let name = "model.safetensors"
        let rev = try revision(in: root, named: "complete", weights: [name, name, name])
        try Data(repeating: 1, count: 8).write(to: rev.appendingPathComponent(name))
        #expect(ModelManager.isSnapshotComplete(at: root))
    }

    @Test(arguments: [1, 2, 3])
    func numberedWeightsArrivingBeforeTheIndexMustFormACompleteSet(missing: Int) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let rev = root.appendingPathComponent("downloading")
        try fm.createDirectory(at: rev, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: rev.appendingPathComponent("config.json"))
        func shard(_ number: Int) -> URL {
            rev.appendingPathComponent(String(format: "model-%05d-of-00003.safetensors", number))
        }
        for number in 1...3 where number != missing {
            try Data([UInt8(number)]).write(to: shard(number))
        }
        #expect(!ModelManager.isSnapshotComplete(at: root))
        // MLX can load the numbered files directly once the last required member arrives.
        try Data([UInt8(missing)]).write(to: shard(missing))
        #expect(ModelManager.isSnapshotComplete(at: root))
    }

    @Test(arguments: [#"{"weight_map":"#, #"{"metadata":{}}"#, #"{"weight_map":{}}"#])
    func anIncompleteIndexCannotCertifyThatTheFirstShardIsTheWholeModel(index: String) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let rev = try revision(in: root, named: "interrupted", weights: [first, second])
        try Data([1, 2, 3, 4]).write(to: rev.appendingPathComponent(first))
        try Data(index.utf8).write(to: rev.appendingPathComponent("model.safetensors.index.json"))
        #expect(!ModelManager.isSnapshotComplete(at: root))
    }
}

extension ModelShardTests {
    @Test(arguments: ["{", "null", "[]", "download interrupted"])
    func modelWithCompleteWeightsWaitsForAReadableConfigurationObject(configuration: String) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let rev = try revision(in: root, named: "config-retry", weights: ["model.safetensors"])
        try Data([1, 2, 3, 4]).write(to: rev.appendingPathComponent("model.safetensors"))
        let config = rev.appendingPathComponent("config.json")
        try Data(configuration.utf8).write(to: config)
        #expect(!ModelManager.isSnapshotComplete(at: root))
        try Data(#"{"model_type":"gemma"}"#.utf8).write(to: config)
        #expect(ModelManager.isSnapshotComplete(at: root))
    }
}
