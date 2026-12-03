import Foundation
import Testing
@testable import Terrazzo

@MainActor
struct ClosedWindowFocusTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    @Test func nothingClosedRefocusesNothing() {
        var closed = ClosedWindowFocus()
        #expect(closed.displayToRefocus(focusIsShown: false, at: start) == nil)
    }

    @Test func focusLandingNowhereGoesBackToTheDisplay() {
        var closed = ClosedWindowFocus()
        closed.closed(on: "A", at: start)
        #expect(closed.displayToRefocus(focusIsShown: false, at: start.addingTimeInterval(0.2)) == "A")
    }

    @Test func focusLandingOnAShownWindowIsKept() {
        var closed = ClosedWindowFocus()
        closed.closed(on: "A", at: start)
        #expect(closed.displayToRefocus(focusIsShown: true, at: start.addingTimeInterval(0.2)) == nil)
        #expect(closed.displayToRefocus(focusIsShown: false, at: start.addingTimeInterval(0.4)) == nil)
    }

    @Test func macOSPickingAnotherAppLaterIsCorrectedAgain() {
        var closed = ClosedWindowFocus()
        closed.closed(on: "A", at: start)
        #expect(closed.displayToRefocus(focusIsShown: false, at: start.addingTimeInterval(0.1)) == "A")
        #expect(closed.displayToRefocus(focusIsShown: false, at: start.addingTimeInterval(0.5)) == "A")
    }

    @Test func itExpires() {
        var closed = ClosedWindowFocus()
        closed.closed(on: "A", at: start)
        #expect(closed.displayToRefocus(focusIsShown: false, at: start.addingTimeInterval(1.5)) == nil)
        #expect(closed.isPending(at: start.addingTimeInterval(0.1)) == false)
    }

    @Test func isPendingUntilFocusLandsOnAShownWindow() {
        var closed = ClosedWindowFocus()
        closed.closed(on: "A", at: start)
        #expect(closed.isPending(at: start.addingTimeInterval(0.1)))
        _ = closed.displayToRefocus(focusIsShown: true, at: start.addingTimeInterval(0.2))
        #expect(closed.isPending(at: start.addingTimeInterval(0.3)) == false)
    }
}
