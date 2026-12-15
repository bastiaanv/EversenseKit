@testable import EversenseKit
import Foundation
import LoopKit
import Testing

/// Covers the error-surfacing contract from issue #86: transmitter NACKs and
/// invalid responses produce typed errors, follower decoding is lenient per
/// record, and credential keychain writes never destroy the previous item.
struct ErrorSurfacingTests {
    // MARK: - TransmitterError

    @Test func parseErrorResponseParsesKnownCode() {
        // The id byte plus a little-endian UInt16 code; E3 (128) and 365 (255)
        // error responses share this shape.
        let data = Data([128, 0x00, 0x04, 0x00]) // code 4 = invalidCRC
        #expect(TransmitterError.parseErrorResponse(data: data) == .commandError(.invalidCRC, payloadLength: 4))
    }

    @Test func parseErrorResponseParsesUnknownCode() {
        let data = Data([255, 0x00, 0x99, 0x00]) // 0x0099 is not a CommandError
        #expect(TransmitterError.parseErrorResponse(data: data) == .unknownCommandError(code: 0x0099, payloadLength: 4))
    }

    @Test func parseErrorResponseRejectsShortPayload() {
        #expect(TransmitterError.parseErrorResponse(data: Data()) == .malformedErrorPayload(length: 0))
        #expect(TransmitterError.parseErrorResponse(data: Data([128, 0x00])) == .malformedErrorPayload(length: 2))
    }

    @Test func transmitterHandleErrorReturnsTypedError() {
        let e3Data = Data([128, 0x00, 0x13, 0x00]) // code 19 = accessDenied
        #expect(EversenseE3.handleError(data: e3Data) == .commandError(.accessDenied, payloadLength: 4))

        let data365 = Data([255, 0x00, 0x04, 0x00])
        #expect(Eversense365.handleError(data: data365) == .commandError(.invalidCRC, payloadLength: 4))

        // A truncated payload still yields a typed error, never a silent success.
        #expect(EversenseE3.handleError(data: Data([128])) == .malformedErrorPayload(length: 1))
    }

    // MARK: - Lenient follower decoding

    private struct Record: Codable, Equatable {
        let id: Int
        let name: String
    }

    @Test func decodeArrayKeepsValidRecordsAndSkipsMalformed() throws {
        let json = """
            [{"id": 1, "name": "a"}, {"id": "not-an-int", "name": "b"}, {"name": "c"}, {"id": 3, "name": "d"}]
            """
        let (items, skipped) = try LenientDecoding.decodeArray(Record.self, from: Data(json.utf8))
        #expect(items == [Record(id: 1, name: "a"), Record(id: 3, name: "d")])
        #expect(skipped == 2)
    }

    @Test func legacyFollowerListSurvivesMalformedRecord() throws {
        let json = """
            [
              {"FollowerEmail": "a@example.com", "ReferenceName": "A", "Status": 1},
              {"FollowerEmail": "b@example.com"},
              {"FollowerEmail": "c@example.com", "ReferenceName": "C", "Status": 1}
            ]
            """
        let (items, skipped) = try LenientDecoding.decodeArray(NowFollower.self, from: Data(json.utf8))
        #expect(items.map(\.FollowerEmail) == ["a@example.com", "c@example.com"])
        #expect(skipped == 1)
    }

    @Test func decodeArrayThrowsOnNonArray() {
        #expect(throws: DecodingError.self) {
            _ = try LenientDecoding.decodeArray(Record.self, from: Data(#"{"id": 1, "name": "a"}"#.utf8))
        }
    }

    @Test func decodeECMSArrayValidatesEnvelopeAndSkipsMalformed() throws {
        let json = #"{"success": true, "data": [{"id": 1, "name": "a"}, {"id": "x", "name": "b"}]}"#
        let (items, skipped) = try LenientDecoding.decodeECMSArray(Record.self, from: Data(json.utf8))
        #expect(items == [Record(id: 1, name: "a")])
        #expect(skipped == 1)
    }

    @Test func decodeECMSArrayThrowsOnRejectedEnvelope() {
        let json = #"{"success": false, "errors": [{"fieldName": "data", "description": "bad"}]}"#

        do {
            _ = try LenientDecoding.decodeECMSArray(Record.self, from: Data(json.utf8))
            Issue.record("Expected the rejected envelope to throw")
        } catch {
            #expect((error as NSError).domain == "ECMS rejected request")
        }
    }

    @Test func decodeECMSArrayWithoutDataIsEmpty() throws {
        let (items, skipped) = try LenientDecoding.decodeECMSArray(Record.self, from: Data(#"{"success": true}"#.utf8))
        #expect(items.isEmpty)
        #expect(skipped == 0)
    }

    // MARK: - Auth token expiration

    @Test func tokenExpirationRejectsNonPositiveExpiresIn() throws {
        func response(expiresIn: Int) throws -> AuthResponse {
            let json = #"{"access_token":"t","expires_in":\#(expiresIn),"token_type":"Bearer","expires":"x","lastLogin":"y"}"#
            return try JSONDecoder().decode(AuthResponse.self, from: Data(json.utf8))
        }

        let valid = try response(expiresIn: 3600)
        #expect((valid.tokenExpiration?.timeIntervalSinceNow ?? 0) > 3500)

        #expect(try response(expiresIn: 0).tokenExpiration == nil)
        #expect(try response(expiresIn: -5).tokenExpiration == nil)
    }
}

/// Keychain credential write safety. The real simulator keychain is not
/// available to the test runner in this environment (every SecItem call
/// returns -34018, verified with a raw probe), so the ordering contract is
/// verified through the injectable read/write/restore seams instead.
struct KeychainCredentialsTests {
    private let keychain = KeychainManager()

    @Test func successfulWriteDoesNotRestorePrevious() throws {
        var written: [Data] = []
        var restored: [Data] = []

        try keychain.writeReplacingPrevious(
            data: Data("new".utf8),
            read: { Data("old".utf8) },
            write: { written.append($0) },
            restore: { restored.append($0) }
        )

        #expect(written == [Data("new".utf8)])
        #expect(restored.isEmpty)
    }

    @Test func failedWriteRestoresPreviousAndThrows() {
        struct WriteFailure: Error {}

        var written: [Data] = []
        var restored: [Data] = []

        do {
            try keychain.writeReplacingPrevious(
                data: Data("new".utf8),
                read: { Data("old".utf8) },
                write: { written.append($0); throw WriteFailure() },
                restore: { restored.append($0) }
            )
            Issue.record("Expected the failed write to throw")
        } catch is WriteFailure {
            // Expected: the caller observes the failure instead of a silent success.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(written == [Data("new".utf8)])
        // The previous item is restored instead of being destroyed.
        #expect(restored == [Data("old".utf8)])
    }

    @Test func failedWriteWithoutPreviousStillThrows() {
        struct WriteFailure: Error {}

        var restored: [Data] = []

        do {
            try keychain.writeReplacingPrevious(
                data: Data("new".utf8),
                read: { nil },
                write: { _ in throw WriteFailure() },
                restore: { restored.append($0) }
            )
            Issue.record("Expected the failed write to throw")
        } catch is WriteFailure {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(restored.isEmpty)
    }
}