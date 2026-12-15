import UIKit

/// Runs an async operation while holding a UIKit background task assertion, giving the DMS
/// network requests time to finish after the CGM fetch callback has already returned.
/// Expiration cancels the operation and releases the assertion exactly once; queued DMS
/// data stays queued and is retried on the next sync.
enum DMSUploadBackgroundTask {
    static func run(_ operation: @escaping () async -> Void) async {
        await run(
            operation,
            begin: { expirationHandler in
                await MainActor.run {
                    UIApplication.shared.beginBackgroundTask(withName: "EversenseDMSUpload", expirationHandler: expirationHandler)
                }
            },
            end: { taskID in
                if Thread.isMainThread {
                    UIApplication.shared.endBackgroundTask(taskID)
                } else {
                    DispatchQueue.main.sync {
                        UIApplication.shared.endBackgroundTask(taskID)
                    }
                }
            }
        )
    }

    /// The UIKit boundary is injected so tests can drive expiration and
    /// cancellation without an app process.
    static func run(
        _ operation: @escaping () async -> Void,
        begin: (@escaping () -> Void) async -> UIBackgroundTaskIdentifier,
        end: @escaping (UIBackgroundTaskIdentifier) -> Void
    ) async {
        let operationTask = Task { await operation() }
        let assertion = BackgroundAssertion()

        let taskID = await begin {
            operationTask.cancel()
            assertion.expire(using: end)
        }
        assertion.attach(taskID, end: end)

        _ = await withTaskCancellationHandler {
            await operationTask.value
        } onCancel: {
            operationTask.cancel()
        }

        assertion.release(using: end)
    }
}

/// Exactly-once release: expiration (which may fire before the ID is attached)
/// and the completion path can race.
private final class BackgroundAssertion: @unchecked Sendable {
    private let lock = NSLock()
    private var taskID: UIBackgroundTaskIdentifier = .invalid
    private var hasEnded = false
    private var didExpire = false

    func attach(_ id: UIBackgroundTaskIdentifier, end: @escaping (UIBackgroundTaskIdentifier) -> Void) {
        lock.lock()
        taskID = id
        let release = id != .invalid && didExpire && !hasEnded
        if release {
            hasEnded = true
            taskID = .invalid
        }
        lock.unlock()

        if release {
            end(id)
        }
    }

    func expire(using end: @escaping (UIBackgroundTaskIdentifier) -> Void) {
        lock.lock()
        didExpire = true
        lock.unlock()
        release(using: end)
    }

    func release(using end: @escaping (UIBackgroundTaskIdentifier) -> Void) {
        lock.lock()
        guard !hasEnded, taskID != .invalid else {
            lock.unlock()
            return
        }
        hasEnded = true
        let id = taskID
        taskID = .invalid
        lock.unlock()

        end(id)
    }
}