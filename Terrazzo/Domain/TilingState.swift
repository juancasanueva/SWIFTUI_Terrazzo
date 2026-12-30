import CoreGraphics

typealias WindowID = UInt32

struct WorkspaceKey: Hashable, Codable, Sendable {
    var display: String
    var space: UInt64
    /// The numbered workspace, 1 to 9, or 0 for the scratchpad. A workspace not showing is treated like a Space
    /// not showing.
    var virtual = 1
}

/// Names a divider across layouts, because its frame changes while it is dragged.
struct DividerID: Hashable, Sendable {
    var key: WorkspaceKey
    var slot: Int
    var movesHorizontally: Bool
}

extension LayoutDivider {
    func id(on key: WorkspaceKey) -> DividerID {
        DividerID(key: key, slot: slot, movesHorizontally: movesHorizontally)
    }
}

enum FullScreenBehavior: String, Codable, CaseIterable, Sendable {
    case stack, floatInMiddle
}

enum MoveIntoFullBehavior: String, Codable, CaseIterable, Sendable {
    case swap, stackOnTop
}

enum Direction: Sendable {
    case left, right, up, down
}

struct TilingPolicy: Equatable, Sendable {
    var kind: LayoutKind = .grid
    var kindIsChosen = false
    var count = 3
    var main: MainSize = .half
    var gap: CGFloat = 8
    var whenFull: FullScreenBehavior = .stack
    var movingIntoFull: MoveIntoFullBehavior = .swap
    /// How far one resize press moves an edge, as a fraction of the screen.
    var resizeStep: CGFloat = 0.05
    /// How much of a waiting scrolling column shows at a peeking edge.
    var peekWidth: CGFloat = 40
    /// How wide a scrolling column starts, on workspaces that haven't chosen their own.
    var columnWidth: ScrollingColumnWidth = .half

    init(
        gap: CGFloat = 8, whenFull: FullScreenBehavior = .stack, movingIntoFull: MoveIntoFullBehavior = .swap
    ) {
        self.gap = gap
        self.whenFull = whenFull
        self.movingIntoFull = movingIntoFull
    }
}

struct ScreenGeometry: Equatable, Sendable {
    var key: WorkspaceKey
    var area: CGRect
    /// Sides where the scrolling layout shows the edge of a waiting column instead of a marker.
    var peek: Set<Direction> = []
}

struct TilingContext {
    var screens: [ScreenGeometry]
    var policy: TilingPolicy
    var minimumSize: (String) -> CGSize
}

struct ObservedWindow: Equatable, Sendable {
    var id: WindowID
    var app: String
    var key: WorkspaceKey
    var frame: CGRect
}

/// What the window system currently shows on the active Spaces.
struct Snapshot: Equatable, Sendable {
    var windows: [ObservedWindow]
    var minimized: [WindowID]
    var focused: WindowID?
    var focusedApp: String?
    /// Every window that still exists, on any Space. Unset means unknown.
    var existing: Set<WindowID>?
}

struct Placement: Equatable, Sendable {
    var id: WindowID
    var frame: CGRect
}

struct Plan: Equatable, Sendable {
    var placements: [Placement] = []
    /// Windows on top of their tile, in slot order.
    var showing: [WindowID] = []
    /// Windows to move once to the middle of their screen.
    var centered: [WindowID] = []
    /// Windows of scrolling-layout columns off screen, which wait at the screen's edge.
    var parked: [WindowID] = []

    /// The frames borders and bars take ahead of their windows, leaving out `skipped` ones: sliding windows
    /// follow their own steps, and a window that refused its last frame keeps its border until it takes one,
    /// instead of the border jumping to a frame the window won't take and back.
    func leadingFrames(except skipped: Set<WindowID>) -> [WindowID: CGRect] {
        let leading = placements.filter { !skipped.contains($0.id) }.map { ($0.id, $0.frame) }
        return Dictionary(leading) { $1 }
    }
}

enum Notice: Equatable, Sendable {
    case stacked, spaceFull, maximumSize, minimumSize
    case doesNotFit(app: String)
}

struct Tile: Equatable, Sendable {
    /// The showing window first, then the rest by most recent use.
    var windows: [WindowID]
    /// In the scrolling layout, neighboring tiles with the same name share a column. Nil is a column of its own.
    var column: Int?
    /// In the scrolling layout, the column's share of the screen width, when not the default.
    var width: CGFloat?
    var isFullWidth = false

    /// A fixed order for showing the stack, newest first, so windows keep their place as they take turns.
    var barOrder: [WindowID] { windows.sorted(by: >) }
}

/// The layout and window count a workspace shows, and the most windows that layout fits on its screen.
struct LayoutChoice: Equatable, Sendable {
    var kind: LayoutKind
    var count: Int
    var maxCount: Int
    var isVertical: Bool
    /// How wide the scrolling layout's columns start.
    var columnWidth: ScrollingColumnWidth
    /// True while the workspace has chosen no layout, window count or column width of its own.
    var followsDefaults: Bool
}

struct Workspace: Equatable, Sendable {
    var tiles: [Tile] = []
    var overflow: [WindowID] = []
    /// Windows the user floats, in the scratchpad only: elsewhere they belong to no workspace.
    var floating: [FloatingWindow] = []
    var kind: LayoutKind?
    var count: Int?
    /// In the scrolling layout, how wide columns start. Nil follows the policy.
    var columnWidth: ScrollingColumnWidth?
    var overrides = SizeOverrides()
    var zoomed: WindowID?
    var cleanSet: [WindowID]?
    var activeTile = 0
    /// The limit last applied, to notice when it changed while the Space was away.
    var appliedLimit: Int?
    /// In the scrolling layout, the column at the screen's left edge.
    var firstColumn = 0
    /// In the dwindle layout, how the tiles split the screen. Nil while not in that layout.
    var splits: SplitTree?

    /// Takes the layout, window count and column width `other` chose where this workspace chose none, so a
    /// workspace that moves to another key keeps its choices instead of falling back to the defaults.
    mutating func adoptChoices(of other: Workspace?) {
        guard let other else { return }
        kind = kind ?? other.kind
        count = count ?? other.count
        columnWidth = columnWidth ?? other.columnWidth
    }
}

struct TilingState: Equatable {
    /// Where a minimized stack member returns: the tile holding the window it shared with.
    private struct Origin: Equatable {
        var key: WorkspaceKey
        var mate: WindowID
    }

    var workspaces: [WorkspaceKey: Workspace] = [:]
    var apps: [WindowID: String] = [:]
    var userFloats: Set<WindowID> = []
    var focused: WindowID?
    private var minimizedOrigins: [WindowID: Origin] = [:]
    private var pendingCenter: [WindowID] = []
    private var lastFrames: [WindowID: CGRect] = [:]
    /// The next name for a scrolling-layout column of more than one tile.
    var nextColumn = 1

    // MARK: Reconciling

    @discardableResult
    mutating func reconcile(_ snapshot: Snapshot, context: TilingContext) -> [Notice] {
        var notices: [Notice] = []
        let activeKeys = Set(context.screens.map(\.key))
        let observed = Dictionary(snapshot.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let minimized = Set(snapshot.minimized)
        var added = snapshot.windows.filter { !isTracked($0.id) && !userFloats.contains($0.id) }

        for key in activeKeys {
            for id in allWindows(on: key) where observed[id] == nil {
                if let index = added.firstIndex(where: { isTabReplacement($0, of: id) }) {
                    replace(id, with: added.remove(at: index))
                } else {
                    // One that only went out of sight, like a minimized one, is still floating when it returns.
                    if isFloatingInScratchpad(id) { userFloats.insert(id) }
                    remove(id, minimized: minimized.contains(id), context: context)
                }
            }
        }

        // Windows closed while their workspace or Space wasn't showing.
        if let existing = snapshot.existing {
            for key in workspaces.keys where !activeKeys.contains(key) {
                for id in allWindows(on: key) where !existing.contains(id) {
                    remove(id, minimized: false, context: context)
                }
            }
        }

        // A window that changed Space, or whose Space is no longer showing on its display, moves to where
        // it now sits and stays in its numbered workspace. Reconnecting a monitor renumbers Spaces, so the
        // display can still be connected while the Space is gone.
        for window in snapshot.windows {
            guard let stored = key(of: window.id), stored != window.key else { continue }
            let spaceShowing = activeKeys.contains { $0.display == stored.display && $0.space == stored.space }
            guard stored.display == window.key.display || !spaceShowing else { continue }
            let target = WorkspaceKey(display: window.key.display, space: window.key.space, virtual: stored.virtual)
            guard target != stored else { continue }
            let left = workspaces[stored]
            remove(window.id, minimized: false, context: context)
            if let float = left?.floating.first(where: { $0.id == window.id }) {
                apps[window.id] = window.app
                workspaces[target, default: Workspace()].floating.append(float)
            } else if activeKeys.contains(target) {
                added.append(ObservedWindow(id: window.id, app: window.app, key: target, frame: window.frame))
            } else {
                // Limits of a workspace that isn't showing are unknown; it is normalized when it returns.
                apps[window.id] = window.app
                workspaces[target, default: Workspace()].adoptChoices(of: left)
                workspaces[target, default: Workspace()].tiles.append(Tile(windows: [window.id]))
            }
        }

        // Floats on other Spaces or in hidden apps are missing from the snapshot but still exist.
        if let existing = snapshot.existing { userFloats = userFloats.filter(existing.contains) }
        pendingCenter = pendingCenter.filter { observed[$0] != nil }

        for window in added where activeKeys.contains(window.key) {
            apps[window.id] = window.app
            notices += place(window, context: context)
        }

        // Settings, rotation or another Space may have changed what this screen allows.
        for key in activeKeys { applyLimit(on: key, context: context) }

        if let id = snapshot.focused {
            noteFocus(id, app: snapshot.focusedApp, context: context)
        }
        focused = snapshot.focused
        return notices
    }

    private func isTracked(_ id: WindowID) -> Bool { key(of: id) != nil }

    func key(of id: WindowID) -> WorkspaceKey? {
        workspaces.first { _, workspace in
            workspace.tiles.contains { $0.windows.contains(id) } || workspace.overflow.contains(id)
                || workspace.floating.contains { $0.id == id } || (workspace.cleanSet?.contains(id) ?? false)
        }?.key
    }

    func allWindows(on key: WorkspaceKey) -> [WindowID] {
        guard let workspace = workspaces[key] else { return [] }
        var ids = workspace.tiles.flatMap(\.windows) + workspace.overflow + workspace.floating.map(\.id)
        for id in workspace.cleanSet ?? [] where !ids.contains(id) { ids.append(id) }
        return ids
    }

    private func isTabReplacement(_ window: ObservedWindow, of id: WindowID) -> Bool {
        guard apps[id] == window.app, let last = lastFrames[id] else { return false }
        return abs(last.minX - window.frame.minX) < 2 && abs(last.minY - window.frame.minY) < 2
            && abs(last.width - window.frame.width) < 2 && abs(last.height - window.frame.height) < 2
    }

    /// How much a tab bar can add to a window's height.
    private static let tabBarRoom: CGFloat = 40

    /// Follows windows floating in the open scratchpad from one native tab to the next: each tab is a window of
    /// its own, and only the selected one is listed. `listed` is every window in sight, tileable or not, and
    /// `arrivals` those just listed: one that was there before can't be the tab that took over.
    mutating func followFloatingTabs(
        on scratchpad: WorkspaceKey, among listed: [ObservedWindow], arrivals: Set<WindowID>
    ) {
        for id in workspaces[scratchpad]?.floating.map(\.id) ?? [] where !listed.contains(where: { $0.id == id }) {
            guard let last = lastFrames[id],
                let tab = listed.first(where: {
                    arrivals.contains($0.id) && !isTracked($0.id) && $0.app == apps[id]
                        && abs(last.minX - $0.frame.minX) < 2 && abs(last.width - $0.frame.width) < 2
                        && abs(last.minY - $0.frame.minY) < Self.tabBarRoom
                        && abs(last.maxY - $0.frame.maxY) < Self.tabBarRoom
                })
            else { continue }
            replace(id, with: tab)
            userFloats.remove(tab.id)
        }
        // No pass places these windows, so where they were is known only from what was seen.
        for window in listed where isFloatingInScratchpad(window.id) { lastFrames[window.id] = window.frame }
    }

    private mutating func replace(_ old: WindowID, with window: ObservedWindow) {
        guard let key = key(of: old), var workspace = workspaces[key] else { return }
        for index in workspace.tiles.indices {
            workspace.tiles[index].windows = workspace.tiles[index].windows.map { $0 == old ? window.id : $0 }
        }
        workspace.overflow = workspace.overflow.map { $0 == old ? window.id : $0 }
        for index in workspace.floating.indices where workspace.floating[index].id == old {
            workspace.floating[index].id = window.id
        }
        workspace.cleanSet = workspace.cleanSet?.map { $0 == old ? window.id : $0 }
        if workspace.zoomed == old { workspace.zoomed = window.id }
        workspaces[key] = workspace
        apps[window.id] = window.app
        lastFrames[window.id] = lastFrames.removeValue(forKey: old)
        apps[old] = nil
    }

    private mutating func remove(_ id: WindowID, minimized: Bool, context: TilingContext) {
        guard let key = key(of: id), var workspace = workspaces[key] else { return }
        if minimized, let mate = workspace.tiles.first(where: { $0.windows.contains(id) })?.windows.first(where: { $0 != id }) {
            minimizedOrigins[id] = Origin(key: key, mate: mate)
        }
        let tilesBefore = workspace.tiles.count
        for index in workspace.tiles.indices { workspace.tiles[index].windows.removeAll { $0 == id } }
        if var splits = SplitTree.synced(workspace.splits, count: tilesBefore), workspace.splits != nil {
            // The other side of each emptied tile's split takes its place.
            for index in workspace.tiles.indices.reversed() where workspace.tiles[index].windows.isEmpty {
                splits = splits.removing(index) ?? .leaf
            }
            workspace.splits = splits
        }
        workspace.tiles.removeAll { $0.windows.isEmpty }
        workspace.overflow.removeAll { $0 == id }
        workspace.floating.removeAll { $0.id == id }
        workspace.cleanSet?.removeAll { $0 == id }
        if workspace.zoomed == id { workspace.zoomed = nil }
        workspaces[key] = workspace
        lastFrames[id] = nil
        if !minimized { apps[id] = nil }
        // A closed dwindle tile's space goes to its sibling, so there is no room to fill.
        let freed = workspace.tiles.count < tilesBefore && !isDwindle(key, context: context)
        normalize(key, pull: freed, context: context)
    }

    private mutating func place(_ window: ObservedWindow, context: TilingContext) -> [Notice] {
        let key = window.key
        var workspace = workspaces[key] ?? Workspace()
        defer { normalize(key, pull: false, context: context) }

        if workspace.cleanSet != nil { workspace.cleanSet?.append(window.id) }

        if let origin = minimizedOrigins.removeValue(forKey: window.id), origin.key == key,
            let tile = workspace.tiles.firstIndex(where: { $0.windows.contains(origin.mate) }) {
            workspace.tiles[tile].windows.insert(window.id, at: 0)
            workspaces[key] = workspace
            return []
        }

        workspaces[key] = workspace
        if canAddTile(on: key, app: window.app, context: context) {
            if isDwindle(key, context: context), !workspace.tiles.isEmpty {
                let focused = min(workspace.activeTile, workspace.tiles.count - 1)
                let splits = SplitTree.synced(workspace.splits, count: workspace.tiles.count)
                workspaces[key]?.splits = splits?.splitting(focused)
                workspaces[key]?.tiles.insert(Tile(windows: [window.id]), at: focused + 1)
            } else if isScrolling(key, context: context), !workspace.tiles.isEmpty {
                let focused = min(workspace.activeTile, workspace.tiles.count - 1)
                let column = ScrollingStrip.columns(workspace.tiles).first { $0.contains(focused) }
                workspaces[key]?.tiles.insert(Tile(windows: [window.id]), at: column?.upperBound ?? workspace.tiles.count)
            } else {
                workspaces[key]?.tiles.append(Tile(windows: [window.id]))
            }
            return []
        }
        switch context.policy.whenFull {
        case .stack:
            if workspace.tiles.isEmpty {
                workspaces[key]?.tiles.append(Tile(windows: [window.id]))
                return []
            }
            let target = min(workspace.activeTile, workspace.tiles.count - 1)
            workspaces[key]?.tiles[target].windows.insert(window.id, at: 0)
            return [.stacked]
        case .floatInMiddle:
            workspaces[key]?.overflow.append(window.id)
            pendingCenter.append(window.id)
            return [.spaceFull]
        }
    }

    private mutating func noteFocus(_ id: WindowID, app: String?, context: TilingContext) {
        guard let key = key(of: id), var workspace = workspaces[key] else {
            // A floating or excluded window was clicked. A dialog of the zoomed app is not "another window",
            // and neither is this app's own interface, which arrives with no app name.
            guard let app else { return }
            let isFloat = userFloats.contains(id)
            // One over the open scratchpad says nothing about the workspace behind it.
            for active in context.frontScreens.map(\.key) {
                if let zoomed = workspaces[active]?.zoomed, isFloat || apps[zoomed] != app {
                    workspaces[active]?.zoomed = nil
                }
            }
            return
        }
        if let tile = workspace.tiles.firstIndex(where: { $0.windows.contains(id) }) {
            workspace.tiles[tile].windows.removeAll { $0 == id }
            workspace.tiles[tile].windows.insert(id, at: 0)
            workspace.activeTile = tile
        }
        if let zoomed = workspace.zoomed, zoomed != id { workspace.zoomed = nil }
        if workspace.cleanSet != nil, workspace.cleanSet?.contains(id) == false {
            workspace.cleanSet?.append(id)
        }
        workspaces[key] = workspace
    }

    // MARK: Capacity

    func area(of key: WorkspaceKey, context: TilingContext) -> CGRect? {
        context.screens.first { $0.key == key }?.area
    }

    func resolvedKind(_ workspace: Workspace, area: CGRect, policy: TilingPolicy) -> LayoutKind {
        if let kind = workspace.kind { return kind }
        if !policy.kindIsChosen, Orientation(area: area) == .vertical { return .rows }
        return policy.kind
    }

    /// What a workspace shows on a screen of this size: its own choices, or the defaults while it has none.
    func layoutChoice(_ workspace: Workspace, area: CGRect, policy: TilingPolicy) -> LayoutChoice {
        let kind = resolvedKind(workspace, area: area, policy: policy)
        let maxCount = LayoutEngine.maxCount(kind: kind, area: area, gap: policy.gap)
        return LayoutChoice(
            kind: kind, count: min(workspace.count ?? policy.count, maxCount), maxCount: maxCount,
            isVertical: Orientation(area: area) == .vertical,
            columnWidth: workspace.columnWidth ?? policy.columnWidth,
            followsDefaults: workspace.kind == nil && workspace.count == nil && workspace.columnWidth == nil)
    }

    func limit(on key: WorkspaceKey, context: TilingContext) -> Int {
        guard let area = area(of: key, context: context) else { return 1 }
        let workspace = workspaces[key] ?? Workspace()
        let kind = resolvedKind(workspace, area: area, policy: context.policy)
        // The strip grows past the screen, and dwindling tiles keep halving, instead of filling up.
        if kind == .scrolling || kind == .dwindle { return .max }
        let cap = LayoutEngine.maxCount(kind: kind, area: area, gap: context.policy.gap)
        return max(1, min(workspace.count ?? context.policy.count, cap))
    }

    /// True while any workspace on screen uses the scrolling layout.
    func showsScrolling(context: TilingContext) -> Bool {
        context.screens.contains { isScrolling($0.key, context: context) }
    }

    func isScrolling(_ key: WorkspaceKey, context: TilingContext) -> Bool {
        guard let area = area(of: key, context: context) else { return false }
        return resolvedKind(workspaces[key] ?? Workspace(), area: area, policy: context.policy) == .scrolling
    }

    func isDwindle(_ key: WorkspaceKey, context: TilingContext) -> Bool {
        guard let area = area(of: key, context: context) else { return false }
        return resolvedKind(workspaces[key] ?? Workspace(), area: area, policy: context.policy) == .dwindle
    }

    private func slotMinimums(_ tiles: [Tile], context: TilingContext) -> [Int: CGSize] {
        var minimums: [Int: CGSize] = [:]
        for (slot, tile) in tiles.enumerated() {
            var size = LayoutEngine.resizeFloor
            for id in tile.windows {
                guard let app = apps[id] else { continue }
                let minimum = context.minimumSize(app)
                size = CGSize(width: max(size.width, minimum.width), height: max(size.height, minimum.height))
            }
            minimums[slot] = size
        }
        return minimums
    }

    private func fits(_ tiles: [Tile], on key: WorkspaceKey, context: TilingContext) -> Bool {
        guard let area = area(of: key, context: context) else { return false }
        if isScrolling(key, context: context) || isDwindle(key, context: context) { return true }
        let workspace = workspaces[key] ?? Workspace()
        let shape = LayoutEngine.shape(
            kind: resolvedKind(workspace, area: area, policy: context.policy), count: tiles.count, area: area,
            main: context.policy.main, overrides: workspace.overrides)
        return LayoutEngine.solve(
            shape: shape, area: area, gap: context.policy.gap, minimums: slotMinimums(tiles, context: context)
        ).overflowingSlots.isEmpty
    }

    private func canAddTile(on key: WorkspaceKey, app: String, context: TilingContext) -> Bool {
        let tiles = workspaces[key]?.tiles ?? []
        guard tiles.count < limit(on: key, context: context) else { return false }
        return tiles.isEmpty || fitsAdding(app, to: tiles, on: key, context: context)
    }

    private func fitsAdding(_ app: String, to tiles: [Tile], on key: WorkspaceKey, context: TilingContext) -> Bool {
        var probe = self
        probe.apps[WindowID.max] = app
        return probe.fits(tiles + [Tile(windows: [WindowID.max])], on: key, context: context)
    }

    private func isFull(_ key: WorkspaceKey, context: TilingContext) -> Bool {
        (workspaces[key]?.tiles.count ?? 0) >= limit(on: key, context: context)
    }

    /// Brings the tiles in line with the screen's limit and, when asked, fills freed room from waiting windows.
    private mutating func normalize(_ key: WorkspaceKey, pull: Bool, context: TilingContext) {
        // Limits of a Space that isn't showing are unknown; it is normalized when it returns.
        guard var workspace = workspaces[key], area(of: key, context: context) != nil else { return }
        let limit = limit(on: key, context: context)

        while workspace.tiles.count > limit
            || (workspace.tiles.count > 1 && !fits(workspace.tiles, on: key, context: context)) {
            let last = workspace.tiles.removeLast()
            if context.policy.whenFull == .floatInMiddle {
                workspace.overflow.append(contentsOf: last.windows)
                pendingCenter.append(contentsOf: last.windows)
            } else {
                workspace.tiles[workspace.tiles.count - 1].windows.append(contentsOf: last.windows)
            }
        }

        // Windows floated only because the screen was full rejoin as soon as there is room.
        while !workspace.overflow.isEmpty, workspace.tiles.count < limit,
            let app = apps[workspace.overflow[0]],
            workspace.tiles.isEmpty || fitsAdding(app, to: workspace.tiles, on: key, context: context) {
            let id = workspace.overflow.removeFirst()
            workspace.tiles.append(Tile(windows: [id]))
            pendingCenter.removeAll { $0 == id }
        }

        if pull {
            while workspace.tiles.count < limit,
                let source = workspace.tiles.lastIndex(where: { $0.windows.count > 1 }),
                let app = apps[workspace.tiles[source].windows[1]],
                fitsAdding(app, to: workspace.tiles, on: key, context: context) {
                let id = workspace.tiles[source].windows.remove(at: 1)
                workspace.tiles.append(Tile(windows: [id]))
            }
        }

        workspace.activeTile = min(workspace.activeTile, max(workspace.tiles.count - 1, 0))
        // Tiles added at the end split the last one. Leaving the layout forgets the splits.
        workspace.splits = isDwindle(key, context: context) ? SplitTree.synced(workspace.splits, count: workspace.tiles.count) : nil
        workspaces[key] = workspace
    }

    // MARK: Planning

    func slotFrames(on key: WorkspaceKey, context: TilingContext) -> [CGRect] {
        guard let area = area(of: key, context: context), let workspace = workspaces[key],
            !workspace.tiles.isEmpty
        else { return [] }
        if let strip = stripLayout(on: key, context: context) { return strip.frames }
        if isDwindle(key, context: context) {
            let splits = SplitTree.synced(workspace.splits, count: workspace.tiles.count)
            return splits?.frames(in: area, gap: context.policy.gap) ?? []
        }
        let shape = LayoutEngine.shape(
            kind: resolvedKind(workspace, area: area, policy: context.policy), count: workspace.tiles.count,
            area: area, main: context.policy.main, overrides: workspace.overrides)
        return LayoutEngine.solve(
            shape: shape, area: area, gap: context.policy.gap,
            minimums: slotMinimums(workspace.tiles, context: context)
        ).frames
    }

    /// Where the scrolling layout puts a workspace's tiles, or nil for the other layouts.
    func stripLayout(on key: WorkspaceKey, context: TilingContext) -> ScrollingStrip.Layout? {
        guard isScrolling(key, context: context), let area = area(of: key, context: context),
            let workspace = workspaces[key], !workspace.tiles.isEmpty
        else { return nil }
        let peek = context.screens.first { $0.key == key }?.peek ?? []
        return ScrollingStrip.layout(
            tiles: workspace.tiles, focusedTile: workspace.activeTile, previousFirst: workspace.firstColumn,
            area: area, gap: context.policy.gap, peek: peek, peekWidth: context.policy.peekWidth,
            defaultWidth: (workspace.columnWidth ?? context.policy.columnWidth).fraction)
    }

    /// Where each window of a scrolling strip sits on it, on screen or off. Empty when the workspace isn't
    /// showing a strip: another layout, Focus mode or Clean Space.
    func stripFrames(on key: WorkspaceKey, context: TilingContext) -> [WindowID: CGRect] {
        guard let strip = stripLayout(on: key, context: context), let workspace = workspaces[key],
            workspace.zoomed == nil, workspace.cleanSet == nil
        else { return [:] }
        var frames: [WindowID: CGRect] = [:]
        for (slot, tile) in workspace.tiles.enumerated() {
            for id in tile.windows { frames[id] = strip.frames[slot] }
        }
        return frames
    }

    /// Windows of scrolling columns peeking at a screen edge, as the plan places them: mostly off screen,
    /// so out of reach once this app stops managing them, like parked ones.
    func peekingWindows(context: TilingContext) -> [WindowID] {
        context.screens.flatMap { screen -> [WindowID] in
            guard let strip = stripLayout(on: screen.key, context: context), let workspace = workspaces[screen.key],
                workspace.cleanSet == nil
            else { return [] }
            return strip.peeking.sorted().flatMap { workspace.tiles[$0].windows }.filter { $0 != workspace.zoomed }
        }
    }

    /// Slots of scrolling-layout columns waiting off screen. Overlays and previews leave them out.
    func offScreenSlots(on key: WorkspaceKey, context: TilingContext) -> Set<Int> {
        stripLayout(on: key, context: context)?.offScreen ?? []
    }

    /// The dividers that can be dragged on a screen. In Focus and Clean Space windows aren't in their slots.
    /// Scrolling columns change width by steps instead. Dwindle has one per split.
    func dividers(on key: WorkspaceKey, context: TilingContext) -> [LayoutDivider] {
        guard let area = area(of: key, context: context), let workspace = workspaces[key],
            !workspace.tiles.isEmpty, workspace.zoomed == nil, workspace.cleanSet == nil,
            !isScrolling(key, context: context)
        else { return [] }
        if isDwindle(key, context: context) {
            let splits = SplitTree.synced(workspace.splits, count: workspace.tiles.count)
            return splits?.dividers(in: area, gap: context.policy.gap) ?? []
        }
        let shape = LayoutEngine.shape(
            kind: resolvedKind(workspace, area: area, policy: context.policy), count: workspace.tiles.count,
            area: area, main: context.policy.main, overrides: workspace.overrides)
        return LayoutEngine.dividers(shape: shape, frames: slotFrames(on: key, context: context))
    }

    mutating func plan(context: TilingContext) -> Plan {
        var plan = Plan()
        for screen in context.screens {
            guard let workspace = workspaces[screen.key] else { continue }
            let gap = context.policy.gap
            let full = screen.area.insetBy(dx: gap, dy: gap)

            if let clean = workspace.cleanSet {
                plan.showing += clean
                let shape = LayoutEngine.shape(
                    kind: .grid, count: clean.count, area: screen.area, main: .half, overrides: SizeOverrides())
                let frames = LayoutEngine.solve(shape: shape, area: screen.area, gap: gap, minimums: [:]).frames
                for (id, frame) in zip(clean, clean.isEmpty ? [] : frames) {
                    plan.placements.append(Placement(id: id, frame: frame))
                }
                continue
            }

            let frames = slotFrames(on: screen.key, context: context)
            let strip = stripLayout(on: screen.key, context: context)
            if let strip { workspaces[screen.key]?.firstColumn = strip.firstColumn }
            for (slot, tile) in workspace.tiles.enumerated() {
                if strip?.offScreen.contains(slot) == true, strip?.peeking.contains(slot) != true {
                    for id in tile.windows {
                        if id == workspace.zoomed {
                            plan.placements.append(Placement(id: id, frame: full))
                        } else {
                            plan.parked.append(id)
                        }
                    }
                    continue
                }
                // A peeking column isn't showing: it is only placed where its edge can be seen.
                if strip?.peeking.contains(slot) != true { plan.showing.append(tile.windows[0]) }
                for id in tile.windows {
                    plan.placements.append(
                        Placement(id: id, frame: id == workspace.zoomed ? full : frames[slot]))
                }
            }
        }
        for placement in plan.placements { lastFrames[placement.id] = placement.frame }
        plan.centered = pendingCenter
        pendingCenter = []
        return plan
    }

    // MARK: Commands

    mutating func swap(_ a: WindowID, with b: WindowID, context: TilingContext) {
        guard a != b, let aKey = key(of: a), let bKey = key(of: b),
            let aTile = workspaces[aKey]?.tiles.firstIndex(where: { $0.windows.contains(a) }),
            let bTile = workspaces[bKey]?.tiles.firstIndex(where: { $0.windows.contains(b) })
        else { return }
        workspaces[aKey]?.tiles[aTile].windows.removeAll { $0 == a }
        workspaces[bKey]?.tiles[bTile].windows.removeAll { $0 == b }
        workspaces[aKey]?.tiles[aTile].windows.insert(b, at: 0)
        workspaces[bKey]?.tiles[bTile].windows.insert(a, at: 0)
        guard aKey != bKey else { return }
        // Each window now belongs to the other screen, with its modes left behind.
        for key in [aKey, bKey] {
            let clean = workspaces[key]?.cleanSet
            workspaces[key]?.cleanSet = clean?.map { $0 == a ? b : $0 == b ? a : $0 }
            if let zoomed = workspaces[key]?.zoomed, zoomed == a || zoomed == b { workspaces[key]?.zoomed = nil }
        }
    }

    mutating func makePrimary(_ id: WindowID, context: TilingContext) {
        guard let key = key(of: id), let first = workspaces[key]?.tiles.first?.windows.first else { return }
        swap(id, with: first, context: context)
    }

    /// Swaps with the neighbor, or moves to the next screen when there is none.
    @discardableResult
    mutating func moveOrSwap(_ id: WindowID, direction: Direction, context: TilingContext) -> [Notice] {
        guard let key = key(of: id), let workspace = workspaces[key],
            let tile = workspace.tiles.firstIndex(where: { $0.windows.contains(id) })
        else { return [] }
        let frames = slotFrames(on: key, context: context)
        // A workspace on a Space that isn't showing has no frames: there is nothing to swap or move.
        guard let frame = frames[safe: tile] else { return [] }
        if let neighbor = Self.neighbor(of: frame, in: frames, direction: direction) {
            swap(id, with: workspace.tiles[neighbor].windows[0], context: context)
            return []
        }
        guard let target = nextScreen(from: key, direction: direction, context: context) else { return [] }
        return move(id, from: key, tile: tile, to: target, context: context)
    }

    /// Sends a window to a chosen screen, under the same rules as moving past a screen edge.
    @discardableResult
    mutating func moveToScreen(_ id: WindowID, target: WorkspaceKey, context: TilingContext) -> [Notice] {
        guard let key = key(of: id), key != target,
            let tile = workspaces[key]?.tiles.firstIndex(where: { $0.windows.contains(id) })
        else { return [] }
        return move(id, from: key, tile: tile, to: target, context: context)
    }

    private mutating func move(
        _ id: WindowID, from key: WorkspaceKey, tile: Int, to target: WorkspaceKey, context: TilingContext
    ) -> [Notice] {
        guard let app = apps[id] else { return [] }
        if isFull(target, context: context) {
            let frames = slotFrames(on: target, context: context)
            guard let source = slotFrames(on: key, context: context)[safe: tile] else { return [] }
            let center = CGPoint(x: source.midX, y: source.midY)
            guard let nearest = frames.indices.min(by: {
                Self.distance(frames[$0], center) < Self.distance(frames[$1], center)
            }) else { return [] }
            // A swap would put a window in the scratchpad that nobody sent there.
            if context.policy.movingIntoFull == .stackOnTop || key.isScratchpad {
                moveToTile(id, tile: nearest, on: target, context: context)
            } else if let other = workspaces[target]?.tiles[nearest].windows.first {
                swap(id, with: other, context: context)
            }
            return []
        }
        if canAddTile(on: target, app: app, context: context) {
            remove(id, minimized: false, keepingApp: true, context: context)
            workspaces[target, default: Workspace()].tiles.append(Tile(windows: [id]))
            normalize(target, pull: false, context: context)
            return []
        }
        return [.doesNotFit(app: app)]
    }

    private mutating func remove(_ id: WindowID, minimized: Bool, keepingApp: Bool, context: TilingContext) {
        let app = apps[id]
        remove(id, minimized: minimized, context: context)
        if keepingApp { apps[id] = app }
    }

    /// A plain drop onto another screen: joins as newest, or reports that it must go back.
    mutating func join(_ id: WindowID, to target: WorkspaceKey, context: TilingContext) -> Bool {
        guard let app = apps[id], canAddTile(on: target, app: app, context: context) else { return false }
        remove(id, minimized: false, keepingApp: true, context: context)
        workspaces[target, default: Workspace()].tiles.append(Tile(windows: [id]))
        return true
    }

    /// Moves a whole workspace to another display.
    mutating func mergeWorkspace(from source: WorkspaceKey, into target: WorkspaceKey, context: TilingContext) {
        guard source != target, let moved = workspaces.removeValue(forKey: source) else { return }
        var merged = workspaces[target] ?? Workspace()
        merged.tiles += moved.tiles
        merged.overflow += moved.overflow
        merged.floating += moved.floating
        merged.adoptChoices(of: moved)
        workspaces[target] = merged
        normalize(target, pull: false, context: context)
    }

    /// Sends a window to a workspace, showing or not; limits apply when it next shows.
    /// Returns the window to focus in the workspace it left.
    mutating func send(_ id: WindowID, to target: WorkspaceKey, context: TilingContext) -> WindowID? {
        guard let source = key(of: id), source != target,
            workspaces[source]?.tiles.contains(where: { $0.windows.contains(id) }) == true
        else { return nil }
        remove(id, minimized: false, keepingApp: true, context: context)
        workspaces[target, default: Workspace()].tiles.append(Tile(windows: [id]))
        if workspaces[target]?.cleanSet != nil { workspaces[target]?.cleanSet?.append(id) }
        normalize(target, pull: false, context: context)
        guard let left = workspaces[source] else { return nil }
        return left.tiles[safe: left.activeTile]?.windows.first ?? left.tiles.first?.windows.first
    }

    /// Puts a window in the scratchpad, open or not. A window of a workspace is tiled there; any other, such as
    /// one the user floats, floats there too.
    mutating func sendToScratchpad(
        _ id: WindowID, app: String, on scratchpad: WorkspaceKey, offset: CGPoint?, context: TilingContext
    ) {
        guard let source = key(of: id) else {
            userFloats.remove(id)
            apps[id] = app
            workspaces[scratchpad, default: Workspace()].floating.append(FloatingWindow(id: id, offset: offset))
            return
        }
        guard !source.isScratchpad else { return }
        remove(id, minimized: false, keepingApp: true, context: context)
        workspaces[scratchpad, default: Workspace()].tiles.append(Tile(windows: [id]))
        normalize(scratchpad, pull: false, context: context)
    }

    /// Moves a window from the scratchpad to a workspace, tiled or floating as it was.
    mutating func takeFromScratchpad(_ id: WindowID, to target: WorkspaceKey, context: TilingContext) {
        guard let source = key(of: id), source.isScratchpad else { return }
        let isFloating = isFloatingInScratchpad(id)
        remove(id, minimized: false, keepingApp: true, context: context)
        if isFloating {
            userFloats.insert(id)
            return
        }
        // Tiled there, or waiting for room to be.
        workspaces[target, default: Workspace()].tiles.append(Tile(windows: [id]))
        if workspaces[target]?.cleanSet != nil { workspaces[target]?.cleanSet?.append(id) }
        normalize(target, pull: false, context: context)
    }

    /// Shows the window on top of the tile, leaving the displaced window behind it.
    mutating func moveToTile(_ id: WindowID, tile: Int, on target: WorkspaceKey, context: TilingContext) {
        guard let targetTile = workspaces[target]?.tiles[safe: tile], !targetTile.windows.contains(id) else { return }
        let displaced = targetTile.windows.first
        remove(id, minimized: false, keepingApp: true, context: context)
        guard var workspace = workspaces[target] else { return }
        let index = displaced.flatMap { shown in
            workspace.tiles.firstIndex { $0.windows.contains(shown) }
        }
        guard let index else { return }
        workspace.tiles[index].windows.insert(id, at: 0)
        workspaces[target] = workspace
    }

    mutating func cycleStack(of id: WindowID, forward: Bool) -> WindowID? {
        guard let key = key(of: id), var workspace = workspaces[key],
            let index = workspace.tiles.firstIndex(where: { $0.windows.contains(id) }),
            workspace.tiles[index].windows.count > 1
        else { return nil }
        var windows = workspace.tiles[index].windows
        let order = workspace.tiles[index].barOrder
        guard let position = order.firstIndex(of: windows[0]) else { return nil }
        let next = order[(position + (forward ? 1 : -1) + order.count) % order.count]
        windows.removeAll { $0 == next }
        windows.insert(next, at: 0)
        workspace.tiles[index].windows = windows
        workspaces[key] = workspace
        return next
    }

    /// Showing windows that macOS just covered: activating an app brings all its windows forward,
    /// including one waiting behind another app's window in a stack.
    func showingWindowsCovered(byApp app: String, on keys: [WorkspaceKey]) -> [WindowID] {
        keys.flatMap { key -> [WindowID] in
            (workspaces[key]?.tiles ?? []).compactMap { tile in
                guard let shown = tile.windows.first, apps[shown] != app,
                    tile.windows.dropFirst().contains(where: { apps[$0] == app })
                else { return nil }
                return shown
            }
        }
    }

    mutating func show(_ id: WindowID) {
        guard let key = key(of: id), var workspace = workspaces[key],
            let index = workspace.tiles.firstIndex(where: { $0.windows.contains(id) })
        else { return }
        workspace.tiles[index].windows.removeAll { $0 == id }
        workspace.tiles[index].windows.insert(id, at: 0)
        // Focus follows right after; the scrolling layout scrolls to it without waiting for macOS to report it.
        workspace.activeTile = index
        workspaces[key] = workspace
    }

    /// The window that directional focus lands on: the neighbor, or the nearest on the next screen.
    func focusTarget(from id: WindowID, direction: Direction, context: TilingContext) -> WindowID? {
        guard let key = key(of: id), let workspace = workspaces[key], workspace.cleanSet == nil,
            let tile = workspace.tiles.firstIndex(where: { $0.windows.contains(id) })
        else { return nil }
        let frames = slotFrames(on: key, context: context)
        guard let current = frames[safe: tile] else { return nil }
        if let neighbor = Self.neighbor(of: current, in: frames, direction: direction) {
            return workspace.tiles[safe: neighbor]?.windows.first
        }
        guard let target = nextScreen(from: key, direction: direction, context: context) else { return nil }
        let targetFrames = slotFrames(on: target, context: context)
        let center = CGPoint(x: current.midX, y: current.midY)
        let waiting = stripLayout(on: target, context: context)?.offScreen ?? []
        let nearest = targetFrames.indices.filter { !waiting.contains($0) }.min {
            Self.distance(targetFrames[$0], center) < Self.distance(targetFrames[$1], center)
        }
        return nearest.flatMap { workspaces[target]?.tiles[safe: $0]?.windows.first }
    }

    func adjacentWindow(to id: WindowID, forward: Bool) -> WindowID? {
        guard let key = key(of: id), let workspace = workspaces[key] else { return nil }
        let showing = workspace.tiles.compactMap(\.windows.first) + workspace.floating.map(\.id)
        guard let index = showing.firstIndex(of: id), showing.count > 1 else { return nil }
        let next = (index + (forward ? 1 : -1) + showing.count) % showing.count
        return showing[next]
    }

    mutating func setCount(_ count: Int, on key: WorkspaceKey, context: TilingContext) -> [Notice] {
        workspaces[key, default: Workspace()].count = count
        normalize(key, pull: true, context: context)
        return []
    }

    /// Sets how wide scrolling columns start on a workspace. Columns given a width of their own keep it.
    mutating func setColumnWidth(_ width: ScrollingColumnWidth, on key: WorkspaceKey, context: TilingContext) {
        workspaces[key, default: Workspace()].columnWidth = width
        normalize(key, pull: true, context: context)
    }

    mutating func setKind(_ kind: LayoutKind, on key: WorkspaceKey, context: TilingContext) {
        workspaces[key, default: Workspace()].kind = kind
        normalize(key, pull: true, context: context)
    }

    /// Switches a workspace to the next layout in the order of the layout buttons, skipping Columns on a
    /// vertical screen, where it isn't offered. Returns the layout it switched to.
    @discardableResult
    mutating func cycleLayout(on key: WorkspaceKey, context: TilingContext) -> LayoutKind {
        guard let area = area(of: key, context: context) else { return context.policy.kind }
        let current = resolvedKind(workspaces[key] ?? Workspace(), area: area, policy: context.policy)
        let isVertical = Orientation(area: area) == .vertical
        let offered = LayoutKind.allCases.filter { !(isVertical && $0 == .columns) }
        let index = offered.firstIndex(of: current) ?? -1
        let next = offered[(index + 1) % offered.count]
        setKind(next, on: key, context: context)
        return next
    }

    /// Re-applies the screen limits after a setting or a learned minimum changed.
    mutating func refreshLimits(context: TilingContext) {
        for screen in context.screens { applyLimit(on: screen.key, context: context) }
    }

    /// Stacked windows spread into free tiles only when the screen's limit grew: a stack below the limit is
    /// one the user built, and it stays.
    private mutating func applyLimit(on key: WorkspaceKey, context: TilingContext) {
        guard workspaces[key] != nil else { return }
        let limit = limit(on: key, context: context)
        let grew = workspaces[key]?.appliedLimit.map { limit > $0 } ?? false
        normalize(key, pull: grew, context: context)
        workspaces[key]?.appliedLimit = limit
    }

    mutating func toggleZoom(_ id: WindowID, context: TilingContext) {
        guard let key = key(of: id), workspaces[key]?.tiles.contains(where: { $0.windows.contains(id) }) == true
        else { return }
        let current = workspaces[key]?.zoomed
        workspaces[key]?.zoomed = current == id ? nil : id
    }

    mutating func toggleFloat(_ id: WindowID, context: TilingContext) {
        if userFloats.remove(id) != nil { return }
        let source = key(of: id)
        let wasFloating = isFloatingInScratchpad(id)
        let app = apps[id]
        remove(id, minimized: false, context: context)
        apps[id] = app
        guard let source, source.isScratchpad else {
            userFloats.insert(id)
            return
        }
        // A window of the scratchpad stays in it either way.
        if wasFloating {
            workspaces[source]?.tiles.append(Tile(windows: [id]))
            normalize(source, pull: false, context: context)
        } else {
            workspaces[source]?.floating.append(FloatingWindow(id: id))
        }
    }

    mutating func toggleClean(on key: WorkspaceKey, active: WindowID?) {
        if workspaces[key]?.cleanSet != nil {
            workspaces[key]?.cleanSet = nil
        } else {
            workspaces[key, default: Workspace()].cleanSet = active.map { [$0] } ?? []
        }
    }

    mutating func endClean() {
        for key in workspaces.keys { workspaces[key]?.cleanSet = nil }
    }

    // MARK: Sizes

    mutating func dragEdges(of id: WindowID, deltas: EdgeDeltas, context: TilingContext) -> Bool {
        if let key = key(of: id), isDwindle(key, context: context) {
            return dragSplits(of: id, deltas: deltas, on: key, context: context)
        }
        return withResizeTarget(id, context: context) { state, key, slot, area, kind, count, minimums in
            LayoutEngine.moveEdges(
                slot: slot, kind: kind, count: count, area: area, main: context.policy.main,
                gap: context.policy.gap, minimums: minimums, deltas: deltas,
                overrides: &state.workspaces[key, default: Workspace()].overrides)
        } ?? false
    }

    /// Moves a divider toward `position`, stopping where a window on either side reaches its smallest size.
    mutating func moveDivider(_ divider: DividerID, to position: CGFloat, context: TilingContext) -> Bool {
        guard let current = dividers(on: divider.key, context: context).first(where: { $0.id(on: divider.key) == divider }),
            let window = workspaces[divider.key]?.tiles[safe: divider.slot]?.windows.first
        else { return false }
        let delta = position - current.position
        let deltas = divider.movesHorizontally ? EdgeDeltas(maxX: delta) : EdgeDeltas(maxY: delta)
        return dragEdges(of: window, deltas: deltas, context: context)
    }

    mutating func step(_ id: WindowID, grow: Bool, context: TilingContext) -> [Notice] {
        // Dwindle splits move with their bars and the resize arrows only.
        if let key = key(of: id), isDwindle(key, context: context) { return [] }
        let result = withResizeTarget(id, context: context) { state, key, slot, area, kind, count, minimums in
            LayoutEngine.step(
                slot: slot, grow: grow, fraction: context.policy.resizeStep, kind: kind, count: count, area: area,
                main: context.policy.main, gap: context.policy.gap, minimums: minimums,
                overrides: &state.workspaces[key, default: Workspace()].overrides)
        }
        guard result == .changed else { return [grow ? .maximumSize : .minimumSize] }
        return []
    }

    /// Moves one edge of the window in a direction: the edge on that side when there is a neighbor
    /// there, else the opposite edge, so the window shrinks. Only that edge moves.
    mutating func nudge(_ id: WindowID, direction: Direction, context: TilingContext) -> [Notice] {
        guard let key = key(of: id), let workspace = workspaces[key], workspace.zoomed == nil,
            workspace.cleanSet == nil,
            let slot = workspace.tiles.firstIndex(where: { $0.windows.contains(id) }),
            let area = area(of: key, context: context)
        else { return [] }
        let frames = slotFrames(on: key, context: context)
        guard let frame = frames[safe: slot] else { return [] }
        let others = frames.enumerated().filter { $0.offset != slot }.map(\.element)
        let opposite: Direction
        switch direction {
        case .left: opposite = .right
        case .right: opposite = .left
        case .up: opposite = .down
        case .down: opposite = .up
        }
        let hasNeighbor = Self.neighbor(of: frame, in: others, direction: direction) != nil
        guard hasNeighbor || Self.neighbor(of: frame, in: others, direction: opposite) != nil else {
            return [.maximumSize]
        }
        let dx = area.width * context.policy.resizeStep
        let dy = area.height * context.policy.resizeStep
        var deltas = EdgeDeltas()
        switch (direction, hasNeighbor) {
        case (.right, true): deltas.maxX = dx
        case (.right, false): deltas.minX = dx
        case (.left, true): deltas.minX = -dx
        case (.left, false): deltas.maxX = -dx
        case (.down, true): deltas.maxY = dy
        case (.down, false): deltas.minY = dy
        case (.up, true): deltas.minY = -dy
        case (.up, false): deltas.maxY = -dy
        }
        guard dragEdges(of: id, deltas: deltas, context: context) else {
            return [hasNeighbor ? .maximumSize : .minimumSize]
        }
        return []
    }

    private mutating func withResizeTarget<Result>(
        _ id: WindowID, context: TilingContext,
        body: (inout TilingState, WorkspaceKey, Int, CGRect, LayoutKind, Int, [Int: CGSize]) -> Result
    ) -> Result? {
        guard let key = key(of: id), let workspace = workspaces[key],
            let slot = workspace.tiles.firstIndex(where: { $0.windows.contains(id) }),
            let area = area(of: key, context: context)
        else { return nil }
        let kind = resolvedKind(workspace, area: area, policy: context.policy)
        let minimums = slotMinimums(workspace.tiles, context: context)
        return body(&self, key, slot, area, kind, workspace.tiles.count, minimums)
    }

    func hasCustomSizes(on key: WorkspaceKey) -> Bool {
        !(workspaces[key]?.overrides.isEmpty ?? true) || workspaces[key]?.splits?.isUneven == true
    }

    mutating func resetSizes(on key: WorkspaceKey) {
        workspaces[key]?.overrides = SizeOverrides()
        let evened = workspaces[key]?.splits?.evened
        workspaces[key]?.splits = evened
    }

    /// Moves the dwindle splits along the window's edges, as far as the windows' minimum sizes let them.
    /// A window already smaller than its minimum doesn't shrink further. True when a split moved.
    private mutating func dragSplits(
        of id: WindowID, deltas: EdgeDeltas, on key: WorkspaceKey, context: TilingContext
    ) -> Bool {
        guard let workspace = workspaces[key], let area = area(of: key, context: context),
            let slot = workspace.tiles.firstIndex(where: { $0.windows.contains(id) }),
            var splits = SplitTree.synced(workspace.splits, count: workspace.tiles.count)
        else { return false }
        let gap = context.policy.gap
        let minimums = slotMinimums(workspace.tiles, context: context)
        var moved = false
        let edges: [(Direction, CGFloat)] = [
            (.left, deltas.minX), (.right, deltas.maxX), (.up, deltas.minY), (.down, deltas.maxY),
        ]
        for (side, delta) in edges where delta != 0 {
            guard let full = splits.movingEdge(of: slot, side: side, by: delta, in: area, gap: gap) else { continue }
            // Sizes change in proportion to the move, so the furthest allowed share of it is found directly.
            let before = splits.frames(in: area, gap: gap)
            let after = full.frames(in: area, gap: gap)
            var share: CGFloat = 1
            for (index, (old, new)) in zip(before, after).enumerated() {
                let minimum = minimums[index] ?? .zero
                for (was, now, least) in [
                    (old.width, new.width, minimum.width), (old.height, new.height, minimum.height),
                ] where now < was {
                    let floor = min(was, least)
                    share = min(share, max(was - floor, 0) / (was - now))
                }
            }
            guard abs(delta * share) >= 0.5,
                let allowed = share == 1
                    ? full : splits.movingEdge(of: slot, side: side, by: delta * share, in: area, gap: gap)
            else { continue }
            splits = allowed
            moved = true
        }
        if moved { workspaces[key]?.splits = splits }
        return moved
    }

    // MARK: Geometry

    static func neighbor(of frame: CGRect, in frames: [CGRect], direction: Direction) -> Int? {
        let tolerance: CGFloat = 1
        let candidates = frames.indices.filter { index in
            let other = frames[index]
            guard other != frame else { return false }
            switch direction {
            case .left: return other.maxX <= frame.minX + tolerance && overlap(other.minY, other.maxY, frame.minY, frame.maxY)
            case .right: return other.minX >= frame.maxX - tolerance && overlap(other.minY, other.maxY, frame.minY, frame.maxY)
            case .up: return other.maxY <= frame.minY + tolerance && overlap(other.minX, other.maxX, frame.minX, frame.maxX)
            case .down: return other.minY >= frame.maxY - tolerance && overlap(other.minX, other.maxX, frame.minX, frame.maxX)
            }
        }
        return candidates.min { first, second in
            let a = frames[first]
            let b = frames[second]
            let (gapA, gapB) = (gapAlong(direction, frame, a), gapAlong(direction, frame, b))
            if abs(gapA - gapB) > tolerance { return gapA < gapB }
            return (a.minY, a.minX) < (b.minY, b.minX)
        }
    }

    private static func overlap(_ a0: CGFloat, _ a1: CGFloat, _ b0: CGFloat, _ b1: CGFloat) -> Bool {
        min(a1, b1) - max(a0, b0) > 1
    }

    private static func gapAlong(_ direction: Direction, _ from: CGRect, _ to: CGRect) -> CGFloat {
        switch direction {
        case .left: from.minX - to.maxX
        case .right: to.minX - from.maxX
        case .up: from.minY - to.maxY
        case .down: to.minY - from.maxY
        }
    }

    private static func distance(_ frame: CGRect, _ point: CGPoint) -> CGFloat {
        hypot(frame.midX - point.x, frame.midY - point.y)
    }

    /// The scratchpad lies over a screen instead of beside one, so no direction leads into it or out of it.
    func nextScreen(from key: WorkspaceKey, direction: Direction, context: TilingContext) -> WorkspaceKey? {
        guard !key.isScratchpad, let area = area(of: key, context: context) else { return nil }
        let others = context.numberedScreens.filter { $0.key != key }
        guard let index = Self.neighbor(of: area, in: others.map(\.area), direction: direction) else { return nil }
        return others[index].key
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
