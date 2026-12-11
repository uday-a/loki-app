import Foundation
import Testing

// Exercise the release packager with a tiny executable. Signing, Mach-O plists,
// and linker caching are real. Both "installed" and rebuilt tools live in a
// temporary directory, and no executable is installed, registered, or run.
@Suite(.serialized) struct FanHelperPackagingTests {
    private struct Fixture {
        static let helperID = "com.uday.loki.fan-helper"
        static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let dir: URL
        var source: URL { dir.appendingPathComponent("Sources/LokiFanHelper/main.c") }
        var installed: URL { dir.appendingPathComponent("approved helper") }
        var product: URL { dir.appendingPathComponent("new helper") }
        var policy: URL { dir.appendingPathComponent("Resources/" + Self.helperID + ".plist") }

        init() throws {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("Loki packaging " + UUID().uuidString)
            try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: policy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: Self.root.appendingPathComponent("Resources/" + Self.helperID + ".plist"), to: policy)
            try """
            // swift-tools-version: 6.0
            import PackageDescription
            let package = Package(name: "Fixture", targets: [.executableTarget(name: "LokiFanHelper")])
            """.write(to: dir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
            try writeCode(0)
        }

        func writeCode(_ result: Int) throws {
            try "int main(void) { return \(result); }\n".write(to: source, atomically: true, encoding: .utf8)
        }

        @discardableResult func run(_ executable: String, _ args: [String], success: Bool = true) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            process.currentDirectoryURL = dir
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let log = String(decoding: data, as: UTF8.self)
            try #require((process.terminationStatus == 0) == success, "\(executable) exit \(process.terminationStatus): \(log)")
            return log
        }

        @discardableResult func package(success: Bool = true, signer: String = "-") throws -> String {
            try run("/bin/bash", [Self.root.appendingPathComponent("scripts/package_local_fan_helper.sh").path,
                                  installed.path, product.path, signer, "identifier \"com.uday.loki\"",
                                  "identifier \"\(Self.helperID)\""], success: success)
        }

        func digest(_ tool: URL) throws -> String {
            let details = try run("/usr/bin/codesign", ["-d", "--verbose=4", tool.path])
            return try #require(details.split(separator: "\n").first { $0.hasPrefix("CDHash=") }).description
        }

        func expectVersion(_ version: String) throws {
            try run("/usr/bin/codesign", ["--verify", "--strict", product.path])
            let info = try run("/bin/launchctl", ["plist", "__TEXT,__info_plist", product.path])
            #expect(info.contains("\"CFBundleVersion\" = \"\(version)\""))
        }

        func approveProduct() throws {
            if FileManager.default.fileExists(atPath: installed.path) { try FileManager.default.removeItem(at: installed) }
            try FileManager.default.copyItem(at: product, to: installed)
        }

        func makeInstalled(version: String, identifier: String = Self.helperID) throws {
            let info = dir.appendingPathComponent("legacy.plist")
            let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": version], format: .xml, options: 0)
            try data.write(to: info)
            try run("/usr/bin/xcrun", ["clang", source.path, "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                      "-Xlinker", "__info_plist", "-Xlinker", info.path, "-o", installed.path])
            try run("/usr/bin/codesign", ["-f", "-s", "-", "--identifier", identifier, installed.path])
        }
    }

    @Test func appOnlyBuildKeepsApprovalAndAChangedHelperNeedsExactlyOneUpdate() throws {
        let f = try Fixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        try f.package()
        try f.expectVersion("1")
        try f.approveProduct()
        // Repack after an unrelated app edit and after cleaning SwiftPM build products.
        try "app-only change".write(to: f.dir.appendingPathComponent("App.swift"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: f.dir.appendingPathComponent(".build"))
        try f.package()
        #expect(try f.digest(f.product) == f.digest(f.installed))
        try f.writeCode(42)
        try f.package()
        try f.expectVersion("2")
        #expect(try f.digest(f.product) != f.digest(f.installed))
        try f.approveProduct()
        try f.package()
        #expect(try f.digest(f.product) == f.digest(f.installed))
    }

    @Test func changedLaunchPolicyIsEmbeddedAndRequiresFreshApproval() throws {
        let f = try Fixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        try f.package()
        try f.approveProduct()
        try f.run("/usr/bin/plutil", ["-insert", "ThrottleInterval", "-integer", "30", f.policy.path])
        try f.package()
        try f.expectVersion("2")
        let embedded = try f.run("/bin/launchctl", ["plist", "__TEXT,__launchd_plist", f.product.path])
        #expect(embedded.contains("ThrottleInterval"))
        #expect(!embedded.contains("BundleProgram") && !embedded.contains("AssociatedBundleIdentifiers"))
    }

    @Test(arguments: ["", "0", "-1", "01", "1.2", "999999999999"])
    func invalidApprovedVersionStopsPackaging(_ version: String) throws {
        let f = try Fixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        try f.makeInstalled(version: version)
        let log = try f.package(success: false)
        #expect(log.contains("Invalid installed fan helper version"))
        #expect(!FileManager.default.fileExists(atPath: f.product.path))
    }

    @Test func aChangedHelperCannotProduceAVersionThatTheNextRebuildWouldReject() throws {
        let f = try Fixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        try f.makeInstalled(version: "99999999999")
        let original = try f.digest(f.installed)
        let log = try f.package(success: false)
        #expect(log.contains("Cannot increment installed fan helper version"))
        #expect(try f.digest(f.installed) == original)
    }

    @Test func unrelatedExecutableCannotSupplyTheInstalledVersion() throws {
        let f = try Fixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        try f.makeInstalled(version: "987654321", identifier: "example.other-helper")
        let original = try f.digest(f.installed)
        try f.package()
        try f.expectVersion("1")
        #expect(try f.digest(f.installed) == original)
    }

    @Test func legacyTimestampIsPreservedWhenIncrementingAndFailedSigningDoesNotChangeTheInstalledTool() throws {
        let f = try Fixture()
        defer { try? FileManager.default.removeItem(at: f.dir) }
        try f.makeInstalled(version: "1795598185")
        let original = try f.digest(f.installed)
        try f.package(success: false, signer: "missing-test-identity-" + UUID().uuidString)
        #expect(try f.digest(f.installed) == original)
        try f.package()
        try f.expectVersion("1795598186")
    }
}
