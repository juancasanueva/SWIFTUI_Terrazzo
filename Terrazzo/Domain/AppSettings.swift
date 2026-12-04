import CoreGraphics
import Foundation

enum HighlightStyle: String, Codable, CaseIterable, Sendable {
    case none, activeBorder, allBorders, glow
}

enum CleanBackground: String, Codable, CaseIterable, Sendable {
    case graphite, mist, stone
}

/// How the scrolling layout shows columns waiting off screen.
enum OffScreenColumns: String, Codable, CaseIterable, Sendable {
    /// A bar at the screen's edge with how many columns wait there.
    case markers
    /// The edge of the nearest waiting column, at screen edges with no other display beside them.
    case peek
}

/// How wide a new scrolling-layout column starts, and so how many fit on the screen.
enum ScrollingColumnWidth: String, Codable, CaseIterable, Sendable {
    case third, half, twoThirds, full

    /// The share of the screen.
    var fraction: CGFloat {
        switch self {
        case .third: 1.0 / 3
        case .half: 0.5
        case .twoThirds: 2.0 / 3
        case .full: 1
        }
    }
}

enum AppearanceChoice: String, Codable, CaseIterable, Sendable {
    case system, light, dark
}

struct ScreenEdges: Codable, Equatable, Sendable {
    var top: CGFloat = 0
    var left: CGFloat = 0
    var bottom: CGFloat = 0
    var right: CGFloat = 0
}

extension ScreenEdges {
    /// Entries for one display aren't in the defaults the file is merged with, so sides left out are filled here.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        top = try container.decodeIfPresent(CGFloat.self, forKey: .top) ?? top
        left = try container.decodeIfPresent(CGFloat.self, forKey: .left) ?? left
        bottom = try container.decodeIfPresent(CGFloat.self, forKey: .bottom) ?? bottom
        right = try container.decodeIfPresent(CGFloat.self, forKey: .right) ?? right
    }
}

/// `~/.config/terrazzo/settings.json`
struct AppSettings: Codable, Equatable, Sendable {
    struct NoPeek: Codable, Equatable, Sendable {
        var dim: Double = 50
        var blur = true
    }

    struct Highlight: Codable, Equatable, Sendable {
        var style: HighlightStyle = .activeBorder
        var color = "#FF9500"
        var width: Double = 3
        /// The corner radius of the windows being outlined. macOS gives no way to read it; 16 is what
        /// standard windows measure, and apps that draw their own corners may differ.
        var cornerRadius: Double = 16

        /// The border's inner edge follows the window, so its outer edge is rounder by its thickness.
        var outerRadius: Double { max(cornerRadius, 0) + width }
    }

    /// The bars above stacked windows.
    struct StackBar: Codable, Equatable, Sendable {
        static let maximumDelay: Double = 10

        var color = "#FF9500"
        /// Seconds the pointer rests on a bar before the panel with the window icons opens.
        var hoverDelay: Double = 1.2

        var resolvedDelay: Duration {
            .milliseconds(Int(min(max(hoverDelay, 0), Self.maximumDelay) * 1000))
        }
    }

    /// Moving the pointer along with focus, so it is where you are working.
    struct MovePointer: Codable, Equatable, Sendable {
        /// To the center of the focused window, when not already over it.
        var onWindowFocus = true
        /// To the center of the monitor, when focus lands on another one.
        var onMonitorChange = true
    }

    var tilingEnabled = true
    var setupFinished = false
    var stackNoticeShown = false
    /// Unset means Grid on landscape screens and Rows on vertical ones.
    var layout: LayoutKind?
    var windowsPerScreen = 3
    var mainSize: MainSize = .half
    /// How far one press of the resize keys moves an edge, as a percentage of the screen.
    var resizeStep: Double = 5
    var whenFull: FullScreenBehavior = .stack
    var movingIntoFull: MoveIntoFullBehavior = .swap
    var gap: Double = 8
    /// Space kept clear on every screen, for bars drawn by other apps.
    var screenEdges = ScreenEdges()
    /// Space kept clear on one screen, by display UUID. Wins over `screenEdges`.
    var screenEdgesByDisplay: [String: ScreenEdges] = [:]
    var highlight = Highlight()
    var noPeek = NoPeek()
    var movePointer = MovePointer()
    var stackBar = StackBar()
    /// A program and its arguments to run when workspaces change, for bars such as SketchyBar.
    /// `{workspace}` becomes the focused workspace number. Runs directly, without a shell.
    var onWorkspaceChange: [String] = []
    var hoverFocus = false
    /// Moving a window to another workspace also goes there, with that window focused.
    var followMovedWindow = true
    /// Workspace number to the displays it prefers, such as `"7": ["Odyssey", "@external"]`. The
    /// workspace always shows on the first of them that is connected.
    var workspaceDisplays: [String: DisplayPreference] = [:]
    var cleanBackground: CleanBackground = .graphite
    var scrollingColumnWidth: ScrollingColumnWidth = .half
    var columnsOffScreen: OffScreenColumns = .markers
    /// How much of a waiting column shows at a peeking edge, in points.
    var peekWidth: Double = 40
    /// Scrolling-layout windows slide to their new place instead of jumping. Reduce Motion turns it off too.
    var animateScrolling = true
    var appearance: AppearanceChoice = .system
    /// Language code, or unset to follow the Mac.
    var language: String?
    var openAtLogin = true
    /// Checking is network traffic, so it stays off until the user turns it on.
    var automaticUpdateChecks = false
}

extension AppSettings {
    static let resizeStepRange = 0.5...25.0
    static let peekWidthRange = 8.0...200.0

    /// The step as a fraction of the screen, within range whatever was typed into the config.
    var resolvedResizeStep: CGFloat {
        CGFloat(min(max(resizeStep, Self.resizeStepRange.lowerBound), Self.resizeStepRange.upperBound) / 100)
    }

    /// The peek width, within range whatever was typed into the config.
    var resolvedPeekWidth: CGFloat {
        CGFloat(min(max(peekWidth, Self.peekWidthRange.lowerBound), Self.peekWidthRange.upperBound))
    }
}

/// `~/.config/terrazzo/apps.json`
struct AppRules: Codable, Equatable, Sendable {
    static let defaultExcluded = [
        "com.apple.calculator", "com.apple.Stickies", "com.apple.systempreferences",
        "com.apple.ScreenContinuity", "com.apple.PhotoBooth",
    ]

    /// Apps whose windows stay where the user put them.
    var excluded = Self.defaultExcluded
    /// Smallest sizes apps accepted, by bundle identifier.
    var learnedMinimums: [String: CGSize] = [:]
}

/// `~/.config/terrazzo/screens.json`, one entry per screen and Space.
struct ScreenPreferences: Codable, Equatable, Sendable {
    var kind: LayoutKind?
    var count: Int?
    /// The scrolling layout's starting column width on this workspace, or unset to follow the settings.
    var columnWidth: ScrollingColumnWidth?
    var overrides = SizeOverrides()
}

extension ScreenPreferences {
    /// A screen's entry isn't in the defaults the file is merged with, so keys left out are filled here.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        kind = try container.decodeIfPresent(LayoutKind.self, forKey: .kind)
        count = try container.decodeIfPresent(Int.self, forKey: .count)
        columnWidth = try container.decodeIfPresent(ScrollingColumnWidth.self, forKey: .columnWidth)
        overrides = try container.decodeIfPresent(SizeOverrides.self, forKey: .overrides) ?? overrides
    }
}

struct ScreensFile: Codable, Equatable, Sendable {
    var screens: [String: ScreenPreferences] = [:]

    static func id(_ key: WorkspaceKey) -> String {
        let base = "\(key.display)#\(key.space)"
        return key.virtual == 1 ? base : "\(base)#\(key.virtual)"
    }

    /// Ignores the Space, because macOS gives a reconnected monitor's Space a new id.
    static func fallbackID(_ key: WorkspaceKey) -> String {
        "\(key.display)#workspace#\(key.virtual)"
    }

    /// For a workspace being set up: its own entry, or the last one saved for its display and number.
    func preferences(for key: WorkspaceKey) -> ScreenPreferences? {
        screens[Self.id(key)] ?? screens[Self.fallbackID(key)]
    }

    /// For a workspace already laid out: only its own entry, so saving another Space's layout on the same
    /// display doesn't change this one.
    func ownPreferences(for key: WorkspaceKey) -> ScreenPreferences? {
        screens[Self.id(key)]
    }

    mutating func set(_ preferences: ScreenPreferences, for key: WorkspaceKey) {
        screens[Self.id(key)] = preferences
        screens[Self.fallbackID(key)] = preferences
    }
}
