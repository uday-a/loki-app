import AppKit
import CryptoKit
import Foundation

/// What a copy holds.
public enum ClipboardKind: String, Codable, Sendable {
    case text, richText, image, files, color

    public var icon: String {
        switch self {
        case .text: return "doc.text.fill"
        case .richText: return "doc.richtext.fill"
        case .image: return "photo.fill"
        case .files: return "folder.fill"
        case .color: return "paintpalette.fill"
        }
    }
}

/// One stored rich representation (RTF, HTML, PNG); its bytes live in a
/// content-hashed file next to the history.
public struct ClipboardFlavor: Codable, Equatable, Sendable {
    public let type: String
    public let blob: String
    public let size: Int
}

/// Reading a copy into an item. Order matters (research §2.4): files win,
/// then text (a spreadsheet's bitmap of the cells is dropped when there's
/// text), then an image, then a colour.
enum ClipboardContent {
    static let fileURLType = "public.file-url"
    static let rtfType = "public.rtf"
    static let htmlType = "public.html"
    static let pngType = "public.png"
    static let tiffType = "public.tiff"
    /// Image types read, best first. PNG, JPEG, HEIC, GIF and WebP stay in
    /// their own format (no quality loss, a GIF keeps its frames). TIFF comes
    /// last: macOS adds it to every image copy by itself, and a TIFF-only copy
    /// (a screenshot) is re-encoded to PNG once (a 5K TIFF is ~60 MB).
    static let imageTypes = [pngType, "public.jpeg", "public.heic", "com.compuserve.gif", "org.webmproject.webp", tiffType]
    private static let imageExtensions = ["public.png": "png", "public.jpeg": "jpg", "public.heic": "heic",
                                          "com.compuserve.gif": "gif", "org.webmproject.webp": "webp"]
    static let colorType = "com.apple.cocoa.pasteboard.color"
    /// A flavour bigger than this is dropped (the rest of the copy is kept).
    static let maxFlavorBytes = 20 * 1024 * 1024

    /// What to save the copy as, or nil when there's nothing to keep. Pure.
    static func kind(types: [String], hasText: Bool, isRemote: Bool) -> ClipboardKind? {
        let set = Set(types)
        // Another device's file URLs point at temporary paths that can't be reopened.
        if set.contains(fileURLType) && !isRemote { return .files }
        if hasText { return set.contains(rtfType) || set.contains(htmlType) ? .richText : .text }
        if !set.isDisjoint(with: imageTypes) { return .image }
        if set.contains(colorType) { return .color }
        return nil
    }

    /// "#3FC59A" or "#3CF" (plus "#3FC59A80" / "#3CF8" with alpha): a colour
    /// written as text, shown with a swatch.
    static func hexColor(_ text: String) -> NSColor? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#"), [4, 5, 7, 9].contains(trimmed.count),
              var value = UInt32(trimmed.dropFirst(), radix: 16) else { return nil }
        var alpha: CGFloat = 1
        if trimmed.count == 5 || trimmed.count == 9 {
            let short = trimmed.count == 5
            alpha = short ? CGFloat((value & 0xF) * 17) / 255 : CGFloat(value & 0xFF) / 255
            value >>= short ? 4 : 8
        }
        if trimmed.count <= 5 {
            let r = (value >> 8) & 0xF, g = (value >> 4) & 0xF, b = value & 0xF
            return NSColor(srgbRed: CGFloat(r * 17) / 255, green: CGFloat(g * 17) / 255, blue: CGFloat(b * 17) / 255, alpha: alpha)
        }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
    }

    static func hex(_ color: NSColor) -> String? {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        let r = Int((srgb.redComponent * 255).rounded()), g = Int((srgb.greenComponent * 255).rounded())
        let b = Int((srgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Reads the copy into a new item, writing its rich flavours to `store`.
    /// Reads only what it keeps (reading a flavour makes a lazy source
    /// render it: slow for Office RTF, see research §2.5).
    @MainActor
    static func read(_ pasteboard: NSPasteboard, types: [String], isRemote: Bool, store: ClipboardBlobStore,
                     date: Date, sourceBundleID: String?, sourceAppName: String?) -> ClipboardItem? {
        let text = pasteboard.string(forType: .string)
        let hasText = !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard let kind = kind(types: types, hasText: hasText, isRemote: isRemote) else { return nil }
        var item: ClipboardItem
        switch kind {
        case .files:
            let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            guard !urls.isEmpty else { return nil }
            item = ClipboardItem(text: urls.map(\.lastPathComponent).joined(separator: "\n"), copiedAt: date)
            item.fileURLs = urls.map(\.path)
        case .text, .richText:
            guard let text, text.utf16.count <= ClipboardHistory.maxCharacters else { return nil }
            item = ClipboardItem(text: text, copiedAt: date)
            for type in [rtfType, htmlType] where types.contains(type) {
                if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type)), data.count <= maxFlavorBytes,
                   let blob = store.write(data, ext: type == rtfType ? "rtf" : "html") {
                    item.flavors.append(ClipboardFlavor(type: type, blob: blob, size: data.count))
                }
            }
        case .image:
            guard let type = imageTypes.first(where: types.contains),
                  let raw = pasteboard.data(forType: NSPasteboard.PasteboardType(type)),
                  let rep = NSBitmapImageRep(data: raw) else { return nil }
            let stored = type == tiffType ? pngType : type
            let data = type == tiffType ? rep.representation(using: .png, properties: [:]) : raw
            guard let data, data.count <= maxFlavorBytes,
                  let blob = store.write(data, ext: imageExtensions[stored] ?? "img") else { return nil }
            item = ClipboardItem(text: "Image \(rep.pixelsWide) × \(rep.pixelsHigh)", copiedAt: date)
            item.flavors = [ClipboardFlavor(type: stored, blob: blob, size: data.count)]
        case .color:
            guard let color = NSColor(from: pasteboard), let hex = hex(color) else { return nil }
            item = ClipboardItem(text: hex, copiedAt: date)
        }
        item.kind = kind
        item.sourceBundleID = sourceBundleID
        item.sourceAppName = sourceAppName
        return item
    }

    /// Puts `item` back on the clipboard as it was copied; `plainText`
    /// drops the formatting (⇧Return).
    @MainActor
    @discardableResult
    static func write(_ item: ClipboardItem, plainText: Bool, to pasteboard: NSPasteboard, store: ClipboardBlobStore) -> Bool {
        // Resolve every representation before taking ownership of the pasteboard.
        let objects: [NSPasteboardWriting]
        switch item.kind {
        case .files where !plainText:
            guard !item.fileURLs.isEmpty, item.fileURLs.allSatisfy({ path in
                path.hasPrefix("/") && (try? FileManager.default.attributesOfItem(atPath: path)) != nil
            }) else { return false }
            objects = item.fileURLs.map { NSURL(fileURLWithPath: $0) }
        case .image:                                           // ⇧Return too: never its "Image W × H" label
            let content = NSPasteboardItem()
            guard let flavor = item.flavors.first, let data = store.read(flavor.blob),
                  let tiff = NSImage(data: data)?.tiffRepresentation,
                  content.setData(tiff, forType: .tiff),
                  content.setData(data, forType: NSPasteboard.PasteboardType(flavor.type)) else { return false }
            objects = [content]
        case .richText where !plainText:
            let pbItem = NSPasteboardItem()
            guard pbItem.setString(item.text, forType: .string) else { return false }
            for flavor in item.flavors {
                if let data = store.read(flavor.blob) { pbItem.setData(data, forType: NSPasteboard.PasteboardType(flavor.type)) }
            }
            objects = [pbItem]
        case .color where !plainText:
            let content = NSPasteboardItem()
            guard content.setString(item.text, forType: .string) else { return false }
            if let color = hexColor(item.text) {
                guard let archive = color.pasteboardPropertyList(forType: .color) as? Data,
                      content.setData(archive, forType: .color) else { return false }
            }
            objects = [content]
        default:
            objects = [item.text as NSString]
        }
        pasteboard.clearContents()
        return pasteboard.writeObjects(objects)
    }
}

/// Content-hashed files for rich flavours, in Application Support/Loki/Clipboard
/// (owner-only, not backed up). Same bytes, same file: a re-copy costs nothing.
struct ClipboardBlobStore {
    let directory: URL?
    /// Encrypts what's written; nil keeps files plain (tests).
    var seal: FileSeal? = nil

    static var defaultDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Loki", isDirectory: true)
            .appendingPathComponent("Clipboard", isDirectory: true)
    }

    func write(_ data: Data, ext: String) -> String? {
        guard let directory else { return nil }
        let name = (seal?.name(for: data) ?? SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()) + "." + ext
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            PrivateFile.makeDirectory(directory)
        }
        let url = directory.appendingPathComponent(name)
        if !fm.fileExists(atPath: url.path) {
            guard let stored = seal.map({ $0.seal(data) }) ?? data, PrivateFile.write(stored, to: url) else { return nil }
        }
        return name
    }

    func read(_ name: String) -> Data? {
        guard let directory else { return nil }
        guard let stored = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        // A file from before encryption is still plain until `sealPlainFiles` reaches it.
        return FileSeal.isSealed(stored) ? seal?.open(stored) : stored
    }

    /// Encrypts the files written before encryption existed. Safe beside the
    /// main thread: `read` takes either form and every write is atomic.
    func sealPlainFiles() {
        guard let directory, let seal,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for url in files where !FileSeal.isSealed(fileAt: url) {
            guard let plain = try? Data(contentsOf: url), let stored = seal.seal(plain),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            PrivateFile.write(stored, to: url)
        }
    }

    /// Deletes every blob no item refers to (after deletes, trims and Clear).
    func collectGarbage(keeping names: Set<String>) {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for file in files where !names.contains(file) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }

    /// Total bytes on disk, for the page.
    func totalSize() -> Int {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        else { return 0 }
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
