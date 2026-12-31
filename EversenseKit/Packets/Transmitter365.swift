import LoopKit

extension Eversense365 {
    static let fakeAppVersion = "8.0.4"
    static let logger = EversenseLogger(category: "TransmitterState365")
    static var sensorIdLength = 0x00

    static func readGlucoseData(
        cgmManager: EversenseCGMManager,
        peripheralManager: PeripheralManager,
        lastGlucoseTimestamp: Date
    ) -> [CGMReading]? {
        do {
            logger.debug("sending GetGlucoseLogRangePacket...")
            let glucoseRange: GetLogRangeResponse = try peripheralManager
                .write(GetLogRangePacket(communicationVersion: cgmManager.state.communicationProtocol, logType: LogTypes.Glucose))

            guard let range = RangeCalculator.calculateGlucoseRange(
                rangeFrom: glucoseRange.rangeFrom,
                rangeTo: glucoseRange.rangeTo,
                lastGlucoseTimestamp: lastGlucoseTimestamp
            ) else {
                logger.warning("[365] Invalid glucose log range: \(glucoseRange.rangeFrom)-\(glucoseRange.rangeTo)")
                return nil
            }

            let historyResponse: GetGlucoseLogValuesResponse = try peripheralManager
                .write(GetGlucoseLogValuesPacket(from: range.from, to: range.to), timeout: .seconds(15))

            if cgmManager.state.shouldUploadToEversenseDMS {
                cgmManager.enqueueLogForDMS(loggedRecords(from: historyResponse.glucoseHistory, after: lastGlucoseTimestamp))
            }

            let samples = readings(
                from: historyResponse.glucoseHistory,
                after: lastGlucoseTimestamp,
                outOfRange: outOfRangeCondition(activeAlarms: cgmManager.state.activeAlarms)
            )

            // Records without a value are not read again
            if let newest = historyResponse.glucoseHistory.map(\.datetime).max(), newest > lastGlucoseTimestamp {
                cgmManager.updateState { $0.lastReadTimestamp = max($0.lastReadTimestamp ?? .distantPast, newest) }
            }

            logger.info(
                "[365] Glucose log range: \(glucoseRange.rangeFrom)-\(glucoseRange.rangeTo), read: \(range.from)-\(range.to), lastGlucoseTimestamp: \(lastGlucoseTimestamp), records: \(historyResponse.glucoseHistory.count), new: \(samples.map(\.logDescription))"
            )

            guard !samples.isEmpty else {
                return nil
            }

            return samples
        } catch {
            logger.error("[365] Something went wrong during readGlucoseData: \(error)")
            return nil
        }
    }

    static let belowRangeGlucoseInMgDl: UInt16 = 40
    static let aboveRangeGlucoseInMgDl: UInt16 = 400

    /// The Out of Range alarms are when the Eversense app shows LO or HI
    static func outOfRangeCondition(activeAlarms: [ActiveAlarm]) -> GlucoseCondition? {
        if activeAlarms.contains(where: { $0.code == .SeriouslyLowAlarm }) {
            return .belowRange
        }
        if activeAlarms.contains(where: { $0.code == .SeriouslyHighAlarm }) {
            return .aboveRange
        }
        return nil
    }

    private static func newRecords(_ history: [GlucoseHistoryItem], after lastGlucoseTimestamp: Date) -> [GlucoseHistoryItem] {
        history
            .filter { $0.datetime > lastGlucoseTimestamp }
            .sorted { $0.datetime < $1.datetime }
    }

    /// Every record as the transmitter logged it, including records without a value
    static func loggedRecords(from history: [GlucoseHistoryItem], after lastGlucoseTimestamp: Date) -> [CGMReading] {
        newRecords(history, after: lastGlucoseTimestamp).map {
            CGMReading(glucoseInMgDl: $0.loggedValueInMgDl, datetime: $0.datetime, trend: $0.trend, raw: $0.raw)
        }
    }

    /// A record without a value is reported as LO or HI only when it is the newest record, it is recent, and the
    /// transmitter's Out of Range Low or High alarm is active. This is when the Eversense app shows LO or HI;
    /// otherwise it shows no glucose.
    static func readings(
        from history: [GlucoseHistoryItem],
        after lastGlucoseTimestamp: Date,
        outOfRange: GlucoseCondition?,
        now: Date = .now
    ) -> [CGMReading] {
        let records = newRecords(history, after: lastGlucoseTimestamp)

        return records.enumerated().compactMap { index, record in
            if let value = record.valueInMgDl {
                return CGMReading(glucoseInMgDl: value, datetime: record.datetime, trend: record.trend, raw: record.raw)
            }

            guard let outOfRange, index == records.count - 1, now.timeIntervalSince(record.datetime) <= .minutes(10) else {
                return nil
            }
            return CGMReading(
                glucoseInMgDl: outOfRange == .belowRange ? belowRangeGlucoseInMgDl : aboveRangeGlucoseInMgDl,
                datetime: record.datetime,
                trend: nil,
                raw: record.raw,
                condition: outOfRange
            )
        }
    }

    private static func getRecentGlucose(peripheralManager: PeripheralManager) -> GetGlucoseDataResponse? {
        do {
            let response: GetGlucoseDataResponse = try peripheralManager.write(GetGlucoseDataPacket())
            guard response.glucoseInMgDl < 0x01C2 else {
                let message =
                    "Invalid Glucose data - value: \(response.glucoseInMgDl) mg/dl, timestamp: \(response.glucoseDatetime)"
                logger.warning(message)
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
            logger.info(
                "[365] Active alarms: \(activeAlarms.alarms.map(\.code)), signal: \(signalStrength.signalStrength) (\(signalStrength.rawValue)), battery: \(sensorInformation.batteryLevel)%"
            )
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
                $0.transmitterModelNumber = sensorInformation.modelNumber
                $0.algorithmParameterFormatVersion = sensorInformation.algorithmParameterFormatVersion
                $0.transmitterOperationStart = sensorInformation.operationStartDate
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
                $0.calibrationPhaseStart = calibrationInfo.phaseStart
                $0.dmsCalibrationPhase = calibrationInfo.dmsPhaseName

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

    static func writeTransmitterSettings(
        peripheralManager: PeripheralManager,
        data: TransmitterSettings
    ) {
        do {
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
        } catch {
            logger.error("[365] Something went wrong setting transmitter settings: \(error)")
        }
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
            logger.info("Sending SetBloodGlucosePointPacket - glucose: \(glucoseInMgDl)mg/dl, timestamp: \(timestamp)")

            let _: SetBloodGlucosePointResponse = try cgmManager.bluetoothManager
                .write(SetBloodGlucosePointPacket(glucoseInMgDl: glucoseInMgDl, timestamp: timestamp))

            logger.info("[365] Calibation has been send - timestamp: \(Date.now)")
        } catch {
            logger.error("[365] Something went wrong during calibration: \(error)")
            throw error
        }
    }

    static func handleError(data: Data) {
        // TODO: Emit error
        logger.warning("Received error from transmitter - data: \(data.hexString())")
    }
}
