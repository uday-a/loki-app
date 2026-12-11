import CoreGraphics
import Foundation

/// A session event tap that swallows chosen keys while a popup is up, so they
/// never reach the app below (a leaked Return sends the Slack message, a
/// leaked Escape closes its sheet). NSEvent monitors can only observe.
/// Install with `start()` when the popup appears, `stop()` when it goes.
@MainActor
final class KeyConsumerTap {
    /// Return true to consume the key (and run your action); false passes it on.
    /// `characters` is what the key types (for a search field), "" for none;
    /// `isRepeat` is a held key's auto-repeat.
    private let handle: (_ keyCode: Int64, _ flags: CGEventFlags, _ characters: String, _ isRepeat: Bool) -> Bool
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Key codes whose key-down was consumed: their key-up is swallowed too.
    internal var consumedDown: Set<Int64> = []
    /// Key code currently inside `handle(...)` so `stopWhenReleased()` called
    /// from the handler knows that key is still held down.
    internal var activeKeyDown: Int64? = nil
    /// Closing: keep swallowing the held keys' repeats until they're released
    /// (a held Return mustn't reach the app after the paste), then stop.
    internal var isStopping = false

    init(handle: @escaping (_ keyCode: Int64, _ flags: CGEventFlags, _ characters: String, _ isRepeat: Bool) -> Bool) {
        self.handle = handle
    }

    var isActive: Bool { tap != nil }

    func start() {
        isStopping = false
        activeKeyDown = nil
        consumedDown.removeAll()
        guard tap == nil else { return }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: keyConsumerTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// Stops once every consumed key is released (at most 1 s later).
    func stopWhenReleased(passingActiveKeyThrough: Bool = false) {
        if let active = activeKeyDown, !passingActiveKeyThrough {
            consumedDown.insert(active)
        }
        guard tap != nil || activeKeyDown != nil else { return }
        guard !consumedDown.isEmpty else { return stop() }
        isStopping = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            if self?.isStopping == true { self?.stop() }
        }
    }

    func stop() {
        isStopping = false
        activeKeyDown = nil
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        source = nil
        tap = nil
        consumedDown.removeAll()
    }

    fileprivate func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Processes one key event and returns `true` when it should be swallowed.
    internal func processEvent(isKeyUp: Bool, keyCode: Int64, flags: CGEventFlags, characters: String, isRepeat: Bool) -> Bool {
        if isKeyUp {
            let wasConsumed = consumedDown.remove(keyCode) != nil
            if isStopping && consumedDown.isEmpty { stop() }
            return wasConsumed
        }
        if isStopping {
            return consumedDown.contains(keyCode)
        }
        activeKeyDown = keyCode
        let consumed = handle(keyCode, flags, characters, isRepeat)
        activeKeyDown = nil
        guard consumed else { return false }
        if isActive || isStopping {
            consumedDown.insert(keyCode)
        }
        return true
    }
}

private func keyConsumerTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                    userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let owner = Unmanaged<KeyConsumerTap>.fromOpaque(userInfo).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { owner.reenable() }
        return Unmanaged.passUnretained(event)
    }
    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
    let flags = event.flags
    var characters = ""
    if type == .keyDown {
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length, unicodeString: &buffer)
        characters = String(utf16CodeUnits: buffer, count: length)
    }
    let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    let consume: Bool = MainActor.assumeIsolated {
        owner.processEvent(isKeyUp: type == .keyUp, keyCode: keyCode, flags: flags, characters: characters, isRepeat: isRepeat)
    }
    return consume ? nil : Unmanaged.passUnretained(event)
}
