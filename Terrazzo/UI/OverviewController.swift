import AppKit
import Carbon.HIToolbox
import SwiftUI

@Observable
final class OverviewModel {
    var displays: [OverviewDisplay] = []
    var layouts: [String: OverviewPanelLayout] = [:]
    var query = ""
    var selection: WindowID?
    var thumbnails: [WindowID: CGImage] = [:]
    var onChoose: ((WindowID) -> Void)?
    var onDismiss: (() -> Void)?

    func cards(on display: String) -> [OverviewCard] {
        layouts[display]?.ribbons.flatMap(\.cards) ?? []
    }

    /// The windows the filter keeps, display by display, in the order Tab goes through them.
    var matchingOrder: [WindowID] {
        displays.flatMap { cards(on: $0.id) }.filter { OverviewNavigation.matches($0.window, query: query) }.map(\.id)
    }

    func display(of id: WindowID) -> String? {
        displays.first { display in cards(on: display.id).contains { $0.id == id } }?.id
    }
}

private final class OverviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Every workspace of every display, with its windows in place, to find and focus any window. Takes keyboard
/// focus while open so typing filters the windows. Titles are read when it opens and dropped when it closes.
final class OverviewController {
    private unowned let controller: AppController
    private let model = OverviewModel()
    private var panels: [String: NSPanel] = [:]
    private var keyMonitor: Any?
    private var activationObserver: NSObjectProtocol?
    private var previousFocus: WindowID?
    private let thumbnails = WindowThumbnails()

    init(controller: AppController) {
        self.controller = controller
    }

    var isOpen: Bool { !panels.isEmpty }

    func toggle() {
        if isOpen {
            dismiss(refocus: true)
        } else {
            open()
        }
    }

    private func open() {
        let displays = buildDisplays()
        guard !displays.isEmpty else { return }
        previousFocus = controller.ax.focusedWindow()
        model.query = ""
        show(displays)
        model.selection = OverviewNavigation.kept(previousFocus, matching: model.matchingOrder)
        model.onChoose = { [weak self] id in self?.choose(id) }
        model.onDismiss = { [weak self] in self?.dismiss(refocus: true) }

        let pointer = Displays.display(containing: Displays.pointerLocation(), in: Displays.current())?.uuid
        let keyDisplay = displays.contains { $0.id == pointer } ? pointer : displays.first?.id
        for display in displays {
            let panel = makePanel(display.id)
            panel.setFrame(Displays.toAppKit(display.frame), display: true)
            panels[display.id] = panel
        }
        NSApp.activate()
        for (id, panel) in panels {
            if id == keyDisplay {
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFrontRegardless()
            }
        }
        captureThumbnails()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) == true ? nil : event }
        }
        // Another app taking focus, as with ⌘Tab, leaves the Overview behind.
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier != getpid() else { return }
            MainActor.assumeIsolated { self?.dismiss(refocus: false) }
        }
    }

    private func show(_ displays: [OverviewDisplay]) {
        model.displays = displays
        model.layouts = Dictionary(
            uniqueKeysWithValues: displays.map { ($0.id, OverviewLayout.layout($0, panelSize: $0.frame.size)) })
    }

    /// Windows are drawn smaller than they are, so each is captured at the size of its card.
    private func captureThumbnails() {
        var sizes: [WindowID: CGSize] = [:]
        for display in model.displays {
            for card in model.cards(on: display.id) where !card.window.isMinimized {
                sizes[card.id] = card.frame.size
            }
        }
        thumbnails.start(sizes: sizes) { [weak self] id, image in self?.model.thumbnails[id] = image }
    }

    private func makePanel(_ display: String) -> NSPanel {
        let panel = OverviewPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: OverviewPanelView(model: model, displayID: display))
        return panel
    }

    // MARK: Windows

    private func buildDisplays() -> [OverviewDisplay] {
        let displays = Displays.current().sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
        let base = controller.context(displays: displays)
        let records = controller.ax.scan(pid: nil)
        var placed: Set<WindowID> = []
        var result = displays.map { display -> OverviewDisplay in
            let showing = controller.workspaceMap.number(on: display.uuid)
            let numbers = [WorkspaceKey.scratchpadNumber] + VirtualWorkspaces.numbers
            let workspaces = numbers.compactMap { number -> OverviewWorkspace? in
                let key = controller.workspaceKey(number, on: display.uuid)
                let windows = tiledWindows(on: key, base: base, placed: &placed)
                guard number == showing || !windows.isEmpty else { return nil }
                return OverviewWorkspace(number: number, isShowing: controller.isShown(key), windows: windows)
            }
            return OverviewDisplay(id: display.uuid, name: display.name, frame: display.frame, workspaces: workspaces)
        }
        // Minimized windows and windows Terrazzo doesn't tile join the workspace showing where they are.
        for record in records where !placed.contains(record.id) {
            let isFloating = !record.isMinimized && record.isTileable && !controller.isParked(record.id)
            guard record.isMinimized || isFloating,
                let display = Displays.display(for: record.frame, in: displays)?.uuid,
                let index = result.firstIndex(where: { $0.id == display }),
                let showing = result[index].workspaces.firstIndex(where: { $0.isShowing && !$0.isScratchpad })
            else { continue }
            result[index].workspaces[showing].windows.append(
                window(record, frame: record.frame, isFloating: isFloating))
        }
        return result
    }

    /// A workspace's windows where its layout puts them, showing or not, then the floating windows it holds.
    private func tiledWindows(on key: WorkspaceKey, base: TilingContext, placed: inout Set<WindowID>)
        -> [OverviewWindow]
    {
        guard let workspace = controller.state.workspaces[key] else { return [] }
        var context = base
        context.screens = base.numberedScreens.map { screen in
            var screen = screen
            if screen.key.display == key.display { screen.key = key }
            if screen.key.isScratchpad { screen.area = ScratchpadLayout.area(in: screen.area) }
            return screen
        }
        let frames = controller.state.slotFrames(on: key, context: context)
        var windows: [OverviewWindow] = []
        for (slot, tile) in workspace.tiles.enumerated() {
            guard let frame = frames[safe: slot] else { continue }
            let records = tile.windows.compactMap { controller.ax.record($0) }
            for (record, part) in zip(records, OverviewLayout.stackParts(of: frame, count: records.count)) {
                windows.append(window(record, frame: part))
                placed.insert(record.id)
            }
        }
        let area = controller.state.area(of: key, context: context) ?? .zero
        for id in workspace.overflow where !placed.contains(id) {
            guard let record = controller.ax.record(id) else { continue }
            // A parked window's frame is its hiding place, so it shows in the middle of its workspace.
            let frame =
                controller.isParked(id)
                ? CGRect(
                    x: area.midX - record.frame.width / 2, y: area.midY - record.frame.height / 2,
                    width: record.frame.width, height: record.frame.height)
                : record.frame
            windows.append(window(record, frame: frame, isFloating: true))
            placed.insert(id)
        }
        for id in workspace.floating.map(\.id) where !placed.contains(id) {
            guard let record = controller.ax.record(id) else { continue }
            var frame = record.frame
            if controller.isParked(id),
                let origin = controller.floatingOrigin(of: id, size: frame.size, on: key, context: base) {
                frame.origin = origin
            }
            windows.append(window(record, frame: frame, isFloating: true))
            placed.insert(id)
        }
        return windows
    }

    private func window(_ record: WindowRecord, frame: CGRect, isFloating: Bool = false) -> OverviewWindow {
        OverviewWindow(
            id: record.id, frame: frame, appName: record.appName, title: controller.ax.title(of: record.id),
            pid: record.pid, isFloating: isFloating, isMinimized: record.isMinimized)
    }

    // MARK: Keys

    /// Returns whether the key was used.
    private func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        switch Int(event.keyCode) {
        case kVK_Escape:
            dismiss(refocus: true)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let selection = model.selection { choose(selection) }
        case kVK_Tab:
            model.selection = OverviewNavigation.next(
                after: model.selection, in: model.matchingOrder, backward: event.modifierFlags.contains(.shift))
        case kVK_LeftArrow: move(.left)
        case kVK_RightArrow: move(.right)
        case kVK_UpArrow: move(.up)
        case kVK_DownArrow: move(.down)
        case kVK_Delete:
            guard !model.query.isEmpty else { return true }
            model.query.removeLast()
            filterChanged()
        case kVK_ANSI_W where modifiers == .command:
            closeSelected()
        default:
            // Terrazzo is the active app while the Overview is open, so a key like ⌘Q would reach its own menu.
            guard modifiers.isEmpty else { return true }
            guard let text = event.characters, Self.isTyped(text) else { return false }
            model.query += text
            filterChanged()
        }
        return true
    }

    /// Printable text, not a control character or a function key's private-use character.
    private static func isTyped(_ text: String) -> Bool {
        !text.isEmpty
            && text.unicodeScalars.allSatisfy {
                !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
            }
    }

    private func filterChanged() {
        model.selection = OverviewNavigation.kept(model.selection, matching: model.matchingOrder)
    }

    private func move(_ direction: Direction) {
        let order = model.matchingOrder
        guard let selection = model.selection, let display = model.display(of: selection) else {
            model.selection = order.first
            return
        }
        let cards = model.cards(on: display).filter { order.contains($0.id) }
        if let next = OverviewNavigation.neighbor(of: selection, direction: direction, among: cards) {
            model.selection = next
        }
    }

    // MARK: Actions

    private func choose(_ id: WindowID) {
        dismiss(refocus: false)
        controller.showWindow(id)
    }

    /// Presses the close button. A window still there shortly after is likely asking to save, so the Overview
    /// steps aside to show it.
    private func closeSelected() {
        guard let id = model.selection else { return }
        let next = OverviewNavigation.next(after: id, in: model.matchingOrder.filter { $0 != id }, backward: false)
        controller.closeWindow(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                if self.controller.ax.currentFrame(of: id) != nil {
                    self.choose(id)
                } else {
                    self.show(self.buildDisplays())
                    self.model.thumbnails[id] = nil
                    self.model.selection = OverviewNavigation.kept(next, matching: self.model.matchingOrder)
                }
            }
        }
    }

    private func dismiss(refocus: Bool) {
        guard isOpen else { return }
        thumbnails.stop()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        panels.values.forEach { $0.orderOut(nil) }
        panels = [:]
        model.displays = []
        model.layouts = [:]
        model.thumbnails = [:]
        model.selection = nil
        model.query = ""
        if refocus, let previousFocus, controller.ax.record(previousFocus) != nil {
            controller.ax.focus(previousFocus)
        }
        previousFocus = nil
    }
}

private struct OverviewPanelView: View {
    @Bindable var model: OverviewModel
    let displayID: String

    private var layout: OverviewPanelLayout {
        model.layouts[displayID] ?? OverviewPanelLayout(ribbons: [], contentSize: .zero)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Rectangle().fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.35))
                .onTapGesture { model.onDismiss?() }
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    ZStack(alignment: .topLeading) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { model.onDismiss?() }
                        ForEach(layout.ribbons) { ribbon($0) }
                    }
                    .frame(
                        width: layout.contentSize.width, height: layout.contentSize.height, alignment: .topLeading)
                }
                .scrollIndicators(.hidden)
                .onChange(of: model.selection) { _, id in
                    guard let id, model.cards(on: displayID).contains(where: { $0.id == id }) else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
            filter.padding(.top, 20)
        }
    }

    private var filter: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            if model.query.isEmpty {
                Text("Type to filter windows").foregroundStyle(.secondary)
            } else {
                Text(model.query)
            }
            Spacer(minLength: 0)
        }
        .font(.title3)
        .padding(.horizontal, 16)
        .frame(width: 420, height: 40)
        .background(.regularMaterial, in: Capsule())
    }

    private func ribbon(_ ribbon: OverviewRibbon) -> some View {
        Group {
            Text(ribbon.number == WorkspaceKey.scratchpadNumber ? "Scratchpad" : "Workspace \(ribbon.number)")
                .font(.headline)
                .foregroundStyle(ribbon.isShowing ? .primary : .secondary)
                .frame(width: ribbon.label.width, height: ribbon.label.height, alignment: .leading)
                .placed(at: ribbon.label.origin)
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(0.06))
                .strokeBorder(Color.white.opacity(ribbon.isShowing ? 0.5 : 0.15), lineWidth: 1)
                .frame(width: ribbon.desktop.width, height: ribbon.desktop.height)
                .placed(at: ribbon.desktop.origin)
            ForEach(ribbon.cards) { card($0) }
        }
    }

    private func card(_ card: OverviewCard) -> some View {
        let inset: CGFloat = 2
        let size = CGSize(width: max(card.frame.width - 2 * inset, 24), height: max(card.frame.height - 2 * inset, 18))
        let matches = OverviewNavigation.matches(card.window, query: model.query)
        let icon = NSRunningApplication(processIdentifier: card.window.pid)?.icon
        return ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 6).fill(.regularMaterial)
            if let image = model.thumbnails[card.id] {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
            } else if let icon {
                Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 64, maxHeight: 64)
                    .padding(.bottom, size.height > 50 ? 34 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if size.height > 50 { caption(card.window, icon: icon) }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            if model.selection == card.id {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 3)
            } else if card.window.isFloating {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.6), lineWidth: 1.5)
            }
        }
        .opacity(matches ? 1 : 0.25)
        .contentShape(Rectangle())
        .onTapGesture { model.onChoose?(card.id) }
        .id(card.id)
        .placed(at: CGPoint(x: card.frame.minX + inset, y: card.frame.minY + inset))
    }

    private func caption(_ window: OverviewWindow, icon: NSImage?) -> some View {
        HStack(spacing: 6) {
            if let icon { Image(nsImage: icon).resizable().frame(width: 24, height: 24) }
            Text(window.title.isEmpty ? window.appName : window.title).lineLimit(1)
        }
        .font(.system(size: 14, weight: .semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial)
    }
}

extension View {
    /// Puts a view at a point of a top-leading `ZStack`, keeping its own frame so it can be scrolled to.
    fileprivate func placed(at origin: CGPoint) -> some View {
        alignmentGuide(.leading) { _ in -origin.x }.alignmentGuide(.top) { _ in -origin.y }
    }
}
