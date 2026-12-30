import AppKit
import SwiftUI

struct OverlayModel {
    var settings: AppSettings
    var state: TilingState
    var context: TilingContext
    var focused: WindowID?
    var noPeekOn: Bool
    var frontFrames: (WindowID) -> CGRect?
    /// Where a window sliding along a scrolling strip is now; nil for a window that isn't sliding.
    var slidingFrame: (WindowID) -> CGRect? = { _ in nil }
}

extension NSColor {
    convenience init?(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
        self.init(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var hexString: String {
        guard let color = usingColorSpace(.sRGB) else { return "#FF9500" }
        return String(
            format: "#%02X%02X%02X", Int(color.redComponent * 255), Int(color.greenComponent * 255),
            Int(color.blueComponent * 255))
    }
}

extension AppSettings.StackBar {
    /// A color typed by hand into the config may not parse.
    var resolvedColor: NSColor {
        NSColor(hex: color) ?? NSColor(hex: Self().color) ?? .systemOrange
    }
}

extension CleanBackground {
    var color: NSColor {
        switch self {
        case .graphite: NSColor(srgbRed: 0.16, green: 0.17, blue: 0.19, alpha: 1)
        case .mist: NSColor(srgbRed: 0.84, green: 0.87, blue: 0.89, alpha: 1)
        case .stone: NSColor(srgbRed: 0.62, green: 0.60, blue: 0.56, alpha: 1)
        }
    }
}

/// Every window the app draws over the desktop: borders, curtains, grips, dividers, highlights and notices.
final class OverlayCenter {
    private var borders: [WindowID: NSPanel] = [:]
    /// The ring drawn in each border panel, kept and restyled rather than redrawn on every pass.
    private var rings: [WindowID: CALayer] = [:]
    private var curtains: [String: CurtainPanel] = [:]
    private var scratchpadLabel: NSPanel?
    private var grips: [WindowID: GripPanel] = [:]
    private var dividers: [DividerID: DividerPanel] = [:]
    private var edgeMarkers: [String: EdgeMarkerPanel] = [:]
    private var highlight: NSPanel?
    private var highlightLabel: NSTextField?
    private var noticePanel: NSPanel?
    private var noticeLabel: NSTextField?
    private var noticeTimer: Timer?

    static func makePanel(_ frame: CGRect, level: NSWindow.Level = .normal, clickThrough: Bool = true) -> NSPanel {
        let panel = NSPanel(
            contentRect: Displays.toAppKit(frame), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = level
        panel.ignoresMouseEvents = clickThrough
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        return panel
    }

    func hideAll() {
        borders.values.forEach { $0.orderOut(nil) }
        borders = [:]
        rings = [:]
        curtains.values.forEach { $0.orderOut(nil) }
        curtains = [:]
        scratchpadLabel?.orderOut(nil)
        grips.values.forEach { $0.orderOut(nil) }
        grips = [:]
        dividers.values.forEach { $0.remove() }
        dividers = [:]
        edgeMarkers.values.forEach { $0.orderOut(nil) }
        edgeMarkers = [:]
        hideDropHighlight()
    }

    func update(_ model: OverlayModel, controller: AppController) {
        updateCurtains(model)
        updateScratchpadLabel(model)
        updateBorders(model)
        updateGrips(model, controller: controller)
        updateDividers(model, controller: controller)
        updateEdgeMarkers(model, controller: controller)
    }

    // MARK: Edge markers

    /// A marker on each side of a screen where scrolling-layout columns wait off screen.
    private func updateEdgeMarkers(_ model: OverlayModel, controller: AppController) {
        var seen: Set<String> = []
        let color = NSColor(hex: model.settings.highlight.color) ?? .systemOrange
        for screen in model.context.frontScreens {
            guard let waiting = model.state.edgeMarkers(on: screen.key, context: model.context) else { continue }
            for (side, count) in [(Direction.left, waiting.left), (.right, waiting.right)] where count > 0 {
                let id = "\(screen.key.display)-\(side == .left ? "left" : "right")"
                seen.insert(id)
                let panel = edgeMarkers[id] ?? EdgeMarkerPanel()
                edgeMarkers[id] = panel
                let key = screen.key
                panel.show(count: count, side: side, key: key, area: screen.area, color: color) { [weak controller] in
                    controller?.scrollStrip(on: key, toward: side)
                }
            }
        }
        for (id, panel) in edgeMarkers where !seen.contains(id) {
            panel.orderOut(nil)
            edgeMarkers[id] = nil
        }
    }

    // MARK: Borders

    private func updateBorders(_ model: OverlayModel) {
        let style = model.settings.highlight.style
        var wanted: [WindowID: CGRect] = [:]
        if style != .none {
            for screen in model.context.screens {
                guard let workspace = model.state.workspaces[screen.key] else { continue }
                let waiting = model.state.offScreenSlots(on: screen.key, context: model.context)
                let showing =
                    workspace.cleanSet
                    ?? workspace.tiles.enumerated().compactMap { waiting.contains($0) ? nil : $1.windows.first }
                for id in showing where style != .activeBorder && style != .glow || id == model.focused {
                    if let frame = model.slidingFrame(id) ?? model.frontFrames(id) { wanted[id] = frame }
                }
            }
        }
        for (id, panel) in borders where wanted[id] == nil {
            panel.orderOut(nil)
            borders[id] = nil
            rings[id] = nil
        }
        let color = NSColor(hex: model.settings.highlight.color) ?? .systemOrange
        let width = CGFloat(model.settings.highlight.width)
        let outset = Self.borderOutset(model.settings.highlight)
        CATransaction.begin()
        // A restyled ring changes at once; an implicit animation would show as a flicker.
        CATransaction.setDisableActions(true)
        for (id, frame) in wanted {
            let rect = frame.insetBy(dx: -outset, dy: -outset)
            let panel = borders[id] ?? Self.makePanel(rect)
            borders[id] = panel
            panel.setFrame(Displays.toAppKit(rect), display: false)
            let view = panel.contentView ?? NSView()
            view.wantsLayer = true
            let ring = rings[id] ?? Self.makeRing(in: view)
            rings[id] = ring
            ring.frame = view.bounds.insetBy(dx: outset - width, dy: outset - width)
            ring.cornerRadius = CGFloat(model.settings.highlight.outerRadius)
            ring.borderWidth = width
            ring.borderColor = color.cgColor
            ring.shadowColor = color.cgColor
            ring.shadowOpacity = style == .glow ? 0.9 : 0
            ring.shadowRadius = 10
            ring.shadowOffset = .zero
            panel.order(.above, relativeTo: Int(id))
        }
        CATransaction.commit()
    }

    /// A border ring that never animates on its own: it moves and restyles only when told to.
    private static func makeRing(in view: NSView) -> CALayer {
        view.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        let ring = CALayer()
        ring.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        ring.cornerCurve = .continuous
        let still = NSNull()
        ring.actions = [
            "bounds": still, "position": still, "frame": still, "borderColor": still, "borderWidth": still,
            "cornerRadius": still, "shadowColor": still, "shadowOpacity": still, "shadowRadius": still,
            "shadowOffset": still,
        ]
        view.layer?.addSublayer(ring)
        return ring
    }

    /// How far a border panel reaches past its window: the ring, or the room a glow needs.
    private static func borderOutset(_ highlight: AppSettings.Highlight) -> CGFloat {
        highlight.style == .glow ? 16 : CGFloat(highlight.width)
    }

    /// Keeps windows' borders and bars with them while they move, a step at a time. The moves show at once
    /// rather than when the run loop next idles, so they don't trail the windows.
    func follow(_ frames: [WindowID: CGRect], highlight: AppSettings.Highlight) {
        guard !frames.isEmpty else { return }
        let outset = Self.borderOutset(highlight)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, frame) in frames {
            if let panel = borders[id] {
                panel.setFrame(Displays.toAppKit(frame.insetBy(dx: -outset, dy: -outset)), display: false)
            }
            grips[id]?.follow(frame)
        }
        CATransaction.commit()
        CATransaction.flush()
    }

    // MARK: Curtains

    private func updateCurtains(_ model: OverlayModel) {
        var wanted: Set<String> = []
        let scratchpad = model.context.screens.first(where: \.key.isScratchpad)?.key
        for screen in model.context.numberedScreens {
            guard let display = Displays.current().first(where: { $0.uuid == screen.key.display }) else { continue }
            let clean = model.state.workspaces[screen.key]?.cleanSet
            if scratchpad?.display == display.uuid {
                // Clean Space stays as it is behind the scratchpad; raising its windows would cover it.
                if clean != nil { wanted.insert(display.uuid) }
                if clean != nil || !model.noPeekOn, let scratchpad {
                    showScratchpadCurtain(model, scratchpad: scratchpad, frame: display.frame)
                    wanted.insert(Self.scratchpadCurtain)
                    continue
                }
            }
            let mode: CurtainPanel.Mode?
            if clean != nil {
                mode = .clean(model.settings.cleanBackground.color)
            } else if model.noPeekOn {
                mode = .dim(amount: model.settings.noPeek.dim / 100, blur: model.settings.noPeek.blur)
            } else {
                mode = nil
            }
            guard let mode else { continue }
            wanted.insert(display.uuid)
            let curtain = curtains[display.uuid] ?? CurtainPanel()
            curtains[display.uuid] = curtain
            curtain.configure(mode: mode, frame: display.frame)
            let raising = CleanSpaceOrder.raising(clean ?? [], focused: model.focused)
            if let lowest = raising.first {
                for id in raising { model.state.apps[id].map { _ in AppController.shared.ax.raise(id) } }
                curtain.order(.below, relativeTo: Int(lowest))
            } else if clean != nil {
                curtain.orderFrontRegardless()
            } else if let focused = model.focused {
                curtain.order(.below, relativeTo: Int(focused))
            } else {
                curtain.orderFrontRegardless()
            }
        }
        for (uuid, curtain) in curtains where !wanted.contains(uuid) {
            curtain.orderOut(nil)
            curtains[uuid] = nil
        }
    }

    private static let scratchpadCurtain = "scratchpad"
    /// With the blur, enough for the workspace behind the scratchpad not to draw the eye.
    private static let scratchpadDim = 0.4

    /// Blurs and dims the workspace behind the open scratchpad, just below the lowest of its windows.
    private func showScratchpadCurtain(_ model: OverlayModel, scratchpad: WorkspaceKey, frame: CGRect) {
        let curtain = curtains[Self.scratchpadCurtain] ?? CurtainPanel()
        curtains[Self.scratchpadCurtain] = curtain
        curtain.configure(mode: .dim(amount: Self.scratchpadDim, blur: true), frame: frame)
        let windows = model.state.windowsInSight(on: scratchpad)
        guard let lowest = Self.windowsFrontToBack().last(where: { windows.contains($0.id) }) else { return }
        curtain.order(.below, relativeTo: Int(lowest.id))
    }

    /// Names the scratchpad below it while it is open.
    private func updateScratchpadLabel(_ model: OverlayModel) {
        guard let key = model.context.screens.first(where: \.key.isScratchpad)?.key,
            let screen = model.context.numberedScreens.first(where: { $0.key.display == key.display })
        else {
            scratchpadLabel?.orderOut(nil)
            return
        }
        let panel = scratchpadLabel ?? Self.makePanel(.zero, level: .floating)
        if scratchpadLabel == nil {
            let label = Self.addMessage(String(localized: "Scratchpad"), to: panel)
            let text = label.intrinsicContentSize
            panel.setContentSize(CGSize(width: ceil(text.width) + 32, height: ceil(text.height) + 14))
            scratchpadLabel = panel
        }
        panel.setFrame(
            Displays.toAppKit(ScratchpadLayout.labelFrame(panel.frame.size, in: screen.area)), display: true)
        panel.orderFrontRegardless()
    }

    // MARK: Grips

    private func updateGrips(_ model: OverlayModel, controller: AppController) {
        var seen: Set<WindowID> = []
        for screen in model.context.frontScreens {
            guard let workspace = model.state.workspaces[screen.key], workspace.cleanSet == nil,
                workspace.zoomed == nil
            else { continue }
            let frames = model.state.slotFrames(on: screen.key, context: model.context)
            let waiting = model.state.offScreenSlots(on: screen.key, context: model.context)
            for (index, tile) in workspace.tiles.enumerated() where !waiting.contains(index) {
                guard let shown = tile.windows.first,
                    let frame = model.slidingFrame(shown) ?? frames[safe: index]
                else { continue }
                let isActive = tile.windows.contains { $0 == model.focused }
                // A plain inactive tile has nothing to show.
                guard isActive || tile.windows.count > 1 else { continue }
                seen.insert(shown)
                let panel = grips[shown] ?? GripPanel(controller: controller)
                grips[shown] = panel
                panel.show(
                    windows: tile.windows, isActive: isActive, above: frame, gap: model.context.policy.gap,
                    style: model.settings.stackBar)
            }
        }
        for (id, panel) in grips where !seen.contains(id) {
            panel.orderOut(nil)
            grips[id] = nil
        }
    }

    // MARK: Dividers

    private func updateDividers(_ model: OverlayModel, controller: AppController) {
        var seen: Set<DividerID> = []
        let frontToBack = Self.windowsFrontToBack()
        for screen in model.context.frontScreens {
            let tiles = Set(model.state.workspaces[screen.key]?.tiles.flatMap(\.windows) ?? [])
            for divider in model.state.dividers(on: screen.key, context: model.context) {
                let id = divider.id(on: screen.key)
                seen.insert(id)
                let panel = dividers[id] ?? DividerPanel(handle: DividerHandleView(id: id, controller: controller))
                dividers[id] = panel
                panel.show(
                    divider,
                    order: DividerMetrics.order(
                        hitFrame: DividerMetrics.hitFrame(of: divider), tiles: tiles, frontToBack: frontToBack))
            }
        }
        for (id, panel) in dividers where !seen.contains(id) {
            panel.remove()
            dividers[id] = nil
        }
    }

    /// Ordinary windows that can take a click, frontmost first. This app's own overlays don't count, and neither
    /// do border utilities, which draw over windows without taking clicks and have no app to activate.
    static func windowsFrontToBack() -> [StackedWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        let overlays = Set(NSApp.windows.filter { $0 is NSPanel }.map(\.windowNumber))
        return (list as? [[String: Any]] ?? []).compactMap { entry in
            guard let number = entry[kCGWindowNumber as String] as? NSNumber,
                !overlays.contains(number.intValue),
                (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                let owner = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                let policy = NSRunningApplication(processIdentifier: owner)?.activationPolicy, policy != .prohibited,
                let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return StackedWindow(id: number.uint32Value, frame: frame)
        }
    }

    // MARK: Drop highlight

    func showDropHighlight(_ frame: CGRect, text: String) {
        let panel = highlight ?? Self.makePanel(frame, level: .floating)
        if highlight == nil {
            let view = NSView()
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.25).cgColor
            view.layer?.borderColor = NSColor.systemOrange.cgColor
            view.layer?.borderWidth = 2
            view.layer?.cornerRadius = 12
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 22, weight: .semibold)
            label.textColor = .white
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ])
            panel.contentView = view
            highlight = panel
            highlightLabel = label
        }
        highlightLabel?.stringValue = text
        panel.setFrame(Displays.toAppKit(frame), display: true)
        panel.orderFrontRegardless()
    }

    func hideDropHighlight() {
        highlight?.orderOut(nil)
    }

    // MARK: Notices

    /// A short message at the top of the screen under the pointer. `large` is for a single word read at a glance,
    /// like a layout's name.
    func showNotice(_ text: String, large: Bool = false) {
        guard let display = Displays.display(containing: Displays.pointerLocation(), in: Displays.current()) else {
            return
        }
        let size =
            large
            ? CGSize(width: min(640, CGFloat(text.count) * 18 + 80), height: 64)
            : CGSize(width: min(640, CGFloat(text.count) * 9 + 48), height: 40)
        let frame = CGRect(
            x: display.visibleFrame.midX - size.width / 2, y: display.visibleFrame.maxY - size.height - 32,
            width: size.width, height: size.height)
        let panel = noticePanel ?? Self.makePanel(frame, level: .statusBar)
        if noticePanel == nil {
            noticeLabel = Self.addMessage(text, to: panel)
            noticePanel = panel
        }
        noticeLabel?.stringValue = text
        noticeLabel?.font = .systemFont(ofSize: large ? 28 : 13, weight: large ? .semibold : .medium)
        panel.setFrame(Displays.toAppKit(frame), display: true)
        panel.orderFrontRegardless()
        noticeTimer?.invalidate()
        noticeTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak panel] _ in
            MainActor.assumeIsolated { panel?.orderOut(nil) }
        }
    }

    /// Fills a panel with a line of text on a rounded backdrop.
    private static func addMessage(_ text: String, to panel: NSPanel) -> NSTextField {
        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        let label = NSTextField(labelWithString: text)
        label.alignment = .center
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: background.centerYAnchor),
        ])
        panel.contentView = background
        return label
    }
}

/// Covers one screen just below the active window, for No peek and Clean Space.
final class CurtainPanel: NSPanel {
    enum Mode: Equatable {
        case dim(amount: Double, blur: Bool)
        case clean(NSColor)
    }

    private var mode: Mode?

    init() {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .normal
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }

    func configure(mode: Mode, frame: CGRect) {
        setFrame(Displays.toAppKit(frame), display: false)
        guard mode != self.mode else { return }
        self.mode = mode
        let container = NSView()
        container.wantsLayer = true
        switch mode {
        case .clean(let color):
            container.layer?.backgroundColor = color.cgColor
        case .dim(let amount, let blur):
            if blur {
                let effect = NSVisualEffectView(frame: container.bounds)
                effect.autoresizingMask = [.width, .height]
                effect.blendingMode = .behindWindow
                effect.material = .fullScreenUI
                effect.state = .active
                container.addSubview(effect)
            }
            let dim = NSView(frame: container.bounds)
            dim.autoresizingMask = [.width, .height]
            dim.wantsLayer = true
            dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(amount).cgColor
            container.addSubview(dim)
        }
        contentView = container
    }
}
