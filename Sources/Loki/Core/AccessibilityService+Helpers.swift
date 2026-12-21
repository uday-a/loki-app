@preconcurrency import ApplicationServices
import AppKit
import Foundation
import os

extension AccessibilityService {
    // MARK: - Private Helpers

    // Conditional casts to CF types always succeed, so verify the CFTypeID first,
    // then convert. The downcast is sound because the type was just checked.
    static func axUIElement(from object: AnyObject?) -> AXUIElement? {
        guard let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(object, to: AXUIElement.self)
    }

    static func axValue(from object: AnyObject?) -> AXValue? {
        guard let object, CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(object, to: AXValue.self)
    }

    func textLength(of element: AXUIElement) -> Int? {
        var countObj: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &countObj) == .success,
           let count = countObj as? NSNumber {
            return count.intValue
        }

        var valueObj: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueObj) == .success,
           let value = valueObj as? String {
            return (value as NSString).length
        }

        return nil
    }

    /// An underline must belong to the requested characters. The selection or
    /// field-frame fallbacks used by the floating icon are too coarse here.
    func wordBounds(in element: AXUIElement, range: CFRange, word: String) -> CGRect? {
        if let rect = exactRangeBounds(element: element, range: range), rect.width > 0, rect.height > 0 { return rect }
        guard let field = stringValue(of: element), let leaf = editorWord(in: element, field: field, range: range, word: word) else { return nil }
        return exactRangeBounds(element: leaf.element, range: leaf.local)
    }

    /// AXValue can add paragraph or layout newlines between Chromium text leaves.
    /// In-leaf newlines, emoji and UTF-16 offsets are part of the renderer text.
    func editorWord(in root: AXUIElement, field: String, range: CFRange, word: String)
        -> (element: AXUIElement, local: CFRange, renderer: CFRange)? {
        let source = field as NSString
        let wanted = NSRange(location: range.location, length: range.length)
        var stack = [root]
        var cursor = 0
        var rendererOffset = 0
        var visited = 0
        while let node = stack.popLast(), visited < 128 {
            visited += 1
            if slackAXValue(kAXRoleAttribute, in: node) as? String == kAXStaticTextRole {
                guard let leaf = stringValue(of: node), !leaf.isEmpty else { continue }
                let remaining = NSRange(location: cursor, length: source.length - cursor)
                let span = source.range(of: leaf, options: .literal, range: remaining)
                guard span.location != NSNotFound else { return nil }
                if NSIntersectionRange(span, wanted) == wanted {
                    let local = CFRange(location: wanted.location - span.location, length: wanted.length)
                    guard (leaf as NSString).substring(with: NSRange(location: local.location, length: local.length)) == word else { return nil }
                    return (node, local, CFRange(location: rendererOffset + local.location, length: local.length))
                }
                cursor = NSMaxRange(span)
                rendererOffset += leaf.utf16.count
                if cursor > wanted.location { return nil }
            } else {
                let children = slackAXValue(kAXChildrenAttribute, in: node) as? [AnyObject] ?? []
                stack.append(contentsOf: children.prefix(128 - visited).reversed().compactMap(Self.axUIElement(from:)))
            }
        }
        return nil
    }

    func selectSlackWord(_ word: String, range: CFRange, in element: AXUIElement, field: String) -> Bool {
        if exactSelection(range, in: element, fullText: field) { return true }
        let renderer = editorWord(in: element, field: field, range: range, word: word)?.renderer
        let candidates = renderer.map { $0.location != range.location ? [$0, range] : [range] } ?? [range]
        for candidate in candidates {
            guard stringValue(of: element) == field, let app = NSWorkspace.shared.frontmostApplication,
                  let focused = focusedEditableElement(in: app), CFEqual(element, focused) else { return false }
            guard selectRange(candidate, in: element) else { continue }
            let deadline = ContinuousClock.now + .milliseconds(80)
            repeat {
                if exactSelection(range, in: element, fullText: field) { return true }
                _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
            } while ContinuousClock.now < deadline
        }
        return false
    }

    private func exactRangeBounds(element: AXUIElement, range: CFRange) -> CGRect? {
        var mutableRange = range
        if let rangeVal = AXValueCreate(.cfRange, &mutableRange) {
            var rectObj: AnyObject?
            let err = AXUIElementCopyParameterizedAttributeValue(
                element,
                kAXBoundsForRangeParameterizedAttribute as CFString,
                rangeVal,
                &rectObj
            )

            if err == .success, let axVal = Self.axValue(from: rectObj) {
                var cgRect = CGRect.zero
                if AXValueGetValue(axVal, .cgRect, &cgRect),
                   (cgRect.width > 0 || cgRect.height > 0),
                   (abs(cgRect.origin.x) > 1 || abs(cgRect.origin.y) > 1) {
                    return convertAccessibilityRectToAppKitScreen(cgRect)
                }
            }
        }

        return nil
    }

    func getBoundsForRange(element: AXUIElement, range: CFRange) -> CGRect? {
        var mutableRange = range
        if mutableRange.length == 0 {
            if let length = textLength(of: element), mutableRange.location >= length {
                // Bumping the caret range to length 1 would run past the end of the
                // text; query the character ending at the caret instead.
                if mutableRange.location > 0 {
                    mutableRange = CFRange(location: mutableRange.location - 1, length: 1)
                } else {
                    mutableRange.length = 1
                }
            } else {
                mutableRange.length = 1
            }
        }

        if let bounds = exactRangeBounds(element: element, range: mutableRange) { return bounds }

        // Chromium/Electron fallback: AXBoundsForRange returns (0,0,0,0) on
        // contenteditable fields (like Slack), whereas AXBoundsForTextMarkerRange
        // on AXSelectedTextMarkerRange returns the accurate selection/caret bounds.
        var markerRangeObj: AnyObject?
        if AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &markerRangeObj) == .success,
           let mr = markerRangeObj {
            var boundsObj: AnyObject?
            let bErr = AXUIElementCopyParameterizedAttributeValue(
                element,
                "AXBoundsForTextMarkerRange" as CFString,
                mr as CFTypeRef,
                &boundsObj
            )
            if bErr == .success, let axVal = Self.axValue(from: boundsObj) {
                var mRect = CGRect.zero
                if AXValueGetValue(axVal, .cgRect, &mRect),
                   (mRect.width > 0 || mRect.height > 0),
                   (abs(mRect.origin.x) > 1 || abs(mRect.origin.y) > 1) {
                    return convertAccessibilityRectToAppKitScreen(mRect)
                }
            }
        }

        // Chromium/Electron leaf fallback:
        // Some Chromium editors return (0,0,0,0) on the outer AXTextArea but
        // expose accurate range/element bounds on AXStaticText descendants.
        if let staticLeafRect = boundsFromStaticTextDescendants(of: element, range: mutableRange) {
            return staticLeafRect
        }

        // Element frame fallback so the popup/icon stays anchored to the input field.
        var origin = CGPoint.zero
        var posObj: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posObj) == .success,
           let posVal = Self.axValue(from: posObj) {
            _ = AXValueGetValue(posVal, .cgPoint, &origin)
        }
        var size = CGSize.zero
        var sizeObj: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeObj) == .success,
           let sizeVal = Self.axValue(from: sizeObj) {
            _ = AXValueGetValue(sizeVal, .cgSize, &size)
        }
        if size.width > 10 && size.height > 10 && (abs(origin.x) > 1 || abs(origin.y) > 1) {
            return convertAccessibilityRectToAppKitScreen(CGRect(origin: origin, size: size))
        }

        return nil
    }

    /// Walks up to 24 descendants looking for `AXStaticText` leaf nodes whose
    /// text slice covers `range`, returning the leaf's range bounds when available.
    private func boundsFromStaticTextDescendants(of root: AXUIElement, range: CFRange) -> CGRect? {
        var queue: [AXUIElement] = [root]
        var visited = 0
        var cursor = 0

        while !queue.isEmpty && visited < 24 {
            let current = queue.removeFirst()
            visited += 1

            var roleObj: AnyObject?
            let role = (AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &roleObj) == .success)
                ? (roleObj as? String) : nil

            if role == (kAXStaticTextRole as String), let leafText = stringValue(of: current), !leafText.isEmpty {
                let leafLen = (leafText as NSString).length
                let leafStart = cursor
                let leafEnd = cursor + leafLen
                cursor = leafEnd

                if range.location >= leafStart && range.location < leafEnd {
                    var localRange = CFRange(
                        location: max(0, range.location - leafStart),
                        length: max(1, min(range.length, leafEnd - range.location))
                    )
                    if let rangeVal = AXValueCreate(.cfRange, &localRange) {
                        var rectObj: AnyObject?
                        if AXUIElementCopyParameterizedAttributeValue(
                            current,
                            kAXBoundsForRangeParameterizedAttribute as CFString,
                            rangeVal,
                            &rectObj
                        ) == .success,
                           let axVal = Self.axValue(from: rectObj) {
                            var cgRect = CGRect.zero
                            if AXValueGetValue(axVal, .cgRect, &cgRect),
                               (cgRect.width > 0 || cgRect.height > 0),
                               (abs(cgRect.origin.x) > 1 || abs(cgRect.origin.y) > 1) {
                                return convertAccessibilityRectToAppKitScreen(cgRect)
                            }
                        }
                    }
                }
                continue
            }

            var childrenObj: AnyObject?
            if AXUIElementCopyAttributeValue(current, kAXChildrenAttribute as CFString, &childrenObj) == .success,
               let children = childrenObj as? [AnyObject] {
                for child in children.prefix(12) {
                    if let axChild = Self.axUIElement(from: child) {
                        queue.append(axChild)
                    }
                }
            }
        }
        return nil
    }

    /// Flips a Quartz screen rect (origin top-left) into AppKit screen coordinates (origin bottom-left).
    /// The part of a text element that is actually on screen (AX / top-left
    /// coordinates): the element clipped to its nearest scroll view and its
    /// window. Falls back to the element when clipping leaves nothing usable.
    nonisolated static func visibleFieldRect(element: CGRect, scrollArea: CGRect?, window: CGRect?) -> CGRect {
        var rect = element
        for clip in [scrollArea, window].compactMap({ $0 }) where clip.width > 0 && clip.height > 0 {
            let clipped = rect.intersection(clip)
            if !clipped.isNull, clipped.width > 40, clipped.height > 12 { rect = clipped }
        }
        return rect
    }

    func frame(of el: AXUIElement) -> CGRect? {
        var posObj: AnyObject?, sizeObj: AnyObject?
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posObj) == .success,
              let posVal = Self.axValue(from: posObj), AXValueGetValue(posVal, .cgPoint, &origin),
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeObj) == .success,
              let sizeVal = Self.axValue(from: sizeObj), AXValueGetValue(sizeVal, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// Nearest AXScrollArea ancestor's frame (up to 8 levels), if any.
    func frame(ofNearestScrollAreaAbove el: AXUIElement) -> CGRect? {
        var current: AXUIElement? = el
        for _ in 0..<8 {
            var parentObj: AnyObject?
            guard let node = current,
                  AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentObj) == .success,
                  let parent = Self.axUIElement(from: parentObj) else { return nil }
            var roleObj: AnyObject?
            if AXUIElementCopyAttributeValue(parent, kAXRoleAttribute as CFString, &roleObj) == .success,
               (roleObj as? String) == (kAXScrollAreaRole as String) {
                return frame(of: parent)
            }
            current = parent
        }
        return nil
    }

    func frame(ofWindowOf el: AXUIElement) -> CGRect? {
        var windowObj: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXWindowAttribute as CFString, &windowObj) == .success,
              let window = Self.axUIElement(from: windowObj) else { return nil }
        return frame(of: window)
    }

    internal static func flippedRect(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        let flippedY = primaryHeight - rect.origin.y - rect.height
        return CGRect(x: rect.origin.x, y: flippedY, width: rect.width, height: rect.height)
    }

    private func convertAccessibilityRectToAppKitScreen(_ axRect: CGRect) -> CGRect {
        guard let primaryScreen = NSScreen.screens.first else { return axRect }
        return Self.flippedRect(axRect, primaryHeight: primaryScreen.frame.height)
    }

    func getDefaultCaretRect() -> CGRect {
        let mouseLoc = NSEvent.mouseLocation
        return CGRect(x: mouseLoc.x, y: mouseLoc.y, width: 2, height: 18)
    }
}
