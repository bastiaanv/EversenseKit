import Foundation
import Security

enum SecureRandomError: Error {
    case generationFailed(status: OSStatus)
}

struct SecRandomNumberGenerator {
    /// Throws instead of trapping when the system RNG is unavailable.
    static func randomBytes(count: Int) throws -> Data {
        guard count > 0 else {
            return Data()
        }

        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { bytes -> OSStatus in
            guard let baseAddress = bytes.baseAddress else {
                return errSecParam
            }

            return SecRandomCopyBytes(kSecRandomDefault, count, baseAddress)
        }

        guard status == errSecSuccess else {
            throw SecureRandomError.generationFailed(status: status)
        }

        return data
    }
}
