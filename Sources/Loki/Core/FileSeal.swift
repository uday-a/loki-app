import CryptoKit
import Foundation
import os
import Security

/// Encrypts Loki's own files on disk (AES-256-GCM) with a key kept in the
/// login Keychain, so a plain read of the file by another program gets
/// nothing. macOS ties the key to Loki's signature: any other program has to
/// ask the user for it.
struct FileSeal: Sendable {
    let key: SymmetricKey

    /// First bytes of every sealed file; a file without them is an older plain one.
    static let magic = Data([0x4C, 0x4F, 0x4B, 0x49, 0x00, 0x53, 0x45, 0x41, 0x4C, 0x01])   // "LOKI\0SEAL\1"

    static func isSealed(_ data: Data) -> Bool { data.starts(with: magic) }

    static func isSealed(fileAt url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: magic.count)) == magic
    }

    func seal(_ plain: Data) -> Data? {
        guard let box = try? AES.GCM.seal(plain, using: key).combined else { return nil }
        return Self.magic + box
    }

    /// Nil when the data isn't sealed, was changed, or was sealed with another key.
    func open(_ stored: Data) -> Data? {
        guard Self.isSealed(stored),
              let box = try? AES.GCM.SealedBox(combined: stored.dropFirst(Self.magic.count)) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    /// A stable file name for these bytes that says nothing about them without the key.
    func name(for data: Data) -> String {
        HMAC<SHA256>.authenticationCode(for: data, using: key).map { String(format: "%02x", $0) }.joined()
    }

    /// The key saved under `account`, made on first use. Nil when the Keychain
    /// refuses (locked, or the user said no): never a fresh key over a saved
    /// one, which would leave everything already written unreadable.
    static func keychain(account: String) -> FileSeal? {
        let log = Logger(subsystem: "com.uday.loki", category: "storage")
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.uday.loki",
            kSecAttrAccount as String: account,
        ]
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecSuccess, let data = found as? Data, data.count == 32 {
            return FileSeal(key: SymmetricKey(data: data))
        }
        guard status == errSecItemNotFound else {
            log.error("could not read key \(account, privacy: .public): \(status)")
            return nil
        }
        let key = SymmetricKey(size: .bits256)
        var new = item
        new[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        new[kSecAttrLabel as String] = "Loki \(account)"
        let added = SecItemAdd(new as CFDictionary, nil)
        guard added == errSecSuccess else {
            log.error("could not save key \(account, privacy: .public): \(added)")
            return nil
        }
        return FileSeal(key: key)
    }
}
