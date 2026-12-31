@testable import EversenseKit
import Foundation
import Testing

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

        #expect(!completed)
        #expect(pages.map(\.index) == [0, 1, 2])
    }

    @Test func outOfRangePagesAreSkippedWithoutBreakingPagination() {
        // 0xFFFF = short-page sentinel from the parser
        let (pages, completed) = EversenseE3.readGlucoseLogPages(from: 0, to: 2, maxGlucose: 450) { index in
            self.page(index, glucose: index == 1 ? 0xFFFF : 120)
        }

        #expect(completed)
        #expect(pages.map(\.index) == [0, 2])
    }
}