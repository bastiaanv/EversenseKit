enum TransmitterError: Error, Equatable {
    case commandError(CommandError, payloadLength: Int)
    case unknownCommandError(code: UInt16, payloadLength: Int)
    case malformedErrorPayload(length: Int)
    case invalidResponse(receivedLength: Int)
}

extension TransmitterError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case let .commandError(error, _):
            return "Transmitter rejected the request: \(error)"
        case let .unknownCommandError(code, _):
            return "Transmitter rejected the request with unknown error code \(code)"
        case let .malformedErrorPayload(length):
            return "Transmitter sent an unparsable error response (\(length) bytes)"
        case let .invalidResponse(length):
            return "Transmitter response failed validation (\(length) bytes)"
        }
    }
}

extension TransmitterError {
    // E3 (id 128) and 365 (id 255) share this layout: bytes 2-3 are the little-endian error code
    static func parseErrorResponse(data: Data) -> TransmitterError {
        guard data.count >= 4 else {
            return .malformedErrorPayload(length: data.count)
        }

        let code = (UInt16(data[3]) << 8) | UInt16(data[2])
        guard let error = CommandError(rawValue: code) else {
            return .unknownCommandError(code: code, payloadLength: data.count)
        }
        return .commandError(error, payloadLength: data.count)
    }
}