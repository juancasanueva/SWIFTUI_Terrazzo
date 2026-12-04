import AppKit
import ScreenCaptureKit

/// Pictures of windows through ScreenCaptureKit, taken again about once a second while wanted. Needs Screen
/// Recording permission, which is asked for once; without it nothing is captured.
final class WindowThumbnails {
    private static let askedKey = "askedForScreenRecording"
    private var task: Task<Void, Never>?

    /// Captures the windows, each at about the size it is drawn, until `stop`.
    func start(sizes: [WindowID: CGSize], onImage: @escaping (WindowID, CGImage) -> Void) {
        stop()
        guard Self.hasPermission() else { return }
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        task = Task {
            while !Task.isCancelled {
                guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                else { return }
                for window in content.windows {
                    guard !Task.isCancelled else { return }
                    guard let size = sizes[window.windowID], window.frame.width > 0, window.frame.height > 0 else {
                        continue
                    }
                    if let image = await Self.capture(window, fitting: size, scale: scale), !Task.isCancelled {
                        onImage(window.windowID, image)
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private static func capture(_ window: SCWindow, fitting size: CGSize, scale: CGFloat) async -> CGImage? {
        let fit = min(size.width / window.frame.width, size.height / window.frame.height, 1)
        let configuration = SCStreamConfiguration()
        configuration.width = max(Int(window.frame.width * fit * scale), 1)
        configuration.height = max(Int(window.frame.height * fit * scale), 1)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: window)
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    /// Asks macOS for Screen Recording the first time only, so the Overview doesn't prompt every time it opens.
    private static func hasPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: askedKey) {
            defaults.set(true, forKey: askedKey)
            CGRequestScreenCaptureAccess()
        }
        return false
    }
}
