import CoreGraphics
import Testing
@testable import Terrazzo

@MainActor
struct DwindleLayoutTests {
    let left = WorkspaceKey(display: "L", space: 1)
    let right = WorkspaceKey(display: "R", space: 1)
    let leftArea = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let rightArea = CGRect(x: 1920, y: 0, width: 1920, height: 1080)

    private func context(gap: CGFloat = 0, oneScreen: Bool = true, area: CGRect? = nil) -> TilingContext {
        var policy = TilingPolicy(gap: gap)
        policy.kind = .dwindle
        policy.kindIsChosen = true
        var screens = [ScreenGeometry(key: left, area: area ?? leftArea)]
        if !oneScreen { screens.append(ScreenGeometry(key: right, area: rightArea)) }
        return TilingContext(screens: screens, policy: policy, minimumSize: { _ in .zero })
    }

    private func snapshot(_ ids: [WindowID], focused: WindowID? = nil) -> Snapshot {
        Snapshot(
            windows: ids.map { ObservedWindow(id: $0, app: "app", key: left, frame: .zero) }, minimized: [],
            focused: focused)
    }

    /// Opens windows one by one, each taking focus as it opens, as macOS does.
    private func filled(_ ids: [WindowID], context ctx: TilingContext? = nil) -> TilingState {
        var state = TilingState()
        let ctx = ctx ?? context()
        for count in 1...ids.count {
            _ = state.reconcile(snapshot(Array(ids[0..<count]), focused: ids[count - 1]), context: ctx)
        }
        return state
    }

    private func tiles(_ state: TilingState) -> [[WindowID]] {
        state.workspaces[left]?.tiles.map(\.windows) ?? []
    }

    private func frames(_ state: inout TilingState, _ ctx: TilingContext? = nil) -> [WindowID: CGRect] {
        let plan = state.plan(context: ctx ?? context())
        return Dictionary(plan.placements.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Geometry

    @Test func eachTileSplitsThePreviousOneAlongItsLongerSide() {
        let area = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(SplitTree.spiral(1)?.frames(in: area, gap: 0) == [area])
        #expect(SplitTree.spiral(2)?.frames(in: area, gap: 0) == [
            CGRect(x: 0, y: 0, width: 960, height: 1080), CGRect(x: 960, y: 0, width: 960, height: 1080),
        ])
        #expect(SplitTree.spiral(4)?.frames(in: area, gap: 0) == [
            CGRect(x: 0, y: 0, width: 960, height: 1080), CGRect(x: 960, y: 0, width: 960, height: 540),
            CGRect(x: 960, y: 540, width: 480, height: 540), CGRect(x: 1440, y: 540, width: 480, height: 540),
        ])
        #expect(SplitTree.spiral(0) == nil)
    }

    @Test func gapsSitBetweenAndAroundTiles() {
        let area = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(SplitTree.spiral(2)?.frames(in: area, gap: 8) == [
            CGRect(x: 8, y: 8, width: 948, height: 1064), CGRect(x: 964, y: 8, width: 948, height: 1064),
        ])
    }

    @Test func aTallScreenSplitsTopAndBottomFirst() {
        let tall = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        #expect(SplitTree.spiral(2)?.frames(in: tall, gap: 0) == [
            CGRect(x: 0, y: 0, width: 1080, height: 960), CGRect(x: 0, y: 960, width: 1080, height: 960),
        ])
    }

    // MARK: Windows

    @Test func thereIsNoWindowLimit() {
        let ids: [WindowID] = Array(1...9)
        var state = filled(ids)
        #expect(tiles(state) == ids.map { [$0] })
        #expect(state.limit(on: left, context: context()) == .max)
        let placed = frames(&state)
        #expect(placed.count == 9)
        #expect(Set(placed.values.map { "\($0)" }).count == 9)
    }

    @Test func aNewWindowHalvesTheFocusedTile() {
        var state = filled([1, 2, 3])
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: context())
        _ = state.reconcile(snapshot([1, 2, 3, 4], focused: 4), context: context())
        #expect(tiles(state) == [[1], [4], [2], [3]])
        let placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 960, height: 540))
        #expect(placed[4] == CGRect(x: 0, y: 540, width: 960, height: 540))
        #expect(placed[2] == CGRect(x: 960, y: 0, width: 960, height: 540))
        #expect(placed[3] == CGRect(x: 960, y: 540, width: 960, height: 540))
    }

    @Test func closingAWindowGivesItsSpaceToItsSibling() {
        var state = filled([1, 2, 3])
        _ = state.reconcile(snapshot([1, 3], focused: 3), context: context())
        var placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 960, height: 1080))
        #expect(placed[3] == CGRect(x: 960, y: 0, width: 960, height: 1080))

        state = filled([1, 2, 3])
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: context())
        _ = state.reconcile(snapshot([1, 2, 3, 4], focused: 4), context: context())
        _ = state.reconcile(snapshot([2, 3, 4], focused: 4), context: context())
        placed = frames(&state)
        #expect(placed[4] == CGRect(x: 0, y: 0, width: 960, height: 1080))
        #expect(placed[2] == CGRect(x: 960, y: 0, width: 960, height: 540))
        #expect(placed[3] == CGRect(x: 960, y: 540, width: 960, height: 540))
    }

    @Test func switchingToDwindleLaysTilesOutInOrder() {
        var grid = context()
        grid.policy.kind = .grid
        grid.policy.count = 4
        var state = filled([1, 2, 3], context: grid)
        state.setKind(.dwindle, on: left, context: grid)
        var placed = frames(&state, grid)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 960, height: 1080))
        #expect(placed[2] == CGRect(x: 960, y: 0, width: 960, height: 540))
        #expect(placed[3] == CGRect(x: 960, y: 540, width: 960, height: 540))

        // A tree shaped by focus is forgotten when the workspace leaves Dwindle.
        state = filled([1, 2, 3])
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: context())
        _ = state.reconcile(snapshot([1, 2, 3, 4], focused: 4), context: context())
        state.setKind(.grid, on: left, context: grid)
        state.setKind(.dwindle, on: left, context: grid)
        placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 960, height: 1080))
        #expect(placed[4] == CGRect(x: 960, y: 0, width: 960, height: 540))
        #expect(placed[2] == CGRect(x: 960, y: 540, width: 480, height: 540))
        #expect(placed[3] == CGRect(x: 1440, y: 540, width: 480, height: 540))
    }

    @Test func switchingAFullGridToDwindleLaysOutStackedWindows() {
        var grid = context()
        grid.policy.kind = .grid
        grid.policy.count = 2
        var state = filled([1, 2, 3, 4], context: grid)
        state.setKind(.dwindle, on: left, context: grid)
        #expect(state.workspaces[left]?.tiles.count == 4)
    }

    @Test func swappingWindowsKeepsTheSplits() {
        var state = filled([1, 2, 3])
        state.moveOrSwap(1, direction: .right, context: context())
        #expect(tiles(state) == [[2], [1], [3]])
        let placed = frames(&state)
        #expect(placed[2] == CGRect(x: 0, y: 0, width: 960, height: 1080))
        #expect(placed[1] == CGRect(x: 960, y: 0, width: 960, height: 540))
    }

    @Test func aWindowMovedInSplitsTheLastTile() {
        let ctx = context(oneScreen: false)
        var state = TilingState()
        let windows = [
            ObservedWindow(id: 1, app: "app", key: left, frame: .zero),
            ObservedWindow(id: 2, app: "app", key: left, frame: .zero),
            ObservedWindow(id: 9, app: "app", key: right, frame: .zero),
        ]
        _ = state.reconcile(Snapshot(windows: windows, minimized: [], focused: 1), context: ctx)
        state.moveToScreen(9, target: left, context: ctx)
        #expect(tiles(state) == [[1], [2], [9]])
        let placed = frames(&state, ctx)
        #expect(placed[2] == CGRect(x: 960, y: 0, width: 960, height: 540))
        #expect(placed[9] == CGRect(x: 960, y: 540, width: 960, height: 540))
    }

    // MARK: Sizes

    @Test func eachSplitHasABarBetweenItsSides() {
        let state = filled([1, 2, 3])
        #expect(state.dividers(on: left, context: context()) == [
            LayoutDivider(slot: 0, movesHorizontally: true, frame: CGRect(x: 960, y: 0, width: 0, height: 1080)),
            LayoutDivider(slot: 1, movesHorizontally: false, frame: CGRect(x: 960, y: 540, width: 960, height: 0)),
        ])
        let gapped = filled([1, 2], context: context(gap: 8))
        #expect(gapped.dividers(on: left, context: context(gap: 8)) == [
            LayoutDivider(slot: 0, movesHorizontally: true, frame: CGRect(x: 956, y: 8, width: 8, height: 1064))
        ])
    }

    @Test func draggingABarMovesItsSplit() {
        var state = filled([1, 2, 3])
        let root = DividerID(key: left, slot: 0, movesHorizontally: true)
        let result1 = state.moveDivider(root, to: 1200, context: context())
        #expect(result1)
        var placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 1200, height: 1080))
        #expect(placed[2] == CGRect(x: 1200, y: 0, width: 720, height: 540))
        #expect(placed[3] == CGRect(x: 1200, y: 540, width: 720, height: 540))

        let inner = DividerID(key: left, slot: 1, movesHorizontally: false)
        let result2 = state.moveDivider(inner, to: 300, context: context())
        #expect(result2)
        placed = frames(&state)
        #expect(placed[2] == CGRect(x: 1200, y: 0, width: 720, height: 300))
        #expect(placed[3] == CGRect(x: 1200, y: 300, width: 720, height: 780))
    }

    @Test func resizeKeysMoveTheActiveWindowsEdge() {
        // Toward a neighbor the window grows.
        var state = filled([1, 2, 3])
        let result3 = state.nudge(1, direction: .right, context: context())
        #expect(result3.isEmpty)
        #expect(frames(&state)[1] == CGRect(x: 0, y: 0, width: 1056, height: 1080))
        // With none that way, the opposite edge comes in and the window shrinks.
        state = filled([1, 2, 3])
        let result4 = state.nudge(1, direction: .left, context: context())
        #expect(result4.isEmpty)
        #expect(frames(&state)[1] == CGRect(x: 0, y: 0, width: 864, height: 1080))
        // An edge moves the nearest split on that side.
        state = filled([1, 2, 3])
        let result5 = state.nudge(2, direction: .down, context: context())
        #expect(result5.isEmpty)
        var placed = frames(&state)
        #expect(placed[2] == CGRect(x: 960, y: 0, width: 960, height: 594))
        #expect(placed[3] == CGRect(x: 960, y: 594, width: 960, height: 486))
        state = filled([1, 2, 3])
        let result6 = state.nudge(3, direction: .left, context: context())
        #expect(result6.isEmpty)
        placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 864, height: 1080))
        #expect(placed[3] == CGRect(x: 864, y: 540, width: 1056, height: 540))
    }

    @Test func draggingAWindowsEdgeMovesItsSplit() {
        var state = filled([1, 2])
        let result7 = state.dragEdges(of: 2, deltas: EdgeDeltas(minX: -160), context: context())
        #expect(result7)
        let placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 800, height: 1080))
        #expect(placed[2] == CGRect(x: 800, y: 0, width: 1120, height: 1080))
        // A lone window has no split to move.
        var lone = filled([1])
        let result8 = lone.dragEdges(of: 1, deltas: EdgeDeltas(maxX: -100), context: context())
        #expect(!result8)
    }

    @Test func noWindowGetsSmallerThanItsMinimum() {
        var state = filled([1, 2])
        let root = DividerID(key: left, slot: 0, movesHorizontally: true)
        let result9 = state.moveDivider(root, to: 50, context: context())
        #expect(result9)
        #expect(abs((frames(&state)[1]?.width ?? 0) - LayoutEngine.resizeFloor.width) < 0.01)
        // Already at its minimum: nothing more to give.
        let result10 = state.moveDivider(root, to: 40, context: context())
        #expect(!result10)
        let result11 = state.nudge(1, direction: .left, context: context())
        #expect(result11 == [.minimumSize])
    }

    @Test func resetSizesEvensTheSplitsAndKeepsTheirDirections() {
        var state = filled([1, 2, 3])
        state.toggleSplit(of: 3, context: context())
        #expect(!state.hasCustomSizes(on: left))
        _ = state.nudge(1, direction: .right, context: context())
        #expect(state.hasCustomSizes(on: left))
        state.resetSizes(on: left)
        #expect(!state.hasCustomSizes(on: left))
        let placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 960, height: 1080))
        #expect(placed[3] == CGRect(x: 1440, y: 0, width: 480, height: 1080))
    }

    @Test func sizesStayWhenAnotherWindowOpensOrCloses() {
        var state = filled([1, 2])
        _ = state.nudge(1, direction: .right, context: context())
        _ = state.reconcile(snapshot([1, 2, 3], focused: 3), context: context())
        var placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 1056, height: 1080))
        #expect(placed[3] == CGRect(x: 1056, y: 540, width: 864, height: 540))
        _ = state.reconcile(snapshot([1, 3], focused: 3), context: context())
        placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 1056, height: 1080))
        #expect(placed[3] == CGRect(x: 1056, y: 0, width: 864, height: 1080))
    }

    @Test func biggerAndSmallerStillDoNothing() {
        var state = filled([1, 2])
        let result12 = state.step(1, grow: true, context: context())
        #expect(result12.isEmpty)
        #expect(frames(&state)[1] == CGRect(x: 0, y: 0, width: 960, height: 1080))
    }

    @Test func stacksStillTakeTurnsInATile() {
        var state = filled([1, 2, 3])
        state.moveToTile(2, tile: 0, on: left, context: context())
        #expect(tiles(state) == [[2, 1], [3]])
        // Closing another window gives its space to the sibling and leaves the stack the user built.
        _ = state.reconcile(snapshot([1, 2], focused: 2), context: context())
        #expect(tiles(state) == [[2, 1]])
        #expect(frames(&state)[1] == leftArea)
    }

    // MARK: Commands

    @Test func toggleSplitTurnsTheSplitHoldingTheWindow() {
        var state = filled([1, 2])
        state.toggleSplit(of: 1, context: context())
        var placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 1920, height: 540))
        #expect(placed[2] == CGRect(x: 0, y: 540, width: 1920, height: 540))
        state.toggleSplit(of: 2, context: context())
        placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 960, height: 1080))

        state = filled([1, 2, 3])
        state.toggleSplit(of: 3, context: context())
        placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 960, height: 1080))
        #expect(placed[2] == CGRect(x: 960, y: 0, width: 480, height: 1080))
        #expect(placed[3] == CGRect(x: 1440, y: 0, width: 480, height: 1080))
    }

    @Test func swapSplitExchangesTheSidesOfTheSplitHoldingTheWindow() {
        var state = filled([1, 2, 3])
        state.swapSplit(of: 1, context: context())
        #expect(tiles(state) == [[2], [3], [1]])
        // The focused window, 3, keeps the focus at its new place.
        #expect(state.workspaces[left]?.activeTile == 1)
        var placed = frames(&state)
        #expect(placed[2] == CGRect(x: 0, y: 0, width: 960, height: 540))
        #expect(placed[3] == CGRect(x: 0, y: 540, width: 960, height: 540))
        #expect(placed[1] == CGRect(x: 960, y: 0, width: 960, height: 1080))

        state = filled([1, 2, 3])
        state.swapSplit(of: 3, context: context())
        #expect(tiles(state) == [[1], [3], [2]])
        placed = frames(&state)
        #expect(placed[3] == CGRect(x: 960, y: 0, width: 960, height: 540))
        #expect(placed[2] == CGRect(x: 960, y: 540, width: 960, height: 540))
    }

    @Test func splitCommandsChangeNothingForALoneWindowOrAnotherLayout() {
        var state = filled([1])
        state.toggleSplit(of: 1, context: context())
        state.swapSplit(of: 1, context: context())
        #expect(frames(&state)[1] == leftArea)

        var grid = context()
        grid.policy.kind = .grid
        state = filled([1, 2, 3], context: grid)
        let before = state
        state.toggleSplit(of: 1, context: grid)
        state.swapSplit(of: 1, context: grid)
        #expect(state == before)
    }

    // MARK: Hotkeys

    @Test func splitKeysDefaultToJAndS() {
        let map = ShortcutMap()
        #expect(map.combo(for: .toggleSplit) == KeyCombo(key: .j, modifiers: [.control, .option]))
        #expect(map.combo(for: .swapSplit) == KeyCombo(key: .s, modifiers: [.control, .option]))
    }

    @Test(arguments: [false, true])
    func splitKeysAreTakenOnlyWhileDwindleShows(scrolling: Bool) {
        let map = ShortcutMap()
        let split: Set<ShortcutAction> = [.toggleSplit, .swapSplit]
        #expect(ShortcutAction.allCases.filter(\.isDwindleSplit).count == 2)
        let without = map.active(scrollingShown: scrolling, dwindleShown: false)
        let with = map.active(scrollingShown: scrolling, dwindleShown: true)
        #expect(split.isDisjoint(with: without.keys))
        #expect(Set(with.keys).subtracting(without.keys) == split)
        // The scrolling column keys follow the scrolling layout alone, as before.
        #expect(with.keys.contains(.cycleColumnWidth) == scrolling)
    }

    @Test func anyShowingDwindleWorkspaceCounts() {
        var grid = context(oneScreen: false)
        grid.policy.kind = .grid
        var state = TilingState()
        #expect(!state.showsDwindle(context: grid))
        state.setKind(.dwindle, on: right, context: grid)
        #expect(state.showsDwindle(context: grid))
        // Default layout Dwindle with no windows at all.
        #expect(TilingState().showsDwindle(context: context()))
    }
}
