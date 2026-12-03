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

    @Test func tilesKeepEvenSizes() {
        var state = filled([1, 2])
        #expect(state.dividers(on: left, context: context()).isEmpty)
        let nudged = state.nudge(1, direction: .right, context: context())
        let stepped = state.step(1, grow: true, context: context())
        let dragged = state.dragEdges(of: 1, deltas: EdgeDeltas(maxX: 100), context: context())
        #expect(nudged.isEmpty)
        #expect(stepped.isEmpty)
        #expect(!dragged)
        let placed = frames(&state)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 960, height: 1080))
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
}
