import CoreGraphics
import Testing
@testable import Terrazzo

@MainActor
struct StripSlidesTests {
    let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    private func column(_ x: CGFloat, width: CGFloat = 960) -> CGRect {
        CGRect(x: x, y: 0, width: width, height: 1080)
    }

    private func slides(
        previous: [WindowID: CGRect], next: [WindowID: CGRect], live: [WindowID: CGRect] = [:],
        free: Set<Direction> = [.left, .right]
    ) -> [WindowID: WindowSlide] {
        StripSlides.slides(previous: previous, next: next, live: live, display: display, freeSides: free)
    }

    @Test func aColumnOnScreenSlidesFromWhereItIsToItsNewPlace() {
        let result = slides(previous: [1: column(960)], next: [1: column(0)], live: [1: column(960)])
        #expect(result == [1: WindowSlide(from: column(960), to: column(0))])
    }

    @Test func aSlideStartsFromWhereTheWindowIsNowEvenMidWay() {
        let result = slides(previous: [1: column(960)], next: [1: column(0)], live: [1: column(500)])
        #expect(result[1]?.from == column(500))
    }

    @Test func aParkedColumnSlidesInFromItsPlaceOnTheStrip() {
        let result = slides(previous: [2: column(1920)], next: [2: column(960)])
        #expect(result == [2: WindowSlide(from: column(1920), to: column(960))])
    }

    @Test func aColumnLeavingSlidesOutAlongTheStrip() {
        let result = slides(previous: [1: column(0)], next: [1: column(-960)], live: [1: column(0)])
        #expect(result == [1: WindowSlide(from: column(0), to: column(-960))])
    }

    @Test func nothingSlidesPastAnEdgeThatTouchesAnotherDisplay() {
        // Coming in from the right and leaving to the left would both show on a display beside it.
        let entering = slides(previous: [2: column(1920)], next: [2: column(960)], free: [.left])
        #expect(entering.isEmpty)
        let leaving = slides(
            previous: [1: column(0)], next: [1: column(-960)], live: [1: column(0)], free: [.right])
        #expect(leaving.isEmpty)
    }

    @Test func aWindowThatChangesSizeJumps() {
        let result = slides(previous: [1: column(0)], next: [1: column(0, width: 640)], live: [1: column(0)])
        #expect(result.isEmpty)
    }

    @Test func windowsThatStayPutOrStayOffScreenDoNotSlide() {
        let result = slides(
            previous: [1: column(0), 5: column(3840)], next: [1: column(0), 5: column(2880)],
            live: [1: column(0)])
        #expect(result.isEmpty)
    }

    @Test func aSlideEasesOutFromStartToEnd() {
        let slide = WindowSlide(from: column(0), to: column(1000))
        #expect(slide.frame(at: 0) == column(0))
        #expect(slide.frame(at: 1) == column(1000))
        // Most of the way is covered early, then it settles.
        #expect(slide.frame(at: 0.5).minX > 500)
        #expect(slide.frame(at: 0.5).size == column(0).size)
        #expect(slide.frame(at: 2) == column(1000))
        #expect(slide.frame(at: -1) == column(0))
    }

    @Test func aSlideShowsWhereItStartsUntilAStepIsSent() {
        let start = ContinuousClock.now
        let running = SlideInProgress(WindowSlide(from: column(0), to: column(1000)), start: start)
        #expect(running.shown == column(0))
        #expect(!running.arrived)
    }

    @Test func aSlideShowsTheLastStepSentNotWhereTheClockIsNow() {
        let start = ContinuousClock.now
        let slide = WindowSlide(from: column(0), to: column(1000))
        var running = SlideInProgress(slide, start: start)
        let sent = running.step(at: start + StripSlides.duration / 4)
        #expect(sent == slide.frame(at: 0.25))
        // However much time passes, the border goes where the window was last sent.
        #expect(running.shown == sent)
        #expect(!running.arrived)
    }

    @Test func aSlideArrivesOnTheStepThatReachesItsEnd() {
        let start = ContinuousClock.now
        var running = SlideInProgress(WindowSlide(from: column(0), to: column(1000)), start: start)
        let sent = running.step(at: start + StripSlides.duration)
        #expect(sent == column(1000))
        #expect(running.shown == column(1000))
        #expect(running.arrived)
    }

    @Test func aSlideCutShortJumpsToItsEnd() {
        let start = ContinuousClock.now
        var running = SlideInProgress(WindowSlide(from: column(0), to: column(1000)), start: start)
        _ = running.step(at: start + StripSlides.duration / 4)
        #expect(running.finish() == column(1000))
        #expect(running.shown == column(1000))
        #expect(running.arrived)
    }
}
