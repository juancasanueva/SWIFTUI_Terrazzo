import CoreGraphics
import Testing
@testable import Terrazzo

@MainActor
struct ScrollingLayoutTests {
    let left = WorkspaceKey(display: "L", space: 1)
    let right = WorkspaceKey(display: "R", space: 1)
    let leftArea = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let rightArea = CGRect(x: 1920, y: 0, width: 1920, height: 1080)

    private func context(gap: CGFloat = 0, oneScreen: Bool = true) -> TilingContext {
        var policy = TilingPolicy(gap: gap)
        policy.kind = .scrolling
        policy.kindIsChosen = true
        var screens = [ScreenGeometry(key: left, area: leftArea)]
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

    private func frames(_ plan: Plan) -> [WindowID: CGRect] {
        Dictionary(plan.placements.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Geometry

    @Test func twoHalvesOrThreeThirdsFillTheScreenWithGaps() {
        let half = ScrollingStrip.width(0.5, available: 1920, gap: 8)
        #expect(half == 948)
        #expect(8 + 2 * (half + 8) == 1920)
        let third = ScrollingStrip.width(1.0 / 3, available: 1920, gap: 8)
        #expect(abs(8 + 3 * (third + 8) - 1920) < 0.001)
        #expect(ScrollingStrip.width(1, available: 1920, gap: 8) == 1904)
    }

    @Test func viewMovesAsLittleAsPossibleToShowTheFocusedColumn() {
        let widths: [CGFloat] = [960, 960, 960, 960]
        // Already visible: no move.
        #expect(ScrollingStrip.firstVisible(widths: widths, focused: 1, previous: 0, available: 1920, gap: 0) == 0)
        // Off to the right: the focused column becomes the last visible one.
        #expect(ScrollingStrip.firstVisible(widths: widths, focused: 3, previous: 0, available: 1920, gap: 0) == 2)
        // Off to the left: the focused column becomes the first visible one.
        #expect(ScrollingStrip.firstVisible(widths: widths, focused: 1, previous: 2, available: 1920, gap: 0) == 1)
    }

    @Test func viewNeverLeavesRoomOnTheRightWhileColumnsWaitOnTheLeft() {
        #expect(ScrollingStrip.firstVisible(widths: [960, 960], focused: 1, previous: 1, available: 1920, gap: 0) == 0)
        #expect(ScrollingStrip.firstVisible(widths: [640, 640, 640], focused: 2, previous: 2, available: 1920, gap: 0) == 0)
    }

    @Test func viewPlacementIsStable() {
        let widths: [CGFloat] = [640, 1280, 960, 640]
        for focused in widths.indices {
            for previous in widths.indices {
                let once = ScrollingStrip.firstVisible(
                    widths: widths, focused: focused, previous: previous, available: 1920, gap: 8)
                let twice = ScrollingStrip.firstVisible(
                    widths: widths, focused: focused, previous: once, available: 1920, gap: 8)
                #expect(once == twice)
            }
        }
    }

    // MARK: Tiling

    @Test func theStripHasNoWindowLimit() {
        let state = filled([1, 2, 3, 4, 5, 6, 7])
        #expect(tiles(state) == [[1], [2], [3], [4], [5], [6], [7]])
        #expect(state.workspaces[left]?.overflow == [])
    }

    @Test func newWindowsGoAfterTheFocusedColumn() {
        var state = filled([1, 2, 3])
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: context())
        _ = state.reconcile(snapshot([1, 2, 3, 4], focused: 1), context: context())
        #expect(tiles(state) == [[1], [4], [2], [3]])
    }

    @Test func columnsStartAtHalfTheScreenAndOffScreenOnesAreParked() {
        var state = filled([1, 2, 3])
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: context())
        let plan = state.plan(context: context())
        let placed = frames(plan)
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 960, height: 1080))
        #expect(placed[2] == CGRect(x: 960, y: 0, width: 960, height: 1080))
        #expect(placed[3] == nil)
        #expect(plan.parked == [3])
        #expect(plan.showing == [1, 2])
    }

    @Test func focusingAnOffScreenColumnScrollsTheView() {
        var state = filled([1, 2, 3])
        _ = state.reconcile(snapshot([1, 2, 3], focused: 3), context: context())
        let plan = state.plan(context: context())
        let placed = frames(plan)
        #expect(placed[2] == CGRect(x: 0, y: 0, width: 960, height: 1080))
        #expect(placed[3] == CGRect(x: 960, y: 0, width: 960, height: 1080))
        #expect(plan.parked == [1])
        // Back to the middle column: it is already on screen, so nothing moves.
        _ = state.reconcile(snapshot([1, 2, 3], focused: 2), context: context())
        #expect(state.plan(context: context()).parked == [1])
    }

    @Test func closingAWindowBringsWaitingColumnsBackIntoView() {
        var state = filled([1, 2, 3])
        _ = state.reconcile(snapshot([1, 2, 3], focused: 3), context: context())
        _ = state.plan(context: context())
        _ = state.reconcile(snapshot([2, 3], focused: 3), context: context())
        let plan = state.plan(context: context())
        #expect(plan.parked == [])
        #expect(frames(plan)[2] == CGRect(x: 0, y: 0, width: 960, height: 1080))
    }

    @Test func windowsInAColumnShareItsHeight() {
        var state = filled([1, 2, 3], context: context(gap: 8))
        state.workspaces[left]?.tiles[0].column = 1
        state.workspaces[left]?.tiles[1].column = 1
        let placed = frames(state.plan(context: context(gap: 8)))
        #expect(placed[1] == CGRect(x: 8, y: 8, width: 948, height: 528))
        #expect(placed[2] == CGRect(x: 8, y: 544, width: 948, height: 528))
        #expect(placed[3] == CGRect(x: 964, y: 8, width: 948, height: 1064))
    }

    @Test func offScreenSlotsKeepTheirPlaceOnTheStrip() {
        var state = filled([1, 2, 3])
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: context())
        let slots = state.slotFrames(on: left, context: context())
        #expect(slots[2] == CGRect(x: 1920, y: 0, width: 960, height: 1080))
        // Directional focus walks the strip before handing off to the next screen.
        #expect(state.focusTarget(from: 2, direction: .right, context: context(oneScreen: false)) == 3)
    }

    @Test func handingOffToAScrollingScreenLandsOnAVisibleColumn() {
        // Window 3 waits off screen to the right, where the right screen's windows are.
        var state = filled([1, 2, 3])
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: context())
        _ = state.plan(context: context())
        let ctx = context(oneScreen: false)
        _ = state.reconcile(
            Snapshot(
                windows: [1, 2, 3].map { ObservedWindow(id: $0, app: "app", key: left, frame: .zero) }
                    + [ObservedWindow(id: 9, app: "app", key: right, frame: .zero)],
                minimized: [], focused: 1), context: ctx)
        _ = state.plan(context: ctx)
        let target = state.focusTarget(from: 9, direction: .left, context: ctx)
        #expect(target == 2)
    }

    @Test func layoutChoiceOffersTheScrollingLayout() {
        #expect(LayoutKind.allCases.contains(.scrolling))
        var state = filled([1, 2])
        state.setKind(.grid, on: left, context: context())
        state.setKind(.scrolling, on: left, context: context())
        #expect(state.workspaces[left]?.kind == .scrolling)
    }

    @Test func switchingToScrollingSpreadsStacksIntoColumns() {
        var policy = TilingPolicy(gap: 0)
        policy.count = 2
        let grid = TilingContext(
            screens: [ScreenGeometry(key: left, area: leftArea)], policy: policy, minimumSize: { _ in .zero })
        var state = TilingState()
        for count in 1...4 {
            _ = state.reconcile(snapshot(Array([WindowID(1), 2, 3, 4][0..<count])), context: grid)
        }
        #expect(tiles(state).count == 2)
        state.setKind(.scrolling, on: left, context: grid)
        #expect(tiles(state).count == 4)
    }

    // MARK: Commands

    private func columns(_ state: TilingState) -> [[WindowID]] {
        let tiles = state.workspaces[left]?.tiles ?? []
        return ScrollingStrip.columns(tiles).map { range in tiles[range].flatMap(\.windows) }
    }

    @Test func aLoneWindowMovesIntoTheNeighboringColumn() {
        var state = filled([1, 2, 3])
        state.consumeOrExpel(3, direction: .left, context: context())
        #expect(columns(state) == [[1], [2, 3]])
        state.consumeOrExpel(1, direction: .right, context: context())
        #expect(columns(state) == [[2, 3, 1]])
        #expect(state.workspaces[left]?.tiles[state.workspaces[left]!.activeTile].windows == [1])
    }

    @Test func aWindowSharingAColumnMovesOutIntoItsOwn() {
        var state = filled([1, 2, 3])
        state.consumeOrExpel(3, direction: .left, context: context())
        state.consumeOrExpel(2, direction: .right, context: context())
        #expect(columns(state) == [[1], [3], [2]])
        state.consumeOrExpel(3, direction: .left, context: context())
        state.consumeOrExpel(3, direction: .left, context: context())
        #expect(columns(state) == [[3], [1], [2]])
    }

    @Test func aLoneWindowAtTheEndOfTheStripStaysPut() {
        var state = filled([1, 2])
        state.consumeOrExpel(1, direction: .left, context: context())
        #expect(columns(state) == [[1], [2]])
    }

    @Test func columnsMoveWithAllTheirWindows() {
        var state = filled([1, 2, 3])
        state.consumeOrExpel(2, direction: .left, context: context())
        state.moveColumn(of: 1, direction: .right, context: context())
        #expect(columns(state) == [[3], [1, 2]])
        state.moveColumn(of: 2, direction: .right, context: context())
        #expect(columns(state) == [[3], [1, 2]])
        state.moveColumn(of: 3, direction: .right, context: context())
        #expect(columns(state) == [[1, 2], [3]])
    }

    @Test func widthCyclesThroughThePresets() {
        var state = filled([1, 2])
        let width = { state.workspaces[left]?.tiles[0].shownWidth }
        state.cycleWidth(of: 1, context: context())
        #expect(width() == 2.0 / 3)
        state.cycleWidth(of: 1, context: context())
        #expect(width() == 1.0 / 3)
        state.cycleWidth(of: 1, context: context())
        #expect(width() == 0.5)
    }

    @Test func fullWidthTogglesBackToTheColumnsWidth() {
        var state = filled([1, 2, 3])
        state.consumeOrExpel(2, direction: .left, context: context())
        state.cycleWidth(of: 1, context: context())
        state.toggleFullWidth(of: 2, context: context())
        #expect(state.workspaces[left]?.tiles[0].shownWidth == 1)
        #expect(state.workspaces[left]?.tiles[1].shownWidth == 1)
        let plan = state.plan(context: context())
        #expect(plan.parked == [3])
        state.toggleFullWidth(of: 1, context: context())
        #expect(state.workspaces[left]?.tiles[0].shownWidth == 2.0 / 3)
    }

    @Test func showingAWindowScrollsToIt() {
        var state = filled([1, 2, 3])
        state.show(1)
        #expect(state.plan(context: context()).parked == [3])
    }

    @Test func showingAWindowInAnotherLayoutStillPutsItOnTop() {
        var policy = TilingPolicy(gap: 0)
        policy.count = 2
        let grid = TilingContext(
            screens: [ScreenGeometry(key: left, area: leftArea)], policy: policy, minimumSize: { _ in .zero })
        var state = TilingState()
        for count in 1...3 {
            _ = state.reconcile(snapshot(Array([WindowID(1), 2, 3][0..<count])), context: grid)
        }
        let stacked = tiles(state).first { $0.count > 1 } ?? []
        state.show(stacked[1])
        #expect(tiles(state).contains([stacked[1], stacked[0]]))
    }

    @Test func columnCommandsLeaveOtherLayoutsAlone() {
        var policy = TilingPolicy(gap: 0)
        policy.count = 3
        let grid = TilingContext(
            screens: [ScreenGeometry(key: left, area: leftArea)], policy: policy, minimumSize: { _ in .zero })
        var state = TilingState()
        for count in 1...3 {
            _ = state.reconcile(snapshot(Array([WindowID(1), 2, 3][0..<count])), context: grid)
        }
        let before = state
        state.consumeOrExpel(3, direction: .left, context: grid)
        state.moveColumn(of: 1, direction: .right, context: grid)
        state.cycleWidth(of: 1, context: grid)
        state.toggleFullWidth(of: 1, context: grid)
        #expect(state == before)
    }

    @Test func columnShortcutsHaveDefaults() {
        let map = ShortcutMap()
        #expect(map.combo(for: .consumeOrExpelLeft) == KeyCombo(key: .left, modifiers: [.control, .option, .shift]))
        #expect(map.combo(for: .moveColumnRight) == KeyCombo(key: .rightBracket, modifiers: [.control, .option, .shift]))
        #expect(map.combo(for: .cycleColumnWidth) == KeyCombo(key: .w, modifiers: [.control, .option]))
        #expect(map.combo(for: .fullWidthColumn) == KeyCombo(key: .w, modifiers: [.control, .option, .shift]))
    }
}
