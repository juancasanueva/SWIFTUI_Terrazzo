import Foundation

/// Remembers that the focused window just closed, or its app quit. macOS then hands focus to an app of its
/// choosing, often one with no window here or a window on another workspace, and sometimes only after a
/// moment. Until focus lands on a showing window, the next window of the workspace takes it.
struct ClosedWindowFocus: Equatable {
    /// How long after the close macOS may still be picking an app.
    static let settleTime: TimeInterval = 1.0

    private var display: String?
    private var closedAt: Date?

    mutating func closed(on display: String, at now: Date) {
        self.display = display
        closedAt = now
    }

    func isPending(at now: Date) -> Bool {
        guard display != nil, let closedAt else { return false }
        return now.timeIntervalSince(closedAt) < Self.settleTime
    }

    /// The display whose showing window should take focus, given where focus landed.
    mutating func displayToRefocus(focusIsShown: Bool, at now: Date) -> String? {
        guard isPending(at: now), !focusIsShown else {
            display = nil
            closedAt = nil
            return nil
        }
        return display
    }
}
