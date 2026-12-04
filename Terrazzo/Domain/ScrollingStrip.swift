import CoreGraphics

/// The scrolling layout: columns side by side on a strip that can be wider than the screen, seen through the
/// screen as through a window. Each column holds one or more tiles, one above the other.
enum ScrollingStrip {
    /// The widths that cycling steps through, as shares of the screen.
    static let presets: [CGFloat] = [1.0 / 3, 0.5, 2.0 / 3]
    static let defaultWidth: CGFloat = 0.5
    /// Rounding slack when asking whether columns fit: columns that fill the screen exactly still fit.
    static let tolerance: CGFloat = 0.5

    /// The width of a column taking `fraction` of the screen, so that two halves or three thirds and the gaps
    /// around them fill it exactly.
    static func width(_ fraction: CGFloat, available: CGFloat, gap: CGFloat) -> CGFloat {
        max(fraction * (available - gap) - gap, 1)
    }

    /// The tiles of each column, in order: runs of neighboring tiles that share a column name.
    static func columns(_ tiles: [Tile]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        for index in tiles.indices.dropFirst() {
            let name = tiles[index].column
            if name == nil || name != tiles[index - 1].column {
                result.append(start..<index)
                start = index
            }
        }
        if !tiles.isEmpty { result.append(start..<tiles.count) }
        return result
    }

    /// The column at the left edge of the screen. It moves as little as it can to show the focused column
    /// whole, and moves back left while there is room to spare at the right.
    static func firstVisible(
        widths: [CGFloat], focused: Int, previous: Int, available: CGFloat, gap: CGFloat
    ) -> Int {
        guard !widths.isEmpty else { return 0 }
        let focused = min(max(focused, 0), widths.count - 1)
        func span(_ range: ClosedRange<Int>) -> CGFloat {
            widths[range].reduce(gap) { $0 + $1 + gap }
        }
        var first = min(max(previous, 0), widths.count - 1)
        if focused < first { first = focused }
        while first < focused, span(first...focused) > available + tolerance { first += 1 }
        while first > 0, span((first - 1)...(widths.count - 1)) <= available + tolerance { first -= 1 }
        return first
    }

    /// The sides of a display where a column can hang past the edge: those with no other display beside them,
    /// which would show the rest of the window.
    static func peekSides(display: CGRect, others: [CGRect]) -> Set<Direction> {
        let reach: CGFloat = 100_000
        let leftward = CGRect(x: display.minX - reach, y: display.minY, width: reach, height: display.height)
        let rightward = CGRect(x: display.maxX, y: display.minY, width: reach, height: display.height)
        var sides: Set<Direction> = []
        if !others.contains(where: { $0.intersects(leftward) }) { sides.insert(.left) }
        if !others.contains(where: { $0.intersects(rightward) }) { sides.insert(.right) }
        return sides
    }

    struct Layout: Equatable {
        /// One frame per tile, on the strip: those of columns off screen lie beyond the screen's edges.
        var frames: [CGRect]
        /// Tiles of columns not wholly on screen, which wait at the screen's edge.
        var offScreen: Set<Int>
        /// Tiles of the waiting columns nearest a peeking edge, placed on the strip so their edge shows.
        var peeking: Set<Int> = []
        var firstColumn: Int
    }

    /// With `peek` sides and columns that don't all fit, the columns share the screen less a strip `peekWidth`
    /// wide at each of those sides, where the nearest waiting column shows its edge. Widths stay the same
    /// while scrolling. Columns not given a width of their own take `defaultWidth` of the screen.
    static func layout(
        tiles: [Tile], focusedTile: Int, previousFirst: Int, area: CGRect, gap: CGFloat,
        peek: Set<Direction> = [], peekWidth: CGFloat = 40, defaultWidth: CGFloat = defaultWidth
    ) -> Layout {
        let whole = arrange(
            tiles: tiles, focusedTile: focusedTile, previousFirst: previousFirst, area: area, gap: gap,
            defaultWidth: defaultWidth)
        guard !peek.isEmpty, !whole.offScreen.isEmpty else { return whole }
        var inner = area
        if peek.contains(.left) {
            inner.origin.x += peekWidth
            inner.size.width -= peekWidth
        }
        if peek.contains(.right) { inner.size.width -= peekWidth }
        var layout = arrange(
            tiles: tiles, focusedTile: focusedTile, previousFirst: previousFirst, area: inner, gap: gap,
            defaultWidth: defaultWidth)
        let columns = columns(tiles)
        let shown = columns.indices.filter { !layout.offScreen.contains(columns[$0].lowerBound) }
        if let first = shown.first, first > 0, peek.contains(.left) {
            layout.peeking.formUnion(columns[first - 1])
        }
        if let last = shown.last, last < columns.count - 1, peek.contains(.right) {
            layout.peeking.formUnion(columns[last + 1])
        }
        return layout
    }

    private static func arrange(
        tiles: [Tile], focusedTile: Int, previousFirst: Int, area: CGRect, gap: CGFloat, defaultWidth: CGFloat
    ) -> Layout {
        let columns = columns(tiles)
        // A column alone fills the screen, unless it was given a width of its own.
        let lone = columns.count == 1 && tiles[0].width == nil
        let widths = columns.map { column in
            let share = lone ? 1 : tiles[column.lowerBound].shownWidth(defaultWidth: defaultWidth)
            return width(share, available: area.width, gap: gap)
        }
        let focusedColumn = columns.firstIndex { $0.contains(focusedTile) } ?? 0
        let first = firstVisible(
            widths: widths, focused: focusedColumn, previous: previousFirst, available: area.width, gap: gap)

        var frames = Array(repeating: CGRect.zero, count: tiles.count)
        var offScreen: Set<Int> = []
        // Strip position of the first visible column's left edge sits at the screen's left edge, plus a gap.
        var x = area.minX + gap - widths[..<first].reduce(0) { $0 + $1 + gap }
        for (column, width) in zip(columns, widths) {
            let count = CGFloat(column.count)
            let height = (area.height - gap * (count + 1)) / count
            for (row, tile) in column.enumerated() {
                frames[tile] = CGRect(
                    x: x, y: area.minY + gap + CGFloat(row) * (height + gap), width: width, height: height)
            }
            if x < area.minX - tolerance || x + width > area.maxX + tolerance { offScreen.formUnion(column) }
            x += width + gap
        }
        return Layout(frames: frames, offScreen: offScreen, firstColumn: first)
    }
}

extension Tile {
    /// The share of the screen this tile's column takes in the scrolling layout, where columns not given a
    /// width of their own take `defaultWidth`.
    func shownWidth(defaultWidth: CGFloat = ScrollingStrip.defaultWidth) -> CGFloat {
        isFullWidth ? 1 : width ?? defaultWidth
    }
}
