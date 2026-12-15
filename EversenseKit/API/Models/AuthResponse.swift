struct AuthResponse: Codable {
    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case tokenType = "token_type"
        case expires
        case lastLogin
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try container.decode(String.self, forKey: .accessToken)
        expiresIn = try container.decode(Int.self, forKey: .expiresIn)
        tokenType = try container.decode(String.self, forKey: .tokenType)
        expires = try container.decode(String.self, forKey: .expires)
        lastLogin = try container.decode(String.self, forKey: .lastLogin)
    }

    let accessToken: String
    let expiresIn: Int
    let tokenType: String
    let expires: String
    let lastLogin: String

    /// The instant the access token expires. Nil when the server sent a
    /// non-positive `expires_in`, which would already be expired and must not
    /// be stored or used.
    var tokenExpiration: Date? {
        guard expiresIn > 0 else {
            return nil
        }
        return Date.now.addingTimeInterval(.seconds(Double(expiresIn)))
    }
}
