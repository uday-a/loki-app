import AppKit
import Foundation
import Testing
@testable import Loki

@MainActor
struct ClipboardRecoveryTests {
    @MainActor
    private struct Fixture {
        let board = NSPasteboard.withUniqueName()
        let directory: URL
        let store: ClipboardBlobStore

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            store = ClipboardBlobStore(directory: directory.appendingPathComponent("blobs"))
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func cleanUp() {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }

        func capture() throws -> ClipboardItem {
            try #require(ClipboardContent.read(board, types: board.types?.map(\.rawValue) ?? [], isRemote: false,
                                               store: store, date: Date(), sourceBundleID: nil, sourceAppName: nil))
        }

        func copyNewerContent() throws -> Int {
            let item = NSPasteboardItem()
            try #require(item.setString("Newer copy", forType: .string))
            try #require(item.setData(Data("<b>Newer copy</b>".utf8), forType: .html))
            board.clearContents()
            try #require(board.writeObjects([item]))
            return board.changeCount
        }

        func expectNewerContent(changeCount: Int) {
            #expect(board.changeCount == changeCount)
            #expect(board.string(forType: .string) == "Newer copy")
            #expect(board.data(forType: .html) == Data("<b>Newer copy</b>".utf8))
        }
    }

    enum BlobFailure: CaseIterable { case missing, corrupt }

    @Test(arguments: BlobFailure.allCases, [false, true])
    func unavailableImageKeepsTheNewerCopyAndCanBeRetriedAfterRecovery(failure: BlobFailure, plain: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try #require(fixture.board.setData(png, forType: .png))
        let saved = try fixture.capture()
        let flavor = try #require(saved.flavors.first)
        let url = try #require(fixture.store.directory).appendingPathComponent(flavor.blob)
        let newerCopy = try fixture.copyNewerContent()
        switch failure {
        case .missing: try FileManager.default.removeItem(at: url)
        case .corrupt: try Data("Unreadable image".utf8).write(to: url)
        }

        #expect(!ClipboardContent.write(saved, plainText: plain, to: fixture.board, store: fixture.store))
        fixture.expectNewerContent(changeCount: newerCopy)

        try png.write(to: url)
        #expect(ClipboardContent.write(saved, plainText: plain, to: fixture.board, store: fixture.store))
        #expect(fixture.board.data(forType: .png) == png)
        #expect(fixture.board.data(forType: .tiff) != nil)
    }

    @Test(arguments: [0, 1])
    func missingMemberOfAFileSelectionKeepsTheNewerCopyUntilAllFilesReturn(missingIndex: Int) throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let urls = ["first.txt", "second.txt"].map { fixture.directory.appendingPathComponent($0) }
        let data = Data("test file".utf8)
        for url in urls { try data.write(to: url) }
        try #require(fixture.board.writeObjects(urls.map { $0 as NSURL }))
        let saved = try fixture.capture()
        let newerCopy = try fixture.copyNewerContent()
        try FileManager.default.removeItem(at: urls[missingIndex])

        #expect(!ClipboardContent.write(saved, plainText: false, to: fixture.board, store: fixture.store))
        fixture.expectNewerContent(changeCount: newerCopy)

        #expect(ClipboardContent.write(saved, plainText: true, to: fixture.board, store: fixture.store))
        #expect(fixture.board.string(forType: .string) == "first.txt\nsecond.txt")

        try data.write(to: urls[missingIndex])
        #expect(ClipboardContent.write(saved, plainText: false, to: fixture.board, store: fixture.store))
        let restored = fixture.board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(restored?.map(\.path) == urls.map(\.path))
    }
}
