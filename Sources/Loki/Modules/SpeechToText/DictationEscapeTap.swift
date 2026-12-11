import CoreGraphics
import Foundation

/// While a dictation is listening, Escape cancels it — and is consumed, so
/// the window below doesn't also get it (closing its sheet or Find bar).
/// NSEvent monitors can only observe keys, so this is a session event tap,
/// installed only while listening (same approach as the rephrase card, §3G).
@MainActor
final class DictationEscapeTap {
    static let shared = DictationEscapeTap()

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    var onEscape: () -> Void = {}

    private init() {}

    /// Keys the listening overlay consumes.
    nonisolated static func consumes(keyCode: Int64) -> Bool {
        keyCode == 53                                   // kVK_Escape
    }

    func setActive(_ active: Bool) {
        active ? install() : remove()
    }

    private func install() {
        guard tap == nil else { return }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: dictationEscapeTapCallback, userInfo: nil) else { return }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func remove() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        source = nil
        tap = nil
    }

    fileprivate func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }
}

private func dictationEscapeTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                        userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { DictationEscapeTap.shared.reenable() }
        return Unmanaged.passUnretained(event)
    }
    guard DictationEscapeTap.consumes(keyCode: event.getIntegerValueField(.keyboardEventKeycode)) else {
        return Unmanaged.passUnretained(event)
    }
    if type == .keyDown {
        MainActor.assumeIsolated { DictationEscapeTap.shared.onEscape() }
    }
    return nil                                          // consumed: the app below never sees it
}
