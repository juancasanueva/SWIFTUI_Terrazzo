import AppKit
import SwiftUI

/// A slim bar at a screen edge saying how many scrolling-layout columns wait off screen on that side.
/// Clicking it scrolls one column that way.
struct EdgeMarkerView: View {
    let count: Int
    let side: Direction
    let onClick: () -> Void

    var body: some View {
        Button(action: onClick) {
            VStack(spacing: 2) {
                Image(systemName: side == .left ? "chevron.left" : "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                Text("\(count)").font(.system(size: 10, weight: .semibold)).monospacedDigit()
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(side == .left ? Text("\(count) more on the left") : Text("\(count) more on the right"))
        .accessibilityLabel(
            side == .left ? Text("\(count) more on the left") : Text("\(count) more on the right"))
    }
}

enum EdgeMarkerMetrics {
    static let size = CGSize(width: 16, height: 72)
    static let inset: CGFloat = 2

    /// Centered on the side of the screen area, just inside its edge.
    static func frame(in area: CGRect, side: Direction) -> CGRect {
        let x = side == .left ? area.minX + inset : area.maxX - inset - size.width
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

    private var shown: (count: Int, side: Direction, key: WorkspaceKey)?

    func show(count: Int, side: Direction, key: WorkspaceKey, area: CGRect, onClick: @escaping () -> Void) {
        if shown?.count != count || shown?.side != side || shown?.key != key {
            contentView = FirstClickHostingView(rootView: EdgeMarkerView(count: count, side: side, onClick: onClick))
            shown = (count, side, key)
        }
        setFrame(Displays.toAppKit(EdgeMarkerMetrics.frame(in: area, side: side)), display: true)
        orderFrontRegardless()
    }
}
