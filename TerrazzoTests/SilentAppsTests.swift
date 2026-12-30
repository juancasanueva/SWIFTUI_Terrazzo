import Foundation
import Testing
@testable import Terrazzo

@MainActor
struct SilentAppsTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    @Test func aSilentAppIsLeftAloneForAWhile() {
        var apps = SilentApps()
        #expect(!apps.isWaiting(1, at: start))
        let wait = apps.wentSilent(1, at: start)
        #expect(apps.isWaiting(1, at: start + wait - 0.1))
        #expect(!apps.isWaiting(1, at: start + wait))
        #expect(!apps.isWaiting(2, at: start))
    }

    @Test func eachSilenceWaitsLongerUpToALimit() {
        var apps = SilentApps()
        var waits: [TimeInterval] = []
        for _ in 0..<8 { waits.append(apps.wentSilent(1, at: start)) }
        #expect(waits == [2, 4, 8, 16, 30, 30, 30, 30])
    }

    @Test func anAnswerStartsOver() {
        var apps = SilentApps()
        for _ in 0..<3 { _ = apps.wentSilent(1, at: start) }
        apps.answered(1)
        #expect(!apps.isWaiting(1, at: start))
        let wait = apps.wentSilent(1, at: start)
        #expect(wait == 2)
    }

    @Test func appsThatQuitAreForgotten() {
        var apps = SilentApps()
        _ = apps.wentSilent(1, at: start)
        apps.keep([2])
        #expect(!apps.isWaiting(1, at: start))
    }
}
