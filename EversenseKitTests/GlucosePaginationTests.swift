@testable import EversenseKit
import Foundation
import Testing

/// Pagination-retention tests for issue #90: a page that fails mid-sync must
/// not be silently lost — the pages already read are reported via `completed`
/// so the caller retries the whole window — and out-of-range pages are skipped
/// without breaking pagination.
struct GlucosePaginationTests {
    struct PageFailure: Error {}

    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func page(_ index: UInt32, glucose: UInt16 = 120) -> EversenseE3.GetGlucoseLogResponse {
        EversenseE3.GetGlucoseLogResponse(
            index: index,
            datetime: base.addingTimeInterval(TimeInterval(index) * 300),
            glucoseInMgDl: glucose
        )
    }

    @Test func failingPageIsRetriedOnceAndReportedComplete() {
        var attempts = 0
        let (pages, completed) = EversenseE3.readGlucoseLogPages(from: 0, to: 2, maxGlucose: 450) { index in
            if index == 1 {
                attempts += 1
                if attempts == 1 {
                    throw PageFailure()
                }
            }
            return self.page(index)
        }

        // The retry succeeds: every page is retained and the read completed.
        #expect(completed)
        #expect(pages.count == 3)
        #expect(attempts == 2)
    }

    @Test func persistentPageFailureStopsPaginationAndReportsIncomplete() {
        let (pages, completed) = EversenseE3.readGlucoseLogPages(from: 0, to: 5, maxGlucose: 450) { index in
            if index >= 3 {
                throw PageFailure()
            }
            return self.page(index)
        }

        // The pages read before the failure are reported; the caller must not
        // advance the read cursor past them, so they are retried, not dropped.
        #expect(!completed)
        #expect(pages.map(\.index) == [0, 1, 2])
    }

    @Test func outOfRangePagesAreSkippedWithoutBreakingPagination() {
        // 0xFFFF is the short-page sentinel from the parser; it must be
        // skipped like any other out-of-range value.
        let (pages, completed) = EversenseE3.readGlucoseLogPages(from: 0, to: 2, maxGlucose: 450) { index in
            self.page(index, glucose: index == 1 ? 0xFFFF : 120)
        }

        #expect(completed)
        #expect(pages.map(\.index) == [0, 2])
    }
}