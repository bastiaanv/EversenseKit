@testable import EversenseKit
import Foundation
import LoopKit
import Testing

/// Covers the credentials-keychain contract (issue #85): plaintext state
/// credentials migrate to the keychain store of record, a failed migration
/// keeps them retryable in state, and reads go keychain-first with the
/// plaintext state as migration fallback.
///
/// The simulator keychain returns -34018 for the test runner (probed in #99),
/// so credential persistence is exercised through the injectable store and
/// operation seams. The migration and read paths are tested through their
/// static forms: constructing a live manager asserts outside an app process,
/// because `BluetoothManager` creates a `CBCentralManager`.
struct CredentialKeychainTests {
    private let expiration = Date(timeIntervalSinceNow: 3600)
    private let keyMaterial = Data([0x01, 0x02, 0x03])

    /// The credential keys of `EversenseCGMState.rawValue`.
    private let credentialKeys = [
        "username", "password", "accessToken", "accessTokenExpiration",
        "publicKeyV2", "privateKeyV2", "clientIdV2", "certificateV2",
    ]

    /// In-memory credential store standing in for the keychain.
    private final class FakeCredentialStore: EversenseCredentialStoring {
        var stored: Credentials?
        var writeError: Error?
        private(set) var setCalls: [Credentials?] = []

        func getEversenseCredentials() -> Credentials? { stored }

        func setEversenseCredentials(credentials: Credentials?) throws {
            setCalls.append(credentials)
            if let writeError { throw writeError }
            stored = credentials
        }

        func updateEversenseCredentials(_ body: (inout Credentials) -> Void) throws {
            var updated = stored ?? Credentials()
            body(&updated)
            try setEversenseCredentials(credentials: updated)
        }
    }

    private func plaintextRawState() -> [String: Any] {
        [
            "username": "user@example.com",
            "password": "plaintext-password-sentinel",
            "accessToken": "plaintext-token-sentinel",
            "accessTokenExpiration": expiration,
            "publicKeyV2": keyMaterial,
            "privateKeyV2": keyMaterial,
            "clientIdV2": keyMaterial,
            "certificateV2": "plaintext-certificate-sentinel",
        ]
    }

    // MARK: - Migration

    @Test func migrationMovesPlaintextCredentialsToKeychain() throws {
        let store = FakeCredentialStore()
        let state = EversenseCGMState(rawValue: plaintextRawState())

        let migrated = EversenseCGMManager.migratePlaintextCredentials(from: state, keychain: store)

        // The keychain seam captured the write.
        let stored = try #require(store.stored)
        #expect(stored.username == "user@example.com")
        #expect(stored.password == "plaintext-password-sentinel")
        #expect(stored.accessToken == "plaintext-token-sentinel")
        #expect(stored.accessTokenExpiration == expiration)
        #expect(stored.publicKeyV2 == keyMaterial)
        #expect(stored.privateKeyV2 == keyMaterial)
        #expect(stored.clientIdV2 == keyMaterial)
        #expect(stored.certificateV2 == "plaintext-certificate-sentinel")

        // The re-saved state carries no credentials.
        #expect(migrated.plaintextCredentials == nil)
        for key in credentialKeys {
            #expect(migrated.rawValue[key] == nil, "rawValue still persists \(key)")
        }
    }

    @Test func migrationKeepsExistingKeychainValuesPerField() throws {
        // A keychain item written after an earlier partial migration wins per
        // field; the plaintext state only fills the gaps.
        let store = FakeCredentialStore()
        store.stored = Credentials(username: "keychain-user", password: "keychain-password")
        let state = EversenseCGMState(rawValue: plaintextRawState())

        let migrated = EversenseCGMManager.migratePlaintextCredentials(from: state, keychain: store)

        let stored = try #require(store.stored)
        #expect(stored.username == "keychain-user")
        #expect(stored.password == "keychain-password")
        #expect(stored.accessToken == "plaintext-token-sentinel")
        #expect(stored.privateKeyV2 == keyMaterial)
        #expect(migrated.plaintextCredentials == nil)
    }

    @Test func failedMigrationKeepsPlaintextRetryable() throws {
        struct KeychainFailure: Error {}
        let store = FakeCredentialStore()
        store.writeError = KeychainFailure()
        let state = EversenseCGMState(rawValue: plaintextRawState())

        let migrated = EversenseCGMManager.migratePlaintextCredentials(from: state, keychain: store)

        // Credentials are retained in state so the next launch can retry...
        #expect(migrated.plaintextCredentials?.password == "plaintext-password-sentinel")
        #expect(migrated.plaintextCredentials?.accessToken == "plaintext-token-sentinel")
        #expect(migrated.plaintextCredentials?.privateKeyV2 == keyMaterial)
        // ...and they stay in the persisted state.
        for key in credentialKeys {
            #expect(migrated.rawValue[key] != nil, "rawValue lost \(key) after a failed migration")
        }
        // Nothing was stored.
        #expect(store.stored == nil)
    }

    @Test func migrationIsANoOpWithoutPlaintextCredentials() throws {
        let store = FakeCredentialStore()
        let state = EversenseCGMState(rawValue: ["isOnboarded": true])

        let migrated = EversenseCGMManager.migratePlaintextCredentials(from: state, keychain: store)

        #expect(store.setCalls.isEmpty)
        #expect(migrated.plaintextCredentials == nil)
    }

    // MARK: - Read path

    @Test func storedCredentialsRoundTripAndDeleteClearsThem() throws {
        let store = FakeCredentialStore()
        let state = EversenseCGMState(rawValue: [:])

        let credentials = Credentials(
            username: "user@example.com",
            password: "p",
            accessToken: "t",
            accessTokenExpiration: expiration,
            publicKeyV2: keyMaterial,
            privateKeyV2: keyMaterial,
            clientIdV2: keyMaterial,
            certificateV2: "cert"
        )
        try store.setEversenseCredentials(credentials: credentials)
        #expect(EversenseCGMManager.storedCredentials(state: state, keychain: store) == credentials)

        try store.setEversenseCredentials(credentials: nil)
        #expect(EversenseCGMManager.storedCredentials(state: state, keychain: store) == nil)
    }

    @Test func storedCredentialsFallBackToPlaintextStateDuringMigration() throws {
        let store = FakeCredentialStore()
        let state = EversenseCGMState(rawValue: plaintextRawState())

        // Migration has not moved the plaintext yet: the state still serves
        // the read path.
        let credentials = try #require(EversenseCGMManager.storedCredentials(state: state, keychain: store))
        #expect(credentials.username == "user@example.com")
        #expect(credentials.accessToken == "plaintext-token-sentinel")
        #expect(credentials.privateKeyV2 == keyMaterial)
    }

    // MARK: - KeychainManager merge seam

    @Test func updateCredentialsMergesIntoTheStoredItem() throws {
        let keychain = KeychainManager()
        var storage: Data? = try JSONEncoder().encode(Credentials(username: "u", password: "p"))

        try keychain.updateEversenseCredentials(
            { $0.accessToken = "fresh-token" },
            read: { storage },
            write: { storage = $0 }
        )

        let merged = try #require(storage.flatMap { try? JSONDecoder().decode(Credentials.self, from: $0) })
        // Untouched fields survive the merge.
        #expect(merged.username == "u")
        #expect(merged.password == "p")
        #expect(merged.accessToken == "fresh-token")
    }

    @Test func updateCredentialsStartsFromEmptyWhenNoItemIsStored() throws {
        let keychain = KeychainManager()
        var storage: Data?

        try keychain.updateEversenseCredentials(
            { $0.privateKeyV2 = Data([0xAA]) },
            read: { storage },
            write: { storage = $0 }
        )

        let updated = try #require(storage.flatMap { try? JSONDecoder().decode(Credentials.self, from: $0) })
        #expect(updated.privateKeyV2 == Data([0xAA]))
        #expect(updated.username == nil)
    }

    @Test func updateCredentialsReplacesAnUnreadableItem() throws {
        let keychain = KeychainManager()
        // A corrupted item is worthless: the update replaces it instead of
        // blocking every future write.
        var storage: Data? = Data("corrupted".utf8)

        try keychain.updateEversenseCredentials(
            { $0.username = "recovered" },
            read: { storage },
            write: { storage = $0 }
        )

        let updated = try #require(storage.flatMap { try? JSONDecoder().decode(Credentials.self, from: $0) })
        #expect(updated.username == "recovered")
    }

    @Test func updateCredentialsThrowsWhenTheReadFails() {
        struct ReadFailure: Error {}
        let keychain = KeychainManager()

        do {
            try keychain.updateEversenseCredentials(
                { $0.username = "x" },
                read: { throw ReadFailure() },
                write: { _ in Issue.record("must not write after a failed read") }
            )
            Issue.record("Expected the failed read to throw")
        } catch is ReadFailure {
            // Expected: a broken keychain read must never clobber the stored item.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    // MARK: - Deletion

    @Test func removeStoredCredentialsClearsTheKeychainItem() throws {
        let store = FakeCredentialStore()
        store.stored = Credentials(username: "user@example.com", password: "p")

        EversenseCGMManager.removeStoredCredentials(keychain: store)

        #expect(store.stored == nil)
        #expect(store.setCalls.count == 1)
        #expect(store.setCalls[0] == nil)
    }

    @Test func removeStoredCredentialsSurvivesAKeychainFailure() {
        struct StoreFailure: Error {}
        let store = FakeCredentialStore()
        store.writeError = StoreFailure()
        store.stored = Credentials(username: "user@example.com")

        // delete() must never be blocked by a failed removal.
        EversenseCGMManager.removeStoredCredentials(keychain: store)

        // The failed write left the item untouched.
        #expect(store.stored != nil)
    }

    // MARK: - State serialization

    @Test func migratedStateStillRoundTripsThroughThePropertyList() throws {
        var raw = plaintextRawState()
        raw["transmitterId"] = "TX-SENTINEL"
        raw["isOnboarded"] = true

        let store = FakeCredentialStore()
        let migrated = EversenseCGMManager.migratePlaintextCredentials(
            from: EversenseCGMState(rawValue: raw),
            keychain: store
        )

        let data = try PropertyListSerialization.data(fromPropertyList: migrated.rawValue, format: .binary, options: 0)
        let restored = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let restoredDict = try #require(restored as? [String: Any])

        // The remaining fields survive; the credential fields do not come back.
        let state = EversenseCGMState(rawValue: restoredDict)
        #expect(state.transmitterId == "TX-SENTINEL")
        #expect(state.isOnboarded)
        #expect(state.plaintextCredentials == nil)
        for key in credentialKeys {
            #expect(state.rawValue[key] == nil)
        }
    }
}