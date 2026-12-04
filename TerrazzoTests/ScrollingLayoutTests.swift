import CoreGraphics
import Testing
@testable import Terrazzo

@MainActor
struct ScrollingLayoutTests {
    let left = WorkspaceKey(display: "L", space: 1)
    let right = WorkspaceKey(display: "R", space: 1)
    let leftArea = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let rightArea = CGRect(x: 1920, y: 0, width: 1920, height: 1080)

    private func context(
        gap: CGFloat = 0, oneScreen: Bool = true, peek: Set<Direction> = [], peekWidth: CGFloat = 40,
        columnWidth: ScrollingColumnWidth = .half
    ) -> TilingContext {
        var policy = TilingPolicy(gap: gap)
        policy.peekWidth = peekWidth
        policy.columnWidth = columnWidth
        policy.kind = .scrolling
        policy.kindIsChosen = true
        var screens = [ScreenGeometry(key: left, area: leftArea, peek: peek)]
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

    @Test func columnsStartAtTheWholeScreenWhenThatIsTheDefault() {
        let whole = context(columnWidth: .full)
        var state = filled([1], context: whole)
        #expect(frames(state.plan(context: whole))[1] == CGRect(x: 0, y: 0, width: 1920, height: 1080))
        state = filled([1, 2], context: whole)
        let plan = state.plan(context: whole)
        #expect(frames(plan)[2] == CGRect(x: 0, y: 0, width: 1920, height: 1080))
        #expect(frames(plan)[1] == nil)
        #expect(plan.parked == [1])
        #expect(plan.showing == [2])
    }

    @Test func columnsStartAtAThirdWhenThatIsTheDefault() {
        let thirds = context(columnWidth: .third)
        var state = filled([1, 2, 3, 4], context: thirds)
        let plan = state.plan(context: thirds)
        #expect(frames(plan)[2] == CGRect(x: 0, y: 0, width: 640, height: 1080))
        #expect(frames(plan)[4] == CGRect(x: 1280, y: 0, width: 640, height: 1080))
        #expect(plan.parked == [1])
        #expect(plan.showing == [2, 3, 4])
        state.cycleWidth(of: 4, context: thirds)
        #expect(state.workspaces[left]?.tiles[3].shownWidth(defaultWidth: 1.0 / 3) == 0.5)
    }

    @Test func aWorkspaceColumnWidthWinsOverTheDefault() {
        var state = filled([1, 2])
        state.setColumnWidth(.full, on: left, context: context())
        let plan = state.plan(context: context())
        #expect(frames(plan)[2] == CGRect(x: 0, y: 0, width: 1920, height: 1080))
        #expect(plan.parked == [1])
        state.cycleWidth(of: 2, context: context())
        #expect(state.workspaces[left]?.tiles[1].width == 1.0 / 3)

        let choice = state.layoutChoice(state.workspaces[left]!, area: leftArea, policy: context().policy)
        #expect(choice.columnWidth == .full)
        #expect(!choice.followsDefaults)
        let other = state.layoutChoice(Workspace(), area: leftArea, policy: context(columnWidth: .third).policy)
        #expect(other.columnWidth == .third)
        #expect(other.followsDefaults)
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
        let width = { state.workspaces[left]?.tiles[0].shownWidth() }
        state.cycleWidth(of: 1, context: context())
        #expect(width() == 2.0 / 3)
        state.cycleWidth(of: 1, context: context())
        #expect(width() == 1.0 / 3)
        state.cycleWidth(of: 1, context: context())
        #expect(width() == 0.5)
    }

    @Test func widthCyclesFromAWholeScreenDefaultToTheNarrowestPreset() {
        let whole = context(columnWidth: .full)
        var state = filled([1, 2], context: whole)
        let width = { state.workspaces[left]?.tiles[0].shownWidth(defaultWidth: 1) }
        #expect(width() == 1)
        state.cycleWidth(of: 1, context: whole)
        #expect(width() == 1.0 / 3)
        state.cycleWidth(of: 1, context: whole)
        #expect(width() == 0.5)
        _ = state.reconcile(snapshot([1, 2], focused: 1), context: whole)
        #expect(frames(state.plan(context: whole))[1] == CGRect(x: 0, y: 0, width: 960, height: 1080))
    }

    @Test func fullWidthTogglesBackToTheColumnsWidth() {
        var state = filled([1, 2, 3])
        state.consumeOrExpel(2, direction: .left, context: context())
        state.cycleWidth(of: 1, context: context())
        state.toggleFullWidth(of: 2, context: context())
        #expect(state.workspaces[left]?.tiles[0].shownWidth() == 1)
        #expect(state.workspaces[left]?.tiles[1].shownWidth() == 1)
        let plan = state.plan(context: context())
        #expect(plan.parked == [3])
        state.toggleFullWidth(of: 1, context: context())
        #expect(state.workspaces[left]?.tiles[0].shownWidth() == 2.0 / 3)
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

    @Test func columnShortcutDefaults() {
        let map = ShortcutMap()
        // Moving into a column rides on the resize arrows instead; these are left for anyone to assign.
        #expect(map.combo(for: .consumeOrExpelLeft) == nil)
        #expect(map.combo(for: .consumeOrExpelRight) == nil)
        // Moving a column rides on the swap arrows instead.
        #expect(map.combo(for: .moveColumnLeft) == nil)
        #expect(map.combo(for: .moveColumnRight) == nil)
        #expect(map.combo(for: .cycleColumnWidth) == KeyCombo(key: .w, modifiers: [.control, .option]))
        #expect(map.combo(for: .fullWidthColumn) == KeyCombo(key: .m, modifiers: [.control, .option]))
    }

    @Test(arguments: ShortcutPrefix.allCases)
    func defaultShortcutsAreDistinctWithEveryPrefix(prefix: ShortcutPrefix) {
        var map = ShortcutMap()
        map.prefix = prefix
        var seen: [KeyCombo: ShortcutAction] = [:]
        var clashes: [String] = []
        for action in ShortcutAction.allCases {
            guard let combo = map.combo(for: action) else { continue }
            if let other = seen[combo] { clashes.append("\(other.rawValue)=\(action.rawValue)") }
            seen[combo] = action
        }
        #expect(clashes == [])
    }

    // MARK: Resize arrows

    @Test func resizeArrowsMoveWindowsBetweenColumnsWhileScrolling() {
        var state = filled([1, 2, 3])
        state.resizeOrMoveAcrossColumns(3, direction: .left, context: context())
        #expect(columns(state) == [[1], [2, 3]])
        state.resizeOrMoveAcrossColumns(3, direction: .right, context: context())
        #expect(columns(state) == [[1], [2], [3]])
    }

    @Test func resizeArrowsAtTheEndOfTheStripLeaveALoneWindowAlone() {
        var state = filled([1, 2])
        let before = state
        state.resizeOrMoveAcrossColumns(1, direction: .left, context: context(oneScreen: false))
        state.resizeOrMoveAcrossColumns(2, direction: .right, context: context(oneScreen: false))
        #expect(state == before)
    }

    @Test func upAndDownResizeArrowsDoNothingWhileScrolling() {
        var state = filled([1, 2, 3])
        state.consumeOrExpel(3, direction: .left, context: context())
        let before = state
        state.resizeOrMoveAcrossColumns(3, direction: .up, context: context())
        state.resizeOrMoveAcrossColumns(2, direction: .down, context: context())
        #expect(state == before)
    }

    @Test func resizeArrowsStillResizeInOtherLayouts() {
        var policy = TilingPolicy(gap: 0)
        policy.count = 3
        let grid = TilingContext(
            screens: [ScreenGeometry(key: left, area: leftArea)], policy: policy, minimumSize: { _ in .zero })
        var state = TilingState()
        for count in 1...3 {
            _ = state.reconcile(snapshot(Array([WindowID(1), 2, 3][0..<count])), context: grid)
        }
        for direction in [Direction.left, .right, .up, .down] {
            var resized = state
            var expected = state
            let notices = resized.resizeOrMoveAcrossColumns(1, direction: direction, context: grid)
            #expect(notices == expected.nudge(1, direction: direction, context: grid))
            #expect(resized == expected)
        }
        var moved = state
        moved.resizeOrMoveAcrossColumns(1, direction: .right, context: grid)
        #expect(moved.workspaces[left]?.overrides != state.workspaces[left]?.overrides)
    }

    // MARK: Swap arrows

    @Test func swapArrowsMoveWholeColumnsWhileScrolling() {
        var state = filled([1, 2, 3])
        state.consumeOrExpel(2, direction: .left, context: context())
        state.swapOrMoveColumn(1, direction: .right, context: context())
        #expect(columns(state) == [[3], [1, 2]])
        state.swapOrMoveColumn(3, direction: .right, context: context())
        #expect(columns(state) == [[1, 2], [3]])
    }

    @Test func upAndDownSwapArrowsStillSwapWithinAColumn() {
        var state = filled([1, 2, 3])
        state.consumeOrExpel(2, direction: .left, context: context())
        var expected = state
        expected.moveOrSwap(2, direction: .up, context: context())
        state.swapOrMoveColumn(2, direction: .up, context: context())
        #expect(state == expected)
        #expect(columns(state) == [[2, 1], [3]])
    }

    @Test func swapArrowsAtTheEndOfTheStripGoToTheNextScreen() {
        let ctx = context(oneScreen: false)
        var state = filled([1, 2, 3], context: ctx)
        var expected = state
        let notices = state.swapOrMoveColumn(3, direction: .right, context: ctx)
        #expect(notices == expected.moveOrSwap(3, direction: .right, context: ctx))
        #expect(state == expected)
        #expect(state.key(of: 3) == right)
    }

    @Test func swapArrowsStillSwapInOtherLayouts() {
        var policy = TilingPolicy(gap: 0)
        policy.count = 3
        let grid = TilingContext(
            screens: [ScreenGeometry(key: left, area: leftArea), ScreenGeometry(key: right, area: rightArea)],
            policy: policy, minimumSize: { _ in .zero })
        var state = TilingState()
        for count in 1...3 {
            _ = state.reconcile(snapshot(Array([WindowID(1), 2, 3][0..<count])), context: grid)
        }
        for id in [WindowID(1), 2, 3] {
            for direction in [Direction.left, .right, .up, .down] {
                var swapped = state
                var expected = state
                let notices = swapped.swapOrMoveColumn(id, direction: direction, context: grid)
                #expect(notices == expected.moveOrSwap(id, direction: direction, context: grid))
                #expect(swapped == expected)
            }
        }
    }

    // MARK: Parking

    @Test func aParkedColumnKeepsItsWorkspaceWhereverItsCornerLies() {
        let elsewhere = WorkspaceKey(display: "A", space: 2)
        let key = VirtualWorkspaces.observedKey(
            located: elsewhere, stored: left, isParked: true, showing: [left, right])
        #expect(key == left)
        // Its corner may even be on a display whose Space it isn't on.
        #expect(
            VirtualWorkspaces.observedKey(located: nil, stored: left, isParked: true, showing: [left]) == left)
    }

    @Test func otherWindowsBelongWhereTheyAre() {
        // Not parked: wherever it was moved.
        #expect(
            VirtualWorkspaces.observedKey(located: right, stored: left, isParked: false, showing: [left, right])
                == right)
        // Parked by a workspace that isn't showing: unchanged rules.
        let hidden = WorkspaceKey(display: "L", space: 1, virtual: 2)
        #expect(
            VirtualWorkspaces.observedKey(located: left, stored: hidden, isParked: true, showing: [left]) == left)
    }

    // MARK: Probes from verification

    private func context(width: CGFloat, gap: CGFloat) -> TilingContext {
        var policy = TilingPolicy(gap: gap)
        policy.kind = .scrolling
        policy.kindIsChosen = true
        return TilingContext(
            screens: [ScreenGeometry(key: left, area: CGRect(x: 0, y: 25, width: width, height: 1000))],
            policy: policy, minimumSize: { _ in .zero })
    }

    @Test(arguments: [CGFloat(1280), 1440, 1470, 1512, 1728, 1920, 2560, 3008, 3440])
    func threeThirdsAllShowWithGaps(width: CGFloat) {
        for gap in [CGFloat(0), 4, 6, 8, 10, 12, 16, 20] {
            let ctx = context(width: width, gap: gap)
            var state = filled([1, 2, 3], context: ctx)
            for id in [WindowID(1), 2, 3] {
                state.cycleWidth(of: id, context: ctx)
                state.cycleWidth(of: id, context: ctx)
            }
            for focused in [WindowID(1), 2, 3] {
                _ = state.reconcile(snapshot([1, 2, 3], focused: focused), context: ctx)
                #expect(state.plan(context: ctx).parked == [])
            }
        }
    }

    @Test func newWindowGoesAfterAStackedFocusedColumn() {
        var state = filled([1, 2, 3])
        state.consumeOrExpel(2, direction: .left, context: context())
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: context())
        _ = state.reconcile(snapshot([1, 2, 3, 4], focused: 1), context: context())
        #expect(columns(state) == [[1, 2], [4], [3]])
    }

    @Test func directionalFocusMovesWithinAColumn() {
        var state = filled([1, 2, 3])
        state.consumeOrExpel(2, direction: .left, context: context())
        #expect(state.focusTarget(from: 1, direction: .down, context: context()) == 2)
        #expect(state.focusTarget(from: 2, direction: .up, context: context()) == 1)
        #expect(state.focusTarget(from: 1, direction: .right, context: context()) == 3)
    }

    @Test func leavingScrollingParksNothing() {
        var state = filled([1, 2, 3, 4, 5, 6, 7])
        state.setKind(.grid, on: left, context: context())
        let plan = state.plan(context: context())
        #expect(plan.parked == [])
        #expect(Set(plan.placements.map(\.id)).union(state.workspaces[left]?.overflow ?? []) == Set(1...7))
    }

    // MARK: Rounding

    private func context(area: CGRect, gap: CGFloat) -> TilingContext {
        var policy = TilingPolicy(gap: gap)
        policy.kind = .scrolling
        policy.kindIsChosen = true
        return TilingContext(
            screens: [ScreenGeometry(key: left, area: area)], policy: policy, minimumSize: { _ in .zero })
    }

    private static let roundingAreas = [
        CGRect(x: 0, y: 25, width: 1470, height: 931), CGRect(x: 1512.5, y: 25, width: 1469.5, height: 931),
        CGRect(x: -1728, y: 38, width: 1727, height: 1079), CGRect(x: 3008.3, y: 0, width: 2560.7, height: 1400),
    ]

    @Test(arguments: roundingAreas)
    func theFocusedColumnIsNeverParked(area: CGRect) {
        for gap in [CGFloat(0), 5, 7, 8, 13] {
            let ctx = context(area: area, gap: gap)
            var state = filled([1, 2, 3, 4, 5, 6], context: ctx)
            for (index, id) in [WindowID(1), 2, 3, 4, 5, 6].enumerated() {
                for _ in 0..<(index % 3) { state.cycleWidth(of: id, context: ctx) }
            }
            for focused in [WindowID(6), 1, 4, 2, 5, 3, 6] {
                _ = state.reconcile(
                    Snapshot(
                        windows: (1...6).map { ObservedWindow(id: WindowID($0), app: "app", key: left, frame: .zero) },
                        minimized: [], focused: focused), context: ctx)
                #expect(!state.plan(context: ctx).parked.contains(focused), "gap \(gap), focused \(focused)")
            }
        }
    }

    @Test(arguments: roundingAreas)
    func aThirdAndTwoThirdsShareTheScreen(area: CGRect) {
        for gap in [CGFloat(0), 5, 7, 8, 13] {
            let ctx = context(area: area, gap: gap)
            var state = filled([1, 2], context: ctx)
            state.cycleWidth(of: 1, context: ctx)
            state.cycleWidth(of: 1, context: ctx)
            state.cycleWidth(of: 2, context: ctx)
            for focused in [WindowID(2), 1, 2] {
                _ = state.reconcile(
                    Snapshot(
                        windows: [1, 2].map { ObservedWindow(id: $0, app: "app", key: left, frame: .zero) },
                        minimized: [], focused: focused), context: ctx)
                #expect(state.plan(context: ctx).parked == [], "gap \(gap), focused \(focused)")
            }
        }
    }

    // MARK: Hotkeys

    private let columnActions: Set<ShortcutAction> = [
        .consumeOrExpelLeft, .consumeOrExpelRight, .moveColumnLeft, .moveColumnRight, .cycleColumnWidth,
        .fullWidthColumn,
    ]

    @Test func columnKeysReachAppsWhileNoWorkspaceScrolls() {
        let map = ShortcutMap()
        let active = map.active(scrollingShown: false, dwindleShown: true)
        #expect(columnActions.isDisjoint(with: active.keys))
        // Every other shortcut is registered as before.
        #expect(Set(active.keys) == Set(map.active.keys).subtracting(columnActions))
    }

    @Test func columnKeysWorkWhileAWorkspaceScrolls() {
        let map = ShortcutMap()
        #expect(map.active(scrollingShown: true, dwindleShown: true) == map.active)
        // Moving into a column and moving a column have no keys of their own: the resize and swap arrows do it.
        let withKeys = columnActions.subtracting([
            .consumeOrExpelLeft, .consumeOrExpelRight, .moveColumnLeft, .moveColumnRight,
        ])
        #expect(withKeys.isSubset(of: map.active(scrollingShown: true, dwindleShown: true).keys))
    }

    @Test func disabledShortcutsStayOffWhileScrolling() {
        var map = ShortcutMap()
        map.enabled = false
        #expect(map.active(scrollingShown: true, dwindleShown: true).isEmpty)
    }

    @Test func anyShowingScrollingWorkspaceCounts() {
        var policy = TilingPolicy(gap: 0)
        policy.kind = .grid
        let ctx = TilingContext(
            screens: [ScreenGeometry(key: left, area: leftArea), ScreenGeometry(key: right, area: rightArea)],
            policy: policy, minimumSize: { _ in .zero })
        var state = TilingState()
        #expect(!state.showsScrolling(context: ctx))
        state.setKind(.scrolling, on: right, context: ctx)
        #expect(state.showsScrolling(context: ctx))
    }

    // MARK: A lone column

    @Test func aLoneWindowFillsTheScreen() {
        let state = filled([1], context: context(gap: 8))
        #expect(frames(peek(state, context(gap: 8)))[1] == CGRect(x: 8, y: 8, width: 1904, height: 1064))
    }

    @Test func aSecondWindowSharesTheScreenInHalves() {
        let state = filled([1, 2])
        let plan = peek(state, context())
        #expect(frames(plan)[1] == CGRect(x: 0, y: 0, width: 960, height: 1080))
        #expect(frames(plan)[2] == CGRect(x: 960, y: 0, width: 960, height: 1080))
        #expect(plan.parked == [])
    }

    @Test func closingBackToOneWindowFillsTheScreenAgain() {
        var state = filled([1, 2])
        _ = state.reconcile(snapshot([2], focused: 2), context: context())
        #expect(frames(peek(state, context()))[2] == CGRect(x: 0, y: 0, width: 1920, height: 1080))
    }

    @Test func aLoneColumnKeepsTheWidthYouGaveIt() {
        var state = filled([1])
        state.cycleWidth(of: 1, context: context())
        #expect(frames(peek(state, context()))[1] == CGRect(x: 0, y: 0, width: 1280, height: 1080))
    }

    @Test func aLoneColumnOfSeveralWindowsFillsTheScreen() {
        var state = filled([1, 2])
        state.consumeOrExpel(2, direction: .left, context: context())
        let placed = frames(peek(state, context()))
        #expect(placed[1] == CGRect(x: 0, y: 0, width: 1920, height: 540))
        #expect(placed[2] == CGRect(x: 0, y: 540, width: 1920, height: 540))
    }

    private func peek(_ state: TilingState, _ ctx: TilingContext) -> Plan {
        var copy = state
        return copy.plan(context: ctx)
    }

    // MARK: Edge markers

    @Test func waitingColumnsAreCountedOnEachSide() {
        var state = filled([1, 2, 3, 4, 5])
        _ = state.reconcile(snapshot([1, 2, 3, 4, 5], focused: 3), context: context())
        _ = state.plan(context: context())
        // The view moved just enough to show 3: columns 2 and 3 show, 1 waits left, 4 and 5 wait right.
        #expect(state.waitingColumns(on: left, context: context()) == WaitingColumns(left: 1, right: 2))
        #expect(state.nearestWaitingWindow(on: left, side: .left, context: context()) == 1)
        #expect(state.nearestWaitingWindow(on: left, side: .right, context: context()) == 4)
    }

    @Test func aStripThatFitsHasNothingWaiting() {
        let state = filled([1, 2])
        #expect(state.waitingColumns(on: left, context: context()) == WaitingColumns(left: 0, right: 0))
        #expect(state.nearestWaitingWindow(on: left, side: .right, context: context()) == nil)
    }

    @Test func aWaitingColumnIsReachedByItsTopWindow() {
        var state = filled([1, 2, 3, 4])
        state.consumeOrExpel(4, direction: .left, context: context())
        _ = state.reconcile(snapshot([1, 2, 3, 4], focused: 1), context: context())
        _ = state.plan(context: context())
        #expect(state.waitingColumns(on: left, context: context()) == WaitingColumns(left: 0, right: 1))
        #expect(state.nearestWaitingWindow(on: left, side: .right, context: context()) == 3)
    }

    @Test func nothingWaitsInOtherLayoutsOrWhileZoomed() {
        var policy = TilingPolicy(gap: 0)
        policy.count = 3
        let grid = TilingContext(
            screens: [ScreenGeometry(key: left, area: leftArea)], policy: policy, minimumSize: { _ in .zero })
        var state = TilingState()
        for count in 1...3 {
            _ = state.reconcile(snapshot(Array([WindowID(1), 2, 3][0..<count])), context: grid)
        }
        #expect(state.waitingColumns(on: left, context: grid) == nil)

        var scrolling = filled([1, 2, 3])
        scrolling.toggleZoom(3, context: context())
        #expect(scrolling.waitingColumns(on: left, context: context()) == nil)
    }

    // MARK: Strip frames

    @Test func everyWindowHasAFrameOnTheStripEvenOffScreen() {
        var state = filled([1, 2, 3])
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: context())
        #expect(state.stripFrames(on: left, context: context()) == [
            1: CGRect(x: 0, y: 0, width: 960, height: 1080),
            2: CGRect(x: 960, y: 0, width: 960, height: 1080),
            3: CGRect(x: 1920, y: 0, width: 960, height: 1080),
        ])
    }

    @Test func noStripFramesWhileZoomedOrInAnotherLayout() {
        var zoomed = filled([1, 2, 3])
        zoomed.toggleZoom(3, context: context())
        #expect(zoomed.stripFrames(on: left, context: context()).isEmpty)

        var grid = context()
        grid.policy.kind = .grid
        var state = TilingState()
        _ = state.reconcile(snapshot([1, 2]), context: grid)
        #expect(state.stripFrames(on: left, context: grid).isEmpty)
    }

    // MARK: Peeking

    @Test func waitingColumnsPeekInAStripLeftAtEachPeekingEdge() {
        let ctx = context(peek: [.left, .right])
        var state = filled([1, 2, 3], context: ctx)
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: ctx)
        let strip = state.stripLayout(on: left, context: ctx)
        // Columns share the screen less the two strips, so two halves still fit between them.
        #expect(strip?.frames[0] == CGRect(x: 40, y: 0, width: 920, height: 1080))
        #expect(strip?.frames[1] == CGRect(x: 960, y: 0, width: 920, height: 1080))
        // Column 3 waits right, its left edge showing in the strip at the screen's right edge.
        #expect(strip?.frames[2] == CGRect(x: 1880, y: 0, width: 920, height: 1080))
        #expect(strip?.offScreen == [2])
        #expect(strip?.peeking == [2])
    }

    @Test func thePeekStripTakesTheChosenWidth() {
        let ctx = context(peek: [.left, .right], peekWidth: 100)
        var state = filled([1, 2, 3], context: ctx)
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: ctx)
        let strip = state.stripLayout(on: left, context: ctx)
        #expect(strip?.frames[0] == CGRect(x: 100, y: 0, width: 860, height: 1080))
        #expect(strip?.frames[1] == CGRect(x: 960, y: 0, width: 860, height: 1080))
        #expect(strip?.frames[2] == CGRect(x: 1820, y: 0, width: 860, height: 1080))
        #expect(strip?.peeking == [2])
    }

    @Test func aStripThatFitsLeavesNoRoomForPeeking() {
        let state = filled([1, 2], context: context(peek: [.left, .right]))
        let strip = state.stripLayout(on: left, context: context(peek: [.left, .right]))
        #expect(strip?.frames[0] == CGRect(x: 0, y: 0, width: 960, height: 1080))
        #expect(strip?.peeking == [])
    }

    @Test func onlyTheNearestWaitingColumnPeeksAndTheRestStayParked() {
        let ctx = context(peek: [.left, .right])
        var state = filled([1, 2, 3, 4, 5], context: ctx)
        _ = state.reconcile(snapshot([1, 2, 3, 4, 5], focused: 3), context: ctx)
        let plan = state.plan(context: ctx)
        // 2 and 3 show, 1 peeks on the left, 4 peeks on the right, 5 waits parked.
        #expect(plan.placements.first { $0.id == 1 }?.frame == CGRect(x: -880, y: 0, width: 920, height: 1080))
        #expect(plan.placements.first { $0.id == 4 }?.frame == CGRect(x: 1880, y: 0, width: 920, height: 1080))
        #expect(plan.parked == [5])
        #expect(!plan.showing.contains(1) && !plan.showing.contains(4))
    }

    @Test func clickingAPeekingColumnScrollsToIt() {
        let ctx = context(peek: [.left, .right])
        var state = filled([1, 2, 3], context: ctx)
        _ = state.reconcile(snapshot([1, 2, 3], focused: 1), context: ctx)
        _ = state.plan(context: ctx)
        _ = state.reconcile(snapshot([1, 2, 3], focused: 3), context: ctx)
        let strip = state.stripLayout(on: left, context: ctx)
        #expect(strip?.offScreen == [0])
        #expect(strip?.peeking == [0])
    }

    @Test func peekingWindowsAreListedSoTheyCanBeBroughtBack() {
        let ctx = context(peek: [.left, .right])
        var state = filled([1, 2, 3, 4, 5], context: ctx)
        _ = state.reconcile(snapshot([1, 2, 3, 4, 5], focused: 3), context: ctx)
        // 1 peeks on the left and 4 on the right; 2 and 3 show, 5 is parked.
        #expect(state.peekingWindows(context: ctx) == [1, 4])
        #expect(state.peekingWindows(context: context()).isEmpty)
    }

    @Test func peekingEdgesShowNoMarkerAndOtherEdgesKeepTheirs() {
        let ctx = context(peek: [.left])
        var state = filled([1, 2, 3, 4, 5], context: ctx)
        _ = state.reconcile(snapshot([1, 2, 3, 4, 5], focused: 3), context: ctx)
        _ = state.plan(context: ctx)
        #expect(state.waitingColumns(on: left, context: ctx) == WaitingColumns(left: 1, right: 2))
        #expect(state.edgeMarkers(on: left, context: ctx) == WaitingColumns(left: 0, right: 2))
        #expect(state.edgeMarkers(on: left, context: context()) == state.waitingColumns(on: left, context: context()))
    }

    @Test func columnsPeekOnlyAtEdgesThatTouchNoOtherDisplay() {
        let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(ScrollingStrip.peekSides(display: main, others: []) == [.left, .right])
        #expect(ScrollingStrip.peekSides(display: main, others: [rightArea]) == [.left])
        // A display beside it, even offset up or down, would show what runs past the edge.
        let lowerLeft = CGRect(x: -1440, y: 600, width: 1440, height: 900)
        #expect(ScrollingStrip.peekSides(display: main, others: [lowerLeft]) == [.right])
        // One above leaves both sides free.
        let above = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        #expect(ScrollingStrip.peekSides(display: main, others: [above]) == [.left, .right])
    }
}
