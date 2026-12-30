import CoreGraphics
import Foundation
import Testing
@testable import Terrazzo

@MainActor
struct ScratchpadTests {
    private let one = WorkspaceKey(display: "L", space: 1)
    private let right = WorkspaceKey(display: "R", space: 1)
    private let pad = WorkspaceKey.scratchpad(on: "L", space: 1)
    private let area = CGRect(x: 0, y: 0, width: 2000, height: 1000)

    private func context(open: Bool = false, twoScreens: Bool = false) -> TilingContext {
        var screens = [ScreenGeometry(key: one, area: area)]
        if twoScreens { screens.append(ScreenGeometry(key: right, area: area.offsetBy(dx: 2000, dy: 0))) }
        var context = TilingContext(screens: screens, policy: TilingPolicy(gap: 0), minimumSize: { _ in .zero })
        if open { context.open(pad) }
        return context
    }

    private func observed(_ ids: [WindowID], on key: WorkspaceKey? = nil) -> [ObservedWindow] {
        ids.map { ObservedWindow(id: $0, app: "app\($0)", key: key ?? one, frame: .zero) }
    }

    private func snapshot(
        _ ids: [WindowID], minimized: [WindowID] = [], focused: WindowID? = nil, existing: Set<WindowID>? = nil
    ) -> Snapshot {
        Snapshot(windows: observed(ids), minimized: minimized, focused: focused, existing: existing)
    }

    /// Windows 1 to 3 tiled on the workspace, with 2 sent to the scratchpad and 9 floating there.
    private func arranged() -> TilingState {
        var state = TilingState()
        state.reconcile(snapshot([1, 2, 3]), context: context())
        state.sendToScratchpad(2, app: "app2", on: pad, offset: nil, context: context())
        state.sendToScratchpad(9, app: "app9", on: pad, offset: CGPoint(x: 100, y: -50), context: context())
        return state
    }

    private func tiles(_ state: TilingState, _ key: WorkspaceKey) -> [[WindowID]] {
        state.workspaces[key]?.tiles.map(\.windows) ?? []
    }

    // MARK: Sending and taking back

    @Test func aTiledWindowIsTiledInTheScratchpad() {
        let state = arranged()
        #expect(tiles(state, one) == [[1], [3]])
        #expect(tiles(state, pad) == [[2]])
        #expect(state.apps[2] == "app2")
    }

    @Test func aFloatingWindowStaysFloatingInTheScratchpad() {
        var state = TilingState()
        state.reconcile(snapshot([1, 2]), context: context())
        state.toggleFloat(2, context: context())
        state.sendToScratchpad(2, app: "app2", on: pad, offset: nil, context: context())
        #expect(tiles(state, pad).isEmpty)
        #expect(state.isFloatingInScratchpad(2))
        #expect(state.key(of: 2) == pad)
        #expect(state.allWindows(on: pad) == [2])
        #expect(!state.userFloats.contains(2))
    }

    @Test func aWindowFloatingOnlyBecauseTheScreenIsFullIsTiledInTheScratchpad() {
        var full = context()
        full.policy.whenFull = .floatInMiddle
        full.policy.count = 1
        var state = TilingState()
        state.reconcile(snapshot([1, 2]), context: full)
        #expect(state.workspaces[one]?.overflow == [2])
        state.sendToScratchpad(2, app: "app2", on: pad, offset: nil, context: full)
        #expect(state.workspaces[one]?.overflow == [])
        #expect(tiles(state, pad) == [[2]])
    }

    @Test func aWindowTakenBackJoinsTheWorkspaceAsItWas() {
        var state = arranged()
        state.takeFromScratchpad(2, to: one, context: context(open: true))
        state.takeFromScratchpad(9, to: one, context: context(open: true))
        #expect(tiles(state, one) == [[1], [3], [2]])
        #expect(state.allWindows(on: pad).isEmpty)
        #expect(state.userFloats == [9])
        #expect(state.key(of: 9) == nil)
        #expect(state.apps[9] == "app9")
    }

    @Test func floatingAWindowInTheScratchpadKeepsItThere() {
        var state = arranged()
        state.toggleFloat(2, context: context(open: true))
        #expect(state.isFloatingInScratchpad(2))
        #expect(state.userFloats.isEmpty)
        state.toggleFloat(2, context: context(open: true))
        #expect(tiles(state, pad) == [[2]])
        #expect(!state.isFloatingInScratchpad(2))
    }

    @Test func openingOnAnotherDisplayBringsEveryWindow() {
        var state = arranged()
        let other = WorkspaceKey.scratchpad(on: "R", space: 1)
        state.mergeWorkspace(from: pad, into: other, context: context(twoScreens: true))
        #expect(state.workspaces[pad] == nil)
        #expect(state.allWindows(on: other) == [2, 9])
        #expect(state.isFloatingInScratchpad(9))
    }

    /// Contexts for a screen that holds one window and floats the rest: scratchpad hidden, then open.
    private func fullAtOne() -> (hidden: TilingContext, open: TilingContext) {
        var hidden = context()
        hidden.policy.whenFull = .floatInMiddle
        hidden.policy.count = 1
        var open = context(open: true)
        open.policy = hidden.policy
        return (hidden, open)
    }

    @Test func aWindowWaitingInAFullScratchpadIsTakenBack() {
        let (hidden, open) = fullAtOne()
        var state = TilingState()
        for id: WindowID in [2, 3] {
            state.reconcile(snapshot([id]), context: hidden)
            state.sendToScratchpad(id, app: "app\(id)", on: pad, offset: nil, context: hidden)
        }
        state.reconcile(snapshot([2, 3]), context: open)
        #expect(state.workspaces[pad]?.overflow == [3])
        state.takeFromScratchpad(3, to: one, context: hidden)
        #expect(tiles(state, one) == [[3]])
        #expect(state.allWindows(on: pad) == [2])
        #expect(state.apps[3] == "app3")
    }

    enum Origin: CaseIterable, Sendable { case tiled, stacked, waiting, floating }

    /// Whatever the workspace holds, the window ends up there, once, and in sight.
    @Test(arguments: Origin.allCases, FullScreenBehavior.allCases)
    func takingAWindowBackLosesNothing(_ origin: Origin, whenFull: FullScreenBehavior) {
        let behind: [Workspace?] = [
            nil, Workspace(), Workspace(tiles: [Tile(windows: [1])]),
            Workspace(tiles: [Tile(windows: [1]), Tile(windows: [2])]),
            Workspace(tiles: [Tile(windows: [1])], cleanSet: [1]), Workspace(tiles: [Tile(windows: [1])], zoomed: 1),
        ]
        for into in MoveIntoFullBehavior.allCases {
            for workspace in behind {
                var context = context()
                context.policy = TilingPolicy(gap: 0, whenFull: whenFull, movingIntoFull: into)
                context.policy.count = 2
                var state = TilingState()
                for id: WindowID in [1, 2, 50, 51, 52] { state.apps[id] = "app\(id)" }
                state.workspaces[one] = workspace
                state.workspaces[pad] =
                    switch origin {
                    case .tiled: Workspace(tiles: [Tile(windows: [50]), Tile(windows: [51])])
                    case .stacked: Workspace(tiles: [Tile(windows: [51, 50])])
                    case .waiting:
                        Workspace(tiles: [Tile(windows: [51]), Tile(windows: [52])], overflow: [50])
                    case .floating: Workspace(tiles: [Tile(windows: [51])], floating: [FloatingWindow(id: 50)])
                    }
                let inside = Set(state.allWindows(on: pad))
                let outside = state.allWindows(on: one)
                state.takeFromScratchpad(50, to: one, context: context)
                state.show(50)
                #expect(Set(state.allWindows(on: pad)) == inside.subtracting([50]))
                if origin == .floating {
                    #expect(state.userFloats == [50])
                    #expect(state.allWindows(on: one) == outside)
                } else {
                    #expect(state.allWindows(on: one).sorted() == (outside + [50]).sorted())
                    let plan = state.plan(context: context)
                    #expect(plan.showing.contains(50) || plan.centered.contains(50))
                }
            }
        }
    }

    @Test func aScratchpadLeftWithOnlyAWaitingWindowStillOpens() {
        let (hidden, open) = fullAtOne()
        var state = TilingState()
        for id: WindowID in [2, 3] {
            state.reconcile(snapshot([id]), context: hidden)
            state.sendToScratchpad(id, app: "app\(id)", on: pad, offset: nil, context: hidden)
        }
        state.reconcile(snapshot([2, 3]), context: open)
        // Its tiled window closes while it is hidden.
        state.reconcile(snapshot([], existing: [3]), context: hidden)
        #expect(state.windowToFocus(on: pad) == 3)
    }

    @Test func movingOutToAFullScreenBringsNothingIn() {
        var open = context(open: true, twoScreens: true)
        open.policy.count = 1
        var state = arranged()
        state.reconcile(
            Snapshot(windows: observed([1, 2, 3, 9]) + observed([5], on: right), minimized: []), context: open)
        state.moveToScreen(2, target: right, context: open)
        #expect(tiles(state, right) == [[2, 5]])
        #expect(state.allWindows(on: pad) == [9])
    }

    // MARK: Reconciling

    @Test func hiddenScratchpadWindowsAreForgottenOnlyWhenClosed() {
        var state = arranged()
        state.reconcile(snapshot([1, 3], existing: [1, 2, 3, 9]), context: context())
        #expect(state.allWindows(on: pad) == [2, 9])
        state.reconcile(snapshot([1, 3], existing: [1, 3]), context: context())
        #expect(state.allWindows(on: pad).isEmpty)
    }

    @Test func openScratchpadWindowsStayInItThoughTheyAreSeenOnTheDisplay() {
        var state = arranged()
        // Scans file every window of a display under the numbered workspace showing there.
        state.reconcile(snapshot([1, 2, 3, 9], focused: 9, existing: [1, 2, 3, 9]), context: context(open: true))
        #expect(tiles(state, one) == [[1], [3]])
        #expect(state.allWindows(on: pad) == [2, 9])
    }

    @Test func aFloatingWindowMinimizedFromTheScratchpadComesBackFloating() {
        var state = arranged()
        state.reconcile(
            snapshot([1, 2, 3], minimized: [9], existing: [1, 2, 3, 9]), context: context(open: true))
        #expect(state.allWindows(on: pad) == [2])
        state.reconcile(snapshot([1, 2, 3, 9], existing: [1, 2, 3, 9]), context: context(open: true))
        #expect(state.userFloats == [9])
        #expect(state.key(of: 9) == nil)
    }

    @Test func aFloatingWindowIsFollowedToItsNextTab() {
        func tab(_ id: WindowID, app: String = "t", x: CGFloat = 600) -> ObservedWindow {
            ObservedWindow(id: id, app: app, key: pad, frame: CGRect(x: x, y: 300, width: 800, height: 400))
        }
        var state = TilingState()
        state.sendToScratchpad(9, app: "t", on: pad, offset: CGPoint(x: 5, y: 5), context: context())
        state.followFloatingTabs(on: pad, among: [tab(9)], arrivals: [])
        // Another app's window in the same place, or the same app's elsewhere, is no tab of it.
        state.followFloatingTabs(on: pad, among: [tab(10, app: "other"), tab(11, x: 0)], arrivals: [10, 11])
        #expect(state.allWindows(on: pad) == [9])
        // Nor is one that was there all along when the floating one closes.
        state.followFloatingTabs(on: pad, among: [tab(12)], arrivals: [])
        #expect(state.allWindows(on: pad) == [9])
        state.followFloatingTabs(on: pad, among: [tab(12)], arrivals: [12])
        #expect(state.workspaces[pad]?.floating == [FloatingWindow(id: 12, offset: CGPoint(x: 5, y: 5))])
        #expect(state.apps[12] == "t")
        // And back, once the window has moved.
        state.followFloatingTabs(on: pad, among: [tab(12, x: 100)], arrivals: [])
        state.followFloatingTabs(on: pad, among: [tab(9, x: 100)], arrivals: [9])
        #expect(state.allWindows(on: pad) == [9])
        // The first extra tab can bring a tab bar that makes the window taller.
        var taller = tab(13, x: 100)
        taller.frame.size.height += 28
        state.followFloatingTabs(on: pad, among: [taller], arrivals: [13])
        #expect(state.allWindows(on: pad) == [13])
    }

    @Test func aWindowIsAnArrivalForAMomentAfterItIsFirstListed() {
        var arrivals = WindowArrivals()
        arrivals.listed([1], at: start)
        arrivals.listed([1, 2], at: start + 5)
        #expect(arrivals.recent(at: start + 5.5) == [2])
        #expect(arrivals.recent(at: start + 7) == [])
        // A tab picked again is listed anew.
        arrivals.listed([2], at: start + 8)
        arrivals.listed([1], at: start + 9)
        #expect(arrivals.recent(at: start + 9) == [1])
    }

    @Test func aFloatingWindowStaysFloatingWhenItsDisplayGoesAway() {
        var state = arranged()
        var remaining = context()
        remaining.screens = [ScreenGeometry(key: right, area: area)]
        state.reconcile(
            Snapshot(windows: observed([1, 2, 3, 9], on: right), minimized: [], existing: [1, 2, 3, 9]),
            context: remaining)
        let moved = WorkspaceKey.scratchpad(on: "R", space: 1)
        #expect(tiles(state, moved) == [[2]])
        #expect(state.isFloatingInScratchpad(9))
        #expect(state.key(of: 9) == moved)
    }

    @Test func aDialogInTheScratchpadLeavesFocusModeBehindItAlone() {
        var state = arranged()
        state.toggleZoom(1, context: context())
        var dialog = snapshot([1, 2, 3, 9], focused: 77)
        dialog.focusedApp = "app2"
        state.reconcile(dialog, context: context(open: true))
        #expect(state.workspaces[one]?.zoomed == 1)
        // With the scratchpad hidden, it ends Focus mode as before.
        state.reconcile(dialog, context: context())
        #expect(state.workspaces[one]?.zoomed == nil)
    }

    // MARK: Showing

    @Test func theOpenScratchpadIsCenteredOverTheWorkspace() {
        var state = arranged()
        let placements = state.plan(context: context(open: true)).placements
        #expect(placements.first { $0.id == 2 }?.frame == CGRect(x: 20, y: 20, width: 1960, height: 944))
        #expect(placements.first { $0.id == 1 }?.frame.minX == 0)
        // Floating windows are the user's to place.
        #expect(!placements.contains { $0.id == 9 })
        let hidden = state.plan(context: context()).placements
        #expect(!hidden.contains { $0.id == 2 })
    }

    @Test func onlyTheScreenUnderTheScratchpadIsCovered() {
        let open = context(open: true, twoScreens: true)
        #expect(open.screens.map(\.key) == [pad, one, right])
        #expect(open.numberedScreens.map(\.key) == [one, right])
        #expect(open.frontScreens.map(\.key) == [pad, right])
        #expect(context(twoScreens: true).frontScreens.map(\.key) == [one, right])
    }

    @Test func theScratchpadDoesNotOpenOnASpaceThatIsNotShowing() {
        var context = context()
        context.open(WorkspaceKey.scratchpad(on: "L", space: 2))
        #expect(context.screens.map(\.key) == [one])
    }

    @Test func directionsStayInsideTheScratchpad() {
        var state = arranged()
        let open = context(open: true, twoScreens: true)
        state.reconcile(
            Snapshot(windows: observed([1, 2, 3, 9]) + observed([5], on: right), minimized: []), context: open)
        #expect(state.focusTarget(from: 2, direction: .right, context: open) == nil)
        state.moveOrSwap(2, direction: .right, context: open)
        #expect(tiles(state, pad) == [[2]])
        // Other screens never lead into it.
        #expect(state.focusTarget(from: 5, direction: .left, context: open) != 2)
    }

    @Test func nextWindowReachesFloatingOnes() {
        let state = arranged()
        #expect(state.adjacentWindow(to: 2, forward: true) == 9)
        #expect(state.adjacentWindow(to: 9, forward: true) == 2)
        #expect(state.adjacentWindow(to: 1, forward: true) == 3)
    }

    @Test(arguments: [CGSize(width: 1280, height: 700), CGSize(width: 3440, height: 1400)])
    func itLeavesANarrowMarginWithRoomForTheLabelBelow(_ size: CGSize) {
        let screen = CGRect(origin: CGPoint(x: 100, y: 50), size: size)
        #expect(
            ScratchpadLayout.area(in: screen)
                == CGRect(x: 120, y: 70, width: size.width - 40, height: size.height - 56))
    }

    @Test func itsLabelSitsInTheMiddleOfTheRoomBelowIt() {
        let screen = CGRect(x: 100, y: 50, width: 1000, height: 1000)
        let frame = ScratchpadLayout.labelFrame(CGSize(width: 121, height: 24), in: screen)
        #expect(frame == CGRect(x: 540, y: 1020, width: 121, height: 24))
        #expect(!frame.intersects(ScratchpadLayout.area(in: screen)))
    }

    @Test func aFloatingWindowReturnsToItsPlaceOnAnyDisplay() {
        let window = CGRect(x: 1200, y: 100, width: 400, height: 200)
        let offset = ScratchpadLayout.offset(of: window, in: area)
        #expect(ScratchpadLayout.origin(of: window.size, offset: offset, in: area) == window.origin)
        let other = area.offsetBy(dx: 2000, dy: 0)
        #expect(ScratchpadLayout.origin(of: window.size, offset: offset, in: other) == CGPoint(x: 3200, y: 100))
        // Never off a smaller display, and in the middle while its place isn't known.
        let small = CGRect(x: 0, y: 0, width: 800, height: 600)
        #expect(ScratchpadLayout.origin(of: window.size, offset: offset, in: small) == CGPoint(x: 400, y: 0))
        #expect(ScratchpadLayout.origin(of: window.size, offset: nil, in: small) == CGPoint(x: 200, y: 200))
    }

    // MARK: Focus

    @Test func anEmptiedScratchpadGivesFocusBackUnlessTheUserHasIt() {
        func givesBack(_ focused: WindowID?, minimized: Bool = false, inThisApp: Bool = false) -> Bool {
            ScratchpadSession.givesFocusBack(
                focused: focused, lastInside: 2, isMinimized: minimized, inThisApp: inThisApp)
        }
        // Closed: macOS leaves focus nowhere, or on a window of its choosing.
        #expect(givesBack(nil))
        #expect(givesBack(7))
        #expect(givesBack(2, minimized: true))
        // Dragged out, sent to another screen or excluded: still in use.
        #expect(!givesBack(2))
        // Working in Settings or the Overview.
        #expect(!givesBack(nil, inThisApp: true))
    }

    private let start = Date(timeIntervalSinceReferenceDate: 0)

    @Test func whereFocusLandsTellsInsideFromOutside() {
        func landing(_ key: WorkspaceKey?, _ record: ScratchpadSession.Untracked?) -> ScratchpadSession.Landing {
            ScratchpadSession.landing(on: key, scratchpad: pad, untracked: record)
        }
        #expect(landing(pad, nil) == .inside)
        #expect(landing(one, nil) == .outside)
        // A floating window or one of an excluded app.
        #expect(landing(nil, .init(isTileable: true, sharesApp: true)) == .outside)
        // A dialog belongs to the scratchpad when its app has a window there.
        #expect(landing(nil, .init(isTileable: false, sharesApp: true)) == .inside)
        #expect(landing(nil, .init(isTileable: false, sharesApp: false)) == .outside)
        // Terrazzo's own windows, or nothing known.
        #expect(landing(nil, nil) == .unclear)
    }

    /// What the session answers to each place focus is seen, in turn.
    private func answers(
        _ session: inout ScratchpadSession, _ steps: [(ScratchpadSession.Landing, TimeInterval)]
    ) -> [Bool] {
        steps.map { session.hasLeft($0.0, at: start + $0.1) }
    }

    @Test func focusOutsideHidesItOnceItStaysThere() {
        var session = ScratchpadSession(key: pad, returnWindow: 1, openedAt: start)
        let first = answers(&session, [(.inside, 0.1), (.outside, 0.2)])
        #expect(first == [false, false])
        #expect(session.isLosingFocus)
        let second = answers(&session, [(.outside, 0.2 + ScratchpadSession.confirmation + 0.01)])
        #expect(second == [true])
    }

    @Test func focusPassingThroughAnotherWindowDoesNotHideIt() {
        var session = ScratchpadSession(key: pad, returnWindow: 1, openedAt: start)
        let passing = answers(&session, [(.inside, 0.1), (.outside, 0.2), (.inside, 0.5)])
        #expect(passing == [false, false, false])
        #expect(!session.isLosingFocus)
        let again = answers(&session, [(.outside, 0.9)])
        #expect(again == [false])
    }

    @Test func theWindowLeftBehindDoesNotHideItWhileFocusIsOnItsWay() {
        var session = ScratchpadSession(key: pad, returnWindow: 1, openedAt: start)
        let early = answers(&session, [(.outside, 0.1), (.outside, 0.6)])
        #expect(early == [false, false])
        #expect(!session.isLosingFocus)
        // An app that never takes focus doesn't keep it open for good.
        let late = ScratchpadSession.arrivalTime
        let overdue = answers(&session, [(.outside, late), (.outside, late + ScratchpadSession.confirmation + 0.01)])
        #expect(overdue == [false, true])
    }

    // MARK: Staying on top

    private func stack(_ ids: [WindowID], apart: Set<WindowID> = []) -> [StackedWindow] {
        ids.map { StackedWindow(id: $0, frame: apart.contains($0) ? CGRect(x: 5000, y: 0, width: 10, height: 10) : area) }
    }

    @Test func windowsBehindThatComeForwardCoverIt() {
        #expect(!ScratchpadOrder.isCovered([2, 9], by: [1, 3], frontToBack: stack([9, 2, 1, 3])))
        #expect(ScratchpadOrder.isCovered([2, 9], by: [1, 3], frontToBack: stack([9, 1, 2, 3])))
        // A dialog of a scratchpad app isn't one of the windows behind.
        #expect(!ScratchpadOrder.isCovered([2, 9], by: [1, 3], frontToBack: stack([77, 9, 2, 1])))
        // Neither is a window that touches none of them, as on another display.
        #expect(!ScratchpadOrder.isCovered([2, 9], by: [1, 3], frontToBack: stack([1, 9, 2], apart: [1])))
    }

    @Test func raisingKeepsTheirOrderAndEndsWithTheFocusedWindow() {
        let order = stack([1, 9, 3, 2, 4])
        #expect(ScratchpadOrder.raising([2, 4, 9], focused: nil, frontToBack: order) == [4, 2, 9])
        #expect(ScratchpadOrder.raising([2, 4, 9], focused: 4, frontToBack: order) == [2, 9, 4])
        #expect(ScratchpadOrder.raising([2, 4, 9], focused: 1, frontToBack: order) == [4, 2, 9])
    }

    // MARK: Restarting

    @Test func theScratchpadSurvivesARestart() throws {
        let data = try JSONEncoder().encode(arranged().savedLayout(map: VirtualWorkspaces()))
        var fresh = TilingState()
        fresh.restore(
            try JSONDecoder().decode(SavedLayout.self, from: data), owners: [1: "app1", 2: "app2", 3: "app3", 9: "app9"])
        #expect(tiles(fresh, pad) == [[2]])
        #expect(fresh.workspaces[pad]?.floating == [FloatingWindow(id: 9, offset: CGPoint(x: 100, y: -50))])
        #expect(fresh.apps[9] == "app9")
        #expect(fresh.userFloats.isEmpty)
    }

    @Test func aFloatingWindowThatIsGoneIsNotRestored() throws {
        var fresh = TilingState()
        fresh.restore(arranged().savedLayout(map: VirtualWorkspaces()), owners: [2: "app2", 9: "other"])
        #expect(fresh.allWindows(on: pad) == [2])
    }

    @Test func layoutFilesFromBeforeTheScratchpadStillLoad() throws {
        let json = """
            {"entries":[{"key":{"display":"L","space":1,"virtual":1},"tiles":[[1]],"overflow":[],"activeTile":0}],
             "apps":{"1":"app1"},"floats":[],"visible":{},"homes":{}}
            """
        var fresh = TilingState()
        fresh.restore(try JSONDecoder().decode(SavedLayout.self, from: Data(json.utf8)), owners: [1: "app1"])
        #expect(tiles(fresh, one) == [[1]])
    }

    // MARK: Keys

    @Test(arguments: ShortcutPrefix.allCases)
    func keysAreFixedWhateverThePrefix(prefix: ShortcutPrefix) {
        var map = ShortcutMap()
        map.prefix = prefix
        #expect(map.combo(for: .scratchpad) == KeyCombo(key: .s, modifiers: [.control, .option]))
        #expect(map.combo(for: .moveToScratchpad) == KeyCombo(key: .s, modifiers: [.control, .shift]))
        for action in [ShortcutAction.scratchpad, .moveToScratchpad] {
            let combo = map.combo(for: action)!
            #expect(map.conflicts(for: combo, action: action, system: []).isEmpty)
            #expect(action.workspaceNumber == nil && action.moveWorkspaceNumber == nil)
        }
        // Swap Split had S; its new key is as free.
        let swap = map.combo(for: .swapSplit)!
        #expect(swap == KeyCombo(key: .x, modifiers: prefix.modifiers))
        #expect(map.conflicts(for: swap, action: .swapSplit, system: []).isEmpty)
    }

    @Test func keysTheUserChoseWinOverTheNewDefaults() {
        var map = ShortcutMap()
        map.bindings["retile"] = KeyCombo(key: .s, modifiers: [.control, .option]).string
        #expect(map.active[.retile] == KeyCombo(key: .s, modifiers: [.control, .option]))
        #expect(map.active[.scratchpad] == nil)
        #expect(map.active[.moveToScratchpad] != nil)
        // Choosing keys for the scratchpad too is the user's own clash to settle.
        map.bindings["scratchpad"] = map.bindings["retile"]
        #expect(map.active[.scratchpad] != nil)
    }

    @Test func aDefaultThatYieldedIsNotShownAsTaken() {
        var map = ShortcutMap()
        #expect(map.combo(for: .scratchpad) == KeyCombo(key: .s, modifiers: [.control, .option]))
        map.bindings["retile"] = map.combo(for: .scratchpad)?.string
        #expect(map.combo(for: .scratchpad) == nil)
        // A name this version doesn't know takes no keys.
        map.bindings = ["unheardOf": KeyCombo(key: .s, modifiers: [.control, .option]).string]
        #expect(map.combo(for: .scratchpad) != nil)
    }

    // MARK: Overview

    @Test func theOverviewShowsTheScratchpadLast() {
        func window(_ id: WindowID) -> OverviewWindow {
            OverviewWindow(id: id, frame: CGRect(x: 0, y: 0, width: 100, height: 100), appName: "", title: "", pid: 1)
        }
        let display = OverviewDisplay(
            id: "L", name: "L", frame: area,
            workspaces: [
                OverviewWorkspace(number: WorkspaceKey.scratchpadNumber, isShowing: false, windows: [window(2)]),
                OverviewWorkspace(number: 1, isShowing: true, windows: [window(1)]),
                OverviewWorkspace(number: 9, isShowing: false, windows: [window(3)]),
            ])
        let layout = OverviewLayout.layout(display, panelSize: area.size)
        #expect(layout.ribbons.map(\.number) == [1, 9, WorkspaceKey.scratchpadNumber])
    }
}
