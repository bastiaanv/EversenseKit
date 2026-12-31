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
