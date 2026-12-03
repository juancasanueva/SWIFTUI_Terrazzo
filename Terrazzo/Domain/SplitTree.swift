import CoreGraphics

/// The dwindle layout: the screen split in two, and one part split in two again for each window that arrives.
/// The leaves, read in order, are the workspace's tiles in order, so windows trading tiles change no split.
indirect enum SplitTree: Equatable, Sendable {
    case leaf
    /// `sideBySide` is nil while the split follows the shape of the area it divides: side by side when that
    /// area is wider than tall, one above the other otherwise. `ratio` is the first side's share of the area.
    case split(SplitTree, SplitTree, sideBySide: Bool?, ratio: CGFloat)

    static let evenRatio: CGFloat = 0.5

    var leafCount: Int {
        switch self {
        case .leaf: 1
        case let .split(first, second, _, _): first.leafCount + second.leafCount
        }
    }

    /// True when some split isn't even.
    var isUneven: Bool {
        switch self {
        case .leaf: false
        case let .split(first, second, _, ratio): ratio != Self.evenRatio || first.isUneven || second.isUneven
        }
    }

    /// Every split even again, each still in the direction it was set to.
    var evened: SplitTree {
        switch self {
        case .leaf: .leaf
        case let .split(first, second, sideBySide, _):
            .split(first.evened, second.evened, sideBySide: sideBySide, ratio: Self.evenRatio)
        }
    }

    /// Tiles laid out as if each had split the one before it: the shape windows opened in order take.
    static func spiral(_ count: Int) -> SplitTree? {
        synced(nil, count: count)
    }

    /// A tree with one leaf per tile. Missing leaves split the last one, as a tile added at the end would;
    /// extra leaves are dropped from the end.
    static func synced(_ tree: SplitTree?, count: Int) -> SplitTree? {
        guard count > 0 else { return nil }
        var tree = tree ?? .leaf
        while tree.leafCount < count { tree = tree.splitting(tree.leafCount - 1) }
        while tree.leafCount > count, let smaller = tree.removing(tree.leafCount - 1) { tree = smaller }
        return tree
    }

    /// Halves a leaf: it keeps the first half and a new leaf, right after it in order, takes the second.
    func splitting(_ leaf: Int) -> SplitTree {
        switch self {
        case .leaf:
            return .split(.leaf, .leaf, sideBySide: nil, ratio: Self.evenRatio)
        case let .split(first, second, sideBySide, ratio):
            let count = first.leafCount
            if leaf < count { return .split(first.splitting(leaf), second, sideBySide: sideBySide, ratio: ratio) }
            return .split(first, second.splitting(leaf - count), sideBySide: sideBySide, ratio: ratio)
        }
    }

    /// Drops a leaf; the other side of its split takes the split's whole area. Nil when no leaf is left.
    func removing(_ leaf: Int) -> SplitTree? {
        guard case let .split(first, second, sideBySide, ratio) = self else { return nil }
        let count = first.leafCount
        if leaf < count {
            guard let rest = first.removing(leaf) else { return second }
            return .split(rest, second, sideBySide: sideBySide, ratio: ratio)
        }
        guard let rest = second.removing(leaf - count) else { return first }
        return .split(first, rest, sideBySide: sideBySide, ratio: ratio)
    }

    /// One frame per tile, with `gap` between tiles and around them.
    func frames(in area: CGRect, gap: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        collect(Self.box(area, gap: gap), gap: gap, into: &frames)
        return frames
    }

    /// One bar per split, in the gap between its two sides. Its slot is the last tile of the first side, whose
    /// right or bottom edge the bar is.
    func dividers(in area: CGRect, gap: CGFloat) -> [LayoutDivider] {
        var dividers: [LayoutDivider] = []
        collectDividers(Self.box(area, gap: gap), gap: gap, offset: 0, into: &dividers)
        return dividers
    }

    /// Moves the edge of `leaf` on `side` by `delta` points, by changing the share of the nearest split that
    /// edge divides. Splits inside that one keep the direction they show, so they don't turn as their area
    /// changes shape. Nil when no split is on that side.
    func movingEdge(of leaf: Int, side: Direction, by delta: CGFloat, in area: CGRect, gap: CGFloat) -> SplitTree? {
        guard leaf >= 0, leaf < leafCount else { return nil }
        return movingEdge(of: leaf, side: side, by: delta, box: Self.box(area, gap: gap))
    }

    /// Turns the split directly holding `leaf` from side by side to one above the other, or back.
    func togglingSplit(of leaf: Int, in area: CGRect, gap: CGFloat) -> SplitTree {
        changingParent(of: leaf, box: Self.box(area, gap: gap)) { first, second, _, ratio, shownSideBySide in
            .split(first, second, sideBySide: !shownSideBySide, ratio: ratio)
        } ?? self
    }

    /// Exchanges the two sides of the split directly holding `leaf`. `order` lists, for each tile in the new
    /// order, the tile it was before, so the tiles can follow their leaves.
    func swappingSides(of leaf: Int) -> (tree: SplitTree, order: [Int])? {
        guard let (first, second) = parentRanges(of: leaf),
            let tree = changingParent(of: leaf, box: .zero, { first, second, sideBySide, ratio, _ in
                .split(second, first, sideBySide: sideBySide, ratio: 1 - ratio)
            })
        else { return nil }
        let count = leafCount
        return (tree, Array(0..<first.lowerBound) + Array(second) + Array(first) + Array(second.upperBound..<count))
    }

    // MARK: Private

    /// The area that splits divide: half a gap in from each side, so that each tile, half a gap in from its
    /// part, ends up a whole gap from its neighbors and from the screen's edges.
    private static func box(_ area: CGRect, gap: CGFloat) -> CGRect {
        area.insetBy(dx: gap / 2, dy: gap / 2)
    }

    private static func halves(of box: CGRect, sideBySide: Bool, ratio: CGFloat) -> (CGRect, CGRect) {
        if sideBySide {
            let width = box.width * ratio
            return (
                CGRect(x: box.minX, y: box.minY, width: width, height: box.height),
                CGRect(x: box.minX + width, y: box.minY, width: box.width - width, height: box.height))
        }
        let height = box.height * ratio
        return (
            CGRect(x: box.minX, y: box.minY, width: box.width, height: height),
            CGRect(x: box.minX, y: box.minY + height, width: box.width, height: box.height - height))
    }

    private static func shown(_ sideBySide: Bool?, box: CGRect) -> Bool {
        sideBySide ?? (box.width > box.height)
    }

    private func collect(_ box: CGRect, gap: CGFloat, into frames: inout [CGRect]) {
        switch self {
        case .leaf:
            frames.append(box.insetBy(dx: gap / 2, dy: gap / 2))
        case let .split(first, second, sideBySide, ratio):
            let (a, b) = Self.halves(of: box, sideBySide: Self.shown(sideBySide, box: box), ratio: ratio)
            first.collect(a, gap: gap, into: &frames)
            second.collect(b, gap: gap, into: &frames)
        }
    }

    private func collectDividers(_ box: CGRect, gap: CGFloat, offset: Int, into dividers: inout [LayoutDivider]) {
        guard case let .split(first, second, sideBySide, ratio) = self else { return }
        let shown = Self.shown(sideBySide, box: box)
        let (a, b) = Self.halves(of: box, sideBySide: shown, ratio: ratio)
        let frame =
            shown
            ? CGRect(x: a.maxX - gap / 2, y: box.minY + gap / 2, width: gap, height: box.height - gap)
            : CGRect(x: box.minX + gap / 2, y: a.maxY - gap / 2, width: box.width - gap, height: gap)
        let count = first.leafCount
        dividers.append(LayoutDivider(slot: offset + count - 1, movesHorizontally: shown, frame: frame))
        first.collectDividers(a, gap: gap, offset: offset, into: &dividers)
        second.collectDividers(b, gap: gap, offset: offset + count, into: &dividers)
    }

    private func movingEdge(of leaf: Int, side: Direction, by delta: CGFloat, box: CGRect) -> SplitTree? {
        guard case let .split(first, second, sideBySide, ratio) = self else { return nil }
        let shown = Self.shown(sideBySide, box: box)
        let (a, b) = Self.halves(of: box, sideBySide: shown, ratio: ratio)
        let count = first.leafCount
        let inFirst = leaf < count
        if inFirst, let moved = first.movingEdge(of: leaf, side: side, by: delta, box: a) {
            return .split(moved, second, sideBySide: sideBySide, ratio: ratio)
        }
        if !inFirst, let moved = second.movingEdge(of: leaf - count, side: side, by: delta, box: b) {
            return .split(first, moved, sideBySide: sideBySide, ratio: ratio)
        }
        let divides: Bool
        switch side {
        case .right: divides = shown && inFirst
        case .left: divides = shown && !inFirst
        case .down: divides = !shown && inFirst
        case .up: divides = !shown && !inFirst
        }
        let length = shown ? box.width : box.height
        guard divides, length > 0 else { return nil }
        let moved = min(max(ratio + delta / length, 0.01), 0.99)
        return .split(first.fixed(box: a), second.fixed(box: b), sideBySide: shown, ratio: moved)
    }

    /// The tree with every split set to the direction it shows in `box`.
    private func fixed(box: CGRect) -> SplitTree {
        guard case let .split(first, second, sideBySide, ratio) = self else { return self }
        let shown = Self.shown(sideBySide, box: box)
        let (a, b) = Self.halves(of: box, sideBySide: shown, ratio: ratio)
        return .split(first.fixed(box: a), second.fixed(box: b), sideBySide: shown, ratio: ratio)
    }

    /// Replaces the split directly holding `leaf` with what `change` makes of its sides, its own direction
    /// setting, its ratio and the direction it shows in. Nil when `leaf` is the only leaf or out of range.
    private func changingParent(
        of leaf: Int, box: CGRect, _ change: (SplitTree, SplitTree, Bool?, CGFloat, Bool) -> SplitTree
    ) -> SplitTree? {
        guard case let .split(first, second, sideBySide, ratio) = self, leaf >= 0, leaf < leafCount else {
            return nil
        }
        let shown = Self.shown(sideBySide, box: box)
        let count = first.leafCount
        let inFirst = leaf < count
        let child = inFirst ? first : second
        if child == .leaf { return change(first, second, sideBySide, ratio, shown) }
        let (a, b) = Self.halves(of: box, sideBySide: shown, ratio: ratio)
        guard let changed = child.changingParent(of: inFirst ? leaf : leaf - count, box: inFirst ? a : b, change)
        else { return nil }
        return inFirst
            ? .split(changed, second, sideBySide: sideBySide, ratio: ratio)
            : .split(first, changed, sideBySide: sideBySide, ratio: ratio)
    }

    /// The tiles on each side of the split directly holding `leaf`.
    private func parentRanges(of leaf: Int, offset: Int = 0) -> (Range<Int>, Range<Int>)? {
        guard case let .split(first, second, _, _) = self, leaf >= 0, leaf < leafCount else { return nil }
        let count = first.leafCount
        let inFirst = leaf < count
        let child = inFirst ? first : second
        if child == .leaf {
            return (offset..<offset + count, offset + count..<offset + leafCount)
        }
        return inFirst
            ? first.parentRanges(of: leaf, offset: offset)
            : second.parentRanges(of: leaf - count, offset: offset + count)
    }
}
