enum EversenseError: LocalizedError, Equatable {
    case notConnected
    case connectionClosed
    case emptyRequest
    case timeout
    case invalidURL
    case authenticationFailed(reason: String)
    case invalidTokenExpiration
    case fleetSecretRequestFailed(statusCode: Int?)
    case ecmsRejected(reasons: [String])

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Not connected to the transmitter"
        case .connectionClosed:
            return "The transmitter connection was closed"
        case .emptyRequest:
            return "Refused to send an empty request to the transmitter"
        case .timeout:
            return "The transmitter did not respond in time"
        case .invalidURL:
            return "Could not create request URL"
        case let .authenticationFailed(reason):
            return "Got invalid response from Authentication: \(reason)"
        case .invalidTokenExpiration:
            return "Auth response contained an invalid expires_in"
        case let .fleetSecretRequestFailed(statusCode):
            return "Failed to fetch the fleet secret: HTTP \(statusCode ?? -1)"
        case let .ecmsRejected(reasons):
            return reasons.isEmpty ? "ECMS success=false" : reasons.joined(separator: "; ")
        }
    }
}
