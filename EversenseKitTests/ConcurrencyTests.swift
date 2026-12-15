import CryptoKit
import Foundation
import Testing
@testable import EversenseKit

/// Concurrency regression tests for issue #84 (thread-safety fixes).
struct ConcurrencyTests {
    // MARK: - EversenseKitDispatchGroup

    /// N threads churn balanced enter/leave pairs while one enter is held.
    /// The old `enter()` incremented `count` under the lock but called
    /// `group.enter()` after releasing it, so a concurrent `leave()` could
    /// leave the group before its matching enter: the wait below would either
    /// return success early (imbalance) or trap on an over-leave.
    @Test func concurrentEnterLeaveStressStaysBalanced() async throws {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let group = EversenseKitDispatchGroup()
                let threadCount = 8
                let iterations = 512

                let start = DispatchSemaphore(value: 0)
                let churnDone = DispatchSemaphore(value: 0)
                let concurrent = DispatchQueue(label: "eversensekit.concurrency.stress", attributes: .concurrent)

                // Held while the other threads churn.
                group.enter()

                for _ in 0 ..< threadCount {
                    start.signal()
                    concurrent.async {
                        start.wait()
                        for _ in 0 ..< iterations {
                            group.enter()
                            group.leave()
                        }
                        churnDone.signal()
                    }
                }

                for _ in 0 ..< threadCount {
                    churnDone.wait()
                }

                // Only the held enter is outstanding: the group must not drain.
                #expect(group.wait(timeout: .now()) == .timedOut)
                group.leave()
                #expect(group.wait(timeout: .now()) == .success)

                continuation.resume()
            }
        }
    }

    /// Plain stress: every enter is matched by a leave, so the group must be
    /// empty once all threads are done (wait returns immediately).
    @Test func enterLeavePairsFromManyThreadsDrainCompletely() async throws {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let group = EversenseKitDispatchGroup()
                let threadCount = 6
                let iterations = 1024

                let done = DispatchSemaphore(value: 0)
                let concurrent = DispatchQueue(label: "eversensekit.concurrency.drain", attributes: .concurrent)

                for _ in 0 ..< threadCount {
                    concurrent.async {
                        for _ in 0 ..< iterations {
                            group.enter()
                            group.leave()
                        }
                        done.signal()
                    }
                }

                for _ in 0 ..< threadCount {
                    done.wait()
                }

                #expect(group.wait(timeout: .now()) == .success)

                continuation.resume()
            }
        }
    }

    // MARK: - CryptoUtil nonce uniqueness

    /// The encrypted payload starts with the two-byte nonce index prefix
    /// (`messageCount << 2`). Concurrent `encrypt` calls on one session key
    /// must never be handed the same index, so all prefixes must be distinct.
    @Test func concurrentEncryptNeverReusesNonce() async throws {
        let cryptoUtil = CryptoUtil()

        // Derive a session key locally; no network involved.
        let privateKey = P256.KeyAgreement.PrivateKey()
        let salt = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        try cryptoUtil.generateSessionKey(
            sessionPublicKey: privateKey.publicKey.rawRepresentation,
            privateKey: privateKey.derRepresentation,
            salt: salt
        )

        let total = 8 * 256 // stays well inside the 0x3FFF nonce space
        let lock = NSLock()
        var outputs: [Data] = []
        outputs.reserveCapacity(total)

        DispatchQueue.concurrentPerform(iterations: total) { _ in
            let output = cryptoUtil.encrypt(data: Data([0xAA, 0xBB]))
            lock.lock()
            outputs.append(output)
            lock.unlock()
        }

        #expect(outputs.count == total)
        #expect(outputs.allSatisfy { !$0.isEmpty })

        let uniquePrefixes = Set(outputs.map { $0.prefix(2) })
        #expect(uniquePrefixes.count == total, "Nonce prefixes must be unique across concurrent encrypt calls")
    }

    // MARK: - Shared static state

    /// An unset (0) sensor ID length must never be handed to packet parsers:
    /// they would compute offsets from zero. The accessor falls back to the
    /// firmware-documented length.
    @Test func sensorIdLengthFallsBackWhenUnset() {
        Eversense365.sensorIdLength = 0x00
        #expect(Eversense365.sensorIdLength == 0x0A)

        Eversense365.sensorIdLength = 0x0B
        #expect(Eversense365.sensorIdLength == 0x0B)

        // Leave the documented default for other tests.
        Eversense365.sensorIdLength = 0x0A
    }

    /// Concurrent reads and writes of the shared static must each observe a
    /// whole, previously stored value (no torn or zero reads).
    @Test func sensorIdLengthConcurrentAccessIsSerialized() async throws {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let iterations = 2000
                let lock = NSLock()
                var violations = 0

                DispatchQueue.concurrentPerform(iterations: iterations) { index in
                    if index % 2 == 0 {
                        Eversense365.sensorIdLength = index % 4 == 0 ? 0x0A : 0x0B
                    } else {
                        let value = Eversense365.sensorIdLength
                        if value != 0x0A && value != 0x0B {
                            lock.lock()
                            violations += 1
                            lock.unlock()
                        }
                    }
                }

                Eversense365.sensorIdLength = 0x0A
                #expect(violations == 0)

                continuation.resume()
            }
        }
    }

    /// `EversenseLogger.cgmManager` is a mutable static read from every logging
    /// thread; concurrent set/get must stay atomic.
    @Test func loggerCgmManagerStaticAccessIsSerialized() async throws {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let original = EversenseLogger.cgmManager
                let iterations = 1000

                DispatchQueue.concurrentPerform(iterations: iterations) { index in
                    // Only nil is written here so no manager instance is needed.
                    EversenseLogger.cgmManager = index % 2 == 0 ? nil : original
                    _ = EversenseLogger.cgmManager
                }

                EversenseLogger.cgmManager = original
                continuation.resume()
            }
        }
    }
}