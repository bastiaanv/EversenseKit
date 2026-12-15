@testable import EversenseKit
import Foundation
import Testing
import UIKit

/// Background-task assertion tests for issue #90: expiration cancels the
/// in-flight upload and releases the assertion exactly once, and cancelling
/// the awaiting task (CGM manager teardown) cancels the operation. UIApplication
/// is unavailable to the bare test runner, so the UIKit boundary is injected.
struct DMSUploadBackgroundTaskTests {
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var isSet = false

        func set() {
            lock.lock()
            isSet = true
            lock.unlock()
        }

        var value: Bool {
            lock.lock()
            defer { lock.unlock() }
            return isSet
        }
    }

    private final class EndedLog: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [UIBackgroundTaskIdentifier] = []

        func append(_ id: UIBackgroundTaskIdentifier) {
            lock.lock()
            ids.append(id)
            lock.unlock()
        }

        var all: [UIBackgroundTaskIdentifier] {
            lock.lock()
            defer { lock.unlock() }
            return ids
        }
    }

    /// An operation that runs until it is cancelled, then records that.
    private func cancellationObservingOperation(_ flag: Flag) -> () async -> Void {
        {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
            flag.set()
        }
    }

    @Test func normalCompletionEndsTheAssertionOnce() async {
        let ended = EndedLog()
        let ran = Flag()

        await DMSUploadBackgroundTask.run(
            { ran.set() },
            begin: { _ in UIBackgroundTaskIdentifier(rawValue: 7) },
            end: { ended.append($0) }
        )

        #expect(ran.value)
        #expect(ended.all == [UIBackgroundTaskIdentifier(rawValue: 7)])
    }

    @Test func expirationCancelsTheOperationAndEndsTheAssertion() async {
        let cancelled = Flag()
        let ended = EndedLog()

        await DMSUploadBackgroundTask.run(
            cancellationObservingOperation(cancelled),
            begin: { expirationHandler in
                // Fire the expiration while the operation is in flight.
                Task {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                    expirationHandler()
                }
                return UIBackgroundTaskIdentifier(rawValue: 9)
            },
            end: { ended.append($0) }
        )

        #expect(cancelled.value)
        #expect(ended.all == [UIBackgroundTaskIdentifier(rawValue: 9)])
    }

    @Test func expirationBeforeTheIdIsKnownStillEndsTheAssertion() async {
        let ended = EndedLog()

        await DMSUploadBackgroundTask.run(
            { },
            begin: { expirationHandler in
                // Expiration fires before beginBackgroundTask returns an ID.
                expirationHandler()
                return UIBackgroundTaskIdentifier(rawValue: 11)
            },
            end: { ended.append($0) }
        )

        #expect(ended.all == [UIBackgroundTaskIdentifier(rawValue: 11)])
    }

    @Test func cancellingTheAwaitingTaskCancelsTheOperation() async {
        let cancelled = Flag()
        let ended = EndedLog()

        let task = Task {
            await DMSUploadBackgroundTask.run(
                cancellationObservingOperation(cancelled),
                begin: { _ in UIBackgroundTaskIdentifier(rawValue: 5) },
                end: { ended.append($0) }
            )
        }
        task.cancel()
        await task.value

        #expect(cancelled.value)
        #expect(ended.all == [UIBackgroundTaskIdentifier(rawValue: 5)])
    }
}