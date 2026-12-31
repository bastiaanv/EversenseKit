@testable import EversenseKit
import Testing

struct LinkStateTests {
    @Test func failureIsReportedOncePerAttempt() {
        let link = LinkState()

        #expect(link.markFailed())
        #expect(!link.markFailed())
        #expect(link.phase == .failed)
    }

    @Test func retryAfterFailureCanSucceed() {
        let link = LinkState()
        _ = link.markFailed()

        link.restart()
        #expect(link.phase == .connecting)

        link.markReady()
        #expect(link.phase == .ready)
    }

    @Test func retryAfterFailureCanFailAgain() {
        let link = LinkState()
        _ = link.markFailed()

        link.restart()
        #expect(link.markFailed())
    }

    @Test func lateFailureDoesNotDowngradeReadyLink() {
        let link = LinkState()
        link.markReady()

        #expect(!link.markFailed())
        #expect(link.phase == .ready)
    }
}
