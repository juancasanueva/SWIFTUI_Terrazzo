import Foundation

/// Apps that let a request time out. Each try holds up the main thread, so a hung app is asked again only now
/// and then, less often the longer it stays silent.
struct SilentApps {
    static let firstWait: TimeInterval = 2
    static let longestWait: TimeInterval = 30

    private var waits: [pid_t: (wait: TimeInterval, until: Date)] = [:]

    func isWaiting(_ pid: pid_t, at now: Date) -> Bool {
        waits[pid].map { now < $0.until } ?? false
    }

    /// Returns how long to leave the app alone.
    mutating func wentSilent(_ pid: pid_t, at now: Date) -> TimeInterval {
        let wait = waits[pid].map { min($0.wait * 2, Self.longestWait) } ?? Self.firstWait
        waits[pid] = (wait, now.addingTimeInterval(wait))
        return wait
    }

    mutating func answered(_ pid: pid_t) { waits[pid] = nil }

    mutating func keep(_ alive: Set<pid_t>) { waits = waits.filter { alive.contains($0.key) } }
}
