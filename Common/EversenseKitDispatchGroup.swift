/// Reference-counted DispatchGroup wrapper.
///
/// Discipline: `count` and `group.enter()`/`group.leave()` are always updated
/// under `lock` in the same critical section, so the group can never see a
/// `leave()` before its matching `enter()` (which would make `wait()` never
/// return). `leave()` on a drained group is a no-op instead of a crash.
final class EversenseKitDispatchGroup {
    private let group = DispatchGroup()
    private let lock = NSLock()
    private var count = 0

    func enter() {
        lock.lock()
        defer { lock.unlock() }

        count += 1
        group.enter()
    }

    func leave() {
        lock.lock()
        defer { lock.unlock() }

        guard count > 0 else {
            return
        }

        count -= 1
        group.leave()
    }

    @discardableResult func wait(timeout: DispatchTime) -> DispatchTimeoutResult {
        group.wait(timeout: timeout)
    }
}