@testable import EversenseKit
import Foundation
import Testing

/// Guards the log-redaction contract: secrets (tokens, keys, certificates),
/// identifiers and glucose values must not reach emitted log entries, and the
/// plaintext log file must not live in the backup-exposed Documents directory.
///
/// Serialized: the tests toggle the process-wide capture seam and write to the
/// shared log file.
@Suite(.serialized)
struct LogRedactionTests {
    // Distinctive sentinels: none may appear in any log output.
    private let username = "redaction-test-user@example.com"
    private let password = "RedactionTestP@ssw0rd-SENTINEL"
    private let accessToken = "SENTINEL-accessToken-9f3a"
    private let certificate = "SENTINELCERTIFICATE9f3a"
    private let peripheralIdentifier = "11111111-2222-3333-4444-555555555555"
    private let bleName = "Eversense-SentinelName-7777"
    private let glucose: UInt16 = 4711

    private func stateWithSecrets() -> EversenseCGMState {
        EversenseCGMState(rawValue: [
            "username": username,
            "password": password,
            "accessToken": accessToken,
            "privateKeyV2": Data([0xDE, 0xAD, 0xBE, 0xEF]),
            "certificateV2": certificate,
            "peripheralIdentifier": peripheralIdentifier,
            "bleNameString": bleName,
            "recentGlucoseInMgDl": glucose,
        ])
    }

    /// Credential store whose writes always fail, standing in for a keychain
    /// the test runner cannot reach.
    private struct FailingCredentialStore: EversenseCredentialStoring {
        struct WriteFailure: Error {}

        func getEversenseCredentials() -> Credentials? { nil }
        func setEversenseCredentials(credentials: Credentials?) throws {}
        func updateEversenseCredentials(_ body: (inout Credentials) -> Void) throws {
            throw WriteFailure()
        }
    }

    @Test func migrationFailureLogsOnlyErrorDomainAndCode() {
        EversenseLogger.isCapturing = true
        defer { EversenseLogger.isCapturing = false }

        _ = EversenseCGMManager.migratePlaintextCredentials(
            from: stateWithSecrets(),
            keychain: FailingCredentialStore()
        )

        let captured = EversenseLogger.capturedMessages.joined(separator: "\n")
        #expect(captured.contains("Failed to migrate credentials"), "the migration failure was not logged")

        for secret in [username, password, accessToken, certificate, "deadbeef"] {
            #expect(!captured.contains(secret), "migration error leaked \(secret)")
        }
    }

    @Test func stateDebugDescriptionRedactsSecretsAndHealthData() {
        let description = stateWithSecrets().debugDescription

        // Secrets and key material: never present.
        for secret in [username, password, accessToken, certificate, "deadbeef", peripheralIdentifier, bleName] {
            #expect(!description.contains(secret), "debugDescription leaked \(secret)")
        }

        // Glucose value: bucketed, not verbatim. 4711 is above the high threshold.
        #expect(!description.contains(String(glucose)))
        #expect(description.contains("high (>=200)"))

        // Identifiers keep a last-4 hint for field correlation.
        #expect(description.contains("5555"))
        #expect(description.contains("7777"))
    }

    @Test func emittedLogEntriesDoNotContainStateSecrets() {
        EversenseLogger.isCapturing = true
        defer { EversenseLogger.isCapturing = false }

        let logger = EversenseLogger(category: "LogRedactionTests")
        logger.info("LogRedactionProbe \(stateWithSecrets().debugDescription)")

        let captured = EversenseLogger.capturedMessages
        #expect(captured.contains { $0.contains("LogRedactionProbe") }, "capture seam did not record the entry")

        for secret in [username, password, accessToken, certificate, "deadbeef", peripheralIdentifier, bleName, String(glucose)] {
            #expect(!captured.joined(separator: "\n").contains(secret), "logged entry leaked \(secret)")
        }
    }

    @Test func cryptoUtilNeverLogsFleetKeyMaterial() {
        EversenseLogger.isCapturing = true
        defer { EversenseLogger.isCapturing = false }

        // Not valid base64: both decode paths fail and must log without the key.
        let sentinelFleetKey = "SENTINELFLEETKEY-not-base64-9f3a"
        let cryptoUtil = CryptoUtil()
        #expect(cryptoUtil.decryptPublicKey(fleetKey: sentinelFleetKey) == nil)
        #expect(cryptoUtil.generateSession(fleetKey: sentinelFleetKey) == nil)

        let captured = EversenseLogger.capturedMessages.joined(separator: "\n")
        #expect(captured.contains("Failed to base64 decode fleet key"))
        #expect(!captured.contains(sentinelFleetKey))
        #expect(!captured.contains("not-base64"))
    }

    @Test func logFilesLiveOutsideTheDocumentsDirectory() {
        let logger = EversenseLogger(category: "LogRedactionTests")
        logger.info("LogRedactionProbe log location")

        let logs = logger.getDebugLogs()
        #expect(!logs.isEmpty, "no log file was produced")

        for url in logs {
            #expect(!url.path.contains("/Documents/"), "log file is backup-exposed under Documents: \(url.path)")
            #expect(url.path.contains("/Caches/"), "log file is not under Caches: \(url.path)")
        }
    }
}