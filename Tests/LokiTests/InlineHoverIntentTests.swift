import Foundation
import Testing
@testable import Loki

struct InlineHoverIntentTests {
    private let first = NSRange(location: 6, length: 4)
    private let second = NSRange(location: 15, length: 4)

    @Test func typingUnderAParkedPointerRequiresLeavingAndReenteringTheWord() {
        var hover = InlineHoverIntent()
        hover.suppressed = first
        #expect(hover.pointerMoved(over: first, alreadyOpen: false) == false)
        #expect(hover.pointerMoved(over: first, alreadyOpen: false) == false)
        #expect(hover.pointerMoved(over: nil, alreadyOpen: false) == false)
        #expect(hover.pointerMoved(over: first, alreadyOpen: false) == true)
        #expect(hover.pointerMoved(over: first, alreadyOpen: true) == false)
    }

    @Test func dismissingOneOccurrenceAllowsAnImmediateHoverOnAnother() {
        var hover = InlineHoverIntent(suppressed: first)
        #expect(hover.pointerMoved(over: second, alreadyOpen: false) == true)
        hover.suppressed = second
        #expect(hover.pointerMoved(over: second, alreadyOpen: false) == false)
        #expect(hover.pointerMoved(over: first, alreadyOpen: false) == true)
    }
}
