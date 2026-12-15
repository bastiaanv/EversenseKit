/// A failure reported by the transmitter dispatch layer, so a rejected or
/// malformed request is distinguishable from a timeout and from an empty
/// result. Thrown by `PeripheralManager.write` instead of surfacing as a
/// generic timeout.
enum TransmitterError: Error, Equatable {
    /// The transmitter rejected the request with a documented error code.
    case commandError(CommandError, payloadLength: Int)
    /// The transmitter rejected the request with an unrecognized code.
    case unknownCommandError(code: UInt16, payloadLength: Int)
    /// An error response arrived that is too short to carry an error code.
    case malformedErrorPayload(length: Int)
    /// A response arrived that did not match the pending request (wrong type,
    /// wrong response id or failed checksum).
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
    /// Parses a transmitter error response. E3 (id 128) and 365 (id 255) share
    /// the same shape: the id byte followed by a little-endian UInt16 code.
    /// The payload can carry health data: only the code and length are ever
    /// logged or exposed.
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