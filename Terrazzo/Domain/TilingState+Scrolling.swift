import CoreGraphics

/// How many scrolling-layout columns wait off screen on each side of a workspace.
struct WaitingColumns: Equatable, Sendable {
    var left: Int
    var right: Int
}

/// Commands of the scrolling layout. Each acts on the column of a window, and does nothing in other layouts.
extension TilingState {
    /// The resize arrows. Scrolling columns take their widths from presets, so there the left and right
    /// arrows move the window into the neighboring column, or out of its own, and up and down do nothing.
    @discardableResult
    mutating func resizeOrMoveAcrossColumns(_ id: WindowID, direction: Direction, context: TilingContext) -> [Notice] {
        guard let key = key(of: id), isScrolling(key, context: context) else {
            return nudge(id, direction: direction, context: context)
        }
        guard direction == .left || direction == .right else { return [] }
        consumeOrExpel(id, direction: direction, context: context)
        return []
    }

    /// The swap arrows. In the scrolling layout, left and right move the window's whole column; at the end of
    /// the strip, and for up and down, they swap or move to the next screen as everywhere else.
    @discardableResult
    mutating func swapOrMoveColumn(_ id: WindowID, direction: Direction, context: TilingContext) -> [Notice] {
        if direction == .left || direction == .right,
            let (_, _, columns, column) = scrollingColumn(of: id, context: context),
            columns.indices.contains(column + (direction == .left ? -1 : 1)) {
            moveColumn(of: id, direction: direction, context: context)
            return []
        }
        return moveOrSwap(id, direction: direction, context: context)
    }

    /// Moves a window that has a column to itself into the neighboring column, at the bottom. A window that
    /// shares its column moves out into a column of its own on that side instead.
    mutating func consumeOrExpel(_ id: WindowID, direction: Direction, context: TilingContext) {
        guard direction == .left || direction == .right,
            let (key, tile, columns, column) = scrollingColumn(of: id, context: context),
            var workspace = workspaces[key]
        else { return }
        let toLeft = direction == .left
        var moving = workspace.tiles[tile]

        if columns[column].count > 1 {
            moving.column = nil
            moving.width = nil
            moving.isFullWidth = false
            workspace.tiles.remove(at: tile)
            let target = toLeft ? columns[column].lowerBound : columns[column].upperBound - 1
            workspace.tiles.insert(moving, at: target)
            workspace.activeTile = target
        } else {
            let neighbor = column + (toLeft ? -1 : 1)
            guard columns.indices.contains(neighbor) else { return }
            let name = workspace.tiles[columns[neighbor].lowerBound].column ?? takeColumnName()
            for index in columns[neighbor] { workspace.tiles[index].column = name }
            let shape = workspace.tiles[columns[neighbor].lowerBound]
            moving.column = name
            moving.width = shape.width
            moving.isFullWidth = shape.isFullWidth
            workspace.tiles.remove(at: tile)
            // The bottom of the neighbor: on the left it ends where this tile was; on the right it moved down one.
            let target = toLeft ? tile : columns[neighbor].upperBound - 1
            workspace.tiles.insert(moving, at: target)
            workspace.activeTile = target
        }
        workspaces[key] = workspace
    }

    /// Swaps a window's column with the neighboring one, all its windows together.
    mutating func moveColumn(of id: WindowID, direction: Direction, context: TilingContext) {
        guard direction == .left || direction == .right,
            let (key, tile, columns, column) = scrollingColumn(of: id, context: context),
            var workspace = workspaces[key]
        else { return }
        let neighbor = column + (direction == .left ? -1 : 1)
        guard columns.indices.contains(neighbor) else { return }
        var order = columns.map { Array(workspace.tiles[$0]) }
        order.swapAt(column, neighbor)
        workspace.tiles = order.flatMap { $0 }
        let start = order[..<neighbor].reduce(0) { $0 + $1.count }
        workspace.activeTile = start + (tile - columns[column].lowerBound)
        workspaces[key] = workspace
    }

    /// Steps a window's column to the next wider preset width, back to the narrowest after the widest.
    mutating func cycleWidth(of id: WindowID, context: TilingContext) {
        guard let (key, _, columns, column) = scrollingColumn(of: id, context: context),
            var workspace = workspaces[key]
        else { return }
        let start = (workspace.columnWidth ?? context.policy.columnWidth).fraction
        let current = workspace.tiles[columns[column].lowerBound].shownWidth(defaultWidth: start)
        let next = ScrollingStrip.presets.first { $0 > current + 0.001 } ?? ScrollingStrip.presets[0]
        for index in columns[column] {
            workspace.tiles[index].width = next
            workspace.tiles[index].isFullWidth = false
        }
        workspaces[key] = workspace
    }

    /// Makes a window's column as wide as the screen, or gives it back the width it had.
    mutating func toggleFullWidth(of id: WindowID, context: TilingContext) {
        guard let (key, _, columns, column) = scrollingColumn(of: id, context: context),
            var workspace = workspaces[key]
        else { return }
        let full = !workspace.tiles[columns[column].lowerBound].isFullWidth
        for index in columns[column] { workspace.tiles[index].isFullWidth = full }
        workspaces[key] = workspace
    }

    /// Columns waiting off screen on each side, or nil when the workspace isn't showing a scrolling strip:
    /// another layout, Focus mode or Clean Space.
    func waitingColumns(on key: WorkspaceKey, context: TilingContext) -> WaitingColumns? {
        guard let strip = stripLayout(on: key, context: context), let workspace = workspaces[key],
            workspace.zoomed == nil, workspace.cleanSet == nil
        else { return nil }
        let columns = ScrollingStrip.columns(workspace.tiles)
        let shown = columns.indices.filter { !strip.offScreen.contains(columns[$0].lowerBound) }
        guard let first = shown.first, let last = shown.last else { return nil }
        return WaitingColumns(left: first, right: columns.count - 1 - last)
    }

    /// Columns waiting on each side that get a marker: sides where a waiting column peeks need none.
    func edgeMarkers(on key: WorkspaceKey, context: TilingContext) -> WaitingColumns? {
        guard var waiting = waitingColumns(on: key, context: context) else { return nil }
        let peek = context.screens.first { $0.key == key }?.peek ?? []
        if peek.contains(.left) { waiting.left = 0 }
        if peek.contains(.right) { waiting.right = 0 }
        return waiting
    }

    /// The window to focus to scroll one column toward a side: the top window of the nearest column waiting there.
    func nearestWaitingWindow(on key: WorkspaceKey, side: Direction, context: TilingContext) -> WindowID? {
        guard let waiting = waitingColumns(on: key, context: context), let workspace = workspaces[key] else {
            return nil
        }
        let columns = ScrollingStrip.columns(workspace.tiles)
        let index: Int
        switch side {
        case .left:
            guard waiting.left > 0 else { return nil }
            index = waiting.left - 1
        case .right:
            guard waiting.right > 0 else { return nil }
            index = columns.count - waiting.right
        case .up, .down:
            return nil
        }
        return workspace.tiles[columns[index].lowerBound].windows.first
    }

    /// The workspace, tile and column of a window shown in the scrolling layout.
    private func scrollingColumn(
        of id: WindowID, context: TilingContext
    ) -> (key: WorkspaceKey, tile: Int, columns: [Range<Int>], column: Int)? {
        guard let key = key(of: id), isScrolling(key, context: context), let workspace = workspaces[key],
            workspace.cleanSet == nil,
            let tile = workspace.tiles.firstIndex(where: { $0.windows.contains(id) })
        else { return nil }
        let columns = ScrollingStrip.columns(workspace.tiles)
        guard let column = columns.firstIndex(where: { $0.contains(tile) }) else { return nil }
        return (key, tile, columns, column)
    }

    private mutating func takeColumnName() -> Int {
        defer { nextColumn += 1 }
        return nextColumn
    }
}
