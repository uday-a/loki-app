import Carbon.HIToolbox
import CoreGraphics

/// Key codes for the ⌘-shortcuts Loki sends (⌘V, ⌘C, ⌘A). They must press
/// the key that types that letter in your layout: on Dvorak the "V" key
/// isn't ANSI key 9 (which types "."), so a hard-coded ⌘V pasted nothing.
@MainActor
enum KeyboardLayout {
    static func keyCode(for character: Character, ansi: CGKeyCode) -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return ansi }
        // "Dvorak – QWERTY ⌘" turns into QWERTY while ⌘ is held: ANSI is right.
        if let idPointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) {
            let id = Unmanaged<CFString>.fromOpaque(idPointer).takeUnretainedValue() as String
            if id.contains("QWERTYCMD") { return ansi }
        }
        guard let dataPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return ansi }
        let data = Unmanaged<CFData>.fromOpaque(dataPointer).takeUnretainedValue() as Data
        let target = String(character).lowercased()
        return data.withUnsafeBytes { raw -> CGKeyCode in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return ansi }
            for code in UInt16(0)..<128 {
                var deadKeys: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, chars.count, &length, &chars)
                if status == noErr, String(utf16CodeUnits: chars, count: length) == target { return CGKeyCode(code) }
            }
            return ansi                              // a layout without that letter (Cyrillic…): apps map ⌘ by ANSI
        }
    }
}
