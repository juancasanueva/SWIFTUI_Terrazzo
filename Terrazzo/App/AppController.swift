import AppKit
import Carbon.HIToolbox
import Observation
import ServiceManagement

enum TilingStatus: Equatable {
    case tiling(count: Int, focus: Bool)
    case stageManager, waitingForSetup, off, needsAccess

    var isTiling: Bool {
        if case .tiling = self { return true }
        return false
    }
}

/// Connects the pure tiling state to the window system, the config files and the interface.
@Observable
final class AppController {
    static let shared = AppController()

    // MARK: Config files

    @ObservationIgnored private let directory = ConfigDirectory.url()
    @ObservationIgnored private lazy var settingsFile = ConfigFile(
        url: directory.appendingPathComponent("settings.json"), defaults: AppSettings())
    @ObservationIgnored private lazy var shortcutsFile = ConfigFile(
        url: directory.appendingPathComponent("shortcuts.json"), defaults: ShortcutMap())
    @ObservationIgnored private lazy var rulesFile = ConfigFile(
        url: directory.appendingPathComponent("apps.json"), defaults: AppRules())
    @ObservationIgnored private lazy var screensFile = ConfigFile(
        url: directory.appendingPathComponent("screens.json"), defaults: ScreensFile())
    @ObservationIgnored private lazy var layoutFile = ConfigFile(
        url: directory.appendingPathComponent("layout.json"), defaults: SavedLayout())
    @ObservationIgnored private var lastSavedLayout: SavedLayout?
    @ObservationIgnored private var lastPublishedReport: WorkspaceReport?
    @ObservationIgnored private var layoutSaveScheduled = false
    @ObservationIgnored private let watcher = ConfigWatcher()
    @ObservationIgnored private var isLoadingConfig = false
    @ObservationIgnored private var builtInRename = BuiltInDisplayRename()

    /// Becomes the real updater in `start()`.
    var updater: any AppUpdating = NoUpdater()

    var settings = AppSettings() {
        didSet {
            guard settings != oldValue else { return }
            if !isLoadingConfig { save(settings, to: settingsFile) }
            settingsChanged(from: oldValue)
        }
    }

    var shortcuts = ShortcutMap() {
        didSet {
            guard shortcuts != oldValue else { return }
            if !isLoadingConfig { save(shortcuts, to: shortcutsFile) }
            registerHotKeys()
        }
    }

    var rules = AppRules() {
        didSet {
            guard rules != oldValue else { return }
            if !isLoadingConfig { save(rules, to: rulesFile) }
            state.refreshLimits(context: context())
            scheduleRefresh(pid: nil)
        }
    }

    @ObservationIgnored private var screens = ScreensFile()
    /// Names the file whose contents could not be used, while the last good values stay in force.
    var configError: String?

    // MARK: System state

    @ObservationIgnored let ax = AXWindowSystem()
    @ObservationIgnored let hotKeys = HotKeyCenter()
    @ObservationIgnored let overlays = OverlayCenter()
    @ObservationIgnored private let spaces = SpaceReader()
    @ObservationIgnored private lazy var dragTracker = DragTracker(controller: self)
    @ObservationIgnored private lazy var hoverFocus = HoverFocus(controller: self)
    @ObservationIgnored lazy var tabView = TabViewController(controller: self)
    @ObservationIgnored lazy var overview = OverviewController(controller: self)

    var isTrusted = AXWindowSystem.isTrusted
    var stageManagerOn = false
    var secureInputOn = false
    var hotKeysFailed = false
    var state = TilingState()
    var noPeekOn = false
    var workspaceMap = VirtualWorkspaces()
    var settingsTab = SettingsTab.general
    var isSetupWindowOpen = false
    /// The app in front, for the panel's per-app switch.
    var frontApp: NSRunningApplication?
    /// Bumped after each refresh so the panel preview follows the windows.
    var revision = 0

    /// Windows parked in a corner because their workspace isn't showing.
    @ObservationIgnored private var hiddenWindows: Set<WindowID> = []
    /// Whether the column shortcuts of the scrolling layout are registered.
    @ObservationIgnored private var scrollingShown = false
    /// Whether the split shortcuts of the dwindle layout are registered.
    @ObservationIgnored private var dwindleShown = false
    @ObservationIgnored private var lastWorkspaceSwitch = Date.distantPast
    @ObservationIgnored private var emptyFocus = EmptyWorkspaceFocus()
    @ObservationIgnored private var working = WorkingWorkspace()
    @ObservationIgnored private var pointerFollowed: (window: WindowID, display: String)?
    @ObservationIgnored private var pendingShownFocus: String?
    @ObservationIgnored private var closedFocus = ClosedWindowFocus()
    /// The scratchpad while it is open, on one display at a time.
    @ObservationIgnored private var scratchpad: ScratchpadSession?
    /// The window to focus the next time the scratchpad opens: the last one used in it or sent to it.
    @ObservationIgnored private var scratchpadFocus: WindowID?
    @ObservationIgnored private var arrivals = WindowArrivals()
    /// Set when the scratchpad opens, for the next pass to bring all its windows forward.
    @ObservationIgnored private var scratchpadIsOpening = false
    @ObservationIgnored private var terminationSource: DispatchSourceSignal?
    @ObservationIgnored private var pendingPids: Set<pid_t> = []
    @ObservationIgnored private var followUps: Set<pid_t> = []
    @ObservationIgnored private var lastActiveApp: pid_t?
    @ObservationIgnored private var lastCheckedFocus: WindowID?
    @ObservationIgnored private var refusals = RefusalTracker()
    @ObservationIgnored private var pendingAll = false
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var lastShowing: Set<WindowID> = []
    @ObservationIgnored private var focusRaise = FocusRaiseTracker()
    @ObservationIgnored private var lastApplied: [WindowID: (requested: CGRect, accepted: CGRect)] = [:]
    /// Scrolling-layout windows sliding to their new place, with when each slide began. A window that
    /// arrived stays listed until every slide has, so it is neither placed nor scanned elsewhere meanwhile.
    @ObservationIgnored private var slides: [WindowID: SlideInProgress] = [:]
    @ObservationIgnored private var slideTask: Task<Void, Never>?
    /// Where each window of a scrolling strip sat on it after the last pass.
    @ObservationIgnored private var lastStripFrames: [WindowID: CGRect] = [:]
    @ObservationIgnored private(set) var recentWindows: [WindowID] = []
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var started = false

    var isOperating: Bool {
        isTrusted && settings.setupFinished && settings.tilingEnabled && !stageManagerOn
    }

    var status: TilingStatus {
        if !isTrusted { return .needsAccess }
        if !settings.setupFinished { return .waitingForSetup }
        if !settings.tilingEnabled { return .off }
        if stageManagerOn { return .stageManager }
        let key = pointerKey()
        let workspace = key.flatMap { state.workspaces[$0] }
        return .tiling(count: workspace?.tiles.reduce(0) { $0 + $1.windows.count } ?? 0, focus: workspace?.zoomed != nil)
    }

    var hasCleanSpace: Bool { state.workspaces.values.contains { $0.cleanSet != nil } }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        reloadConfig()
        updater = SparkleUpdateChecker(automaticChecks: settings.automaticUpdateChecks)
        watcher.onChange = { [weak self] in self?.reloadConfig() }
        watcher.start(directory: directory)
        ax.onChange = { [weak self] pid in self?.windowsChanged(pid: pid) }
        hotKeys.onPress = { [weak self] action in self?.perform(action) }

        let workspace = NSWorkspace.shared.notificationCenter
        let refreshAll: (Notification) -> Void = { [weak self] _ in self?.scheduleRefresh(pid: nil) }
        for name in [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didActivateApplicationNotification,
        ] {
            workspace.addObserver(forName: name, object: nil, queue: .main, using: refreshAll)
        }
        workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
            [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let app { self?.ax.askAgain(app.processIdentifier) }
        }
        // A launching app has no windows yet, and may not answer until it finishes starting.
        workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) {
            [weak self] _ in
            for delay in [1.0, 3.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.scheduleRefresh(pid: nil) }
            }
        }
        let endClean: (Notification) -> Void = { [weak self] _ in self?.endCleanSpaces() }
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: endClean)
        workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: endClean)
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: endClean)
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main, using: refreshAll)
        // Parked corners depend on the arrangement, so they are worked out again.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.hiddenWindows = []
            self?.scheduleRefresh(pid: nil)
        }

        // A plain `kill` must also bring parked windows back.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        terminationSource = source

        DistributedNotificationCenter.default().addObserver(
            forName: TerrazzoCommandLine.switchNotification, object: nil, queue: .main
        ) { [weak self] note in
            if let text = note.object as? String, let number = Int(text), VirtualWorkspaces.numbers.contains(number) {
                self?.switchToWorkspace(number)
            }
        }

        // A moved or renamed app loses its login item, so bring it back if it's meant to be on.
        if settings.setupFinished, settings.openAtLogin, SMAppService.mainApp.status != .enabled {
            applyLoginItem()
        }

        restoreLayout()
        syncWorkspaces()
        applyAppearance()
        pollSystemState()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollSystemState() }
        }
        operatingChanged()
    }

    /// Accessibility access, Stage Manager and Secure Input have no change notification to rely on.
    private func pollSystemState() {
        let wasOperating = isOperating
        let trusted = AXWindowSystem.isTrusted
        if trusted != isTrusted {
            isTrusted = trusted
            if trusted { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .default) }
        }
        let stage = SystemState.stageManagerEnabled
        if stage != stageManagerOn { stageManagerOn = stage }
        let secure = IsSecureEventInputEnabled()
        if secure != secureInputOn { secureInputOn = secure }
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != frontApp?.processIdentifier { frontApp = front }
        if wasOperating != isOperating { operatingChanged() }
    }

    private func operatingChanged() {
        if isOperating {
            registerHotKeys()
            dragTracker.start()
            hoverFocus.update(enabled: settings.hoverFocus)
            scheduleRefresh(pid: nil)
        } else {
            hideScratchpad()
            // Windows stay where they are, except parked ones, which would be out of reach.
            revealHiddenWindows()
            hotKeys.unregisterAll()
            dragTracker.stop()
            hoverFocus.update(enabled: false)
            overlays.hideAll()
            ax.forgetAll()
            noPeekOn = false
            lastApplied = [:]
            slides = [:]
            lastStripFrames = [:]
        }
    }

    func registerHotKeys() {
        guard isOperating else { return }
        hotKeysFailed = !hotKeys.register(
            shortcuts.active(scrollingShown: scrollingShown, dwindleShown: dwindleShown)).isEmpty
    }

    /// Takes the column keys of the scrolling layout, or the split keys of the dwindle layout, when a workspace
    /// using that layout comes on screen, and gives them back to apps when none is left.
    private func updateLayoutHotKeys(context: TilingContext) {
        let scrolling = state.showsScrolling(context: context)
        let dwindle = state.showsDwindle(context: context)
        guard scrolling != scrollingShown || dwindle != dwindleShown else { return }
        scrollingShown = scrolling
        dwindleShown = dwindle
        registerHotKeys()
    }

    func finishSetup() {
        var updated = settings
        updated.setupFinished = true
        settings = updated
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .default)
        applyLoginItem()
        operatingChanged()
    }

    // MARK: Config

    private func reloadConfig() {
        isLoadingConfig = true
        var problems: [String] = []
        func load<Value>(_ file: ConfigFile<Value>, into apply: (Value) -> Void) {
            do {
                apply(try file.load())
            } catch {
                problems.append(file.url.lastPathComponent)
            }
        }
        // The built-in display goes by role from here on, whether or not the file can be rewritten.
        let builtIn = Displays.current().first(where: \.isBuiltIn)?.name
        var renamed: AppSettings?
        load(settingsFile) { loaded in
            settings = loaded.namingBuiltInDisplayByRole(builtIn)
            renamed = builtInRename.settingsToSave(loaded: loaded, builtInName: builtIn)
        }
        load(shortcutsFile) { shortcuts = $0 }
        load(rulesFile) { rules = $0 }
        load(screensFile) { screens = $0 }
        applyScreenPreferencesToWorkspaces()
        let message = problems.isEmpty ? nil : problems.joined(separator: ", ")
        if message != configError {
            configError = message
            if let message {
                overlays.showNotice(String(localized: "\(message) has an error. Keeping the last good values."))
            }
        }
        isLoadingConfig = false
        // Saved, so the file stops depending on the language macOS names the built-in display in.
        if let renamed { save(renamed, to: settingsFile) }
    }

    private func save<Value>(_ value: Value, to file: ConfigFile<Value>) {
        do {
            try file.save(value)
        } catch {
            configError = file.url.lastPathComponent
            overlays.showNotice(
                String(localized: "\(file.url.lastPathComponent) has an error. Fix it to save this change."))
        }
    }

    /// Must run before the first scan, so windows aren't taken for new ones.
    private func restoreLayout() {
        guard let saved = try? layoutFile.load(), !saved.entries.isEmpty else { return }
        lastSavedLayout = saved
        workspaceMap.restore(visible: saved.visible, homes: saved.homes)
        saved.entries.forEach { hydrate($0.key) }
        state.restore(saved, owners: Self.windowOwners())
    }

    /// Every window that exists, on any Space, with its app, named the way scans name it.
    private static func windowOwners() -> [WindowID: String] {
        guard let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var owners: [WindowID: String] = [:]
        for entry in list {
            guard let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            else { continue }
            owners[id] = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid.\(pid)"
        }
        return owners
    }

    /// Tells the command line and other tools how workspaces stand, when that has changed.
    private func publishWorkspaces(displays: [DisplayInfo]) {
        var appsByNumber: [Int: [String]] = [:]
        for (key, workspace) in state.workspaces
        where displays.contains(where: { $0.uuid == key.display })
            && key.space == spaces.activeSpace(ofDisplay: key.display) {
            let ids = workspace.tiles.flatMap(\.windows) + workspace.overflow
            appsByNumber[key.virtual, default: []] += ids.compactMap(appName)
        }
        let focusedKey = state.focused.flatMap { state.key(of: $0) }.flatMap { isShown($0) ? $0 : nil }
        // The scratchpad has no number: over a workspace, that one is still the current one.
        let current = emptyFocus.display.map(workspaceMap.number(on:))
            ?? (focusedKey.map { visibleKey($0.display) } ?? pointerKey())?.virtual
        let report = WorkspaceReport.build(
            map: workspaceMap,
            displays: WorkspaceReport.monitorOrder(screens: displays.map(\.uuid), managed: spaces.displayOrder()),
            focused: current, appsByNumber: appsByNumber)
        guard report != lastPublishedReport else { return }
        lastPublishedReport = report
        if let data = try? JSONEncoder().encode(report) {
            let url = TerrazzoCommandLine.reportURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
        runWorkspaceHook(focused: report.focused)
    }

    private func appName(_ id: WindowID) -> String? {
        if let record = ax.record(id) { return record.appName }
        guard let bundle = state.apps[id] else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.localizedName ?? bundle
    }

    private func runWorkspaceHook(focused: Int?) {
        let arguments = TerrazzoCommand.hookArguments(settings.onWorkspaceChange, focused: focused)
        guard let program = arguments.first else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = Array(arguments.dropFirst())
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private func scheduleLayoutSave() {
        guard !layoutSaveScheduled else { return }
        layoutSaveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.layoutSaveScheduled = false
            self?.saveLayoutNow()
        }
    }

    func saveLayoutNow() {
        let saved = state.savedLayout(map: workspaceMap)
        guard saved != lastSavedLayout else { return }
        // This file belongs to the app, so a damaged one is simply replaced.
        if (try? layoutFile.load()) == nil { try? FileManager.default.removeItem(at: layoutFile.url) }
        guard (try? layoutFile.save(saved)) != nil else { return }
        lastSavedLayout = saved
    }

    private func saveScreenPreferences(_ key: WorkspaceKey) {
        guard let workspace = state.workspaces[key] else { return }
        screens.set(
            ScreenPreferences(
                kind: workspace.kind, count: workspace.count, columnWidth: workspace.columnWidth,
                overrides: workspace.overrides),
            for: key)
        save(screens, to: screensFile)
    }

    private func hydrate(_ key: WorkspaceKey) {
        guard state.workspaces[key] == nil else { return }
        state.workspaces[key] = storedWorkspace(key)
    }

    /// A workspace not set up yet, with the choices saved for it.
    private func storedWorkspace(_ key: WorkspaceKey) -> Workspace {
        var workspace = Workspace()
        if let stored = screens.preferences(for: key) {
            workspace.kind = stored.kind
            workspace.count = stored.count
            workspace.columnWidth = stored.columnWidth
            workspace.overrides = stored.overrides
        }
        return workspace
    }

    private func applyScreenPreferencesToWorkspaces() {
        var changed = false
        for key in state.workspaces.keys {
            guard let stored = screens.ownPreferences(for: key), var workspace = state.workspaces[key] else {
                continue
            }
            if workspace.kind != stored.kind || workspace.count != stored.count
                || workspace.columnWidth != stored.columnWidth || workspace.overrides != stored.overrides {
                workspace.kind = stored.kind
                workspace.count = stored.count
                workspace.columnWidth = stored.columnWidth
                workspace.overrides = stored.overrides
                state.workspaces[key] = workspace
                changed = true
            }
        }
        if changed {
            state.refreshLimits(context: context())
            scheduleRefresh(pid: nil)
        }
    }

    private func settingsChanged(from old: AppSettings) {
        if old.appearance != settings.appearance { applyAppearance() }
        if old.openAtLogin != settings.openAtLogin { applyLoginItem() }
        settings.applyUpdatePreference(changedFrom: old, to: updater)
        if old.hoverFocus != settings.hoverFocus { hoverFocus.update(enabled: settings.hoverFocus && isOperating) }
        if let language = settings.language, language != old.language {
            UserDefaults.standard.set([language], forKey: "AppleLanguages")
        } else if settings.language == nil, old.language != nil {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
        if old.tilingEnabled != settings.tilingEnabled || old.setupFinished != settings.setupFinished {
            operatingChanged()
            return
        }
        state.refreshLimits(context: context())
        if isOperating { scheduleRefresh(pid: nil) }
    }

    private func applyAppearance() {
        switch settings.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func applyLoginItem() {
        guard settings.setupFinished,
            let change = LoginItemChange.needed(
                openAtLogin: settings.openAtLogin, status: SMAppService.mainApp.status)
        else { return }
        do {
            switch change {
            case .register: try SMAppService.mainApp.register()
            case .unregister: try SMAppService.mainApp.unregister()
            }
        } catch {
            overlays.showNotice(String(localized: "Could not change the Open at login setting."))
        }
    }

    // MARK: Refresh

    func scheduleRefresh(pid: pid_t?) {
        if let pid { pendingPids.insert(pid) } else { pendingAll = true }
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refreshNow()
        }
    }

    /// A closing window can still be listed when its notification arrives, so look again shortly after.
    private func windowsChanged(pid: pid_t) {
        scheduleRefresh(pid: pid)
        guard followUps.insert(pid).inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.followUps.remove(pid)
            self?.scheduleRefresh(pid: pid)
        }
    }

    private func refreshNow() {
        // A locked session reports no windows at all; believing it would forget the whole layout.
        guard isOperating, !dragTracker.isActive, !SystemState.isSessionLocked else { return }
        let all = pendingAll
        let pids = pendingPids
        pendingAll = false
        pendingPids = []
        // A drag that ends as this pass starts schedules another, whose work this one already did. With nothing
        // to look at, that one would take every window for closed.
        guard all || !pids.isEmpty else { return }

        var records: [WindowRecord] = []
        if all {
            records = ax.scan(pid: nil)
        } else {
            for pid in pids { records = ax.scan(pid: pid) }
        }

        let displays = Displays.current()
        syncWorkspaces()
        let focused = ax.focusedWindow()
        let previous = state.focused
        let previousKey = previous.flatMap { state.key(of: $0) }
        followFocusToWorkspace(focused)
        var context = context(displays: displays)
        context.screens.forEach { hydrate($0.key) }
        for key in state.workspaces.keys where state.workspaces[key]?.cleanSet != nil {
            if !displays.contains(where: { $0.uuid == key.display }) { state.workspaces[key]?.cleanSet = nil }
        }

        let excluded = Set(rules.excluded)
        let showing = Set(context.screens.map(\.key))
        let emptyWorkspace = emptyFocus.display.map(visibleKey)
        let frontmostApp = focusedOtherApp()
        let inSight = records.filter { !$0.isMinimized }
        arrivals.listed(Set(inSight.map(\.id)), at: Date())
        if let key = scratchpad?.key {
            state.followFloatingTabs(
                on: key,
                among: inSight.map { ObservedWindow(id: $0.id, app: $0.bundleID, key: key, frame: $0.frame) },
                arrivals: arrivals.recent(at: Date()))
        }
        var windows: [ObservedWindow] = []
        for record in records
        where !record.isMinimized
            && (record.isTileable && !excluded.contains(record.bundleID) || state.isFloatingInScratchpad(record.id)) {
            if isParked(record.id, displays: displays) { continue }
            guard
                var key = VirtualWorkspaces.observedKey(
                    located: key(for: record, displays: displays), stored: state.key(of: record.id),
                    // A window sliding along a strip can be off every display for a moment, like a parked one.
                    isParked: hiddenWindows.contains(record.id) || slides[record.id] != nil, showing: showing)
            else { continue }
            // Never seen before: a window restored from the Dock keeps its app and returns where it was.
            if state.apps[record.id] == nil, !state.userFloats.contains(record.id) {
                key = working.destination(
                    ofWindow: record.id, from: record.bundleID, frontmostApp: frontmostApp, landedOn: key,
                    emptyWorkspace: emptyWorkspace, showing: showing)
            }
            working.saw(record.id)
            windows.append(ObservedWindow(id: record.id, app: record.bundleID, key: key, frame: record.frame))
        }
        // Order is opening order: window numbers grow as windows are created.
        windows.sort { $0.id < $1.id }

        if let focused {
            recentWindows.removeAll { $0 == focused }
            recentWindows.insert(focused, at: 0)
        }
        let snapshot = Snapshot(
            windows: windows, minimized: records.filter(\.isMinimized).map(\.id), focused: focused,
            focusedApp: focusedOtherApp(), existing: Self.existingWindows())
        show(state.reconcile(snapshot, context: context))
        if let previous, let previousKey, state.key(of: previous) == nil, !snapshot.minimized.contains(previous) {
            closedFocus.closed(on: previousKey.display, at: Date())
        }
        if let id = state.focused, let key = state.key(of: id), showing.contains(key), let app = state.apps[id] {
            working.focused(app, on: key)
        }
        emptyFocus.focusObserved(
            window: focused, isShown: focused.flatMap { state.key(of: $0) }.map(isShown) ?? false)
        // Where focus is, or where it was just sent.
        var landed = focused
        if hideScratchpadIfLeft(focused) {
            context = self.context(displays: displays)
            landed = state.focused
        }
        apply(context: context)
        movePointerIfFocusMoved(landed, displays: displays)
        restoreCoveredStacks(context: context)
        if let display = pendingShownFocus {
            pendingShownFocus = nil
            focusShowingWindow(on: frontKey(display))
        } else {
            refocusAfterClose(landed, showing: showing)
        }
    }

    /// Quitting an app or closing its last window leaves focus wherever macOS puts it, often nowhere on
    /// this workspace. The window that takes the closed one's place gets it instead.
    private func refocusAfterClose(_ focused: WindowID?, showing: Set<WorkspaceKey>) {
        // A dialog, a floating window or another app's window that is in view is a fine place for focus.
        // The Overview keeps keyboard focus while a window is closed from it.
        guard !overview.isOpen else { return }
        // After a window of the scratchpad closes, macOS often picks one behind it.
        let inFront = scratchpad.map { [$0.key] } ?? showing
        let focusIsShown = focused.map { id in state.key(of: id).map(inFront.contains) ?? true } ?? false
        guard let display = closedFocus.displayToRefocus(focusIsShown: focusIsShown, at: Date()) else { return }
        let key = frontKey(display)
        guard state.windowToFocus(on: key) != nil else { return }
        focusShowingWindow(on: key)
    }

    private func focusedOtherApp() -> String? {
        let app = NSWorkspace.shared.frontmostApplication
        return app?.processIdentifier == getpid() ? nil : app?.bundleIdentifier
    }

    /// Runs on every change of app or window: moving between windows of one app can also bring all
    /// of its windows forward.
    private func restoreCoveredStacks(context: TilingContext) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        guard pid != lastActiveApp || state.focused != lastCheckedFocus else { return }
        lastActiveApp = pid
        lastCheckedFocus = state.focused
        let name = app.bundleIdentifier ?? "pid.\(pid)"
        raiseCoveredStacks(appName: name, context: context)
        // The app may still be bringing its windows forward, and some apps take their time.
        for delay in [0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isOperating, self.lastActiveApp == pid else { return }
                self.raiseCoveredStacks(appName: name, context: self.context())
            }
        }
    }

    private func raiseCoveredStacks(appName: String, context: TilingContext) {
        let covered = state.showingWindowsCovered(byApp: appName, on: context.screens.map(\.key))
        if !covered.isEmpty {
            covered.forEach(ax.raise)
            // Raising can take the keyboard within an app, so the focused window goes last.
            if let focused = state.focused { ax.raise(focused) }
        }
        if keepScratchpadOnTop(context: context) { updateOverlays(context: context) }
    }

    /// Window numbers on every Space, hidden or not. Uses numbers only.
    private static func existingWindows() -> Set<WindowID>? {
        guard let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        return Set(list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    private func key(for record: WindowRecord, displays: [DisplayInfo]) -> WorkspaceKey? {
        guard let display = Displays.display(for: record.frame, in: displays) else { return nil }
        let active = spaces.activeSpace(ofDisplay: display.uuid)
        let windowSpaces = spaces.spaces(ofWindow: record.id)
        if !windowSpaces.isEmpty, active != 0, !windowSpaces.contains(active) { return nil }
        return WorkspaceKey(display: display.uuid, space: active, virtual: workspaceMap.number(on: display.uuid))
    }

    private func visibleKey(_ display: String) -> WorkspaceKey {
        WorkspaceKey(
            display: display, space: spaces.activeSpace(ofDisplay: display),
            virtual: workspaceMap.number(on: display))
    }

    /// The workspace on top on a display: the scratchpad while it is open there.
    private func frontKey(_ display: String) -> WorkspaceKey {
        scratchpad.map(\.key).flatMap { $0.display == display ? $0 : nil } ?? visibleKey(display)
    }

    /// True for windows of a workspace that isn't showing on their current Space and connected display.
    private func isParked(_ id: WindowID, displays: [DisplayInfo]) -> Bool {
        guard let stored = state.key(of: id), displays.contains(where: { $0.uuid == stored.display }) else {
            return false
        }
        return stored.space == spaces.activeSpace(ofDisplay: stored.display) && !isShown(stored)
    }

    func isShown(_ key: WorkspaceKey) -> Bool {
        key.isScratchpad ? key == scratchpad?.key : key.virtual == workspaceMap.number(on: key.display)
    }

    func isParked(_ id: WindowID) -> Bool { hiddenWindows.contains(id) }

    private func syncWorkspaces() {
        let displays = Displays.current()
        var updated = workspaceMap
        updated.setPins(VirtualWorkspaces.resolvePins(settings.workspaceDisplays, displays: displays))
        var occupied: [Int: String] = [:]
        for (key, workspace) in state.workspaces
        where !key.isScratchpad && !workspace.tiles.isEmpty && key.space == spaces.activeSpace(ofDisplay: key.display)
            && displays.contains(where: { $0.uuid == key.display }) {
            // A number can hold windows on two displays for a moment; the one showing it keeps it.
            if occupied[key.virtual] == nil || workspaceMap.display(showing: key.virtual) == key.display {
                occupied[key.virtual] = key.display
            }
        }
        updated.sync(displays: displays.map(\.uuid), occupied: occupied)
        if updated != workspaceMap { workspaceMap = updated }
        bringWorkspacesToPinnedDisplays(displays: displays)
        // Its display is gone, or shows another Space.
        if let session = scratchpad, !isReachable(session.key, displays: displays) {
            hideScratchpad()
            // Another Space brings its own focus. A lost display leaves it on a window that is now out of sight.
            if !displays.contains(where: { $0.uuid == session.key.display }) { rescueFocus(from: session) }
        }
    }

    private func bringWorkspacesToPinnedDisplays(displays: [DisplayInfo]) {
        for key in Array(state.workspaces.keys) {
            guard let pin = workspaceMap.pinnedDisplay(of: key.virtual), pin != key.display,
                displays.contains(where: { $0.uuid == key.display }),
                key.space == spaces.activeSpace(ofDisplay: key.display)
            else { continue }
            let target = WorkspaceKey(display: pin, space: spaces.activeSpace(ofDisplay: pin), virtual: key.virtual)
            state.allWindows(on: key).forEach { hiddenWindows.remove($0) }
            hydrate(target)
            state.mergeWorkspace(from: key, into: target, context: context(displays: displays))
        }
    }

    /// Cmd-Tab, the Dock or a notification can pick a parked window: go to its workspace. Only a change
    /// of focus counts, and not right after a switch, when the old window may still report focus.
    private func followFocusToWorkspace(_ focused: WindowID?) {
        guard let focused, focused != state.focused, Date().timeIntervalSince(lastWorkspaceSwitch) > 0.7,
            emptyFocus.followsFocus(to: focused),
            let key = state.key(of: focused), isParked(focused, displays: Displays.current())
        else { return }
        // Closing a window hands focus to another of the app's windows, which may be parked. The user
        // didn't ask to go there, so stay and give focus to what is showing.
        if let previous = state.focused, let existing = Self.existingWindows(), !existing.contains(previous) {
            pendingShownFocus = key.display
            return
        }
        // Quitting an app can hand focus to a parked window a moment later, once the window is forgotten.
        if closedFocus.isPending(at: Date()) { return }
        if key.isScratchpad {
            openScratchpad(on: pointerKey()?.display ?? key.display, focusing: focused, returningTo: state.focused)
            return
        }
        _ = workspaceMap.show(key.virtual, focusedDisplay: key.display, isEmpty: false)
    }

    // MARK: Workspaces

    func isWorkspaceEmpty(_ number: Int) -> Bool {
        !state.workspaces.contains { key, workspace in
            key.virtual == number && (!workspace.tiles.isEmpty || !workspace.overflow.isEmpty)
        }
    }

    func switchToWorkspace(_ number: Int) {
        guard isOperating else { return }
        syncWorkspaces()
        guard let focusedDisplay = activeKey()?.display else { return }
        hideScratchpad()
        let display = workspaceMap.show(number, focusedDisplay: focusedDisplay, isEmpty: isWorkspaceEmpty(number))
        lastWorkspaceSwitch = Date()
        let key = visibleKey(display)
        hydrate(key)
        apply()
        focusShowingWindow(on: key)
    }

    func moveFocusedWindow(toWorkspace number: Int) {
        guard isOperating, let id = shownFocusedWindow(), let source = state.key(of: id) else { return }
        syncWorkspaces()
        guard state.workspaces[source]?.tiles.contains(where: { $0.windows.contains(id) }) == true else { return }
        let display =
            workspaceMap.pinnedDisplay(of: number)
            ?? workspaceMap.display(showing: number)
            ?? (isWorkspaceEmpty(number) ? nil : workspaceMap.home(of: number))
            ?? source.display
        let target = WorkspaceKey(
            display: display, space: spaces.activeSpace(ofDisplay: display), virtual: number)
        guard target != source else { return }
        hydrate(target)
        workspaceMap.adopt(number, on: display)
        lastWorkspaceSwitch = Date()
        _ = state.send(id, to: target, context: context())
        if settings.followMovedWindow {
            showWindow(id)
            movePointer(toWindow: id, displays: Displays.current())
        } else if source.isScratchpad, state.allWindows(on: source).isEmpty {
            closeScratchpad()
        } else {
            apply()
            focusShowingWindow(on: source)
        }
    }

    /// With nothing to focus, keyboard input must not keep going to a parked window.
    private func focusShowingWindow(on key: WorkspaceKey) {
        if let id = state.windowToFocus(on: key) {
            emptyFocus.windowChosen()
            ax.focus(id)
            state.focused = id
            apply()
            movePointer(toWindow: id, displays: Displays.current())
        } else {
            emptyFocus.wentToEmpty(display: key.display, focused: ax.focusedWindow())
            state.focused = nil
            NSApp.activate()
            apply()
            let displays = Displays.current()
            if let display = displays.first(where: { $0.uuid == key.display }),
                let target = PointerPolicy.destination(
                    pointer: Displays.pointerLocation(), window: nil, display: display.frame,
                    rules: settings.movePointer) {
                Displays.movePointer(to: target)
            }
        }
    }

    // MARK: Scratchpad

    func toggleScratchpad() {
        guard isOperating else { return }
        if scratchpad == nil { showScratchpad() } else { closeScratchpad() }
    }

    /// Opens the scratchpad over the workspace in use and focuses the window last used in it, or `chosen`.
    private func showScratchpad(focusing chosen: WindowID? = nil) {
        syncWorkspaces()
        guard let display = activeKey()?.display else { return }
        let previous = ax.focusedWindow()
        guard let id = openScratchpad(on: display, focusing: chosen, returningTo: previous) else {
            overlays.showNotice(String(localized: "The scratchpad is empty."))
            return
        }
        state.focused = id
        apply()
        ax.focus(id)
        movePointer(toWindow: id, displays: Displays.current())
        // Looks again once apps had time to take focus, in case none reports a change after that.
        DispatchQueue.main.asyncAfter(deadline: .now() + ScratchpadSession.arrivalTime) { [weak self] in
            if self?.scratchpad != nil { self?.scheduleRefresh(pid: nil) }
        }
    }

    /// Gathers the windows sent to the scratchpad on every display and marks it open on one; the next pass shows
    /// them. Windows on a Space that isn't showing can't be brought over, so they wait there. Returns the window
    /// to focus, or nil when there is nothing to open.
    @discardableResult
    private func openScratchpad(
        on display: String, focusing chosen: WindowID?, returningTo previous: WindowID?
    ) -> WindowID? {
        let displays = Displays.current()
        let target = scratchpadKey(on: display)
        hydrate(target)
        for key in Array(state.workspaces.keys)
        where key.isScratchpad && key != target && isReachable(key, displays: displays) {
            state.mergeWorkspace(from: key, into: target, context: context(displays: displays))
        }
        let last = scratchpadFocus.flatMap { state.key(of: $0) == target ? $0 : nil }
        guard let id = chosen ?? last ?? state.windowToFocus(on: target) else { return nil }
        scratchpad = ScratchpadSession(key: target, returnWindow: previous, openedAt: Date())
        scratchpadFocus = id
        scratchpadIsOpening = true
        emptyFocus.windowChosen()
        lastWorkspaceSwitch = Date()
        state.show(id)
        return id
    }

    /// Hides the scratchpad and gives focus back to the window that had it.
    private func closeScratchpad() {
        guard let session = scratchpad else { return }
        hideScratchpad()
        returnFocus(from: session)
    }

    private func returnFocus(from session: ScratchpadSession) {
        // The window just hidden may still report focus for a moment.
        lastWorkspaceSwitch = Date()
        guard let id = session.returnWindow, let record = ax.record(id), !record.isMinimized,
            Self.existingWindows()?.contains(id) != false, state.key(of: id).map(isInView) ?? true
        else {
            apply()
            let isConnected = Displays.current().contains { $0.uuid == session.key.display }
            guard let key = isConnected ? visibleKey(session.key.display) : pointerKey() else { return }
            focusShowingWindow(on: key)
            return
        }
        showWindow(id)
        movePointer(toWindow: id, displays: Displays.current())
    }

    /// Marks the scratchpad closed, leaving focus alone. The next pass parks its windows.
    private func hideScratchpad() {
        guard let key = scratchpad?.key else { return }
        if let focused = state.focused, state.key(of: focused) == key { scratchpadFocus = focused }
        if let screen = context().numberedScreens.first(where: { $0.key.display == key.display })?.area {
            for id in state.workspaces[key]?.floating.map(\.id) ?? [] where !hiddenWindows.contains(id) {
                guard let frame = ax.currentFrame(of: id) else { continue }
                state.setFloatingOffset(ScratchpadLayout.offset(of: frame, in: screen), of: id, on: key)
            }
        }
        scratchpad = nil
        scratchpadIsOpening = false
    }

    /// Hides the scratchpad once focus went to a window outside it, or once it has no windows left.
    /// Returns whether it did.
    private func hideScratchpadIfLeft(_ focused: WindowID?) -> Bool {
        guard let key = scratchpad?.key else { return false }
        if state.allWindows(on: key).isEmpty {
            let givesFocusBack = ScratchpadSession.givesFocusBack(
                focused: focused, lastInside: scratchpadFocus,
                isMinimized: focused.flatMap { ax.record($0) }?.isMinimized ?? false,
                inThisApp: overview.isOpen || NSApp.keyWindow != nil)
            if givesFocusBack { closeScratchpad() } else { hideScratchpad() }
            return true
        }
        // Kept as it goes: by the time the scratchpad hides, focus is already elsewhere.
        if let focused, state.key(of: focused) == key { scratchpadFocus = focused }
        // The window that takes a closed one's place is chosen after this pass.
        guard !closedFocus.isPending(at: Date()) else { return false }
        var whereFocusIs = ScratchpadSession.Landing.unclear
        if let focused { whereFocusIs = landing(on: focused, scratchpad: key) }
        guard scratchpad?.hasLeft(whereFocusIs, at: Date()) == true else {
            if scratchpad?.isLosingFocus == true {
                DispatchQueue.main.asyncAfter(deadline: .now() + ScratchpadSession.confirmation) { [weak self] in
                    self?.scheduleRefresh(pid: nil)
                }
            }
            return false
        }
        hideScratchpad()
        return true
    }

    private func landing(on id: WindowID, scratchpad key: WorkspaceKey) -> ScratchpadSession.Landing {
        let untracked = ax.record(id).map { record in
            ScratchpadSession.Untracked(
                isTileable: record.isTileable,
                sharesApp: state.allWindows(on: key).contains { ax.record($0)?.pid == record.pid })
        }
        return ScratchpadSession.landing(on: state.key(of: id), scratchpad: key, untracked: untracked)
    }

    /// A press outside the scratchpad hides it at once, without waiting for focus to follow the click. On the
    /// desktop there is no window to take focus, so it goes back to the one that had it.
    func pointerPressed(at point: CGPoint) {
        guard let key = scratchpad?.key else { return }
        // Resize handles reach a few points outside the window.
        switch topWindow(at: point, tolerance: 6) {
        case .interface:
            return
        case .window(let id, let pid):
            switch landing(on: id, scratchpad: key) {
            case .inside: return
            // A menu-bar app's window, unless it is a popover of an app in the scratchpad.
            case .unclear where state.allWindows(on: key).contains { ax.record($0)?.pid == pid }: return
            case .unclear, .outside: hideScratchpadForPress()
            }
        case .desktop:
            if Displays.display(containing: point, in: Displays.current())?.uuid == key.display {
                closeScratchpad()
            } else {
                hideScratchpadForPress()
            }
        }
    }

    /// The press usually takes focus with it. A ⌘-click or a drag from a window in back doesn't, and typing must
    /// not go on to a window out of sight.
    private func hideScratchpadForPress() {
        guard let session = scratchpad else { return }
        hideScratchpad()
        apply()
        rescueFocus(from: session)
    }

    private func rescueFocus(from session: ScratchpadSession) {
        DispatchQueue.main.asyncAfter(deadline: .now() + ScratchpadSession.arrivalTime) { [weak self] in
            guard let self, isOperating, scratchpad == nil, let id = ax.focusedWindow(),
                state.key(of: id)?.isScratchpad == true
            else { return }
            // Bringing another app forward would disturb a drag.
            if NSEvent.pressedMouseButtons == 0 { returnFocus(from: session) } else { rescueFocus(from: session) }
        }
    }

    /// While the scratchpad is open, resting the pointer on a window behind it doesn't focus that window.
    func hoverCanFocus(_ id: WindowID) -> Bool {
        scratchpad == nil || state.key(of: id) == scratchpad?.key
    }

    /// Sends the focused window to the scratchpad, tiled or floating as it is, and stays in the workspace. In the
    /// scratchpad, brings the window back to the workspace behind it.
    func moveFocusedWindowToScratchpad() {
        guard isOperating, let id = ax.focusedWindow(), let record = ax.record(id), !record.isMinimized else { return }
        syncWorkspaces()
        let source = state.key(of: id)
        // macOS can keep reporting a window that was just parked or left behind on another Space.
        if let source, !isInView(source) { return }
        if let source, source.isScratchpad {
            let target = visibleKey(source.display)
            hydrate(target)
            hideScratchpad()
            state.takeFromScratchpad(id, to: target, context: context())
            // An excluded app's windows float by that rule alone.
            if rules.excluded.contains(record.bundleID) { state.userFloats.remove(id) }
            showWindow(id)
            return
        }
        guard ax.canMove(id), let frame = ax.currentFrame(of: id),
            let display = source?.display ?? Displays.display(for: frame, in: Displays.current())?.uuid,
            let screen = context().numberedScreens.first(where: { $0.key.display == display })?.area
        else {
            overlays.showNotice(String(localized: "This window can't go to the scratchpad."))
            return
        }
        let target = scratchpadKey(on: display)
        hydrate(target)
        state.sendToScratchpad(
            id, app: record.bundleID, on: target, offset: ScratchpadLayout.offset(of: frame, in: screen),
            context: context())
        scratchpadFocus = id
        lastWorkspaceSwitch = Date()
        apply()
        focusShowingWindow(on: visibleKey(display))
    }

    /// Raises the scratchpad's windows if any window behind it is over them. Returns whether it did.
    @discardableResult
    private func keepScratchpadOnTop(context: TilingContext) -> Bool {
        // Focus on its way out must not be fought over.
        guard let scratchpad, !scratchpad.isLosingFocus else { return false }
        let windows = state.windowsInSight(on: scratchpad.key)
        if scratchpadIsOpening {
            scratchpadIsOpening = false
            CleanSpaceOrder.raising(windows, focused: state.focused).forEach(ax.raise)
            return true
        }
        // Dialogs aren't tileable, so those of its own apps stay over it.
        let behind = ax.tileableWindows.subtracting(state.allWindows(on: scratchpad.key))
        let frontToBack = OverlayCenter.windowsFrontToBack()
        guard ScratchpadOrder.isCovered(windows, by: behind, frontToBack: frontToBack) else { return false }
        ScratchpadOrder.raising(windows, focused: state.focused, frontToBack: frontToBack).forEach(ax.raise)
        return true
    }

    private func placeFloating(_ id: WindowID, on key: WorkspaceKey, context: TilingContext) -> Bool {
        guard let size = ax.currentFrame(of: id)?.size,
            let origin = floatingOrigin(of: id, size: size, on: key, context: context)
        else { return false }
        ax.move(id, to: origin)
        return true
    }

    /// Where a window floating in the scratchpad shows, on the display of `key`.
    func floatingOrigin(of id: WindowID, size: CGSize, on key: WorkspaceKey, context: TilingContext) -> CGPoint? {
        guard let floating = state.workspaces[key]?.floating.first(where: { $0.id == id }),
            let screen = context.numberedScreens.first(where: { $0.key.display == key.display })?.area
        else { return nil }
        return ScratchpadLayout.origin(of: size, offset: floating.offset, in: screen)
    }

    private func scratchpadKey(on display: String) -> WorkspaceKey {
        .scratchpad(on: display, space: spaces.activeSpace(ofDisplay: display))
    }

    /// On a connected display that shows its Space, so its windows can be moved.
    private func isReachable(_ key: WorkspaceKey, displays: [DisplayInfo]) -> Bool {
        displays.contains { $0.uuid == key.display } && key.space == spaces.activeSpace(ofDisplay: key.display)
    }

    // MARK: Parking

    /// Parked windows the plan won't place: floats of a full workspace, windows behind Clean Space, and
    /// windows no longer tiled at all, such as an app just excluded.
    private func bringBackWindowsWithoutAPlace(context: TilingContext, except parked: Set<WindowID>) {
        for screen in context.screens {
            for id in state.allWindows(on: screen.key) where !parked.contains(id) && hiddenWindows.remove(id) != nil {
                if state.isFloatingInScratchpad(id) {
                    // Still parked if its app didn't answer: its corner must not pass for the place it was left in.
                    if !placeFloating(id, on: screen.key, context: context) { hiddenWindows.insert(id) }
                } else {
                    center(id, context: context)
                }
            }
        }
        let released = hiddenWindows.filter { state.key(of: $0) == nil }
        guard !released.isEmpty else { return }
        let displays = Displays.current()
        for id in released {
            hiddenWindows.remove(id)
            guard let frame = ax.currentFrame(of: id),
                let display = Displays.display(containing: frame.origin, in: displays)
            else { continue }
            let area = display.visibleFrame
            ax.move(id, to: CGPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2))
        }
    }

    /// Scrolling-layout columns off screen wait where windows of hidden workspaces do, and stay in their
    /// workspace: the corner keeps them on their own display.
    private func parkOffScreenColumns(_ ids: [WindowID]) {
        guard !ids.isEmpty else { return }
        let displays = Displays.current()
        for id in ids where !hiddenWindows.contains(id) {
            guard let key = state.key(of: id), let display = displays.first(where: { $0.uuid == key.display }),
                let frame = ax.currentFrame(of: id)
            else { continue }
            let others = displays.filter { $0.uuid != display.uuid }.map(\.frame)
            ax.move(
                id, to: VirtualWorkspaces.hiddenOrigin(display: display.frame, others: others, windowSize: frame.size))
            hiddenWindows.insert(id)
            lastApplied[id] = nil
        }
    }

    private func hideWindowsOfOtherWorkspaces(context: TilingContext) {
        let displays = Displays.current()
        for (key, workspace) in state.workspaces where !isShown(key) {
            guard let display = displays.first(where: { $0.uuid == key.display }),
                key.space == spaces.activeSpace(ofDisplay: key.display)
            else { continue }
            let others = displays.filter { $0.uuid != display.uuid }.map(\.frame)
            // The scratchpad can hold floating windows alone.
            for id in state.allWindows(on: key)
            where !hiddenWindows.contains(id) && (key.isScratchpad || !workspace.tiles.isEmpty) {
                guard let frame = ax.currentFrame(of: id) else { continue }
                ax.move(
                    id,
                    to: VirtualWorkspaces.hiddenOrigin(display: display.frame, others: others, windowSize: frame.size))
                hiddenWindows.insert(id)
                lastApplied[id] = nil
            }
        }
    }

    /// Follows focus to another window, or the same window to another monitor. Focus already standing
    /// when the app starts doesn't count, and neither does a window just parked.
    private func movePointerIfFocusMoved(_ focused: WindowID?, displays: [DisplayInfo]) {
        guard let focused, !(state.key(of: focused).map { !isShown($0) } ?? false),
            let frame = ax.currentFrame(of: focused), let display = Displays.display(for: frame, in: displays)
        else { return }
        guard let last = pointerFollowed else {
            pointerFollowed = (focused, display.uuid)
            return
        }
        guard last.window != focused || last.display != display.uuid else { return }
        movePointer(toWindow: focused, displays: displays)
    }

    private func movePointer(toWindow id: WindowID, displays: [DisplayInfo]) {
        guard let frame = ax.currentFrame(of: id), let display = Displays.display(for: frame, in: displays) else {
            return
        }
        pointerFollowed = (id, display.uuid)
        // Never pull the pointer away in the middle of a drag.
        guard NSEvent.pressedMouseButtons == 0,
            let target = PointerPolicy.destination(
                pointer: Displays.pointerLocation(), window: frame, display: display.frame,
                rules: settings.movePointer)
        else { return }
        Displays.movePointer(to: target)
    }

    /// Puts parked windows back on screen, for when this app stops managing them.
    func revealHiddenWindows() {
        let displays = Displays.current()
        // Peeking columns hang mostly off screen.
        hiddenWindows.formUnion(state.peekingWindows(context: context(displays: displays)))
        // A window caught sliding along a strip may be off every display, out of reach like a parked one.
        for id in slides.keys {
            guard let frame = ax.currentFrame(of: id),
                !displays.contains(where: { $0.frame.intersects(frame) })
            else { continue }
            hiddenWindows.insert(id)
        }
        slides = [:]
        for (index, id) in hiddenWindows.sorted().enumerated() {
            let home = state.key(of: id).flatMap { key in displays.first { $0.uuid == key.display } } ?? displays.first
            guard let home else { continue }
            let offset = CGFloat(index % 8) * 32
            ax.move(id, to: CGPoint(x: home.visibleFrame.minX + 40 + offset, y: home.visibleFrame.minY + 40 + offset))
        }
        hiddenWindows = []
    }

    func context(displays: [DisplayInfo] = Displays.current()) -> TilingContext {
        var policy = TilingPolicy(
            gap: CGFloat(settings.gap), whenFull: settings.whenFull, movingIntoFull: settings.movingIntoFull)
        policy.kind = settings.layout ?? .grid
        policy.kindIsChosen = settings.layout != nil
        policy.count = settings.windowsPerScreen
        policy.main = settings.mainSize
        policy.resizeStep = settings.resolvedResizeStep
        policy.peekWidth = settings.resolvedPeekWidth
        policy.columnWidth = settings.scrollingColumnWidth
        let learned = rules.learnedMinimums
        let screens = displays.map { display -> ScreenGeometry in
            let edges = settings.screenEdgesByDisplay[display.uuid] ?? settings.screenEdges
            let area = CGRect(
                x: display.visibleFrame.minX + edges.left, y: display.visibleFrame.minY + edges.top,
                width: display.visibleFrame.width - edges.left - edges.right,
                height: display.visibleFrame.height - edges.top - edges.bottom)
            let others = displays.filter { $0.uuid != display.uuid }.map(\.frame)
            return ScreenGeometry(
                key: visibleKey(display.uuid),
                area: area,
                peek: settings.columnsOffScreen == .peek
                    ? ScrollingStrip.peekSides(display: display.frame, others: others) : [])
        }
        var context = TilingContext(screens: screens, policy: policy, minimumSize: { learned[$0] ?? .zero })
        if let scratchpad { context.open(scratchpad.key) }
        return context
    }

    /// Puts every window where the plan says. Returns how many actually had to move.
    @discardableResult
    /// With `bordersFirst`, borders and bars go to the planned frames before the windows are asked to move, so
    /// they keep up while the user drags. Windows that refused their last frame keep their borders until the
    /// pass places them, and the pass corrects any border whose window refuses.
    func apply(context: TilingContext? = nil, depth: Int = 0, bordersFirst: Bool = false) -> Int {
        guard isOperating else { return 0 }
        let context = context ?? self.context()
        let plan = state.plan(context: context)
        var moved = startSlides(context: context)
        if bordersFirst {
            let refused = lastApplied.filter { !Self.close($0.value.requested, $0.value.accepted) }.keys
            let skipped = Set(slides.keys).union(refused)
            overlays.follow(plan.leadingFrames(except: skipped), highlight: settings.highlight)
        }
        var learnedNewMinimum = false

        for placement in plan.placements {
            // A sliding window gets there a step at a time.
            if slides[placement.id] != nil { continue }
            guard let live = ax.currentFrame(of: placement.id) else { continue }
            if Self.close(live, placement.frame) {
                refusals.forget(placement.id)
                continue
            }
            if let last = lastApplied[placement.id], last.requested == placement.frame,
                Self.close(live, last.accepted) {
                continue  // The app already refused this exact frame.
            }
            // An app too busy to report the new frame counts as not having moved yet. Nothing is remembered
            // as refused, so the next pass asks again.
            let readBack = ax.setFrame(placement.id, to: placement.frame)
            let accepted = readBack ?? live
            if readBack != nil { lastApplied[placement.id] = (placement.frame, accepted) }
            moved += 1
            if learnMinimum(
                id: placement.id, requested: placement.frame, accepted: accepted, previous: live, context: context)
            {
                learnedNewMinimum = true
            }
        }

        for id in plan.centered { center(id, context: context) }
        for placement in plan.placements { hiddenWindows.remove(placement.id) }
        bringBackWindowsWithoutAPlace(context: context, except: Set(plan.parked))
        // A column sliding off screen is parked when it gets there.
        parkOffScreenColumns(plan.parked.filter { slides[$0] == nil })
        hideWindowsOfOtherWorkspaces(context: context)

        let showing = Set(plan.showing)
        let newlyShowing = plan.showing.filter { !lastShowing.contains($0) }
        newlyShowing.forEach(ax.raise)
        lastShowing = showing
        let zoomedWindows = context.frontScreens.compactMap { state.workspaces[$0.key]?.zoomed }
        zoomedWindows.forEach(ax.raise)
        let shownFocus = state.focused.flatMap { showing.contains($0) ? $0 : nil }
        let othersRaised =
            !plan.centered.isEmpty || !newlyShowing.isEmpty || zoomedWindows.contains { $0 != shownFocus }
        if focusRaise.shouldRaise(focused: shownFocus, othersRaised: othersRaised), let shownFocus {
            ax.raise(shownFocus)
        }
        keepScratchpadOnTop(context: context)

        if learnedNewMinimum, depth < 2 {
            state.refreshLimits(context: context)
            return moved + apply(context: context, depth: depth + 1)
        }
        updateOverlays(context: context)
        updateLayoutHotKeys(context: context)
        revision &+= 1
        scheduleLayoutSave()
        publishWorkspaces(displays: Displays.current())
        return moved
    }

    // MARK: Sliding

    /// Starts sliding the scrolling-layout windows that moved along their strip since the last pass, and
    /// stops slides whose window is now going somewhere else. Returns how many began.
    private func startSlides(context: TilingContext) -> Int {
        var next: [WindowID: CGRect] = [:]
        for screen in context.screens {
            next.merge(state.stripFrames(on: screen.key, context: context)) { $1 }
        }
        let previous = lastStripFrames
        lastStripFrames = next
        // A window going anywhere else is placed at once, by the pass.
        slides = slides.filter { next[$0.key] == $0.value.slide.to }
        guard settings.animateScrolling, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            slides = [:]
            return 0
        }

        let displays = Displays.current()
        let now = ContinuousClock.now
        var started = 0
        for screen in context.screens {
            guard let display = displays.first(where: { $0.uuid == screen.key.display }) else { continue }
            // Only windows whose place on the strip changed; those already sliding there carry on.
            let moving = state.stripFrames(on: screen.key, context: context).filter { id, frame in
                previous[id] != frame && slides[id]?.slide.to != frame
            }
            guard !moving.isEmpty else { continue }
            var live: [WindowID: CGRect] = [:]
            for id in moving.keys where !hiddenWindows.contains(id) { live[id] = ax.currentFrame(of: id) }
            let others = displays.filter { $0.uuid != display.uuid }.map(\.frame)
            let found = StripSlides.slides(
                previous: previous, next: moving, live: live, display: display.frame,
                freeSides: ScrollingStrip.peekSides(display: display.frame, others: others))
            for (id, slide) in found {
                slides[id] = SlideInProgress(slide, start: now)
                started += 1
            }
        }
        if !slides.isEmpty { runSlides() }
        return started
    }

    /// Where a sliding window was last sent, so its border and bar stay with it and never run ahead.
    private func slidingFrame(of id: WindowID) -> CGRect? {
        slides[id]?.shown
    }

    /// Moves every sliding window a step about every frame until all have arrived, then lets a pass settle
    /// them: it parks columns that slid off screen and fixes any window that didn't keep up.
    private func runSlides() {
        guard slideTask == nil else { return }
        slideTask = Task { [weak self] in
            while let self, isOperating, slides.values.contains(where: { !$0.arrived }) {
                let stepStart = ContinuousClock.now
                var steps: [WindowID: CGRect] = [:]
                for id in slides.keys where slides[id]?.arrived == false {
                    steps[id] = slides[id]?.step(at: stepStart)
                }
                // Borders and bars move first: the window moves are slow calls, and a border sent after them
                // trails behind.
                overlays.follow(steps, highlight: settings.highlight)
                for (id, frame) in steps { ax.slide(id, to: frame.origin) }
                // Apps too slow to keep up would stutter: everything goes straight to its end instead.
                if ContinuousClock.now - stepStart > .milliseconds(50) {
                    var ends: [WindowID: CGRect] = [:]
                    for id in slides.keys where slides[id]?.arrived == false { ends[id] = slides[id]?.finish() }
                    overlays.follow(ends, highlight: settings.highlight)
                    for (id, frame) in ends { ax.slide(id, to: frame.origin) }
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard let self else { return }
            slides = [:]
            slideTask = nil
            apply()
        }
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1.5 && abs(a.minY - b.minY) < 1.5 && abs(a.width - b.width) < 1.5
            && abs(a.height - b.height) < 1.5
    }

    /// Records a size the app really refuses to go below.
    private func learnMinimum(
        id: WindowID, requested: CGRect, accepted: CGRect, previous: CGRect, context: TilingContext
    ) -> Bool {
        guard let app = state.apps[id], NSEvent.pressedMouseButtons == 0,
            let key = state.key(of: id), let area = state.area(of: key, context: context)
        else { return false }
        switch refusals.note(
            id: id, requested: requested, accepted: accepted, previous: previous, area: area, now: Date())
        {
        case .none:
            return false
        case .checkAgain(let delay):
            lastApplied[id] = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.scheduleRefresh(pid: nil)
            }
            return false
        case .learn(let size):
            let current = rules.learnedMinimums[app] ?? .zero
            let updated = CGSize(width: max(current.width, size.width), height: max(current.height, size.height))
            guard updated != current else { return false }
            rules.learnedMinimums[app] = updated
            return true
        }
    }

    private func center(_ id: WindowID, context: TilingContext) {
        guard let frame = ax.currentFrame(of: id), let key = state.key(of: id),
            let area = state.area(of: key, context: context)
        else { return }
        ax.move(id, to: CGPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2))
        ax.raise(id)
    }

    private func updateOverlays(context: TilingContext) {
        overlays.update(
            OverlayModel(
                settings: settings, state: state, context: context, focused: state.focused, noPeekOn: noPeekOn,
                frontFrames: { [ax] id in ax.record(id)?.frame },
                slidingFrame: { [weak self] id in self?.slidingFrame(of: id) }),
            controller: self)
    }

    // MARK: Notices

    func show(_ notices: [Notice]) {
        for notice in notices {
            switch notice {
            case .stacked:
                guard !settings.stackNoticeShown else { continue }
                settings.stackNoticeShown = true
                overlays.showNotice(String(localized: "This screen is full, so the window joined this tile's stack."))
            case .spaceFull:
                overlays.showNotice(String(localized: "This Space is full"))
            case .maximumSize:
                overlays.showNotice(String(localized: "Maximum size reached"))
                NSSound.beep()
            case .minimumSize:
                overlays.showNotice(String(localized: "Minimum size reached"))
                NSSound.beep()
            case .doesNotFit(let app):
                let name = NSWorkspace.shared.runningApplications
                    .first { $0.bundleIdentifier == app }?.localizedName ?? app
                overlays.showNotice(String(localized: "There isn't enough room for \(name) on that screen."))
            }
        }
    }

    // MARK: Shortcuts

    enum SettingsTab: Hashable {
        case general, layout, displays, highlight, keyboard, apps, about
    }

    func perform(_ action: ShortcutAction) {
        guard isOperating else { return }
        if action == .tabView || action == .tabViewBackward {
            tabView.pressed(backward: action == .tabViewBackward)
            return
        }
        if action == .overview {
            overview.toggle()
            return
        }
        if action == .scratchpad {
            toggleScratchpad()
            return
        }
        if action == .moveToScratchpad {
            moveFocusedWindowToScratchpad()
            return
        }
        if let number = action.workspaceNumber {
            switchToWorkspace(number)
            return
        }
        if let number = action.moveWorkspaceNumber {
            moveFocusedWindow(toWorkspace: number)
            return
        }
        if let direction = action.resizeDirection {
            guard let id = shownFocusedWindow(), let key = state.key(of: id) else { return }
            show(state.resizeOrMoveAcrossColumns(id, direction: direction, context: context()))
            saveScreenPreferences(key)
            apply()
            return
        }
        if let direction = action.focusDirection {
            // Tab View uses the same keys to move its selection while it is open.
            if tabView.isOpen {
                tabView.moveSelection(direction)
            } else if let id = shownFocusedWindow(),
                let target = state.focusTarget(from: id, direction: direction, context: context()) {
                showWindow(target)
            }
            return
        }
        let context = context()
        if let count = action.tileCount {
            guard let key = activeKey() else { return }
            setCount(count, on: key)
            return
        }
        switch action {
        case .noPeek:
            toggleNoPeek()
            return
        case .cleanSpace:
            toggleCleanSpace()
            return
        case .retile:
            retile()
            return
        case .cycleLayout:
            guard let key = activeKey() else { return }
            cycleLayout(on: key)
            return
        case .resetSizes:
            guard let key = activeKey() else { return }
            resetSizes(on: key)
            return
        case .float, .alwaysFloat:
            floatCommand(always: action == .alwaysFloat)
            return
        default:
            break
        }

        // Everything else acts on a tiled window only.
        guard let id = shownFocusedWindow() else { return }
        switch action {
        case .swapLeft: show(state.swapOrMoveColumn(id, direction: .left, context: context))
        case .swapRight: show(state.swapOrMoveColumn(id, direction: .right, context: context))
        case .swapUp: show(state.swapOrMoveColumn(id, direction: .up, context: context))
        case .swapDown: show(state.swapOrMoveColumn(id, direction: .down, context: context))
        case .makePrimary: state.makePrimary(id, context: context)
        case .nextWindow, .previousWindow:
            if let next = state.adjacentWindow(to: id, forward: action == .nextWindow) { ax.focus(next) }
            return
        case .nextInTile, .previousInTile:
            if let next = state.cycleStack(of: id, forward: action == .nextInTile) {
                ax.focus(next)
                state.focused = next
            }
        case .bigger, .smaller:
            show(state.step(id, grow: action == .bigger, context: context))
            if let key = state.key(of: id) { saveScreenPreferences(key) }
        case .focus: state.toggleZoom(id, context: context)
        case .consumeOrExpelLeft: state.consumeOrExpel(id, direction: .left, context: context)
        case .consumeOrExpelRight: state.consumeOrExpel(id, direction: .right, context: context)
        case .moveColumnLeft: state.moveColumn(of: id, direction: .left, context: context)
        case .moveColumnRight: state.moveColumn(of: id, direction: .right, context: context)
        case .cycleColumnWidth: state.cycleWidth(of: id, context: context)
        case .fullWidthColumn: state.toggleFullWidth(of: id, context: context)
        case .toggleSplit: state.toggleSplit(of: id, context: context)
        case .swapSplit: state.swapSplit(of: id, context: context)
        default: return
        }
        apply(context: context)
        for key in Set(context.screens.map(\.key)) { persistCount(key) }
    }

    private func persistCount(_ key: WorkspaceKey) {
        guard let workspace = state.workspaces[key] else { return }
        let stored = screens.ownPreferences(for: key)
        if stored?.count != workspace.count || stored?.kind != workspace.kind { saveScreenPreferences(key) }
    }

    private func floatCommand(always: Bool) {
        guard let id = ax.focusedWindow(), let record = ax.record(id) else { return }
        // macOS can keep reporting a window that was just parked or left behind on another Space.
        if let key = state.key(of: id), !isInView(key) { return }
        if always {
            if !rules.excluded.contains(record.bundleID) { rules.excluded.append(record.bundleID) }
            return
        }
        guard record.isTileable, !rules.excluded.contains(record.bundleID) else { return }
        state.toggleFloat(id, context: context())
        scheduleRefresh(pid: nil)
    }

    func retile() {
        lastApplied = [:]
        let moved = apply()
        overlays.showNotice(
            moved == 0
                ? String(localized: "Everything was already in place.")
                : String(localized: "Put \(moved) windows back in place."))
    }

    func setCount(_ count: Int, on key: WorkspaceKey) {
        hydrate(key)
        show(state.setCount(count, on: key, context: context()))
        saveScreenPreferences(key)
        apply()
    }

    func setColumnWidth(_ width: ScrollingColumnWidth, on key: WorkspaceKey) {
        hydrate(key)
        state.setColumnWidth(width, on: key, context: context())
        saveScreenPreferences(key)
        apply()
    }

    func setKind(_ kind: LayoutKind, on key: WorkspaceKey) {
        hydrate(key)
        state.setKind(kind, on: key, context: context())
        saveScreenPreferences(key)
        apply()
    }

    /// Switches a workspace to the next layout and says which one it is now.
    func cycleLayout(on key: WorkspaceKey) {
        hydrate(key)
        let kind = state.cycleLayout(on: key, context: context())
        saveScreenPreferences(key)
        apply()
        overlays.showNotice(kind.name, large: true)
    }

    func resetSizes(on key: WorkspaceKey) {
        state.resetSizes(on: key)
        saveScreenPreferences(key)
        apply()
    }

    func toggleNoPeek() {
        noPeekOn.toggle()
        apply()
    }

    func toggleCleanSpace(on chosen: WorkspaceKey? = nil) {
        guard let key = chosen ?? activeKey(), !key.isScratchpad else { return }
        hydrate(key)
        state.toggleClean(on: key, active: ax.focusedWindow().flatMap { state.key(of: $0) == key ? $0 : nil })
        lastApplied = [:]
        apply()
    }

    private func endCleanSpaces() {
        guard hasCleanSpace else { return }
        state.endClean()
        apply()
    }

    func toggleTile(for bundleID: String) {
        if rules.excluded.contains(bundleID) {
            rules.excluded.removeAll { $0 == bundleID }
        } else {
            rules.excluded.append(bundleID)
        }
    }

    // MARK: Lookups

    /// The focused window, unless it is untracked, parked, or on a Space that isn't showing: after switching
    /// to an empty workspace or desktop, macOS can keep reporting the window that was just hidden.
    func shownFocusedWindow() -> WindowID? {
        guard let id = ax.focusedWindow(), let key = state.key(of: id), isInView(key) else { return nil }
        return id
    }

    /// Showing, on the Space its display shows.
    private func isInView(_ key: WorkspaceKey) -> Bool {
        key == visibleKey(key.display) || key == scratchpad?.key
    }

    func activeKey() -> WorkspaceKey? {
        if let display = emptyFocus.display { return visibleKey(display) }
        if let id = shownFocusedWindow(), let key = state.key(of: id) { return key }
        return pointerKey()
    }

    func pointerKey() -> WorkspaceKey? {
        let displays = Displays.current()
        guard let display = Displays.display(containing: Displays.pointerLocation(), in: displays) else { return nil }
        return visibleKey(display.uuid)
    }

    /// The tiled window on top at a point, using window bounds only.
    func tiledWindow(at point: CGPoint, tolerance: CGFloat = 0) -> WindowID? {
        guard case .window(let id, _) = topWindow(at: point, tolerance: tolerance), let key = state.key(of: id),
            isShown(key), !state.isFloatingInScratchpad(id)
        else { return nil }
        return id
    }

    private enum PointerTarget {
        case window(WindowID, pid: pid_t)
        /// This app's own interface, or a menu, the Dock or another small window above the normal level.
        case interface
        case desktop
    }

    private func topWindow(at point: CGPoint, tolerance: CGFloat) -> PointerTarget {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]
        else { return .interface }
        for entry in list {
            guard let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: bounds),
                rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point),
                let number = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                let owner = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            else { continue }
            if owner == getpid() {
                // A window of ours that AppKit doesn't know is let through, like the overlays.
                let ignoresMouse = NSApp.window(withWindowNumber: Int(number))?.ignoresMouseEvents ?? true
                if PointerPolicy.ownWindowTakesPointer(frame: rect, ignoresMouse: ignoresMouse, pointer: point) {
                    return .interface
                }
                continue
            }
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if layer != 0 {
                // Notification Center and others keep invisible full-screen windows up here.
                if Displays.current().contains(where: { rect.contains($0.frame) }) { continue }
                // Menus, the Dock and other small windows above the normal level take the point.
                return .interface
            }
            // Border utilities draw over windows without taking clicks; they have no app to activate.
            let policy = NSRunningApplication(processIdentifier: owner)?.activationPolicy
            if policy == nil || policy == .prohibited { continue }
            return .window(number, pid: owner)
        }
        return .desktop
    }

    /// The tile under a point on any active screen.
    func tile(at point: CGPoint, context: TilingContext) -> (key: WorkspaceKey, index: Int?)? {
        guard let screen = context.screens.first(where: { $0.area.contains(point) }) else { return nil }
        let frames = state.slotFrames(on: screen.key, context: context)
        return (screen.key, frames.firstIndex { $0.contains(point) })
    }

    // MARK: Dragging

    func dragHover(id: WindowID, pointer: CGPoint, modifiers: NSEvent.ModifierFlags) {
        let context = context()
        guard let source = state.key(of: id), let target = tile(at: pointer, context: context) else {
            overlays.hideDropHighlight()
            return
        }
        let command = modifiers.contains(.command)
        let option = modifiers.contains(.option)
        let frames = state.slotFrames(on: target.key, context: context)
        if let index = target.index, frames.indices.contains(index) {
            let own = state.workspaces[target.key]?.tiles[safe: index]?.windows.contains(id) ?? false
            if own {
                overlays.hideDropHighlight()
            } else if command, option {
                overlays.showDropHighlight(frames[index], text: String(localized: "Add to stack"))
            } else if command {
                overlays.showDropHighlight(frames[index], text: String(localized: "Swap"))
            } else if target.key != source {
                overlays.showDropHighlight(frames[index], text: String(localized: "Move here"))
            } else {
                overlays.hideDropHighlight()
            }
        } else if target.key != source, let area = state.area(of: target.key, context: context) {
            overlays.showDropHighlight(area.insetBy(dx: 40, dy: 40), text: String(localized: "Move here"))
        } else {
            overlays.hideDropHighlight()
        }
    }

    func finishMove(id: WindowID, pointer: CGPoint, modifiers: NSEvent.ModifierFlags) {
        overlays.hideDropHighlight()
        let context = context()
        guard let source = state.key(of: id), let target = tile(at: pointer, context: context) else { return }
        let command = modifiers.contains(.command)
        let option = modifiers.contains(.option)
        let shown = target.index.flatMap { state.workspaces[target.key]?.tiles[safe: $0]?.windows.first }

        if command, option, let index = target.index {
            state.moveToTile(id, tile: index, on: target.key, context: context)
        } else if command, let shown {
            state.swap(id, with: shown, context: context)
        } else if target.key != source {
            hydrate(target.key)
            _ = state.join(id, to: target.key, context: context)
        }
        state.show(id)
        lastApplied[id] = nil
        saveScreenPreferences(target.key)
    }

    func finishResize(id: WindowID, frame: CGRect) {
        let context = context()
        // In Focus and Clean Space the window isn't in its slot, so the drag says nothing about the slot.
        guard let key = state.key(of: id), state.workspaces[key]?.zoomed == nil,
            state.workspaces[key]?.cleanSet == nil,
            let index = state.workspaces[key]?.tiles.firstIndex(where: { $0.windows.contains(id) }),
            let slot = state.slotFrames(on: key, context: context)[safe: index]
        else { return }
        let deltas = EdgeDeltas(
            minX: frame.minX - slot.minX, maxX: frame.maxX - slot.maxX,
            minY: frame.minY - slot.minY, maxY: frame.maxY - slot.maxY)
        if state.dragEdges(of: id, deltas: deltas, context: context) { saveScreenPreferences(key) }
        lastApplied[id] = nil
    }

    func moveDivider(_ divider: DividerID, to position: CGFloat) {
        let context = context()
        guard state.moveDivider(divider, to: position, context: context) else { return }
        // Resizing windows are slow calls; a border sent after them trails the divider.
        apply(context: context, bordersFirst: true)
    }

    /// Windows that refused a size while the button was down get asked again, so their minimum can be learned.
    func finishDividerDrag(_ divider: DividerID) {
        for tile in state.workspaces[divider.key]?.tiles ?? [] {
            tile.windows.forEach { lastApplied[$0] = nil }
        }
        saveScreenPreferences(divider.key)
        dragEnded()
    }

    /// A click on a window says where the user is, even when macOS never stopped reporting that window.
    func windowPressed() {
        guard emptyFocus.display != nil else { return }
        emptyFocus.windowChosen()
        scheduleRefresh(pid: nil)
    }

    func dragEnded() {
        scheduleRefresh(pid: nil)
    }

    func dropChip(id: WindowID) {
        let context = context()
        guard let target = tile(at: Displays.pointerLocation(), context: context), let index = target.index else {
            overlays.hideDropHighlight()
            return
        }
        overlays.hideDropHighlight()
        state.moveToTile(id, tile: index, on: target.key, context: context)
        apply(context: context)
        ax.focus(id)
    }

    func chipDragHover(id: WindowID) {
        let context = context()
        guard let target = tile(at: Displays.pointerLocation(), context: context), let index = target.index,
            let frame = state.slotFrames(on: target.key, context: context)[safe: index],
            state.workspaces[target.key]?.tiles[index].windows.contains(id) == false
        else {
            overlays.hideDropHighlight()
            return
        }
        overlays.showDropHighlight(frame, text: String(localized: "Move here"))
    }

    /// Scrolls a scrolling-layout workspace one column toward a side, by focusing the nearest column waiting there.
    func scrollStrip(on key: WorkspaceKey, toward side: Direction) {
        guard let id = state.nearestWaitingWindow(on: key, side: side, context: context()) else { return }
        showWindow(id)
    }

    func showWindow(_ id: WindowID) {
        emptyFocus.windowChosen()
        let key = state.key(of: id)
        if let key, key.isScratchpad, !isShown(key) {
            showScratchpad(focusing: id)
            return
        }
        if key?.isScratchpad != true, scratchpad != nil {
            hideScratchpad()
            // The window just hidden may still report focus for a moment.
            lastWorkspaceSwitch = Date()
        }
        // Tab View and chips can pick a window from a workspace that isn't showing.
        if let key, !isShown(key) {
            _ = workspaceMap.show(key.virtual, focusedDisplay: key.display, isEmpty: false)
            lastWorkspaceSwitch = Date()
            hydrate(visibleKey(key.display))
        }
        state.show(id)
        ax.focus(id)
        // Otherwise applying the plan re-raises the previous window and undoes the switch.
        state.focused = id
        apply()
    }

    /// Screens in the order of System Settings → Displays → Arrange, left to right.
    func orderedScreens() -> [(key: WorkspaceKey, name: String)] {
        Displays.current().sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }.map {
            (visibleKey($0.uuid), $0.name)
        }
    }

    func moveWindow(_ id: WindowID, to target: WorkspaceKey) {
        hydrate(target)
        show(state.moveToScreen(id, target: target, context: context()))
        apply()
    }

    func moveToNextScreen(_ id: WindowID) {
        let screens = orderedScreens()
        guard screens.count > 1, let key = state.key(of: id).map({ $0.isScratchpad ? visibleKey($0.display) : $0 }),
            let index = screens.firstIndex(where: { $0.key == key })
        else { return }
        moveWindow(id, to: screens[(index + 1) % screens.count].key)
    }

    func toggleFloatWindow(_ id: WindowID) {
        state.toggleFloat(id, context: context())
        scheduleRefresh(pid: nil)
    }

    func toggleZoomWindow(_ id: WindowID) {
        state.toggleZoom(id, context: context())
        apply()
    }

    func makePrimaryWindow(_ id: WindowID) {
        state.makePrimary(id, context: context())
        apply()
    }

    /// A numbered workspace on a display, in the Space showing there now, whether the workspace is showing or not.
    func workspaceKey(_ number: Int, on display: String) -> WorkspaceKey {
        WorkspaceKey(display: display, space: spaces.activeSpace(ofDisplay: display), virtual: number)
    }

    /// The layout and window count a workspace shows, using its display's size even while it isn't showing.
    func layoutChoice(for key: WorkspaceKey) -> LayoutChoice? {
        let context = context()
        let screen =
            context.screens.first { $0.key == key } ?? context.numberedScreens.first { $0.key.display == key.display }
        guard let area = screen?.area else { return nil }
        return state.layoutChoice(state.workspaces[key] ?? storedWorkspace(key), area: area, policy: context.policy)
    }

    func closeWindow(_ id: WindowID) {
        if !ax.close(id) {
            overlays.showNotice(String(localized: "This window has no close option."))
        }
    }
}
