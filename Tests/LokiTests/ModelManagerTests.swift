import Foundation
import Testing
@testable import Loki

struct ModelManagerTests {
    @Test(arguments: ["safetensors", "onnx"])
    func aCancelledOrSplitDownloadBecomesAvailableOnlyWhenOneRevisionIsUsable(ext: String) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let old = root.appendingPathComponent("old")
        let retry = root.appendingPathComponent("retry")
        for rev in [old, retry] { try fm.createDirectory(at: rev, withIntermediateDirectories: true) }
        try Data("{}".utf8).write(to: old.appendingPathComponent("config.json"))
        try Data("weight data".utf8).write(to: retry.appendingPathComponent("model." + ext))
        #expect(!ModelManager.isSnapshotComplete(at: root))
        let weights = old.appendingPathComponent("model." + ext)
        try Data().write(to: weights)
        #expect(!ModelManager.isSnapshotComplete(at: root))
        try Data("complete".utf8).write(to: weights)
        #expect(ModelManager.isSnapshotComplete(at: root))
        try fm.removeItem(at: weights)
        try Data().write(to: retry.appendingPathComponent("config.json"))
        #expect(!ModelManager.isSnapshotComplete(at: root))
        try Data("{}".utf8).write(to: retry.appendingPathComponent("config.json"))
        #expect(ModelManager.isSnapshotComplete(at: root))
    }

    @Test func snapshotDetectionRejectsDirectoriesAndAcceptsReadableHuggingFaceSymlinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("loki-snapshot-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        let invalidRevision = root.appendingPathComponent("invalid/snapshots/rev", isDirectory: true)
        try fm.createDirectory(at: invalidRevision.appendingPathComponent("config.json"), withIntermediateDirectories: true)
        try fm.createDirectory(at: invalidRevision.appendingPathComponent("weights.safetensors"), withIntermediateDirectories: true)
        #expect(!ModelManager.isSnapshotComplete(at: invalidRevision.deletingLastPathComponent()))

        let validRevision = root.appendingPathComponent("valid/snapshots/rev", isDirectory: true)
        let blobs = root.appendingPathComponent("valid/blobs", isDirectory: true)
        try fm.createDirectory(at: validRevision, withIntermediateDirectories: true)
        try fm.createDirectory(at: blobs, withIntermediateDirectories: true)
        let configBlob = blobs.appendingPathComponent("config-blob")
        let weightsBlob = blobs.appendingPathComponent("weights-blob")
        try Data("{}".utf8).write(to: configBlob)
        try Data("weights".utf8).write(to: weightsBlob)
        try fm.createSymbolicLink(at: validRevision.appendingPathComponent("config.json"), withDestinationURL: configBlob)
        try fm.createSymbolicLink(at: validRevision.appendingPathComponent("weights.safetensors"), withDestinationURL: weightsBlob)

        #expect(ModelManager.isSnapshotComplete(at: validRevision.deletingLastPathComponent()))
    }
}
