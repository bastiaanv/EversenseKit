import LoopKit

extension EversenseE3 {
    static let fakeAppVersion = "8.0.1"
    static let logger = EversenseLogger(category: "TransmitterStateE3")
    static let maxGlucose: UInt16 = 450 // mg/dl

    static func readGlucoseData(
        peripheralManager: PeripheralManager,
        cgmManager _: EversenseCGMManager,
        lastGlucoseTimestamp: Date
    ) -> [CGMReading]? {
        do {
            guard let mostRecentGlucose = getRecentGlucose(peripheralManager: peripheralManager) else {
                return nil
            }

            logger.debug("Sending GetLogRangePacket...")
            let glucoseRange: GetLogRangeResponse = try peripheralManager.write(GetLogRangePacket(type: .bloodGlucose))
            let range = RangeCalculator.calculateGlucoseRange(
                rangeFrom: glucoseRange.rangeFrom,
                rangeTo: glucoseRange.rangeTo,
                lastGlucoseTimestamp: lastGlucoseTimestamp
            )

            let message =
                "GetLogValuePacket -  from: \(range.from), to: \(range.to), lastGlucoseTimestamp: \(lastGlucoseTimestamp)"
            logger.debug(message)

            let (glucoseHistory, completed) = readGlucoseLogPages(
                from: range.from,
                to: range.to,
                maxGlucose: maxGlucose
            ) { index in
                try peripheralManager.write(GetGlucoseLogPacket(index: index))
            }

            // Pagination aborted: deliver nothing so the read cursor does not
            // advance and the next heartbeat retries the whole window.
            guard completed else {
                return nil
            }

            // De-duplicate by timestamp: a repeated page would deliver the
            // same reading twice.
            var seenDatetimes = Set<Date>()
            var samples = glucoseHistory
                .filter { $0.datetime > lastGlucoseTimestamp && $0.datetime != mostRecentGlucose.datetime }
                .sorted { $0.datetime < $1.datetime }
                .compactMap { page -> CGMReading? in
                    guard seenDatetimes.insert(page.datetime).inserted else {
                        return nil
                    }
                    return CGMReading(
                        glucoseInMgDl: page.glucoseInMgDl,
                        datetime: page.datetime,
                        trend: nil,
                        raw: ""
                    )
                }
            samples.append(CGMReading(
                glucoseInMgDl: mostRecentGlucose.glucoseInMgDl,
                datetime: mostRecentGlucose.datetime,
                trend: mostRecentGlucose.trend,
                raw: ""
            ))

            logger.info("[E3] Glucose data read  - timestamp: \(Date.now), count: \(samples.count)")
            return samples
        } catch {
            logger.error("[E3] Something went wrong during readGlucoseData: \(error)")
            return nil
        }
    }

    /// Reads the glucose log pages one at a time, retrying a failing page
    /// once. If it still fails, pagination stops and `completed == false`
    /// tells the caller to retry the whole window instead of silently
    /// dropping the pages already read.
    static func readGlucoseLogPages(
        from: UInt32,
        to: UInt32,
        maxGlucose: UInt16,
        fetchPage: (UInt32) throws -> GetGlucoseLogResponse
    ) -> (pages: [GetGlucoseLogResponse], completed: Bool) {
        var pages: [GetGlucoseLogResponse] = []

        for index in from ... to {
            let pageResponse: GetGlucoseLogResponse
            do {
                pageResponse = try fetchPage(index)
            } catch {
                do {
                    pageResponse = try fetchPage(index)
                } catch {
                    logger.warning(
                        "[E3] Glucose log page \(index) failed after retry - error: \(error.localizedDescription)"
                    )
                    return (pages, false)
                }
            }

            if pageResponse.glucoseInMgDl >= maxGlucose {
                // Health values stay out of logs; the timestamp pins the bad sample.
                logger.warning("Received invalid Glucose data - timestamp sample: \(pageResponse.datetime)")
                continue
            }

            pages.append(pageResponse)
        }

        return (pages, true)
    }

    private static func getRecentGlucose(peripheralManager: PeripheralManager) -> GetCurrentGlucoseResponse? {
        do {
            logger.debug("Sending GetCurrentGlucosePacket...")
            let glucoseData: GetCurrentGlucoseResponse = try peripheralManager.write(GetCurrentGlucosePacket())

            guard glucoseData.glucoseInMgDl < maxGlucose else {
                logger.error("Received invalid Glucose data - timestamp sample: \(glucoseData.datetime)")
                return nil
            }

            return glucoseData
        } catch {
            logger.error("[E3] Failed to get recent glucose: \(error.localizedDescription)")
            return nil
        }
    }

    private static func getSensorId(peripheralManager: PeripheralManager) -> Data? {
        do {
            logger.debug("Sending GetSensorIdPacket...")
            let response: GetSensorIdResponse = try peripheralManager.write(GetSensorIdPacket())
            return response.sensorId
        } catch {
            logger.error("[E3] Failed to get sensorId: \(error.localizedDescription)")
            return nil
        }
    }

    static func fullSync(
        peripheralManager: PeripheralManager,
        cgmManager: EversenseCGMManager
    ) {
        do {
            cgmManager.updateState { $0.isSyncing = true }

            let currentDateTime: GetCurrentDateTimeResponse = try peripheralManager
                .write(GetCurrentDateTimePacket())
            let timeDifference = currentDateTime.datetime.timeIntervalSince1970 - (Date.nowWithTimezone() ?? Date.now).timeIntervalSince1970
            if abs(timeDifference) >= TimeInterval.minutes(2) {
                logger.info("Updating transmitter datetime -> current date \(currentDateTime.datetime)")
                let _: SetCurrentDateTimeResponse = try peripheralManager
                    .write(SetCurrentDateTimePacket())
            }

            // Get MMA Features
            let mmaResponse: GetMmaFeaturesResponse = try peripheralManager
                .write(GetMmaFeaturesPacket())

            // Get battery percentage
            let batteryPercentage: GetBatteryPercentageResponse = try peripheralManager
                .write(GetBatteryPercentagePacket())

            // Do Ping
            let pingResponse: PingResponse = try peripheralManager.write(PingPacket())

            let sensorIdResponse: GetSensorIdResponse = try peripheralManager.write(GetSensorIdPacket())

            // Get Transmitter version & extended Version
            let versionResponse: GetVersionResponse = try peripheralManager
                .write(GetVersionPacket())
            let versionExtendedResponse: GetVersionExtendedResponse = try peripheralManager
                .write(GetVersionExtendedPacket())

            // Get last calibration datetime
            let lastCalibrationDate: GetLastCalibrationDateResponse = try peripheralManager
                .write(GetLastCalibrationDatePacket())
            let lastCalibrationTime: GetLastCalibrationTimeResponse = try peripheralManager
                .write(GetLastCalibrationTimePacket())
            let lastCalibration = Date.fromComponents(
                date: lastCalibrationDate.date,
                time: lastCalibrationTime.time
            )

            // Get current calibration phase
            let calibrationMode: CalibrationMode
            do {
                let isOneCalPhase: GetIsOneCalPhaseResponse = try peripheralManager
                    .write(GetIsOneCalPhasePacket())

                calibrationMode = isOneCalPhase.value ? .DailySingle : .DailyDual
            } catch {
                // Keep the .Default fallback, but make the failure visible
                // instead of silently collapsing it.
                logger.warning("[E3] Failed to read calibration phase, falling back to .Default - error: \(error.localizedDescription)")
                calibrationMode = .Default
            }

            let calibrationCount: GetCompletedCalibrationsCountResponse = try peripheralManager
                .write(GetCompletedCalibrationsCountPacket())
            let calibrationPhase: GetCurrentCalibrationPhaseResponse = try peripheralManager
                .write(GetCurrentCalibrationPhasePacket())
            let calibrationReadiness: GetCalibrationReadinessResponse = try peripheralManager
                .write(GetCalibrationReadinessPacket())

            let insertionDate: GetInsertionDateResponse = try peripheralManager.write(GetInsertionDatePacket())
            let insertionTime: GetInsertionTimeResponse = try peripheralManager.write(GetInsertionTimePacket())
            let activatedAt = Date.fromComponents(
                date: insertionDate.insertionDate,
                time: insertionTime.insertionTime
            )

            // Write the fake app version
            if let appVersion = SetAppVersionPacket.parseAppVersion(version: fakeAppVersion) {
                let _: SetAppVersionResponse = try peripheralManager
                    .write(SetAppVersionPacket(appVersion: appVersion))
            }

            // Get glucose alarms & status
            let glucoseAlarmsStatus: GetGlucoseAlertsAndStatusPacketResonse = try peripheralManager
                .write(GetGlucoseAlertsAndStatusPacket(currentGlucose: cgmManager.state.recentGlucoseInMgDl ?? 0))

            let vibrateMode: GetVibrateModeResponse = try peripheralManager
                .write(GetVibrateModePacket())

            // Get glucose alarm enabled & thresholds
            let isGlucoseAlarmEnabled: GetHighGlucoseAlarmEnabledResponse = try peripheralManager
                .write(GetHighGlucoseAlarmEnabledPacket())
            let lowGlucoseAlarm: GetLowGlucoseAlarmResponse = try peripheralManager
                .write(GetLowGlucoseAlarmPacket())
            let highGlucoseAlarm: GetHighGlucoseAlarmResponse = try peripheralManager
                .write(GetHighGlucoseAlarmPacket())

            // Get predictive values
            let isPredictionLowEnabled: GetPredictiveLowAlertsResponse = try peripheralManager
                .write(GetPredictiveLowAlertsPacket())
            let isPredictionHighEnabled: GetPredictiveHighAlertsResponse = try peripheralManager
                .write(GetPredictiveHighAlertsPacket())
            let predictionFallingInterval: GetPredictiveFallingTimeIntervalResponse = try peripheralManager
                .write(GetPredictiveFallingTimeIntervalPacket())
            let predictionRisingInterval: GetPredictiveRisingTimeIntervalResponse = try peripheralManager
                .write(GetPredictiveRisingTimeIntervalPacket())
            let predictionFallingThreshold: GetPredictiveFallingThresholdResponse = try peripheralManager
                .write(GetPredictiveFallingThresholdPacket())
            let predictionRisingThreshold: GetPredictiveRisingThresholdResponse = try peripheralManager
                .write(GetPredictiveRisingThresholdPacket())

            // Get rate values
            let isFallingRateEnabled: GetRateFallingAlertResponse = try peripheralManager
                .write(GetRateFallingAlertPacket())
            let isRisingRateEnabled: GetRateRisingAlertResponse = try peripheralManager
                .write(GetRateRisingAlertPacket())
            let rateFallingThreshold: GetRateFallingThresholdResponse = try peripheralManager
                .write(GetRateFallingThresholdPacket())
            let rateRisingThreshold: GetRateRisingThresholdResponse = try peripheralManager
                .write(GetRateRisingThresholdPacket())

            // Get interval values
            let bleDisconnect: GetBleDisconnectResponse = try peripheralManager.write(GetBleDisconnectPacket())
            let lowGlucoseInterval: GetLowGlucoseRepeatIntervalResponse = try peripheralManager
                .write(GetLowGlucoseRepeatIntervalPacket())
            let highGlucoseInterval: GetHighGlucoseRepeatIntervalResponse = try peripheralManager
                .write(GetHighGlucoseRepeatIntervalPacket())

            // Get signal strength
            let rawSignalStrength: GetSignalStrengthRawResponse = try peripheralManager
                .write(GetSignalStrengthRawPacket())

            cgmManager.updateState {
                $0.isSyncing = false
                $0.lastSynced = Date.now

                $0.mmaFeatures = mmaResponse.value
                $0.batteryPercentage = batteryPercentage.value.percentage()
                $0.transmitterId = pingResponse.transmitterId
                $0.sensorId = sensorIdResponse.sensorId
                $0.version = versionResponse.version
                $0.extVersion = versionExtendedResponse.extVersion

                $0.lastCalibration = lastCalibration
                $0.nextCalibration = lastCalibration.addingTimeInterval(.hours(24))
                $0.calibrationMode = calibrationMode
                $0.calibrationCount = calibrationCount.value
                $0.calibrationPhase = calibrationPhase.phase
                $0.calibrationReadiness = calibrationReadiness.calibrationReadiness

                $0.activatedAt = activatedAt
                $0.expiresAt = activatedAt.addingTimeInterval(.days(180))
                $0.vibrateMode = vibrateMode.value

                $0.isGlucoseHighAlarmEnabled = isGlucoseAlarmEnabled.value
                $0.lowGlucoseAlarmInMgDl = lowGlucoseAlarm.valueInMgDl
                $0.highGlucoseAlarmInMgDl = highGlucoseAlarm.valueInMgDl

                $0.isPredictionLowEnabled = isPredictionLowEnabled.value
                $0.isPredictionHighEnabled = isPredictionHighEnabled.value
                $0.predictionFallingInterval = predictionFallingInterval.value
                $0.predictionRisingInterval = predictionRisingInterval.value
                $0.predictionFallingThreshold = predictionFallingThreshold.value
                $0.predictionRisingThreshold = predictionRisingThreshold.value

                $0.isFallingRateEnabled = isFallingRateEnabled.value
                $0.isRisingRateEnabled = isRisingRateEnabled.value
                $0.rateFallingThreshold = rateFallingThreshold.value
                $0.rateRisingThreshold = rateRisingThreshold.value

                $0.repeatLowTimeout = lowGlucoseInterval.interval
                $0.repeatHighTimeout = highGlucoseInterval.interval
                $0.bleDisconnectTimeout = bleDisconnect.interval

                $0.signalStrength = rawSignalStrength.signalStrength
                $0.signalStrengthRaw = rawSignalStrength.rawValue
            }

            // Alarm side effects fire only once the sync has been applied; a
            // failure after this point must not raise alarms for an incomplete
            // sync. The alarms are re-read on the next sync.
            cgmManager.handleAlarm(alarms: glucoseAlarmsStatus.alarms)

            logger.info("[E3] Sync completed - timestamp: \(Date.now)")

        } catch {
            cgmManager.updateState { $0.isSyncing = false }

            logger.error("[E3] Something went wrong during full sync: \(error)")
        }
    }

    static func updateSignalStrength(cgmManager: EversenseCGMManager) -> GetSignalStrengthRawResponse? {
        do {
            let rawSignalStrength: GetSignalStrengthRawResponse = try cgmManager.bluetoothManager
                .write(GetSignalStrengthRawPacket())
            cgmManager.updateState {
                $0.signalStrength = rawSignalStrength.signalStrength
                $0.signalStrengthRaw = rawSignalStrength.rawValue
            }

            return rawSignalStrength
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

    /// Writes the transmitter settings. Throws when a write or its response
    /// fails, so callers can tell a failed write from a successful one.
    static func writeTransmitterSettings(
        peripheralManager: PeripheralManager,
        data: TransmitterSettings
    ) throws {
        let _: SetVibrateModeResponse = try peripheralManager.write(SetVibrateModePacket(enabled: data.vibrationMode))

        let _: SetHighGlucoseAlarmEnabledResponse = try peripheralManager
            .write(SetHighGlucoseAlarmEnabledPacket(enabled: data.glucoseHighEnabled))
        let _: SetHighGlucoseAlarmResponse = try peripheralManager
            .write(SetHighGlucoseAlarmPacket(value: data.glucoseHighInMgDl))
        let _: SetLowGlucoseAlarmResponse = try peripheralManager
            .write(SetLowGlucoseAlarmPacket(value: data.glucoseLowInMgDl))

        let _: SetRateRisingEnabledResponse = try peripheralManager
            .write(SetRateRisingEnabledPacket(enabled: data.rateRisingEnabled))
        let _: SetRateRisingThresholdResponse = try peripheralManager
            .write(SetRateRisingThresholdPacket(value: data.rateRisingThreshold))
        let _: SetRateFallingEnabledResponse = try peripheralManager
            .write(SetRateFallingEnabledPacket(enabled: data.rateFallingEnabled))
        let _: SetRateFallingThresholdResponse = try peripheralManager
            .write(SetRateFallingThresholdPacket(value: data.rateFallingThreshold))

        let _: SetPredictionHighEnabledResponse = try peripheralManager
            .write(SetPredictionHighEnabledPacket(enabled: data.predictiveHighEnabled))
        let _: SetPredictionHighTimeResponse = try peripheralManager
            .write(SetPredictionHighTimePacket(time: data.predictiveHighTime))
        let _: SetPredictionHighThresholdResponse = try peripheralManager
            .write(SetPredictionHighThresholdPacket(value: data.predictiveHighThreshold))
        let _: SetPredictionLowEnabledResponse = try peripheralManager
            .write(SetPredictionLowEnabledPacket(enabled: data.predictiveLowEnabled))
        let _: SetPredictionLowTimeResponse = try peripheralManager
            .write(SetPredictionLowTimePacket(time: data.predictiveLowTime))
        let _: SetPredictionLowThresholdResponse = try peripheralManager
            .write(SetPredictionLowThresholdPacket(value: data.predictiveLowThreshold))

        let _: SetBleDisconnectResponse = try peripheralManager.write(SetBleDisconnectPacket(interval: data.bleDisconnect))
        let _: SetLowGlucoseRepeatIntervalResponse = try peripheralManager
            .write(SetLowGlucoseRepeatIntervalDayPacket(interval: data.repeatAlarmLow))
        let _: SetLowGlucoseRepeatIntervalResponse = try peripheralManager
            .write(SetLowGlucoseRepeatIntervalNightPacket(interval: data.repeatAlarmLow))
        let _: SetHighGlucoseRepeatIntervalResponse = try peripheralManager
            .write(SetHighGlucoseRepeatIntervalDayPacket(interval: data.repeatAlarmHigh))
        let _: SetHighGlucoseRepeatIntervalResponse = try peripheralManager
            .write(SetHighGlucoseRepeatIntervalNightPacket(interval: data.repeatAlarmHigh))

        logger.info("[E3] Transmitter settings have been written - timestamp: \(Date.now)")
    }

    /// Parses and logs a transmitter error response, returning the typed error
    /// so `PeripheralManager` can fail the pending write with it.
    static func handleError(data: Data) -> TransmitterError {
        let error = TransmitterError.parseErrorResponse(data: data)
        // Redaction strategy: the payload is never logged, only the parsed
        // error, code or length.
        logger.warning("[E3] Received error from transmitter - \(error.localizedDescription)")
        return error
    }

    static func calibrateSensors(cgmManager: EversenseCGMManager, glucoseInMgDl: UInt16, timestamp: Date) throws {
        do {
            // The calibration glucose value is health data: log the timestamp only.
            logger.info("Sending SetBloodGlucosePointPacket - timestamp: \(timestamp)")

            let _: SetBloodGlucosePointResponse = try cgmManager.bluetoothManager
                .write(SetBloodGlucosePointPacket(glucoseInMgDl: glucoseInMgDl, timestamp: timestamp), timeout: .seconds(15))

            logger.info("[E3] Calibation has been send - timestamp: \(Date.now)")
        } catch {
            logger.error("[E3] Something went wrong during calibration: \(error)")
            throw error
        }
    }
}
