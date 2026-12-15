import CryptoKit
import Foundation
import Testing
@testable import EversenseKit

struct ConcurrencyTests {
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

                #expect(group.wait(timeout: .now()) == .timedOut)
                group.leave()
                #expect(group.wait(timeout: .now()) == .success)

                continuation.resume()
            }
        }
    }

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

    /// The encrypted payload starts with a two-byte nonce index prefix (`messageCount << 2`); concurrent encrypts must never reuse one.
    @Test func concurrentEncryptNeverReusesNonce() async throws {
        let cryptoUtil = CryptoUtil()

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

    @Test func sensorIdLengthFallsBackWhenUnset() {
        Eversense365.sensorIdLength = 0x00
        #expect(Eversense365.sensorIdLength == 0x0A)

        Eversense365.sensorIdLength = 0x0B
        #expect(Eversense365.sensorIdLength == 0x0B)

        // Leave the documented default for other tests.
        Eversense365.sensorIdLength = 0x0A
    }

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