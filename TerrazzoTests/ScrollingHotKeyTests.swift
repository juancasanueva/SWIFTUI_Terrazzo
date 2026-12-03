import CoreGraphics
import Testing
@testable import Terrazzo

@MainActor
struct ScrollingHotKeyTests {
    let a = WorkspaceKey(display: "A", space: 1)
    let b = WorkspaceKey(display: "B", space: 1)

    private func context(_ keys: [WorkspaceKey], kind: LayoutKind = .grid) -> TilingContext {
        var policy = TilingPolicy(gap: 0)
        policy.kind = kind
        policy.kindIsChosen = true
        let screens = keys.enumerated().map {
            ScreenGeometry(key: $1, area: CGRect(x: CGFloat($0) * 1920, y: 0, width: 1920, height: 1080))
        }
        return TilingContext(screens: screens, policy: policy, minimumSize: { _ in .zero })
    }

    @Test func showsScrollingFollowsScreensAndLayouts() {
        var state = TilingState()
        let both = context([a, b])
        #expect(!state.showsScrolling(context: both))
        state.setKind(.scrolling, on: b, context: both)
        #expect(state.showsScrolling(context: both))
        // Display B unplugged: its workspace is no longer on screen.
        #expect(!state.showsScrolling(context: context([a])))
        // Layout changed back.
        state.setKind(.grid, on: b, context: both)
        #expect(!state.showsScrolling(context: both))
        // Another workspace switched in on B (different virtual number) uses the default again.
        state.setKind(.scrolling, on: b, context: both)
        let switched = WorkspaceKey(display: "B", space: 1, virtual: 2)
        #expect(!state.showsScrolling(context: context([a, switched])))
        // Default layout Scrolling with no windows at all.
        #expect(TilingState().showsScrolling(context: context([a], kind: .scrolling)))
    }

    @Test(arguments: ShortcutPrefix.allCases)
    func onlyColumnKeysAreHeldBack(prefix: ShortcutPrefix) {
        var map = ShortcutMap()
        map.prefix = prefix
        map.bindings[ShortcutAction.cycleColumnWidth.rawValue] = "ctrl+opt+k"
        let all = map.active
        let off = map.active(scrollingShown: false, dwindleShown: true)
        #expect(map.active(scrollingShown: true, dwindleShown: true) == all)
        #expect(off == all.filter { !$0.key.isScrollingColumn })
        // Moving into a column and moving a column have no default keys: they ride on the resize and swap arrows.
        #expect(Set(all.keys).subtracting(off.keys) == [.cycleColumnWidth, .fullWidthColumn])
        #expect(ShortcutAction.allCases.filter(\.isScrollingColumn).count == 6)
    }
}
