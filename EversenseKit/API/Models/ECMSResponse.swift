struct ECNSError: Decodable {
    let errorCode: Int?
    let fieldName: String?
    let description: String?

    var summary: String {
        [fieldName, description].compactMap { $0 }.joined(separator: ": ")
    }
}

private enum ECMSEnvelopeCodingKeys: String, CodingKey {
    case data = "data"
    case dataPascal = "Data"
    case success = "success"
    case successPascal = "Success"
    case isSuccess = "isSuccess"
    case isSuccessPascal = "IsSuccess"
    case errors = "errors"
}

private func decodeECMSSuccessFlag(from container: KeyedDecodingContainer<ECMSEnvelopeCodingKeys>) throws -> Bool? {
    for key in [ECMSEnvelopeCodingKeys.success, .successPascal, .isSuccess, .isSuccessPascal] {
        if let value = try container.decodeIfPresent(Bool.self, forKey: key) {
            return value
        }
    }
    return nil
}

struct ECMSEnvelopeStatus: Decodable {
    let success: Bool?
    let errors: [ECNSError]?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: ECMSEnvelopeCodingKeys.self)
        self.success = try decodeECMSSuccessFlag(from: container)
        self.errors = try container.decodeIfPresent([ECNSError].self, forKey: .errors)
    }
}

struct ECMSResponse<T: Decodable>: Decodable {
    let data: T?
    let success: Bool?
    let errors: [ECNSError]?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: ECMSEnvelopeCodingKeys.self)
        self.success = try decodeECMSSuccessFlag(from: container)
        self.errors = try container.decodeIfPresent([ECNSError].self, forKey: .errors)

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
