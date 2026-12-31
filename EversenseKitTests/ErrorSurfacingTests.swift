@testable import EversenseKit
import Foundation
import LoopKit
import Testing

struct ErrorSurfacingTests {
    @Test func parseErrorResponseParsesKnownCode() {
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

        #expect(EversenseE3.handleError(data: Data([128])) == .malformedErrorPayload(length: 1))
    }

    @Test func lateReplyToAnotherWriteDoesNotMatchPendingWrite() throws {
        let previous = Eversense365.SetHighGlucoseAlarmEnabledPacket(enabled: true)
        let pending = Eversense365.SetHighGlucoseAlarmPacket(value: 200)
        #expect(previous.responseType == pending.responseType)

        let lateReply = Data([previous.responseType, try #require(previous.responseId), 0])
        #expect(previous.matchesResponse(lateReply))
        #expect(!pending.matchesResponse(lateReply))
        #expect(!pending.matchesResponse(Data([pending.responseType])))
        #expect(!pending.matchesResponse(Data()))
    }

    @Test func responseWithFailedChecksumStillMatchesPendingWrite() {
        let pending = EversenseE3.SetVibrateModePacket(enabled: true)
        let corrupted = Data([pending.responseType, 0, 0, 0, 0xFF, 0xFF])
        #expect(!pending.checkPacket(data: corrupted, doChecksum: true))
        #expect(pending.matchesResponse(corrupted))
    }

    @Test func rejectionReasonOnlyForExplicitFailure() {
        func reason(_ json: String) -> String? { DMSApi.rejectionReason(in: Data(json.utf8)) }

        #expect(reason(#"{"success": false}"#) == "ECMS success=false")
        #expect(reason(#"{"success": false, "errors": [{"fieldName": "email", "description": "invalid"}]}"#) == "email: invalid")
        #expect(reason(#"{"success": true}"#) == nil)
        #expect(reason("") == nil)
    }

    @Test func decodeNowUsersThrowsOnRejectedEnvelope() {
        let json = #"{"success": false, "errors": [{"fieldName": "data", "description": "bad"}]}"#

        do {
            _ = try DMSApi.decodeNowUsers(from: Data(json.utf8))
            Issue.record("Expected the rejected envelope to throw")
        } catch {
            #expect(error.localizedDescription == "Eversense rejected the request: data: bad")
        }
    }

    @Test(arguments: [#"{"success": true}"#, #"{"success": true, "data": null}"#, #"{"success": true, "data": []}"#])
    func decodeNowUsersWithoutFollowersIsEmpty(json: String) throws {
        #expect(try DMSApi.decodeNowUsers(from: Data(json.utf8)).isEmpty)
    }

    @Test func decodeNowUsersThrowsOnMalformedList() {
        #expect(throws: DecodingError.self) {
            _ = try DMSApi.decodeNowUsers(from: Data(#"{"success": true, "data": [{"status": 1}]}"#.utf8))
        }
    }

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

// SecItem calls return -34018 (errSecMissingEntitlement) in the simulator test runner, so the keychain operations are injected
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
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(written == [Data("new".utf8)])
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
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(restored.isEmpty)
    }
}