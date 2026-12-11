import AppKit
import Foundation
import Testing
@testable import Loki

/// A copy must come back exactly as it went in (an image as an image, files
/// as files, formatting kept unless you ask for plain text), and the store
/// must never keep data no item needs. These run on a private pasteboard,
/// never the real clipboard.
@MainActor
struct ClipboardContentTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func scratch() -> (NSPasteboard, ClipboardBlobStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loki-clip-\(UUID().uuidString)")
        return (NSPasteboard(name: NSPasteboard.Name("loki.tests.\(UUID().uuidString)")), ClipboardBlobStore(directory: dir), dir)
    }

    @Test(arguments: [false, true])
    func missingRichFlavorNeverLosesTextOrRestoresAnOldPasteboardValue(plain: Bool) throws {
        let (board, store, dir) = scratch()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: dir) }
        let html = Data("<b>Résumé</b>".utf8)
        let blob = try #require(store.write(html, ext: "html"))
        var item = ClipboardItem(text: "Résumé", copiedAt: t0)
        item.kind = .richText
        item.flavors = [ClipboardFlavor(type: "public.rtf", blob: "missing.rtf", size: 10),
                        ClipboardFlavor(type: "public.html", blob: blob, size: html.count)]
        board.setString("previous copy", forType: .string)
        ClipboardContent.write(item, plainText: plain, to: board, store: store)
        #expect(board.string(forType: .string) == item.text)
        #expect(board.data(forType: .rtf) == nil)
        #expect(board.data(forType: .html) == (plain ? nil : html))
    }

    /// Files win; text beats a bitmap of the same cells; another device's
    /// file paths can't be reopened, so they're skipped.
    @Test func kind_followsTheResearchOrder() {
        #expect(ClipboardContent.kind(types: ["public.file-url", "public.utf8-plain-text"], hasText: true, isRemote: false) == .files)
        #expect(ClipboardContent.kind(types: ["public.file-url", "public.utf8-plain-text"], hasText: true, isRemote: true) == .text)
        #expect(ClipboardContent.kind(types: ["public.utf8-plain-text", "public.png"], hasText: true, isRemote: false) == .text)
        #expect(ClipboardContent.kind(types: ["public.utf8-plain-text", "public.rtf"], hasText: true, isRemote: false) == .richText)
        #expect(ClipboardContent.kind(types: ["public.tiff"], hasText: false, isRemote: false) == .image)
        #expect(ClipboardContent.kind(types: ["com.apple.cocoa.pasteboard.color"], hasText: false, isRemote: false) == .color)
        for type in ["public.jpeg", "public.heic", "com.compuserve.gif", "org.webmproject.webp"] {   // not only PNG/TIFF
            #expect(ClipboardContent.kind(types: [type], hasText: false, isRemote: false) == .image)
        }
        #expect(ClipboardContent.kind(types: ["com.example.private"], hasText: false, isRemote: false) == nil)
    }

    @Test func hexColors_parseAndFormat() {
        #expect(ClipboardContent.hexColor("#3FC59A").flatMap(ClipboardContent.hex) == "#3FC59A")
        #expect(ClipboardContent.hexColor("#fff").flatMap(ClipboardContent.hex) == "#FFFFFF")
        #expect(ClipboardContent.hexColor("3FC59A") == nil)
        #expect(ClipboardContent.hexColor("#12345") == nil)
    }

    /// Copying the same text with formatting later upgrades the saved item
    /// instead of adding a near-duplicate.
    @Test func history_mergesFormattingIntoTheSameText() {
        var history = ClipboardHistory()
        history.record("Hello", at: t0, sourceBundleID: nil, sourceAppName: nil, limit: 10)
        var rich = ClipboardItem(text: "Hello", copiedAt: t0 + 1)
        rich.kind = .richText
        rich.flavors = [ClipboardFlavor(type: "public.rtf", blob: "abc.rtf", size: 10)]
        history.record(rich, limit: 10)
        #expect(history.items.count == 1)
        #expect(history.items[0].kind == .richText && history.items[0].flavors.count == 1 && history.items[0].copyCount == 2)
        #expect(history.referencedBlobs == ["abc.rtf"])
    }

    @Test func blobs_dedupeByContentAndCollectGarbage() throws {
        let (_, store, dir) = scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try #require(store.write(Data("one".utf8), ext: "rtf"))
        #expect(store.write(Data("one".utf8), ext: "rtf") == a)                 // same bytes, same file
        let b = try #require(store.write(Data("two".utf8), ext: "html"))
        #expect(store.read(a) == Data("one".utf8))
        store.collectGarbage(keeping: [b])
        #expect(store.read(a) == nil && store.read(b) == Data("two".utf8))
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(b).path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    private func roundTrip(_ fill: (NSPasteboard) -> Void, plainText: Bool = false) throws -> (ClipboardItem, NSPasteboard) {
        let (pasteboard, store, dir) = scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        fill(pasteboard)
        let types = pasteboard.types?.map(\.rawValue) ?? []
        let item = try #require(ClipboardContent.read(pasteboard, types: types, isRemote: false, store: store, date: t0,
                                                      sourceBundleID: nil, sourceAppName: nil))
        ClipboardContent.write(item, plainText: plainText, to: pasteboard, store: store)
        return (item, pasteboard)
    }

    @Test func roundTrip_textAndRichText() throws {
        let (text, pbText) = try roundTrip { $0.clearContents(); $0.setString("plain", forType: .string) }
        #expect(text.kind == .text && pbText.string(forType: .string) == "plain")

        let rtf = try NSAttributedString(string: "bold").data(from: NSRange(location: 0, length: 4),
                                                                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let fill: (NSPasteboard) -> Void = { pb in
            pb.clearContents()
            let item = NSPasteboardItem()
            item.setString("bold", forType: .string)
            item.setData(rtf, forType: .rtf)
            pb.writeObjects([item])
        }
        let (rich, pbRich) = try roundTrip(fill)
        #expect(rich.kind == .richText && pbRich.data(forType: .rtf) == rtf && pbRich.string(forType: .string) == "bold")
        let (_, pbPlain) = try roundTrip(fill, plainText: true)                  // ⇧Return
        #expect(pbPlain.data(forType: .rtf) == nil && pbPlain.string(forType: .string) == "bold")
    }

    @Test func roundTrip_imageFilesAndColor() throws {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let tiff = try #require(rep.tiffRepresentation)
        let (image, pbImage) = try roundTrip { $0.clearContents(); $0.setData(tiff, forType: .tiff) }
        #expect(image.kind == .image && image.text == "Image 3 × 2")
        #expect(image.flavors.first?.type == "public.png")                     // TIFF re-encoded once
        #expect(pbImage.data(forType: .png) != nil)

        // A JPEG-only copy (a photo) is kept as JPEG, and comes back as JPEG plus TIFF.
        let jpeg = try #require(rep.representation(using: .jpeg, properties: [:]))
        let (photo, pbPhoto) = try roundTrip { $0.clearContents(); $0.setData(jpeg, forType: NSPasteboard.PasteboardType("public.jpeg")) }
        #expect(photo.kind == .image && photo.flavors.first?.type == "public.jpeg" && photo.text == "Image 3 × 2")
        #expect(pbPhoto.data(forType: NSPasteboard.PasteboardType("public.jpeg")) == jpeg && pbPhoto.data(forType: .tiff) != nil)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("loki-clip-file-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let (files, pbFiles) = try roundTrip { $0.clearContents(); $0.writeObjects([file as NSURL]) }
        #expect(files.kind == .files && files.fileURLs == [file.path] && files.text == file.lastPathComponent)
        let back = pbFiles.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(back?.map(\.path) == [file.path])

        let (color, pbColor) = try roundTrip { $0.clearContents(); $0.writeObjects([NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)]) }
        #expect(color.kind == .color && color.text == "#FF0000")
        #expect(NSColor(from: pbColor).flatMap(ClipboardContent.hex) == "#FF0000")
    }

    /// ISSUE-029: Figma/CSS hex with alpha gets a swatch too.
    @Test func hexColors_withAlpha() {
        #expect(ClipboardContent.hexColor("#FF000080").flatMap(ClipboardContent.hex) == "#FF0000")
        #expect(abs((ClipboardContent.hexColor("#FF000080")?.alphaComponent ?? 0) - 128.0 / 255) < 0.001)
        #expect(ClipboardContent.hexColor("#F008")?.alphaComponent == CGFloat(0x88) / 255)
    }
}
