import CoreBluetooth

/// Owns one connected CBPeripheral: service discovery, the 365 handshake and
/// request/response writes.
///
/// Queue discipline:
/// - CoreBluetooth delegate callbacks arrive on the central's queue
///   (`BluetoothManager.managerQueue`); `write` callers run on their own thread
///   and are serialized by `writeSerialQueue`.
/// - `packet`, `writeQueue`, `writeResponse`, `requestCharacteristic`,
///   `isCleaningUp`, `needsHandshake`, `securityHandshakeCompleted` and
///   `isHandshaking` are only touched while holding `writeLock` (a recursive
///   lock). `connectCompletion` is guarded separately by `completionLock`.
/// - `writeLock` is never held while waiting on a response or calling into
///   `EversenseCGMManager`; snapshots are taken under the lock and used after.
class PeripheralManager: NSObject {
    private let logger = EversenseLogger(category: "PeripheralManager")
    let peripheral: CBPeripheral
    private let cgmManager: EversenseCGMManager
    private let cryptoUtil = CryptoUtil()

    /// Guards `connectCompletion` and `connectCompleted`: the CoreBluetooth
    /// delegate queue and the handshake Task can both end a connect, and only
    /// the first outcome may fire the completion (exactly-once).
    private let completionLock = NSLock()
    private var connectCompletion: ((ConnectFailure?) -> Void)?
    private var connectCompleted = false

    private var _securityHandshakeCompleted = false

    /// Set once the 365 auth flow has derived a session key; guarded by `writeLock`
    /// because the handshake Task writes it and the delegate queue reads it.
    private var securityHandshakeCompleted: Bool {
        get {
            writeLock.lock()
            defer { writeLock.unlock() }
            return _securityHandshakeCompleted
        }
        set {
            writeLock.lock()
            defer { writeLock.unlock() }
            _securityHandshakeCompleted = newValue
        }
    }
    private var service: CBService?
    private var requestCharacteristic: CBCharacteristic?

    /// Services and characteristics have been discovered; writes are possible.
    var isConfigured: Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        return requestCharacteristic != nil
    }

    /// The 365 handshake failed on this link, so nothing can be decrypted until it is retried.
    var needsHandshake: Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        return _needsHandshake
    }
    private var _needsHandshake = false

    /// A 365 handshake is running; a second one must not start over the same link.
    private var isHandshaking = false
    private var responseCharacteristic: CBCharacteristic?

    private var framingState = PacketFraming.State()
    private var packet: (any BasePacket)?
    private var writeQueue: EversenseKitDispatchGroup?
    private var writeResponse: AnyObject?
    /// Failure of the pending write (transmitter NACK or invalid response),
    /// thrown by `write` instead of surfacing as a timeout.
    private var writeError: (any Error)?
    private var isCleaningUp = false
    private let writeSerialQueue = DispatchQueue(label: "com.bastiaanv.eversensekit.peripheralWriteQueue")

    /// Protects `packet`, `writeQueue`, `writeResponse`, `writeError`,
    /// `isCleaningUp`, `requestCharacteristic`, `responseCharacteristic`,
    /// `isHandshaking`, `_needsHandshake` and `_securityHandshakeCompleted`,
    /// which are touched both by the thread performing the write and by the
    /// CoreBluetooth delegate.
    private let writeLock = NSRecursiveLock()

    private let maxPacketSize: Int

    init(peripheral: CBPeripheral, cgmManager: EversenseCGMManager, connectCompletion: @escaping (ConnectFailure?) -> Void) {
        self.peripheral = peripheral
        self.cgmManager = cgmManager
        self.connectCompletion = connectCompletion

        // Need the MTU for the 365 transmitter
        maxPacketSize = self.peripheral.maximumWriteValueLength(for: .withoutResponse)
        super.init()

        self.peripheral.delegate = self
    }

    func cleanup() {
        writeLock.lock()
        isCleaningUp = true
        // Drop the pending write so a late response cannot signal a group that
        // was already left, and the identity of the left group is the one that
        // was actually pending when cleanup ran.
        let writeAction = writeQueue
        writeQueue = nil
        writeResponse = nil
        writeError = nil
        packet = nil
        writeLock.unlock()

        writeAction?.leave()
    }

    func write<T>(_ packet: any BasePacket, timeout: TimeInterval = .seconds(5)) throws -> T {
        try writeSerialQueue.sync { [self] in
            var data = packet.getRequestData()
            guard !data.isEmpty else {
                // Nothing to send: fail immediately instead of waiting for the timeout.
                logger.error("Refusing to write an empty request packet", type: .send)
                throw NSError(domain: "Empty request data", code: 0, userInfo: nil)
            }

            let writeQ = EversenseKitDispatchGroup()
            writeQ.enter()

            let characteristic: CBCharacteristic
            writeLock.lock()
            // cleanup() may have run while we were queued waiting for the serial queue
            guard !isCleaningUp else {
                writeLock.unlock()
                writeQ.leave()
                throw NSError(domain: "PeripheralManager cleaned up", code: -1)
            }

            guard let currentCharacteristic = requestCharacteristic else {
                writeLock.unlock()
                writeQ.leave()
                logger.error("Not connected anymore...", type: .send)
                throw NSError(domain: "Not connected anymore...", code: 0, userInfo: nil)
            }
            characteristic = currentCharacteristic

            self.packet = packet
            writeQueue = writeQ
            writeResponse = nil
            writeError = nil
            writeLock.unlock()

            // Absolute deadline: chunk pacing below cannot consume the caller's
            // timeout budget, and the interval is not truncated to whole seconds.
            let deadline = DispatchTime.now().advanced(by: .milliseconds(Int((timeout * 1000).rounded())))

            if cgmManager.state.security == .none {
                // Request payloads can contain auth material and health data:
                // log the packet type and length only.
                logger.debug("[RAW] Writing \(type(of: packet)) - \(data.count) bytes", type: .send)
                peripheral.writeValue(data, for: characteristic, type: .withoutResponse)
            } else {
                if packet.responseType != Eversense365.PacketIds.AuthenticateV2ResponseId.rawValue {
                    data = cryptoUtil.encrypt(data: data)
                }
                let encodedMessage = try EncodingOperations.encode(data: data, chunkSize: maxPacketSize)
                for message in EncodingOperations.split(data: encodedMessage, chunkSize: maxPacketSize) {
                    logger.debug("[ENCODED] Writing \(type(of: packet)) chunk - \(message.count) bytes", type: .send)

                    peripheral.writeValue(message, for: characteristic, type: .withoutResponse)
                    // Pacing for the without-response writes; the deadline above
                    // already accounts for it.
                    Thread.sleep(forTimeInterval: .milliseconds(100))
                }
            }

            // Wait for response or timeout deadline...
            _ = writeQ.wait(timeout: deadline)

            writeLock.lock()
            writeQueue = nil
            let writeFailure = writeError
            let response = writeResponse as? T
            writeResponse = nil
            writeError = nil
            writeLock.unlock()

            // A transmitter NACK or invalid response outranks the timeout: the
            // caller must be able to tell a device failure from no response.
            if let writeFailure {
                throw writeFailure
            }

            guard let response else {
                throw NSError(domain: "Timeout has been hit...", code: 0, userInfo: nil)
            }

            return response
        }
    }

    /// Signals the pending write that its response (or error) has arrived.
    /// Returns false when there is no pending write.
    private func signalPendingWrite() -> Bool {
        writeLock.lock()
        let stream = writeQueue
        writeLock.unlock()

        guard let stream else {
            logger.warning("No pending writeQueue", type: .receive)
            return false
        }

        stream.leave()
        return true
    }

    private func failConnect(_ reason: ConnectFailure) {
        completionLock.lock()
        guard !connectCompleted else {
            completionLock.unlock()
            return
        }
        connectCompleted = true
        let completion = connectCompletion
        connectCompletion = nil
        completionLock.unlock()

        completion?(reason)
    }

    private func succeedConnect() {
        completionLock.lock()
        guard !connectCompleted else {
            completionLock.unlock()
            return
        }
        connectCompleted = true
        let completion = connectCompletion
        connectCompletion = nil
        completionLock.unlock()

        completion?(nil)
    }
}

extension PeripheralManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        if let error = error {
            logger.error("Got error while discovering services: \(error.localizedDescription)")
            failConnect(ConnectFailure.failedToDiscoverServices)
            return
        }

        self.service = peripheral.services?.first { $0.uuid == CBUUID.serviceUUID }
        guard let service = self.service else {
            logger.error("Service not found: \(peripheral.services?.map(\.uuid.uuidString) ?? [])")
            failConnect(ConnectFailure.failedToDiscoverServices)
            return
        }

        logger.debug("Start discovering characteristics...")
        peripheral.discoverCharacteristics(nil, for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        if let error = error {
            logger.error("Got error while discovering characteristics: \(error.localizedDescription)")
            failConnect(ConnectFailure.failedToDiscoverCharacteristics)
            return
        }

        // Ordered: `.none` is checked first, then falls back to the secure tiers.
        let tiers: [(security: SecurityType, requestUUID: CBUUID, responseUUID: CBUUID, log: String)] = [
            (
                .none,
                CBUUID.requestCharacteristicUUID,
                CBUUID.responseCharacteristicUUID,
                "[NONE security] Discovering completed -> Enabling notifing & send bleBondingInformation..."
            ),
            (
                .v2,
                CBUUID.requestCharacteristicSecureV2UUID,
                CBUUID.responseCharacteristicSecureV2UUID,
                "[V2 security] Discovering completed -> Enabling notifing..."
            )
        ]

        for tier in tiers {
            guard let requestCharacteristic = service.characteristics?.first(where: { $0.uuid == tier.requestUUID }),
                  let responseCharacteristic = service.characteristics?.first(where: { $0.uuid == tier.responseUUID })
            else {
                continue
            }

            cgmManager.updateState { $0.security = tier.security }
            writeLock.lock()
            self.requestCharacteristic = requestCharacteristic
            self.responseCharacteristic = responseCharacteristic
            writeLock.unlock()

            logger.debug(tier.log)
            peripheral.setNotifyValue(true, for: responseCharacteristic)
            return
        }

        logger.error("Characteristics could not found: \(service.characteristics ?? [])")
        failConnect(ConnectFailure.failedToDiscoverCharacteristics)
    }

    func peripheral(_: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        if let error = error {
            logger.error("Failed to write to uuid: \(characteristic.uuid.uuidString) - Error: \(error.localizedDescription)")
        }
    }

    func peripheral(_: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        if let error = error {
            logger.error("Failed to enable notify for \(characteristic.uuid.uuidString): \(error.localizedDescription)")
        } else {
            logger.info("Successfully enabled notify for \(characteristic.uuid.uuidString)")

            switch cgmManager.state.security {
            case .none:
                Task { writeNoneSecurity() }
            case .v2:
                runHandshakeV2()
            }
        }
    }

    private func runHandshakeV2() {
        writeLock.lock()
        guard !isHandshaking else {
            // A handshake is already running on this link; starting a second one
            // would interleave auth writes over the same session.
            writeLock.unlock()
            return
        }
        isHandshaking = true
        _needsHandshake = false
        writeLock.unlock()

        Task { [weak self] in
            guard let self else {
                return
            }

            await self.authFlowV2()
            self.finishHandshake()
        }
    }

    /// Clears the in-flight handshake flag and records whether the handshake
    /// succeeded. Synchronous so the lock use stays out of the Task's async
    /// context.
    private func finishHandshake() {
        writeLock.lock()
        isHandshaking = false
        _needsHandshake = !_securityHandshakeCompleted
        writeLock.unlock()
    }

    /// Retries the 365 handshake if the last attempt failed; no-op otherwise.
    func retryHandshakeIfNeeded() {
        guard needsHandshake else {
            return
        }
        runHandshakeV2()
    }

    func peripheral(_: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error {
            logger.error("Received error on value update: \(error.localizedDescription)", type: .receive)
            failConnect(.unknown(reason: "Received error on value update: \(error.localizedDescription)"))
            return
        }

        guard let data = characteristic.value else {
            logger.warning("Empty data received", type: .receive)
            return
        }

        let isE3 = cgmManager.state.security == .none
        guard PacketFraming.appendReceivedChunk(data, to: &framingState, isE3: isE3) else {
            return
        }
        var actualData = Data(framingState.payload)

        if !isE3, needsHandshake {
            // The transmitter is pushing to a link whose handshake failed; retry it now
            logger.info("Received data on an unauthenticated link, retrying handshake", type: .receive)
            framingState.reset()
            runHandshakeV2()
            return
        }

        if !isE3, securityHandshakeCompleted {
            // Only decrypt if packet is for 365 & not for Authentication
            actualData = cryptoUtil.decrypt(data: actualData)
            guard !actualData.isEmpty else {
                logger.error("Failed to decrypt payload", type: .receive)
                framingState.reset()
                return
            }
        }

        // Received payloads can contain auth material and health data: log the
        // length only.
        logger.debug("Received payload - \(actualData.count) bytes", type: .receive)
        framingState.reset()

        if handleKeepAlive(actualData) {
            return
        }

        if handleAlarm(actualData) {
            return
        }

        if handleErrorResponse(
            id: EversenseE3.PacketIds.errorResponseId.rawValue,
            handler: EversenseE3.handleError,
            data: actualData
        ) {
            return
        }

        if handleErrorResponse(
            id: Eversense365.PacketIds.ErrorResponseId.rawValue,
            handler: Eversense365.handleError,
            data: actualData
        ) {
            return
        }

        // From here we assume it is a normal packet
        handleNormalPacket(actualData, isE3: isE3)
    }

    // E3 keepalive + 365 push handling. Returns true when the packet was handled.
    private func handleKeepAlive(_ data: Data) -> Bool {
        if data[0] == EversenseE3.PacketIds.keepAlivePush.rawValue {
            // TODO: Detect alarm notification
            logger.debug("[E3] Got keep alive message", type: .receive)

            if cgmManager.state.recentGlucoseDateTime == nil || cgmManager.state.recentGlucoseDateTime!
                .addingTimeInterval(.minutes(4.5)) > Date.now
            {
                cgmManager.heartbeathOperation()
            }
            return true
        }

        guard PacketFraming.matchesNotification(data, pushId: .KeepAlive) else {
            return false
        }

        let packet = Eversense365.PushKeepAlivePacket()
        let response = packet.parseResponse(data: data)

        logger.debug(
            "[365] Got keep alive message - mostRecentGlucoseDatetime: \(response.mostRecenteGlucoseDatetime)",
            type: .receive
        )
        if response.mostRecenteGlucoseDatetime > (cgmManager.state.recentGlucoseDateTime ?? .distantPast) {
            cgmManager.heartbeathOperation()
        }

        return true
    }

    // 365 alarm-with-data. Returns true when the packet was handled.
    private func handleAlarm(_ data: Data) -> Bool {
        guard PacketFraming.matchesNotification(data, pushId: .AlarmWithData) else {
            return false
        }

        let packet = Eversense365.PushAlarmWithDataPacket(currentGlucose: cgmManager.state.recentGlucoseInMgDl ?? 0)
        let response = packet.parseResponse(data: data)
        guard response.alarm.code != .unknown else {
            logger.warning("[365] Received unknown alarm: \(response.alarmRaw)", type: .receive)
            return true
        }

        cgmManager.handleAlarm(alarms: EversenseCGMManager.alarms(afterPush: response.alarm, current: cgmManager.state.activeAlarms))

        logger.debug("[365] Received alarm", type: .receive)
        return true
    }

    // E3 (id 128) and 365 (id 255) error responses share the same shape; the ids are
    // exclusive to each family. Returns true when this packet was an error response.
    private func handleErrorResponse(id: UInt8, handler: (Data) -> TransmitterError, data: Data) -> Bool {
        guard data[0] == id else {
            return false
        }

        let error = handler(data)

        // Fail the pending write with the parsed error instead of letting it
        // surface as a timeout; an unsolicited error is simply logged by the
        // handler and dropped.
        writeLock.lock()
        writeError = error
        let stream = writeQueue
        writeQueue = nil
        writeLock.unlock()

        stream?.leave()
        return true
    }

    // Checksum, parse and signal the pending write. Assumes a normal packet.
    private func handleNormalPacket(_ data: Data, isE3: Bool) {
        var actualData = data

        writeLock.lock()
        let activePacket = packet
        writeLock.unlock()

        guard let activePacket else {
            logger.error("No active packet - \(actualData.count) bytes", type: .receive)
            return
        }

        guard activePacket.checkPacket(data: actualData, doChecksum: isE3) else {
            logger
                .warning(
                    "Received invalid response, invalid response code or checksum failed - \(actualData.count) bytes",
                    type: .receive
                )

            // Fail the pending write with a typed error instead of letting it
            // surface as a timeout — but only when the packet carries the
            // pending request's response type (a bad response id or checksum).
            // A packet of any other type is an unsolicited push: leave the
            // write waiting for its real response, as before.
            guard actualData.first == activePacket.responseType else {
                return
            }

            writeLock.lock()
            let stream = writeQueue
            writeQueue = nil
            if stream != nil {
                writeError = TransmitterError.invalidResponse(receivedLength: actualData.count)
            }
            writeLock.unlock()

            stream?.leave()
            return
        }

        if isE3 {
            actualData = actualData.subdata(in: 1 ..< actualData.count - 2)
        }

        let parsedResponse = activePacket.parseResponse(data: actualData) as AnyObject

        writeLock.lock()
        writeResponse = parsedResponse
        let stream = writeQueue
        writeQueue = nil
        writeLock.unlock()

        guard let stream else {
            logger.warning("No pending writeQueue - \(actualData.count) bytes", type: .receive)
            return
        }

        stream.leave()
    }
}

// Eversense E3 specific auth flow
extension PeripheralManager {
    private func writeNoneSecurity() {
        do {
            let _: EversenseE3.SaveBleBondingInformationResponse = try write(EversenseE3.SaveBleBondingInformationPacket())

            cgmManager.readGlucoseAfterConnect(self)
            EversenseE3.fullSync(peripheralManager: self, cgmManager: cgmManager)
            succeedConnect()
        } catch {
            logger.error("Failed to SaveBleBondingInformationResponse: \(error.localizedDescription)")
            failConnect(.failedToFetchFleetKey(reason: error.localizedDescription))
        }
    }
}

// Eversense 365 specific auth flow
extension PeripheralManager {
    private func authFlowV2() async {
        // One credential snapshot for the flow: the keychain item wins per
        // field, plaintext state fills gaps while a failed migration has not
        // been retried.
        var credentials = cgmManager.storedCredentials ?? Credentials()

        if credentials.publicKeyV2 == nil || credentials.privateKeyV2 == nil || credentials.clientIdV2 == nil {
            do {
                let (newPrivateKey, newPublicKey, newClientId) = try cryptoUtil.generateKeyPair()
                try cgmManager.keychain.updateEversenseCredentials { stored in
                    stored.publicKeyV2 = newPublicKey
                    stored.privateKeyV2 = newPrivateKey
                    stored.clientIdV2 = newClientId
                }
                credentials.publicKeyV2 = newPublicKey
                credentials.privateKeyV2 = newPrivateKey
                credentials.clientIdV2 = newClientId
            } catch {
                logger.error("Failed to generate or store keypair: \(error.localizedDescription)")
                failConnect(.preconditionFailed(reason: "Failed to generate keypair..."))
                return
            }
        }

        guard
            let clientId = credentials.clientIdV2,
            let privateKey = credentials.privateKeyV2
        else {
            logger.error("Failed to generate keypair")
            failConnect(.preconditionFailed(reason: "Failed to generate keypair..."))
            return
        }

        var hasEnteredAuthFlow = false

        do {
            if credentials.certificateV2 == nil {
                hasEnteredAuthFlow = true
                guard
                    let username = credentials.username,
                    let password = credentials.password,
                    let publicKey = credentials.publicKeyV2
                else {
                    logger.error("Missing credentials...")
                    failConnect(.preconditionFailed(reason: "Missing credentials..."))
                    return
                }

                let whoAmIResponse: Eversense365.AuthWhoAmIResponse =
                    try write(Eversense365.AuthWhoAmIPacket(secret: clientId))

                let accessResponse = try await AuthenticationApi.login(
                    cgmManager: cgmManager,
                    username: username,
                    password: password
                )

                func requestCertificate(flags: Bool) async -> SecureKeyResponse? {
                    await KeyVaultApi.getFleetSecretV2(
                        cgmManager: cgmManager,
                        accessToken: accessResponse.accessToken,
                        serialNumber: whoAmIResponse.serialNumber.base64Safe(),
                        nonce: whoAmIResponse.nonce.base64Safe(),
                        flags: flags,
                        kpClientUniqueId: publicKey.subdata(in: 27 ..< publicKey.count).base64Safe()
                    )
                }

                var fleetSecret = await requestCertificate(flags: whoAmIResponse.flags)

                // The meaning of the WhoAmI flag bytes isn't confirmed. Some transmitters report
                // 01 00 (parsed as tx_flags=false) yet the key vault only returns their
                // certificate for tx_flags=true, answering IsKeyAvailable=false otherwise.
                // When no certificate comes back, ask once more with the flag inverted.
                if fleetSecret?.result.certificate == nil {
                    logger.warning(
                        "No certificate for tx_flags=\(whoAmIResponse.flags) " +
                            "(IsKeyAvailable=\(fleetSecret?.result.isKeyAvailable.description ?? "nil")), " +
                            "retrying with tx_flags=\(!whoAmIResponse.flags)"
                    )
                    let retry = await requestCertificate(flags: !whoAmIResponse.flags)
                    if retry?.result.certificate != nil {
                        logger.info("Got certificate with tx_flags=\(!whoAmIResponse.flags)")
                        fleetSecret = retry
                    }
                }

                guard let fleetSecret = fleetSecret,
                      fleetSecret.status == "Success",
                      let certificate = fleetSecret.result.certificate
                else {
                    logger.error("FleetSecret is empty or is missing information...")
                    let reason = fleetSecret?.result.isKeyAvailable == false
                        ? "Eversense has no key for this transmitter on your account (IsKeyAvailable=false)."
                        : "FleetSecret is empty..."
                    failConnect(.preconditionFailed(reason: reason))
                    return
                }

                try cgmManager.keychain.updateEversenseCredentials { stored in
                    stored.certificateV2 = certificate
                }
                guard let certificateData = Data(hexString: certificate) else {
                    // The certificate is key material: log its length only.
                    logger.error("Could not parse certificate - \(certificate.count) chars")
                    failConnect(.preconditionFailed(reason: "No cert available..."))
                    return
                }

                logger.debug("Sending IDENTITY...")
                let _: Eversense365
                    .AuthIdentityResponse = try write(Eversense365.AuthIdentityPacket(secret: certificateData))
            } else {
                logger.info("Skipping online keyVault call, certificate already set")
            }

            let (ephemPrivateKey, ephemPublicKey, salt, digitalSignature) = try cryptoUtil.generateEphem(privateKey: privateKey)
            guard digitalSignature.count == 64 else {
                logger.error("Generated an invalid signature - length: \(digitalSignature.count)")
                failConnect(.preconditionFailed(reason: "Signature failed..."))
                return
            }

            logger.debug("Sending START...")
            let startResponse: Eversense365.AuthStartResponse = try write(Eversense365.AuthStartPacket(
                clientId: clientId,
                ephemPublicKey: ephemPublicKey,
                salt: salt,
                digitalSignature: digitalSignature
            ))

            guard startResponse.sessionPublicKey.count > 6 else {
                failConnect(.preconditionFailed(reason: "Auth flow failed"))
                return
            }

            try cryptoUtil.generateSessionKey(
                sessionPublicKey: startResponse.sessionPublicKey,
                privateKey: ephemPrivateKey,
                salt: salt
            )

            securityHandshakeCompleted = true
            cgmManager.readGlucoseAfterConnect(self)
            Eversense365.fullSync(peripheralManager: self, cgmManager: cgmManager)
            succeedConnect()

        } catch {
            if hasEnteredAuthFlow {
                // Only reset certificate if auth flow failed
                try? cgmManager.keychain.updateEversenseCredentials { $0.certificateV2 = nil }
            }

            logger.error("Failed to write Auth v2 - \(error.localizedDescription)")
            failConnect(.failedToFetchFleetKey(reason: "Failed to write Auth v2 - \(error.localizedDescription)"))
            return
        }
    }
}
