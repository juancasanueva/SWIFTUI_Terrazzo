import CoreGraphics

/// A window moving from one frame to another of the same size, shown a step at a time.
struct WindowSlide: Equatable, Sendable {
    var from: CGRect
    var to: CGRect

    /// Where the window is at `progress`, 0 at the start and 1 at the end. It covers most of the way early
    /// and settles gently, so the movement reads as one push.
    func frame(at progress: Double) -> CGRect {
        let clamped = min(max(progress, 0), 1)
        let eased = CGFloat(1 - pow(1 - clamped, 3))
        return CGRect(
            x: from.minX + (to.minX - from.minX) * eased, y: from.minY + (to.minY - from.minY) * eased,
            width: to.width, height: to.height)
    }
}

/// A slide under way, and the frame last sent to its window. Borders and bars follow that frame, not the
/// clock, so they never run ahead of the window.
struct SlideInProgress: Equatable, Sendable {
    let slide: WindowSlide
    let start: ContinuousClock.Instant
    private(set) var shown: CGRect
    private(set) var arrived = false

    init(_ slide: WindowSlide, start: ContinuousClock.Instant) {
        self.slide = slide
        self.start = start
        shown = slide.from
    }

    /// The step to send at `now`, remembered as shown; the step that reaches the end arrives.
    mutating func step(at now: ContinuousClock.Instant) -> CGRect {
        let progress = (now - start) / StripSlides.duration
        shown = slide.frame(at: progress)
        if progress >= 1 { arrived = true }
        return shown
    }

    /// Skips the rest of the way, for a window too slow to keep up.
    mutating func finish() -> CGRect {
        shown = slide.to
        arrived = true
        return shown
    }
}

/// Which windows slide when a scrolling strip moves, instead of jumping to their new place.
enum StripSlides {
    static let duration: Duration = .milliseconds(200)
    /// Rounding slack: frames this close count as the same.
    private static let tolerance: CGFloat = 1.5

    /// `previous` and `next` are the windows' frames on the strip before and after, `live` where the windows
    /// on screen are now. A window slides when it moves without changing size and is on the display before
    /// or after. Nothing slides past an edge that isn't in `freeSides`: a display beside it would show it.
    static func slides(
        previous: [WindowID: CGRect], next: [WindowID: CGRect], live: [WindowID: CGRect], display: CGRect,
        freeSides: Set<Direction>
    ) -> [WindowID: WindowSlide] {
        var result: [WindowID: WindowSlide] = [:]
        for (id, to) in next {
            guard let from = live[id] ?? previous[id],
                abs(from.width - to.width) < tolerance, abs(from.height - to.height) < tolerance,
                abs(from.minX - to.minX) >= tolerance || abs(from.minY - to.minY) >= tolerance,
                from.intersects(display) || to.intersects(display),
                !spills(from, display: display, freeSides: freeSides),
                !spills(to, display: display, freeSides: freeSides)
            else { continue }
            result[id] = WindowSlide(from: from, to: to)
        }
        return result
    }

    private static func spills(_ frame: CGRect, display: CGRect, freeSides: Set<Direction>) -> Bool {
        (frame.minX < display.minX - tolerance && !freeSides.contains(.left))
            || (frame.maxX > display.maxX + tolerance && !freeSides.contains(.right))
    }
}
