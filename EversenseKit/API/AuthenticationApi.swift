enum AuthenticationApi {
    private static let clientId = "eversenseMMAAndroid"
    private static let clientSecret = "6ksPx#]~wQ3U"

    private static let logger = EversenseLogger(category: "AuthenticationApi")

    static func login(cgmManager: EversenseCGMManager, username: String, password: String) async throws -> AuthResponse {
        guard let url = URL(string: cgmManager.state.apiZone.tokenUrl) else {
            logger.error("Could not create URL...")
            throw NSError(domain: "Could not create URL...", code: -1)
        }

        do {
            let message = [
                "grant_type=password",
                "client_id=\(clientId)",
                "client_secret=\(clientSecret)",
                "username=\(username)",
                "password=\(password)"
            ].joined(separator: "&")

            logger.debug("Logging in to eversensedms API...")

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = message.data(using: .utf8)

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                // The body can carry tokens: log the status and the OAuth failure
                // reason only.
                let message =
                    "Got invalid response from Authentication: HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)\(Self.failureReason(from: data))"

                logger.error(message)
                throw NSError(domain: message, code: -1)
            }

            logger.debug("Login completed!")
            return try! JSONDecoder().decode(AuthResponse.self, from: data)
        } catch {
            logger.error("Failed to do request: \(error.localizedDescription)")
            throw error
        }
    }

    /// Extracts the OAuth failure reason (`error` + `error_description`) from an
    /// error response, so field diagnosis keeps its meaning without logging the
    /// raw body.
    private static func failureReason(from data: Data) -> String {
        guard
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = json["error"] as? String
        else {
            return ""
        }

        if let description = json["error_description"] as? String {
            return " (\(error): \(description))"
        }

        return " (\(error))"
    }
}
