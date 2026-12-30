import CoreGraphics
import Foundation

extension WorkspaceKey {
    /// The scratchpad is the workspace below the numbered ones. It shows over whichever of them is showing.
    static let scratchpadNumber = 0

    static func scratchpad(on display: String, space: UInt64) -> WorkspaceKey {
        WorkspaceKey(display: display, space: space, virtual: scratchpadNumber)
    }

    var isScratchpad: Bool { virtual == Self.scratchpadNumber }
}

/// A window that floats in the scratchpad. Unlike other floating windows, it hides with its workspace.
struct FloatingWindow: Codable, Equatable, Sendable {
    var id: WindowID
    /// From the middle of the screen to the middle of the window, so it keeps its place on any display.
    /// Nil until known.
    var offset: CGPoint?
}

enum ScratchpadLayout {
    /// How much of the screen the scratchpad takes each way, so the workspace behind stays in sight.
    static let share: CGFloat = 0.8

    static func area(in screen: CGRect) -> CGRect {
        let size = CGSize(width: (screen.width * share).rounded(), height: (screen.height * share).rounded())
        return CGRect(
            x: (screen.midX - size.width / 2).rounded(), y: (screen.midY - size.height / 2).rounded(),
            width: size.width, height: size.height)
    }

    /// Where the label naming it goes: in the middle of the room left below it.
    static func labelFrame(_ size: CGSize, in screen: CGRect) -> CGRect {
        let middle = (area(in: screen).maxY + screen.maxY) / 2
        return CGRect(
            x: (screen.midX - size.width / 2).rounded(), y: (middle - size.height / 2).rounded(),
            width: size.width, height: size.height)
    }

    static func offset(of window: CGRect, in screen: CGRect) -> CGPoint {
        CGPoint(x: window.midX - screen.midX, y: window.midY - screen.midY)
    }

    /// Where a floating window goes: its place, moved as little as needed to be on the screen, with its title
    /// bar in reach if it is larger than the screen.
    static func origin(of size: CGSize, offset: CGPoint?, in screen: CGRect) -> CGPoint {
        let offset = offset ?? .zero
        let x = screen.midX + offset.x - size.width / 2
        let y = screen.midY + offset.y - size.height / 2
        return CGPoint(
            x: max(min(x, screen.maxX - size.width), screen.minX),
            y: max(min(y, screen.maxY - size.height), screen.minY))
    }
}

extension TilingContext {
    /// Adds the scratchpad over its display's workspace. It goes first: a point in both is in the scratchpad.
    mutating func open(_ scratchpad: WorkspaceKey) {
        guard let screen = screens.first(where: {
            $0.key.display == scratchpad.display && $0.key.space == scratchpad.space
        }) else { return }
        screens.insert(ScreenGeometry(key: scratchpad, area: ScratchpadLayout.area(in: screen.area)), at: 0)
    }

    /// One screen per display, with the numbered workspace showing there.
    var numberedScreens: [ScreenGeometry] { screens.filter { !$0.key.isScratchpad } }

    /// The screens with nothing over them: the open scratchpad covers the workspace behind it.
    var frontScreens: [ScreenGeometry] {
        let covered = screens.first(where: \.key.isScratchpad)?.key.display
        return screens.filter { $0.key.isScratchpad || $0.key.display != covered }
    }
}

extension TilingState {
    func isFloatingInScratchpad(_ id: WindowID) -> Bool {
        workspaces.contains { $0.key.isScratchpad && $0.value.floating.contains { $0.id == id } }
    }

    mutating func setFloatingOffset(_ offset: CGPoint, of id: WindowID, on key: WorkspaceKey) {
        guard let index = workspaces[key]?.floating.firstIndex(where: { $0.id == id }) else { return }
        workspaces[key]?.floating[index].offset = offset
    }

    /// The windows in sight while a workspace shows, back to front as they first appear.
    func windowsInSight(on key: WorkspaceKey) -> [WindowID] {
        guard let workspace = workspaces[key] else { return [] }
        return workspace.tiles.compactMap(\.windows.first) + workspace.overflow + workspace.floating.map(\.id)
    }

    /// The window that takes focus when a workspace shows.
    func windowToFocus(on key: WorkspaceKey) -> WindowID? {
        guard let workspace = workspaces[key] else { return nil }
        return workspace.tiles[safe: workspace.activeTile]?.windows.first ?? workspace.tiles.first?.windows.first
            // Hidden, the scratchpad isn't laid out again when a tile frees room for a window waiting in it.
            ?? workspace.floating.last?.id ?? (key.isScratchpad ? workspace.overflow.first : nil)
    }
}

/// The scratchpad while it is open. macOS can't keep other apps' windows on top, so the scratchpad hides when
/// focus goes to a window outside it. Focus takes a moment to settle, and can touch another window of an app
/// on its way to the one asked for.
struct ScratchpadSession: Equatable {
    enum Landing { case inside, outside, unclear }

    /// What is known about a focused window that no workspace holds.
    struct Untracked {
        var isTileable: Bool
        /// Its app has a window in the scratchpad.
        var sharesApp: Bool
    }

    /// How long apps get to take focus after the scratchpad opens.
    static let arrivalTime: TimeInterval = 1
    /// How long focus must stay outside to count.
    static let confirmation: TimeInterval = 0.12

    let key: WorkspaceKey
    /// The window that had focus before, which gets it back.
    let returnWindow: WindowID?
    let openedAt: Date
    private var hasArrived = false
    private var outsideSince: Date?

    init(key: WorkspaceKey, returnWindow: WindowID?, openedAt: Date) {
        self.key = key
        self.returnWindow = returnWindow
        self.openedAt = openedAt
    }

    /// Focus is outside, but may only be passing through.
    var isLosingFocus: Bool { outsideSince != nil }

    /// Where a window sits. `untracked` is nil for a window nothing is known about, like Terrazzo's own.
    static func landing(on key: WorkspaceKey?, scratchpad: WorkspaceKey, untracked: Untracked?) -> Landing {
        if let key { return key == scratchpad ? .inside : .outside }
        guard let untracked else { return .unclear }
        // A dialog of an app in the scratchpad belongs to it; an ordinary window left floating doesn't.
        return !untracked.isTileable && untracked.sharesApp ? .inside : .outside
    }

    /// Once the scratchpad is empty, whether focus goes back to the window that had it before. It stays with the
    /// last window used inside, `lastInside`, when that one was taken out rather than closed, and with this app
    /// while the user works in it.
    static func givesFocusBack(
        focused: WindowID?, lastInside: WindowID?, isMinimized: Bool, inThisApp: Bool
    ) -> Bool {
        guard !inThisApp else { return false }
        guard let focused, focused == lastInside else { return true }
        return isMinimized
    }

    /// Notes where focus is, and says whether the user has left the scratchpad.
    mutating func hasLeft(_ landing: Landing, at now: Date) -> Bool {
        switch landing {
        case .inside:
            hasArrived = true
            outsideSince = nil
        case .unclear:
            outsideSince = nil
        case .outside:
            guard hasArrived || now.timeIntervalSince(openedAt) >= Self.arrivalTime else { return false }
            guard let outsideSince else {
                outsideSince = now
                return false
            }
            return now.timeIntervalSince(outsideSince) >= Self.confirmation
        }
        return false
    }
}

/// When each window in sight was first listed, to tell a tab just selected from a window that was there before.
struct WindowArrivals {
    /// The old and the new tab can be listed together for a moment.
    static let recency: TimeInterval = 1

    private var since: [WindowID: Date] = [:]

    mutating func listed(_ windows: Set<WindowID>, at now: Date) {
        since = Dictionary(uniqueKeysWithValues: windows.map { ($0, since[$0] ?? now) })
    }

    func recent(at now: Date) -> Set<WindowID> {
        Set(since.filter { now.timeIntervalSince($0.value) < Self.recency }.keys)
    }
}

/// Keeps the scratchpad over the workspace: activating an app brings all its windows forward, including the
/// ones behind the scratchpad.
enum ScratchpadOrder {
    static func isCovered(
        _ scratchpad: [WindowID], by behind: Set<WindowID>, frontToBack: [StackedWindow]
    ) -> Bool {
        frontToBack.enumerated().contains { index, window in
            behind.contains(window.id)
                && frontToBack[(index + 1)...].contains {
                    scratchpad.contains($0.id) && $0.frame.intersects(window.frame)
                }
        }
    }

    /// The order to raise its windows in to keep them as they are among themselves. Raising can take the
    /// keyboard within an app, so the focused window goes last and keeps it.
    static func raising(
        _ scratchpad: [WindowID], focused: WindowID?, frontToBack: [StackedWindow]
    ) -> [WindowID] {
        let backToFront = frontToBack.reversed().map(\.id).filter(scratchpad.contains)
        let unlisted = scratchpad.filter { !backToFront.contains($0) }
        return CleanSpaceOrder.raising(unlisted + backToFront, focused: focused)
    }
}
