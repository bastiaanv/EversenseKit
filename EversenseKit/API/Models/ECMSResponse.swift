/// One entry of the ECMS envelope's `errors` array (validation/business errors).
struct ECNSError: Decodable {
    let errorCode: Int?
    let fieldName: String?
    let description: String?

    /// Human-readable summary for logs and rejection messages.
    var summary: String {
        [fieldName, description].compactMap { $0 }.joined(separator: ": ")
    }
}

/// Envelope keys. The lowerCamelCase spellings are the live-verified production shape;
/// the alternatives are accepted defensively (see ECMSResponse).
private enum ECMSEnvelopeCodingKeys: String, CodingKey {
    case data = "data"
    case dataPascal = "Data"
    case success = "success"
    case successPascal = "Success"
    case isSuccess = "isSuccess"
    case isSuccessPascal = "IsSuccess"
    case errors = "errors"
}

/// Tolerant decoding of the envelope `success` flag: accepts `success`, `Success`,
/// `isSuccess`, `IsSuccess`; nil when none is present.
private func decodeECMSSuccessFlag(from container: KeyedDecodingContainer<ECMSEnvelopeCodingKeys>) throws -> Bool? {
    for key in [ECMSEnvelopeCodingKeys.success, .successPascal, .isSuccess, .isSuccessPascal] {
        if let value = try container.decodeIfPresent(Bool.self, forKey: key) {
            return value
        }
    }
    return nil
}

/// Status portion of the ECMS envelope, for responses whose payload is not needed
/// (e.g. upload evaluation). Same tolerant key handling as ECMSResponse.
struct ECMSEnvelopeStatus: Decodable {
    let success: Bool?
    let errors: [ECNSError]?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: ECMSEnvelopeCodingKeys.self)
        self.success = try decodeECMSSuccessFlag(from: container)
        self.errors = try container.decodeIfPresent([ECNSError].self, forKey: .errors)
    }
}

/// Decoder for the ECMS response envelope. Live-verified production shape:
/// `{ "data": <T>, "success": <bool>, "errors": [ { "errorCode": 1000, "fieldName": "...", "description": "..." } ] }`
/// Key casing is tolerated defensively: `data`/`Data`, `success`/`Success`/`isSuccess`/`IsSuccess`.
struct ECMSResponse<T: Decodable>: Decodable {
    let data: T?
    let success: Bool?
    let errors: [ECNSError]?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: ECMSEnvelopeCodingKeys.self)
        self.success = try decodeECMSSuccessFlag(from: container)
        self.errors = try container.decodeIfPresent([ECNSError].self, forKey: .errors)

        // Failure envelopes can carry a non-conforming payload (observed live:
        // `"data": false` with `"success": false`); skipping the payload decode lets
        // callers report the failure reason instead of a confusing typeMismatch.
        guard self.success != false else {
            self.data = nil
            return
        }

        if container.contains(.data) {
            self.data = try Self.decodePayload(container, forKey: .data, codingPath: decoder.codingPath)
        } else if container.contains(.dataPascal) {
            self.data = try Self.decodePayload(container, forKey: .dataPascal, codingPath: decoder.codingPath)
        } else {
            self.data = nil
        }
    }

    /// Decodes the envelope payload. A null or absent payload yields nil; a present
    /// payload of the wrong type is rethrown as a clear dataCorrupted error instead
    /// of a bare typeMismatch.
    private static func decodePayload(
        _ container: KeyedDecodingContainer<ECMSEnvelopeCodingKeys>,
        forKey key: ECMSEnvelopeCodingKeys,
        codingPath: [CodingKey]
    ) throws -> T? {
        do {
            return try container.decodeIfPresent(T.self, forKey: key)
        } catch let error as DecodingError {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: codingPath,
                    debugDescription: "ECMS envelope `\(key.stringValue)` payload does not match the expected type: \(error)"
                )
            )
        }
    }
}
