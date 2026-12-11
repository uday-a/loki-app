import Foundation
import CryptoKit
import Security

public enum FanMode: String, CaseIterable, Identifiable, Sendable {
    case system, manual, max, autoMax, curve
    public var id: Self { self }
    public var title: String {
        switch self {
        case .system: "System"
        case .manual: "Manual"
        case .max: "Max"
        case .autoMax: "Auto Max"
        case .curve: "Fan curve"
        }
    }
}

public struct FanSettings: Codable, Equatable, Sendable {
    public var manualPercent = 50
    public var threshold = 80
    public var startTemperature = 55
    public var fullTemperature = 85
    public var startPercent = 25
    public init() {}

    public var isValid: Bool {
        (0...100).contains(manualPercent) && (0...100).contains(startPercent)
            && (15...105).contains(threshold) && (15...105).contains(startTemperature)
            && (15...105).contains(fullTemperature) && fullTemperature > startTemperature
    }

    public static func isUsableTemperature(_ reading: Double?) -> Bool {
        guard let reading else { return false }
        return reading.isFinite && (10...120).contains(reading)
    }

    /// A nil target gives the firmware control. Percentages span each fan's own hardware range.
    public func target(for mode: FanMode, celsius: Double?, wasBoosting: Bool) -> Int? {
        guard isValid else { return nil }
        switch mode {
        case .system: return nil
        case .manual: return manualPercent
        case .max: return 100
        case .autoMax, .curve:
            guard let celsius, Self.isUsableTemperature(celsius) else { return nil }
            if mode == .autoMax {
                return celsius >= Double(wasBoosting ? threshold - 3 : threshold) ? 100 : nil
            }
            guard celsius >= Double(startTemperature) else { return nil }
            let rise = min(celsius, Double(fullTemperature)) - Double(startTemperature)
            let increase = rise * Double(100 - startPercent) / Double(fullTemperature - startTemperature)
            return startPercent + Int(increase.rounded())
        }
    }
}

@objc(LokiFanControlIPC) public protocol FanControlIPC {
    func apply(_ percent: Int, withReply reply: @escaping (String?) -> Void)
}

public enum FanIPC {
    public static let appID = "com.uday.loki"
    public static let helperID = "com.uday.loki.fan-helper"
    public static let name = helperID
    public static let supportsHardware: Bool = {
        var model = [CChar](repeating: 0, count: 64)
        var size = model.count
        guard sysctlbyname("hw.model", &model, &size, nil, 0) == 0 else { return false }
        let identifier = String(decoding: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return ["Mac17,8", "Mac17,9"].contains(identifier)
    }()

    /// Bind both XPC peers to this build's signer, including locally signed development builds.
    public static func requirement(for identifier: String) -> String? {
        guard identifier == appID || identifier == helperID else { return nil }
        var ownCode: SecCode?
        var staticCode: SecStaticCode?
        var details: CFDictionary?
        guard SecCodeCopySelf([], &ownCode) == errSecSuccess, let ownCode,
              SecCodeCopyStaticCode(ownCode, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &details) == errSecSuccess,
              let leaf = ((details as NSDictionary?)?[kSecCodeInfoCertificates] as? [SecCertificate])?.first else { return nil }
        let digest = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data)
        let pin = digest.map { String(format: "%02x", $0) }.joined()
        return "identifier \"\(identifier)\" and certificate leaf = H\"\(pin)\""
    }
}
