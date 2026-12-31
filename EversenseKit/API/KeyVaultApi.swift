enum KeyVaultApi {
    private static let transmitterNo = "000000"
    private static let clientNo = 2
    private static let clientType = 128

    private static let logger = EversenseLogger(category: "KeyVaultApi")

    static func getFleetSecret(cgmManager: EversenseCGMManager, accessToken: String) async throws -> SecureKeyResponse {
        let message = [
            "transmitterNo=\(transmitterNo)",
            "clientNo=\(clientNo)"
        ].joined(separator: "&")

        guard let url = URL(string: "\(cgmManager.state.apiZone.keyVaultUrl)/GetTxFleetSecret?\(message)") else {
            logger.error("Could not create URL...")
            throw EversenseError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.allHTTPHeaderFields = ["Authorization": "Bearer \(accessToken)"]

        let (data, response) = try await URLSession.shared.data(for: request)
        // The body carries the fleet secret: log the status only.
        logger.info("Received response from KeyVault GetTxFleetSecret: \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            logger.error("Got invalid response from KeyVault GetTxFleetSecret")
            throw EversenseError.fleetSecretRequestFailed(statusCode: (response as? HTTPURLResponse)?.statusCode)
        }

        return try JSONDecoder().decode(SecureKeyResponse.self, from: data)
    }

    static func getFleetSecretV2(
        cgmManager: EversenseCGMManager,
        accessToken: String,
        serialNumber: String,
        nonce: String,
        flags: Bool,
        kpClientUniqueId: String
    ) async -> SecureKeyResponse? {
        let message = [
            "tx_flags=\(flags)",
            "txSerialNumber=\(serialNumber)",
            "nonce=\(nonce)",
            "clientNo=\(clientNo)",
            "clientType=\(clientType)",
            "kp_client_unique_id=\(kpClientUniqueId)"
        ].joined(separator: "&")

        guard let url = URL(string: "\(cgmManager.state.apiZone.keyVaultUrl)/GetTxCertificate?\(message)") else {
            logger.error("Could not create URL...")
            return nil
        }

        // The query carries the transmitter serial and nonce: log the endpoint only.
        logger.debug("Sending request to KeyVault GetTxCertificate")
        do {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.allHTTPHeaderFields = ["Authorization": "Bearer \(accessToken)"]

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                logger.error(
                    "Got invalid response from KeyVault GetTxCertificate: \((response as? HTTPURLResponse)?.statusCode ?? -1)"
                )
                return nil
            }

            // The body carries the fleet secret certificate: log the status only.
            logger.info("Received response from KeyVault GetTxCertificate: \((response as? HTTPURLResponse)?.statusCode ?? -1)")
            return try JSONDecoder().decode(SecureKeyResponse.self, from: data)
        } catch {
            logger.error("Failed to do request: \(error.localizedDescription)")
            return nil
        }
    }
}
