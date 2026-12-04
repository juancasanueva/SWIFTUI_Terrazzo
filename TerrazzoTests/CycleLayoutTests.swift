import CoreGraphics
import Testing
@testable import Terrazzo

@MainActor
struct CycleLayoutTests {
    let key = WorkspaceKey(display: "L", space: 1)

    private func context(area: CGRect = CGRect(x: 0, y: 0, width: 1920, height: 1080)) -> TilingContext {
        TilingContext(
            screens: [ScreenGeometry(key: key, area: area)], policy: TilingPolicy(gap: 0), minimumSize: { _ in .zero })
    }

    @Test func layoutsFollowEachOtherInTheirButtonOrder() {
        var state = TilingState()
        var seen: [LayoutKind] = []
        for _ in LayoutKind.allCases {
            seen.append(state.cycleLayout(on: key, context: context()))
        }
        // Starts from the default, Grid, and comes back to it.
        #expect(seen == [.columns, .rows, .side, .scrolling, .dwindle, .grid])
        #expect(state.workspaces[key]?.kind == .grid)
    }

    @Test func verticalScreensSkipColumns() {
        let tall = context(area: CGRect(x: 0, y: 0, width: 1080, height: 1920))
        var state = TilingState()
        state.setKind(.grid, on: key, context: tall)
        #expect(state.cycleLayout(on: key, context: tall) == .rows)
    }

    @Test func cyclingKeepsTheWindows() {
        var state = TilingState()
        for count in 1...3 {
            _ = state.reconcile(
                Snapshot(
                    windows: (1...count).map { ObservedWindow(id: WindowID($0), app: "app", key: key, frame: .zero) },
                    minimized: [], focused: nil), context: context())
        }
        for _ in LayoutKind.allCases {
            state.cycleLayout(on: key, context: context())
            #expect(Set(state.allWindows(on: key)) == [1, 2, 3])
        }
    }

    @Test func controlOptionLCyclesLayoutsWhateverThePrefix() {
        let layoutKey = KeyCombo(key: .l, modifiers: [.control, .option])
        for prefix in ShortcutPrefix.allCases {
            var map = ShortcutMap()
            map.prefix = prefix
            #expect(map.combo(for: .cycleLayout) == layoutKey)
            let others = ShortcutAction.allCases.filter { $0 != .cycleLayout }.compactMap { map.combo(for: $0) }
            #expect(!others.contains(layoutKey))
        }
    }
}
