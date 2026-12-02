import AppKit
import SwiftUI

/// A slim bar at a screen edge saying how many scrolling-layout columns wait off screen on that side.
/// Clicking it scrolls one column that way.
struct EdgeMarkerView: View {
    let count: Int
    let side: Direction
    let color: NSColor
    let onClick: () -> Void

    var body: some View {
        Button(action: onClick) {
            VStack(spacing: 4) {
                Image(systemName: side == .left ? "chevron.left" : "chevron.right")
                    .font(.system(size: 13, weight: .heavy))
                Text("\(count)").font(.system(size: 13, weight: .bold)).monospacedDigit()
            }
            .foregroundStyle(.white)
            .frame(width: EdgeMarkerMetrics.barSize.width, height: EdgeMarkerMetrics.barSize.height)
            .background(Capsule().fill(Color(nsColor: color).opacity(0.92)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.5), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 4)
            .contentShape(Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .help(side == .left ? Text("\(count) more on the left") : Text("\(count) more on the right"))
        .accessibilityLabel(
            side == .left ? Text("\(count) more on the left") : Text("\(count) more on the right"))
    }
}

enum EdgeMarkerMetrics {
    static let barSize = CGSize(width: 24, height: 110)
    /// Room around the bar for its shadow.
    static let margin: CGFloat = 6
    static let size = CGSize(width: barSize.width + 2 * margin, height: barSize.height + 2 * margin)
    /// The bar's distance from the screen edge.
    static let inset: CGFloat = 2

    /// Centered on the side of the screen area, just inside its edge.
    static func frame(in area: CGRect, side: Direction) -> CGRect {
        let x = side == .left ? area.minX + inset - margin : area.maxX - inset - barSize.width - margin
        return CGRect(x: x, y: area.midY - size.height / 2, width: size.width, height: size.height)
    }
}

final class EdgeMarkerPanel: NSPanel {
    /// This panel never becomes key, so the first click has to count. Not generic, like the grip's.
    private final class FirstClickHostingView: NSHostingView<EdgeMarkerView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    init() {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        ignoresMouseEvents = false
    }

    private var shown: (count: Int, side: Direction, key: WorkspaceKey, color: NSColor)?

    func show(
        count: Int, side: Direction, key: WorkspaceKey, area: CGRect, color: NSColor, onClick: @escaping () -> Void
    ) {
        if shown?.count != count || shown?.side != side || shown?.key != key || shown?.color != color {
            contentView = FirstClickHostingView(
                rootView: EdgeMarkerView(count: count, side: side, color: color, onClick: onClick))
            shown = (count, side, key, color)
        }
        setFrame(Displays.toAppKit(EdgeMarkerMetrics.frame(in: area, side: side)), display: true)
        orderFrontRegardless()
    }
}
