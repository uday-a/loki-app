import Foundation
import os

/// Loki's own files on disk: an owner-only folder (0o700), an owner-only file
/// (0o600), both left out of backups. A failure is logged, never dropped
/// (`log stream --predicate 'subsystem == "com.uday.loki" && category == "storage"'`).
enum PrivateFile {
    private static let log = Logger(subsystem: "com.uday.loki", category: "storage")

    static func failed(_ action: String, _ url: URL, _ error: Error) {
        log.error("could not \(action, privacy: .public) \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    /// Makes the folder if it's missing, out of backups. False when it couldn't.
    @discardableResult
    static func makeDirectory(_ directory: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            failed("create folder", directory, error)
            return false
        }
        excludeFromBackup(directory)
        return true
    }

    /// Owner-only and out of backups.
    static func protect(_ url: URL) {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            failed("restrict", url, error)
        }
        excludeFromBackup(url)
    }

    /// Replaces the whole file in one step. False when the data did not reach disk.
    @discardableResult
    static func write(_ data: Data, to url: URL) -> Bool {
        makeDirectory(url.deletingLastPathComponent())
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            failed("write", url, error)
            return false
        }
        protect(url)
        return true
    }

    private static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try url.setResourceValues(values)
        } catch {
            failed("keep out of backups", url, error)
        }
    }
}
