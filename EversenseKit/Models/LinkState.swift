import Foundation

final class LinkState {
    enum Phase {
        case connecting
        case ready
        case failed
    }

    private let lock = NSLock()
    private var _phase = Phase.connecting

    var phase: Phase {
        lock.lock()
        defer { lock.unlock() }
        return _phase
    }

    func restart() {
        lock.lock()
        defer { lock.unlock() }
        _phase = .connecting
    }

    func markReady() {
        lock.lock()
        defer { lock.unlock() }
        _phase = .ready
    }

    /// Returns false when this attempt already ended, so the failure must not be reported.
    func markFailed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard _phase == .connecting else {
            return false
        }
        _phase = .failed
        return true
    }
}
