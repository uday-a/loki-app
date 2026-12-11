import Foundation
import IOKit

package enum SMCReader {
    package static func read(_ key: String, connection: io_connect_t) -> (type: String, bytes: [UInt8])? {
        let characters = Array(key.utf8)
        guard characters.count == 4 else { return nil }
        // SMCParamStruct is 80 bytes: keyInfo at 28, result at 40, command at 42, bytes at 48.
        // Explicit bytes avoid relying on Swift struct padding for this driver ABI.
        var input = [UInt8](repeating: 0, count: 80)
        var keyCode = characters.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        withUnsafeBytes(of: &keyCode) { input.replaceSubrange(0..<4, with: $0) }
        input[42] = 9 // Get key metadata, never write a value.
        guard let metadata = call(input, connection: connection) else { return nil }
        let size = (0..<4).reduce(UInt32(0)) { $0 | UInt32(metadata[28 + $1]) << ($1 * 8) }
        guard (1...32).contains(size) else { return nil }
        input.replaceSubrange(28..<40, with: metadata[28..<40])
        input[42] = 5 // Read key bytes.
        guard let value = call(input, connection: connection) else { return nil }
        let type = String(bytes: metadata[32..<36].reversed(), encoding: .ascii) ?? ""
        return (type, Array(value[48..<(48 + Int(size))]))
    }

    package static func call(_ input: [UInt8], connection: io_connect_t) -> [UInt8]? {
        guard input.count == 80 else { return nil }
        var output = [UInt8](repeating: 0, count: 80)
        var outputSize = output.count
        let result = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                IOConnectCallStructMethod(connection, 2, source.baseAddress, source.count, destination.baseAddress, &outputSize)
            }
        }
        guard result == KERN_SUCCESS, outputSize == 80, output[40] == 0 else { return nil }
        return output
    }
}
