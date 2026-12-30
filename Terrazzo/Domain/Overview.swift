import CoreGraphics
import Foundation

/// A window as the Overview shows it.
struct OverviewWindow: Equatable, Identifiable, Sendable {
    var id: WindowID
    /// Where it is, or would be when its workspace shows, in window-system coordinates. Unused when minimized.
    var frame: CGRect
    var appName: String
    var title: String
    var pid: pid_t
    var isFloating = false
    var isMinimized = false
}

/// A numbered workspace of one display, or its scratchpad: its tiles in order, then its floating and minimized windows.
struct OverviewWorkspace: Equatable, Identifiable, Sendable {
    var number: Int
    var isShowing: Bool
    var windows: [OverviewWindow]

    var id: Int { number }
    var isScratchpad: Bool { number == WorkspaceKey.scratchpadNumber }
}

struct OverviewDisplay: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    /// The whole display, in window-system coordinates.
    var frame: CGRect
    var workspaces: [OverviewWorkspace]
}

/// A window's card, in the coordinates of its display's panel content.
struct OverviewCard: Equatable, Identifiable, Sendable {
    var window: OverviewWindow
    var frame: CGRect

    var id: WindowID { window.id }
}

/// One workspace in the Overview: its number above a scaled copy of the display.
struct OverviewRibbon: Equatable, Identifiable, Sendable {
    var number: Int
    var isShowing: Bool
    var label: CGRect
    /// The display, scaled down.
    var desktop: CGRect
    /// Tiles first, floating windows over them, then the row of minimized windows.
    var cards: [OverviewCard]
    /// Everything the ribbon draws, including columns waiting beyond the display's edge.
    var extent: CGRect

    var id: Int { number }

    func shifted(by x: CGFloat) -> OverviewRibbon {
        var ribbon = self
        ribbon.label = label.offsetBy(dx: x, dy: 0)
        ribbon.desktop = desktop.offsetBy(dx: x, dy: 0)
        ribbon.cards = cards.map { OverviewCard(window: $0.window, frame: $0.frame.offsetBy(dx: x, dy: 0)) }
        ribbon.extent = extent.offsetBy(dx: x, dy: 0)
        return ribbon
    }
}

struct OverviewPanelLayout: Equatable, Sendable {
    var ribbons: [OverviewRibbon]
    var contentSize: CGSize
}

/// Lays out a display's workspaces from top to bottom, each a scaled copy of the display with its windows in place.
enum OverviewLayout {
    static let padding: CGFloat = 40
    /// Room above the first ribbon for the filter text.
    static let topInset: CGFloat = 72
    static let labelHeight: CGFloat = 28
    static let spacing: CGFloat = 32
    static let minimizedSize = CGSize(width: 120, height: 72)
    static let minimizedGap: CGFloat = 8
    /// About two ribbons fit on the screen at once.
    private static let heightShare: CGFloat = 0.45

    static func layout(_ display: OverviewDisplay, panelSize: CGSize) -> OverviewPanelLayout {
        let screen = display.frame
        let scale = min(
            (panelSize.width - 2 * padding) / max(screen.width, 1),
            (panelSize.height - topInset - padding) * heightShare / max(screen.height, 1))
        let size = CGSize(width: screen.width * scale, height: screen.height * scale)
        let workspaces = display.workspaces
            .filter { $0.isShowing || !$0.windows.isEmpty }
            // The scratchpad follows the numbered workspaces.
            .sorted { ($0.isScratchpad ? 1 : 0, $0.number) < ($1.isScratchpad ? 1 : 0, $1.number) }

        var top = topInset
        var ribbons: [OverviewRibbon] = []
        for workspace in workspaces {
            let label = CGRect(x: (panelSize.width - size.width) / 2, y: top, width: size.width, height: labelHeight)
            let desktop = CGRect(origin: CGPoint(x: label.minX, y: label.maxY), size: size)
            var cards: [OverviewCard] = []
            var minimizedX = desktop.minX
            for window in workspace.windows {
                let frame: CGRect
                if window.isMinimized {
                    frame = CGRect(
                        origin: CGPoint(x: minimizedX, y: desktop.maxY + minimizedGap), size: minimizedSize)
                    minimizedX = frame.maxX + minimizedGap
                } else {
                    frame = CGRect(
                        x: desktop.minX + (window.frame.minX - screen.minX) * scale,
                        y: desktop.minY + (window.frame.minY - screen.minY) * scale,
                        width: window.frame.width * scale, height: window.frame.height * scale)
                }
                cards.append(OverviewCard(window: window, frame: frame))
            }
            // Floating windows are drawn over the tiles, and minimized ones in their row last.
            cards.sort { rank($0.window) < rank($1.window) }
            var ribbon = OverviewRibbon(
                number: workspace.number, isShowing: workspace.isShowing, label: label, desktop: desktop,
                cards: cards, extent: cards.reduce(label.union(desktop)) { $0.union($1.frame) })
            // Scrolling columns waiting on the left would start outside the panel.
            if ribbon.extent.minX < padding { ribbon = ribbon.shifted(by: padding - ribbon.extent.minX) }
            ribbons.append(ribbon)
            let extent = ribbon.extent
            top = extent.maxY + spacing
        }
        let width = ribbons.map { $0.extent.maxX + padding }.max() ?? 0
        let height = (ribbons.last?.extent.maxY ?? topInset) + padding
        return OverviewPanelLayout(
            ribbons: ribbons, contentSize: CGSize(width: max(panelSize.width, width), height: height))
    }

    private static func rank(_ window: OverviewWindow) -> Int {
        window.isMinimized ? 2 : window.isFloating ? 1 : 0
    }

    /// Windows stacked in a tile share it side by side, so each can be picked.
    static func stackParts(of frame: CGRect, count: Int) -> [CGRect] {
        guard count > 0 else { return [] }
        let width = frame.width / CGFloat(count)
        return (0..<count).map { index in
            CGRect(x: frame.minX + CGFloat(index) * width, y: frame.minY, width: width, height: frame.height)
        }
    }
}

/// Moving the Overview's selection and filtering its windows.
enum OverviewNavigation {
    /// Whether a window's title or app name contains the typed text, ignoring case and accents.
    static func matches(_ window: OverviewWindow, query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return window.title.range(of: text, options: options) != nil
            || window.appName.range(of: text, options: options) != nil
    }

    /// The next window in order for Tab, wrapping around. From a window not in the order, the first one.
    static func next(after id: WindowID?, in order: [WindowID], backward: Bool) -> WindowID? {
        guard !order.isEmpty else { return nil }
        guard let id, let index = order.firstIndex(of: id) else { return order.first }
        return order[(index + (backward ? -1 : 1) + order.count) % order.count]
    }

    /// The nearest card that way from a window, among one display's cards.
    static func neighbor(of id: WindowID, direction: Direction, among cards: [OverviewCard]) -> WindowID? {
        guard let current = cards.first(where: { $0.id == id }) else { return nil }
        return TilingState.neighbor(of: current.frame, in: cards.map(\.frame), direction: direction).map {
            cards[$0].id
        }
    }

    /// The selection after the filter changed: kept while it matches, else the first window that does.
    static func kept(_ selection: WindowID?, matching order: [WindowID]) -> WindowID? {
        if let selection, order.contains(selection) { return selection }
        return order.first
    }
}
