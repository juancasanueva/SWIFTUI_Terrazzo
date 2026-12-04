import CoreGraphics
import Testing
@testable import Terrazzo

@MainActor
struct OverviewLayoutTests {
    private let panel = CGSize(width: 1000, height: 1000)
    /// A display to the right of another, so frames don't start at zero.
    private let displayFrame = CGRect(x: 1000, y: 0, width: 2000, height: 1000)

    private func window(
        _ id: WindowID, _ frame: CGRect, app: String = "App", title: String = "", floating: Bool = false,
        minimized: Bool = false
    ) -> OverviewWindow {
        OverviewWindow(
            id: id, frame: frame, appName: app, title: title, pid: 0, isFloating: floating, isMinimized: minimized)
    }

    private func display(_ workspaces: [OverviewWorkspace]) -> OverviewDisplay {
        OverviewDisplay(id: "D", name: "Display", frame: displayFrame, workspaces: workspaces)
    }

    @Test func windowsKeepTheirPlaceInTheScaledDisplay() throws {
        let left = window(1, CGRect(x: 1000, y: 0, width: 1000, height: 1000))
        let right = window(2, CGRect(x: 2000, y: 0, width: 1000, height: 500))
        let layout = OverviewLayout.layout(
            display([OverviewWorkspace(number: 1, isShowing: true, windows: [left, right])]), panelSize: panel)
        let ribbon = try #require(layout.ribbons.first)
        let desktop = ribbon.desktop
        #expect(abs(desktop.width / desktop.height - 2) < 0.001)
        let cards = ribbon.cards.map(\.frame)
        #expect(cards[0] == CGRect(x: desktop.minX, y: desktop.minY, width: desktop.width / 2, height: desktop.height))
        #expect(
            cards[1]
                == CGRect(x: desktop.midX, y: desktop.minY, width: desktop.width / 2, height: desktop.height / 2))
    }

    @Test func emptyWorkspacesAreLeftOutButTheShowingOne() {
        let layout = OverviewLayout.layout(
            display([
                OverviewWorkspace(number: 1, isShowing: true, windows: []),
                OverviewWorkspace(number: 2, isShowing: false, windows: []),
                OverviewWorkspace(number: 3, isShowing: false, windows: [window(1, displayFrame)]),
            ]), panelSize: panel)
        #expect(layout.ribbons.map(\.number) == [1, 3])
    }

    @Test func ribbonsStackTopToBottomByNumber() {
        let layout = OverviewLayout.layout(
            display([
                OverviewWorkspace(number: 4, isShowing: false, windows: [window(2, displayFrame)]),
                OverviewWorkspace(number: 2, isShowing: true, windows: [window(1, displayFrame)]),
            ]), panelSize: panel)
        #expect(layout.ribbons.map(\.number) == [2, 4])
        #expect(layout.ribbons[1].label.minY > layout.ribbons[0].desktop.maxY)
        #expect(layout.ribbons[0].desktop.minY > layout.ribbons[0].label.minY)
        #expect(layout.contentSize.height > layout.ribbons[1].desktop.maxY)
    }

    @Test func aRibbonFitsInsideThePanel() throws {
        let layout = OverviewLayout.layout(
            display([OverviewWorkspace(number: 1, isShowing: true, windows: [])]), panelSize: panel)
        let desktop = try #require(layout.ribbons.first?.desktop)
        #expect(desktop.minX >= OverviewLayout.padding)
        #expect(desktop.maxX <= panel.width - OverviewLayout.padding)
        #expect(abs(desktop.midX - panel.width / 2) < 0.001)
    }

    @Test func columnsWaitingOffScreenContinueToTheRight() throws {
        let shown = window(1, CGRect(x: 1000, y: 0, width: 2000, height: 1000))
        let waiting = window(2, CGRect(x: 3000, y: 0, width: 1000, height: 1000))
        let layout = OverviewLayout.layout(
            display([OverviewWorkspace(number: 1, isShowing: true, windows: [shown, waiting])]), panelSize: panel)
        let ribbon = try #require(layout.ribbons.first)
        #expect(ribbon.cards[1].frame.minX >= ribbon.desktop.maxX - 0.001)
        #expect(ribbon.extent.maxX >= ribbon.cards[1].frame.maxX)
        #expect(layout.contentSize.width >= ribbon.extent.maxX)
    }

    @Test func minimizedWindowsGoInARowUnderTheirDesktop() throws {
        let tiled = window(1, displayFrame)
        let first = window(2, .zero, minimized: true)
        let second = window(3, .zero, minimized: true)
        let layout = OverviewLayout.layout(
            display([OverviewWorkspace(number: 1, isShowing: true, windows: [tiled, first, second])]),
            panelSize: panel)
        let ribbon = try #require(layout.ribbons.first)
        let row = ribbon.cards.filter(\.window.isMinimized).map(\.frame)
        #expect(row.count == 2)
        #expect(row[0].minY > ribbon.desktop.maxY)
        #expect(row[0].minX == ribbon.desktop.minX)
        #expect(row[1].minX > row[0].maxX)
        #expect(row[1].minY == row[0].minY)
        #expect(ribbon.extent.maxY >= row[0].maxY)
    }

    @Test func stackedWindowsShareTheirTileSideBySide() {
        let parts = OverviewLayout.stackParts(of: CGRect(x: 10, y: 20, width: 300, height: 100), count: 3)
        #expect(
            parts == [
                CGRect(x: 10, y: 20, width: 100, height: 100), CGRect(x: 110, y: 20, width: 100, height: 100),
                CGRect(x: 210, y: 20, width: 100, height: 100),
            ])
    }

    @Test func theFilterMatchesTitleOrAppIgnoringCase() {
        let mail = window(1, .zero, app: "Mail", title: "Inbox — Work")
        #expect(OverviewNavigation.matches(mail, query: ""))
        #expect(OverviewNavigation.matches(mail, query: "mai"))
        #expect(OverviewNavigation.matches(mail, query: "INBOX"))
        #expect(OverviewNavigation.matches(mail, query: "  work "))
        #expect(!OverviewNavigation.matches(mail, query: "safari"))
    }

    @Test func tabGoesThroughMatchesInOrderAndWraps() {
        let order: [WindowID] = [4, 7, 9]
        #expect(OverviewNavigation.next(after: 4, in: order, backward: false) == 7)
        #expect(OverviewNavigation.next(after: 9, in: order, backward: false) == 4)
        #expect(OverviewNavigation.next(after: 4, in: order, backward: true) == 9)
        // A selection that no longer matches starts from the first match.
        #expect(OverviewNavigation.next(after: 5, in: order, backward: false) == 4)
        #expect(OverviewNavigation.next(after: 5, in: [], backward: false) == nil)
    }

    @Test func arrowsMoveToTheNearestWindowAcrossRibbons() {
        let left = window(1, CGRect(x: 1000, y: 0, width: 1000, height: 1000))
        let right = window(2, CGRect(x: 2000, y: 0, width: 1000, height: 1000))
        let below = window(3, CGRect(x: 1000, y: 0, width: 2000, height: 1000))
        let layout = OverviewLayout.layout(
            display([
                OverviewWorkspace(number: 1, isShowing: true, windows: [left, right]),
                OverviewWorkspace(number: 2, isShowing: false, windows: [below]),
            ]), panelSize: panel)
        let cards = layout.ribbons.flatMap(\.cards)
        #expect(OverviewNavigation.neighbor(of: 1, direction: .right, among: cards) == 2)
        #expect(OverviewNavigation.neighbor(of: 2, direction: .down, among: cards) == 3)
        #expect(OverviewNavigation.neighbor(of: 3, direction: .up, among: cards) == 1)
        #expect(OverviewNavigation.neighbor(of: 1, direction: .left, among: cards) == nil)
    }

    @Test func theOverviewKeyIsControlOptionOWhateverThePrefix() {
        let overviewKey = KeyCombo(key: .o, modifiers: [.control, .option])
        var map = ShortcutMap()
        #expect(map.combo(for: .overview) == overviewKey)
        for prefix in ShortcutPrefix.allCases {
            map.prefix = prefix
            #expect(map.combo(for: .overview) == overviewKey)
            let others = ShortcutAction.allCases.filter { $0 != .overview }.compactMap { map.combo(for: $0) }
            #expect(!others.contains(overviewKey))
        }
    }

    @Test func columnsWaitingOnTheLeftStayInsideThePanel() throws {
        let waiting = window(1, CGRect(x: -1000, y: 0, width: 2000, height: 1000))
        let shown = window(2, displayFrame)
        let layout = OverviewLayout.layout(
            display([OverviewWorkspace(number: 1, isShowing: true, windows: [waiting, shown])]), panelSize: panel)
        let ribbon = try #require(layout.ribbons.first)
        #expect(ribbon.extent.minX >= OverviewLayout.padding - 0.001)
        #expect(ribbon.cards[0].frame.maxX <= ribbon.desktop.minX + 0.001)
        #expect(ribbon.label.minX == ribbon.desktop.minX)
    }

    @Test func theSelectionStaysWhileItMatchesElseMovesToTheFirstMatch() {
        #expect(OverviewNavigation.kept(7, matching: [4, 7]) == 7)
        #expect(OverviewNavigation.kept(5, matching: [4, 7]) == 4)
        #expect(OverviewNavigation.kept(nil, matching: [4, 7]) == 4)
        #expect(OverviewNavigation.kept(7, matching: []) == nil)
    }
}
