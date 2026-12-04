import CoreGraphics
import Testing
@testable import Terrazzo

@MainActor
struct OverviewRegressionTests {
    private let panel = CGSize(width: 1000, height: 1000)
    private let screen = CGRect(x: 0, y: 0, width: 2000, height: 1000)

    private func window(
        _ id: WindowID, _ frame: CGRect, app: String = "App", title: String = "", floating: Bool = false,
        minimized: Bool = false
    ) -> OverviewWindow {
        OverviewWindow(
            id: id, frame: frame, appName: app, title: title, pid: 0, isFloating: floating, isMinimized: minimized)
    }

    private func display(_ id: String, _ frame: CGRect, _ workspaces: [OverviewWorkspace]) -> OverviewDisplay {
        OverviewDisplay(id: id, name: id, frame: frame, workspaces: workspaces)
    }

    // S2: stacked windows share their tile side by side.
    @Test func stackedWindowsShareTheirTileSideBySide() {
        let tile = CGRect(x: 10, y: 20, width: 300, height: 100)
        let parts = OverviewLayout.stackParts(of: tile, count: 3)
        #expect(parts.map(\.minX) == [10, 110, 210])
        #expect(parts.allSatisfy { $0.width == 100 && $0.height == 100 && $0.minY == 20 })
        #expect(OverviewLayout.stackParts(of: tile, count: 1) == [tile])
        #expect(OverviewLayout.stackParts(of: tile, count: 0).isEmpty)
    }

    // S2: floating windows are drawn over the tiles, minimized ones in a row under the ribbon.
    @Test func floatingDrawOverTilesAndMinimizedSitInARowUnderTheRibbon() throws {
        let windows = [
            window(3, .zero, minimized: true),
            window(2, CGRect(x: 500, y: 250, width: 1000, height: 500), floating: true),
            window(1, screen),
            window(4, .zero, minimized: true),
        ]
        let layout = OverviewLayout.layout(
            display("D", screen, [OverviewWorkspace(number: 1, isShowing: true, windows: windows)]), panelSize: panel)
        let ribbon = try #require(layout.ribbons.first)
        #expect(ribbon.cards.map(\.id) == [1, 2, 3, 4])
        let minimized = ribbon.cards.filter(\.window.isMinimized).map(\.frame)
        #expect(minimized.allSatisfy { $0.minY == ribbon.desktop.maxY + OverviewLayout.minimizedGap })
        #expect(minimized.allSatisfy { $0.size == OverviewLayout.minimizedSize })
        #expect(minimized[0].minX == ribbon.desktop.minX)
        #expect(minimized[1].minX == minimized[0].maxX + OverviewLayout.minimizedGap)
        #expect(ribbon.extent.contains(minimized[1]))
    }

    // S2: columns waiting off screen on the right continue in the same row, and the panel scrolls sideways.
    @Test func columnsWaitingOnTheRightWidenTheContent() throws {
        let shown = window(1, screen)
        let waiting = window(2, CGRect(x: 2000, y: 0, width: 2000, height: 1000))
        let layout = OverviewLayout.layout(
            display("D", screen, [OverviewWorkspace(number: 1, isShowing: true, windows: [shown, waiting])]),
            panelSize: panel)
        let ribbon = try #require(layout.ribbons.first)
        let card = ribbon.cards[1].frame
        #expect(abs(card.minX - ribbon.desktop.maxX) < 0.001)
        #expect(card.minY == ribbon.desktop.minY)
        #expect(layout.contentSize.width > panel.width)
    }

    // S2: the panel scrolls vertically when ribbons don't fit.
    @Test func manyRibbonsMakeTheContentTallerThanThePanel() {
        let workspaces = (1...9).map { OverviewWorkspace(number: $0, isShowing: $0 == 1, windows: [window(WindowID($0), screen)]) }
        let layout = OverviewLayout.layout(display("D", screen, workspaces), panelSize: panel)
        #expect(layout.ribbons.map(\.number) == Array(1...9))
        #expect(layout.contentSize.height > panel.height)
        #expect(layout.contentSize.width == panel.width)
    }

    // S4: typing filters by window title or app name, ignoring case.
    @Test func theFilterMatchesTitleOrAppIgnoringCase() {
        let mail = window(1, screen, app: "Mail", title: "Inbox – Work")
        #expect(OverviewNavigation.matches(mail, query: "inbox"))
        #expect(OverviewNavigation.matches(mail, query: "MAIL"))
        #expect(OverviewNavigation.matches(mail, query: "work"))
        #expect(!OverviewNavigation.matches(mail, query: "safari"))
        #expect(OverviewNavigation.matches(mail, query: ""))
        #expect(OverviewNavigation.matches(mail, query: "  "))
    }

    // S4: Tab goes through matching windows in order, display by display.
    @Test func tabOrderGoesDisplayByDisplayAndSkipsDimmedWindows() {
        let left = display("L", screen, [
            OverviewWorkspace(number: 1, isShowing: true, windows: [
                window(1, CGRect(x: 0, y: 0, width: 1000, height: 1000), app: "Safari"),
                window(2, CGRect(x: 1000, y: 0, width: 1000, height: 1000), app: "Mail"),
            ]),
            OverviewWorkspace(number: 2, isShowing: false, windows: [window(3, screen, app: "Safari")]),
        ])
        let rightFrame = CGRect(x: 2000, y: 0, width: 2000, height: 1000)
        let right = display("R", rightFrame, [
            OverviewWorkspace(number: 1, isShowing: true, windows: [window(4, rightFrame, app: "Safari")]),
        ])
        let model = OverviewModel()
        model.displays = [left, right]
        model.layouts = ["L": OverviewLayout.layout(left, panelSize: panel), "R": OverviewLayout.layout(right, panelSize: panel)]
        #expect(model.matchingOrder == [1, 2, 3, 4])
        model.query = "saf"
        #expect(model.matchingOrder == [1, 3, 4])
        #expect(OverviewNavigation.next(after: 3, in: model.matchingOrder, backward: false) == 4)
        #expect(OverviewNavigation.next(after: 4, in: model.matchingOrder, backward: false) == 1)
        #expect(OverviewNavigation.next(after: 1, in: model.matchingOrder, backward: true) == 4)
        #expect(model.display(of: 4) == "R")
        #expect(model.display(of: 9) == nil)
    }

    // S4: arrows skip windows the filter dims.
    @Test func arrowsSkipDimmedWindows() {
        let windows = (0..<3).map { window(WindowID($0 + 1), CGRect(x: CGFloat($0) * 600, y: 0, width: 600, height: 1000)) }
        let layout = OverviewLayout.layout(
            display("D", screen, [OverviewWorkspace(number: 1, isShowing: true, windows: windows)]), panelSize: panel)
        let cards = layout.ribbons.flatMap(\.cards).filter { $0.id != 2 }
        #expect(OverviewNavigation.neighbor(of: 1, direction: .right, among: cards) == 3)
    }

    // S6: the Overview key can be rebound or turned off in shortcuts.json.
    @Test func theOverviewKeyCanBeReboundOrTurnedOff() {
        var map = ShortcutMap()
        #expect(map.active[.overview] == KeyCombo(key: .o, modifiers: .control))
        map.bindings["overview"] = ShortcutMap.off
        #expect(map.combo(for: .overview) == nil)
        #expect(map.active[.overview] == nil)
        map.bindings["overview"] = "ctrl+opt+o"
        #expect(map.combo(for: .overview) == KeyCombo(key: .o, modifiers: [.control, .option]))
        map.bindings = [:]
        map.enabled = false
        #expect(map.active[.overview] == nil)
    }
}
