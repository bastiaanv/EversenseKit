import LoopKit

extension Eversense365 {
    static let fakeAppVersion = "8.0.4"
    static let logger = EversenseLogger(category: "TransmitterState365")

    /// Sensor ID length in bytes reported by the transmitter during
    /// GetSensorInformation. Guarded by `sensorIdLengthLock`: fullSync updates it
    /// on the CGM operation queue while packet parsing reads it on BLE/Task
    /// threads. A stored 0 (never set, e.g. before the first full sync) falls back
    /// to the firmware-documented length on read so offsets are never silently
    /// computed from zero.
    private static let sensorIdLengthLock = NSLock()
    private static var _sensorIdLength = 0x00

    static var sensorIdLength: Int {
        get {
            sensorIdLengthLock.lock()
            defer { sensorIdLengthLock.unlock() }
            return _sensorIdLength == 0x00 ? 0x0A : _sensorIdLength
        }
        set {
            sensorIdLengthLock.lock()
            defer { sensorIdLengthLock.unlock() }
            _sensorIdLength = newValue
        }
    }

    static func readGlucoseData(
        cgmManager: EversenseCGMManager,
        peripheralManager: PeripheralManager,
        lastGlucoseTimestamp: Date
    ) -> [CGMReading]? {
        do {
            logger.debug("sending GetGlucoseLogRangePacket...")
            let glucoseRange: GetLogRangeResponse = try peripheralManager
                .write(GetLogRangePacket(communicationVersion: cgmManager.state.communicationProtocol, logType: LogTypes.Glucose))

            let range = RangeCalculator.calculateGlucoseRange(
                rangeFrom: glucoseRange.rangeFrom,
                rangeTo: glucoseRange.rangeTo,
                lastGlucoseTimestamp: lastGlucoseTimestamp
            )

            let message =
                "GetLogValuePacket -  from: \(range.from), to: \(range.to), lastGlucoseTimestamp: \(lastGlucoseTimestamp)"
            logger.debug(message)

            let historyResponse: GetGlucoseLogValuesResponse = try peripheralManager
                .write(GetGlucoseLogValuesPacket(from: range.from, to: range.to), timeout: .seconds(15))

            let samples = historyResponse.glucoseHistory
                .filter { $0.datetime > lastGlucoseTimestamp }
                .sorted { $0.datetime < $1.datetime }
                .map {
                    CGMReading(
                        glucoseInMgDl: $0.valueInMgDl,
                        datetime: $0.datetime,
                        trend: $0.trend,
                        raw: $0.raw
                    )
                }

            guard !samples.isEmpty else {
                return nil
            }

            logger.info("[365] Glucose data read  - timestamp: \(Date.now), count: \(samples.count)")
            return samples
        } catch {
            logger.error("[365] Something went wrong during readGlucoseData: \(error)")
            return nil
        }
    }

    private static func getRecentGlucose(peripheralManager: PeripheralManager) -> GetGlucoseDataResponse? {
        do {
            let response: GetGlucoseDataResponse = try peripheralManager.write(GetGlucoseDataPacket())
            guard response.glucoseInMgDl < 0x01C2 else {
                // Health values stay out of logs; the timestamp pins the bad sample.
                logger.warning("Invalid Glucose data - timestamp: \(response.glucoseDatetime)")
                return nil
            }

            return response
        } catch {
            logger.error("Failed to fetch Glucose data - error: \(error.localizedDescription)")
            return nil
        }
    }

    static func fullSync(
        peripheralManager: PeripheralManager,
        cgmManager: EversenseCGMManager
    ) {
        do {
            cgmManager.updateState { $0.isSyncing = true }

            // Do Ping
            logger.debug("Sending PING")
            let _: PingResponse = try peripheralManager.write(PingPacket())

            // Get transmitter information
            logger.debug("Sending GetSensorInformationPacket")
            let sensorInformation: GetSensorInformationResponse = try peripheralManager
                .write(GetSensorInformationPacket())

            sensorIdLength = sensorInformation.sensorIdLength

            let timeDifference = sensorInformation.transmitterDatetime.timeIntervalSince1970 - (Date.nowWithTimezone() ?? Date.now)
                .timeIntervalSince1970
            if abs(timeDifference) >= TimeInterval.seconds(10) {
                logger.info("Updating transmitter datetime -> current date \(sensorInformation.transmitterDatetime)")
                let _: Eversense365.SetCurrentDateTimeResponse = try peripheralManager
                    .write(Eversense365.SetCurrentDateTimePacket())
            }

            // Fetch signal strength
            logger.debug("Sending GetSignalStrenghtPacket")
            let signalStrength: GetSignalStrenghtResponse = try peripheralManager.write(GetSignalStrenghtPacket())

            logger.debug("Sending GetCalibrationInfoPacket")
            let calibrationInfo: GetCalibrationInfoResponse = try peripheralManager.write(GetCalibrationInfoPacket())

            logger.debug("Sending SetAppVersionPacket")
            let _: SetAppVersionResponse = try peripheralManager.write(SetAppVersionPacket(appVersion: fakeAppVersion))

            logger.debug("Sending GetPatientSettingsPacket")
            let patientSettings: GetPatientSettingsResponse = try peripheralManager.write(GetPatientSettingsPacket())

            logger.debug("Sending GetActiveAlarmsPacket")
            let alarmsRequest = GetActiveAlarmsPacket(currentGlucose: cgmManager.state.recentGlucoseInMgDl ?? 0)
            let activeAlarms: GetActiveAlarmsResponse = try peripheralManager.write(alarmsRequest)
            cgmManager.handleAlarm(alarms: activeAlarms.alarms)

            cgmManager.updateState {
                $0.isSyncing = false
                $0.lastSynced = Date.now

                $0.transmitterId = sensorInformation.serialNumber
                $0.mmaFeatures = sensorInformation.mmaFeatures
                $0.sensorId = sensorInformation.sensorId
                $0.batteryPercentage = sensorInformation.batteryLevel
                $0.version = sensorInformation.version
                $0.extVersion = sensorInformation.extVersion
                $0.communicationProtocol = sensorInformation.communicationProtocolVersion
                $0.activatedAt = sensorInformation.insertionDate
                $0.expiresAt = sensorInformation.insertionDate.addingTimeInterval(.days(365))

                $0.signalStrengthRaw = signalStrength.rawValue
                $0.signalStrength = signalStrength.signalStrength

                $0.calibrationCount = UInt16(calibrationInfo.countCalibrations)
                $0.calibrationReadiness = calibrationInfo.calibrationReadiness
                $0.calibrationMode = calibrationInfo.calibrationMode
                $0.lastCalibration = calibrationInfo.lastCalibration
                $0.nextCalibration = calibrationInfo.nextCalibration

                $0.vibrateMode = patientSettings.vibrateMode
                $0.lowGlucoseAlarmInMgDl = patientSettings.lowGlucoseAlarmInMgDl
                $0.isGlucoseHighAlarmEnabled = patientSettings.highGlucoseEnabled
                $0.highGlucoseAlarmInMgDl = patientSettings.highGlucoseAlarmInMgDl
                $0.isPredictionLowEnabled = patientSettings.predictionLowEnabled
                $0.isPredictionHighEnabled = patientSettings.predictionHighEnabled
                $0.predictionFallingInterval = patientSettings.predictionFallingInterval
                $0.predictionRisingInterval = patientSettings.predictionRisingInterval
                $0.predictionFallingThreshold = patientSettings.predictionFallingThreshold
                $0.predictionRisingThreshold = patientSettings.predictionRisingThreshold
                $0.isFallingRateEnabled = patientSettings.rateFallingEnabled
                $0.isRisingRateEnabled = patientSettings.rateRisingEnabled
                $0.rateFallingThreshold = patientSettings.rateFallingThreshold
                $0.rateRisingThreshold = patientSettings.rateRisingThreshold
                $0.bleDisconnectTimeout = patientSettings.disconnectTimeout
                $0.repeatLowTimeout = patientSettings.repeatLowTimeout
                $0.repeatHighTimeout = patientSettings.repeatHighTimeout
            }

            if cgmManager.state.shouldUploadToEversenseDMS {
                do {
                    logger.debug("Reading battery logs")
                    let batteryLogRange: GetLogRangeResponse = try peripheralManager
                        .write(GetLogRangePacket(communicationVersion: cgmManager.state.communicationProtocol, logType: .Battery))

                    if let range = RangeCalculator.calculateRange(
                        lastRecord: cgmManager.state.lastBatteryRecord,
                        rangeFrom: batteryLogRange.rangeFrom,
                        rangeTo: batteryLogRange.rangeTo
                    ) {
                        let batteryLogResponse: GetBatteryLogResponse = try peripheralManager
                            .write(GetBatteryLogPacket(from: range.from, to: range.to))
                        cgmManager.updateState {
                            $0.lastBatteryRecord = batteryLogResponse.rangeTo
                            $0.batteryReadingsToUpload.append(contentsOf: batteryLogResponse.logs)
                        }
                    } else {
                        // Up-to-date, not a failure — but keep the skip visible.
                        logger.debug("[365] Battery log range is up-to-date, nothing to read")
                    }

                    logger.debug("Reading rawGlucose logs")
                    let rawGlucoseRange: GetLogRangeResponse = try peripheralManager
                        .write(GetLogRangePacket(
                            communicationVersion: cgmManager.state.communicationProtocol,
                            logType: .RawGlucose
                        ))

                    if let range = RangeCalculator.calculateRange(
                        lastRecord: cgmManager.state.lastRawGlucoseRecord,
                        rangeFrom: rawGlucoseRange.rangeFrom,
                        rangeTo: rawGlucoseRange.rangeTo
                    ) {
                        let rawGlucoseLogResponse: GetRawGlucoseLogResponse = try peripheralManager
                            .write(GetRawGlucoseLogPacket(from: range.from, to: range.to))
                        cgmManager.updateState {
                            $0.lastRawGlucoseRecord = rawGlucoseLogResponse.rangeTo
                            $0.rawGlucoseReadingsToUpload.append(contentsOf: rawGlucoseLogResponse.logs)
                        }
                    } else {
                        // Up-to-date, not a failure — but keep the skip visible.
                        logger.debug("[365] Raw glucose log range is up-to-date, nothing to read")
                    }
                } catch {
                    logger.error("[365] Failed to read DMS diagnostic logs: \(error)")
                }
            }

            logger.info("[365] Sync completed - timestamp: \(Date.now)")

        } catch {
            cgmManager.updateState { $0.isSyncing = false }
            logger.error("[365] Something went wrong during full sync: \(error)")
        }
    }

    /// Writes the transmitter settings. Throws when a write or its response
    /// fails, so callers can tell a failed write from a successful one.
    static func writeTransmitterSettings(
        peripheralManager: PeripheralManager,
        data: TransmitterSettings
    ) throws {
        logger.debug("Write vibration")
        let _: SetDoNotDisturbResponse = try peripheralManager.write(SetDoNotDisturbRequest(vibrationEnabled: data.vibrationMode))

        logger.debug("Write glucose alerts")
        let _: SetHighGlucoseAlarmEnabledResponse = try peripheralManager
            .write(SetHighGlucoseAlarmEnabledPacket(enabled: data.glucoseHighEnabled))
        let _: SetHighGlucoseAlarmResponse = try peripheralManager
            .write(SetHighGlucoseAlarmPacket(value: data.glucoseHighInMgDl))
        let _: SetLowGlucoseAlarmResponse = try peripheralManager
            .write(SetLowGlucoseAlarmPacket(value: data.glucoseLowInMgDl))

        logger.debug("Write rate alerts")
        let _: SetRateRisingEnabledResponse = try peripheralManager
            .write(SetRateRisingEnabledPacket(enabled: data.rateRisingEnabled))
        let _: SetRateRisingThresholdResponse = try peripheralManager
            .write(SetRateRisingThresholdPacket(value: data.rateRisingThreshold))
        let _: SetRateFallingEnabledResponse = try peripheralManager
            .write(SetRateFallingEnabledPacket(enabled: data.rateFallingEnabled))
        let _: SetRateFallingThresholdResponse = try peripheralManager
            .write(SetRateFallingThresholdPacket(value: data.rateFallingThreshold))

        logger.debug("Write prediction alerts")
        let _: SetPredictionLowEnabledResponse = try peripheralManager
            .write(SetPredictionLowEnabledPacket(enabled: data.predictiveLowEnabled))
        let _: SetPredictionLowIntervalResponse = try peripheralManager
            .write(SetPredictionLowIntervalPacket(time: data.predictiveLowTime))
        let _: SetPredictionLowThresholdResponse = try peripheralManager
            .write(SetPredictionLowThresholdPacket(value: data.predictiveLowThreshold))
        let _: SetPredictionHighEnabledResponse = try peripheralManager
            .write(SetPredictionHighEnabledPacket(enabled: data.predictiveHighEnabled))
        let _: SetPredictionHighIntervalResponse = try peripheralManager
            .write(SetPredictionHighIntervalPacket(time: data.predictiveHighTime))
        let _: SetPredictionHighThresholdResponse = try peripheralManager
            .write(SetPredictionHighThresholdPacket(value: data.predictiveHighThreshold))

        logger.debug("Write timeouts")
        let _: SetBleDisconnectResponse = try peripheralManager.write(SetBleDisconnectPacket(interval: data.bleDisconnect))
        let _: SetRepeatLowGlucoseResponse = try peripheralManager
            .write(SetRepeatLowGlucosePacket(interval: data.repeatAlarmLow))
        let _: SetRepeatHighGlucoseResponse = try peripheralManager
            .write(SetRepeatHighGlucosePacket(interval: data.repeatAlarmHigh))

        logger.info("[365] Transmitter settings have been written - timestamp: \(Date.now)")
    }

    static func updateSignalStrength(cgmManager: EversenseCGMManager) -> GetSignalStrenghtResponse? {
        do {
            logger.debug("sending GetSignalStrenghtResponse...")
            let signalStrength: GetSignalStrenghtResponse = try cgmManager.bluetoothManager.write(GetSignalStrenghtPacket())
            cgmManager.updateState {
                $0.signalStrengthRaw = signalStrength.rawValue
                $0.signalStrength = signalStrength.signalStrength
            }

            return signalStrength
        } catch {
            logger.error("Failed to update signal strength - error: \(error)")
            return nil
        }
    }

    static func setDiagnosticMode(cgmManager: EversenseCGMManager, isEnabled: Bool) {
        do {
            logger.debug("sending \(isEnabled ? "enterDiagnosticModePhx2" : "exitDiagnosticModePhx2")...")
            let _: SetDiagnosticModeResponse = try cgmManager.bluetoothManager.write(SetDiagnosticModePacket(enabled: isEnabled))
        } catch {
            logger.error("Failed to set diagnostic mode: \(error)")
        }
    }

    static func calibrateSensors(cgmManager: EversenseCGMManager, glucoseInMgDl: UInt16, timestamp: Date) throws {
        do {
            // The calibration glucose value is health data: log the timestamp only.
            logger.info("Sending SetBloodGlucosePointPacket - timestamp: \(timestamp)")

            let _: SetBloodGlucosePointResponse = try cgmManager.bluetoothManager
                .write(SetBloodGlucosePointPacket(glucoseInMgDl: glucoseInMgDl, timestamp: timestamp))

            logger.info("[365] Calibation has been send - timestamp: \(Date.now)")
        } catch {
            logger.error("[365] Something went wrong during calibration: \(error)")
            throw error
        }
    }

    /// Parses and logs a transmitter error response, returning the typed error
    /// so `PeripheralManager` can fail the pending write with it.
    static func handleError(data: Data) -> TransmitterError {
        let error = TransmitterError.parseErrorResponse(data: data)
        // Redaction strategy: the payload is never logged, only the parsed
        // error, code or length.
        logger.warning("[365] Received error from transmitter - \(error.localizedDescription)")
        return error
    }
}
